package com.evcharger.reservation.service;

import com.evcharger.reservation.config.ReservationProperties;
import com.evcharger.reservation.domain.Reservation;
import com.evcharger.reservation.redis.LuaScripts;
import com.evcharger.reservation.redis.RedisKeys;
import java.time.Clock;
import java.util.ArrayList;
import java.util.List;
import java.util.UUID;
import java.util.regex.Pattern;
import org.springframework.stereotype.Service;
import redis.clients.jedis.JedisPooled;
import redis.clients.jedis.exceptions.JedisDataException;
import redis.clients.jedis.exceptions.JedisNoScriptException;

@Service
public class ReservationService {

  static final long MAX_SAFE_MILLIS = (1L << 53) - 1;
  private static final Pattern PILE_ID = Pattern.compile("[A-Za-z0-9_-]{1,64}");
  private static final Pattern CALLER_TOKEN = Pattern.compile("[A-Za-z0-9_.@-]{1,64}");
  private static final int MAX_PAGE = 200;

  private final JedisPooled jedis;
  private final ReservationProperties properties;
  private final Clock clock;
  private final String checkAndReserve;
  private final String deleteScript;
  private final String listScript;
  private volatile String checkSha;
  private volatile String deleteSha;
  private volatile String listSha;

  public ReservationService(JedisPooled jedis, ReservationProperties properties, Clock clock) {
    this.jedis = jedis;
    this.properties = properties;
    this.clock = clock;
    this.checkAndReserve = LuaScripts.load("lua/check_and_reserve.lua");
    this.deleteScript = LuaScripts.load("lua/delete.lua");
    this.listScript = LuaScripts.load("lua/list.lua");
  }

  public boolean available(String pileId, long start, long end) {
    requirePile(pileId);
    requireRange(start, end);
    return asLong(eval(checkAndReserve, () -> checkSha, sha -> checkSha = sha, keys(pileId),
        List.of(Long.toString(start), Long.toString(end), "check", "", "", now(), ""))) == 1L;
  }

  public Reservation create(String pileId, long start, long end, String owner, String idempotencyKey) {
    requirePile(pileId);
    requireRange(start, end);
    requireToken(owner, "X-Owner");
    requireToken(idempotencyKey, "Idempotency-Key");
    String id = UUID.randomUUID().toString();
    Object reply;
    try {
      reply = eval(checkAndReserve, () -> checkSha, sha -> checkSha = sha, keys(pileId),
          List.of(
              Long.toString(start),
              Long.toString(end),
              "reserve",
              id,
              owner,
              now(),
              idempotencyKey));
    } catch (JedisDataException ex) {
      String message = ex.getMessage() == null ? "" : ex.getMessage();
      if (message.contains("幂等键已用于不同的预约")) {
        throw new BadRequestException("幂等键已用于不同的预约");
      }
      throw ex;
    }
    List<?> row = asList(reply);
    long status = asLong(row.get(0));
    if (status == 0L) {
      throw new ReservationConflictException("该时段与已有预约冲突");
    }
    if (status != 1L && status != 2L) {
      throw new IllegalStateException("预约脚本返回了意外状态: " + status);
    }
    String storedId = String.valueOf(row.get(1));
    return new Reservation(storedId, pileId, start, end, owner);
  }

  public void delete(String pileId, String reservationId, String owner) {
    requirePile(pileId);
    requireToken(owner, "X-Owner");
    if (reservationId == null || reservationId.isBlank()) {
      throw new ReservationNotFoundException("预约不存在或不属于该充电桩");
    }
    long status = asLong(eval(deleteScript, () -> deleteSha, sha -> deleteSha = sha,
        List.of(RedisKeys.byStart(pileId), RedisKeys.byEnd(pileId), RedisKeys.bookings(pileId)),
        List.of(reservationId, owner)));
    if (status == -2L) {
      throw new ForbiddenException("只能删除自己的预约");
    }
    if (status != 1L) {
      throw new ReservationNotFoundException("预约不存在或不属于该充电桩");
    }
  }

  public List<Reservation> list(String pileId, int offset, int limit) {
    requirePile(pileId);
    if (offset < 0 || limit < 1 || limit > MAX_PAGE) {
      throw new BadRequestException("offset 不能为负，limit 必须在 1 到 " + MAX_PAGE + " 之间");
    }
    Object reply = eval(listScript, () -> listSha, sha -> listSha = sha,
        List.of(RedisKeys.byStart(pileId), RedisKeys.byEnd(pileId), RedisKeys.bookings(pileId)),
        List.of(now(), Integer.toString(offset), Integer.toString(limit)));
    List<?> flat = asList(reply);
    List<Reservation> reservations = new ArrayList<>(flat.size() / 2);
    for (int i = 0; i + 1 < flat.size(); i += 2) {
      reservations.add(parse(pileId, String.valueOf(flat.get(i)), String.valueOf(flat.get(i + 1))));
    }
    return reservations;
  }

  private String now() {
    return Long.toString(clock.millis());
  }

  private Object eval(
      String source,
      java.util.function.Supplier<String> sha,
      java.util.function.Consumer<String> saveSha,
      List<String> keys,
      List<String> args) {
    String current = sha.get();
    if (current == null) {
      current = jedis.scriptLoad(source);
      saveSha.accept(current);
    }
    try {
      return jedis.evalsha(current, keys, args);
    } catch (JedisNoScriptException ex) {
      current = jedis.scriptLoad(source);
      saveSha.accept(current);
      return jedis.evalsha(current, keys, args);
    }
  }

  private static List<String> keys(String pileId) {
    return List.of(
        RedisKeys.byStart(pileId),
        RedisKeys.byEnd(pileId),
        RedisKeys.bookings(pileId),
        RedisKeys.idempotency(pileId));
  }

  private void requireRange(long start, long end) {
    if (start < 0 || end < 0 || start > MAX_SAFE_MILLIS || end > MAX_SAFE_MILLIS) {
      throw new BadRequestException("时间戳必须在 0 到 2^53-1 之间");
    }
    if (start >= end) {
      throw new BadRequestException("start 必须小于 end");
    }
    if (end - start > properties.getMaxDurationMs()) {
      throw new BadRequestException("预约时长超过上限");
    }
    long now = clock.millis();
    if (start < now - properties.getClockSkewMs()) {
      throw new BadRequestException("不能预约已经过去的时间");
    }
    if (start > now + properties.getMaxLeadMs()) {
      throw new BadRequestException("超出可提前预约的范围");
    }
  }

  private static void requirePile(String pileId) {
    if (pileId == null || !PILE_ID.matcher(pileId).matches()) {
      throw new BadRequestException("pileId 只能包含字母、数字、下划线和连字符，长度 1 到 64");
    }
  }

  private static void requireToken(String value, String name) {
    if (value == null || !CALLER_TOKEN.matcher(value).matches()) {
      throw new BadRequestException(name + " 只能包含字母、数字和 . _ @ -，长度 1 到 64");
    }
  }

  private static Reservation parse(String pileId, String id, String body) {
    int first = body.indexOf('|');
    int second = body.indexOf('|', first + 1);
    if (first < 0 || second < 0) {
      throw new IllegalStateException("预约正文无法解析: " + id);
    }
    return new Reservation(
        id,
        pileId,
        Long.parseLong(body.substring(0, first)),
        Long.parseLong(body.substring(first + 1, second)),
        body.substring(second + 1));
  }

  private static List<?> asList(Object reply) {
    if (reply instanceof List<?> list) {
      return list;
    }
    throw new IllegalStateException("Redis 脚本返回了无法识别的结果: " + reply);
  }

  private static long asLong(Object reply) {
    if (reply instanceof Long number) {
      return number;
    }
    if (reply instanceof Integer number) {
      return number.longValue();
    }
    throw new IllegalStateException("Redis 脚本返回了无法识别的结果: " + reply);
  }
}
