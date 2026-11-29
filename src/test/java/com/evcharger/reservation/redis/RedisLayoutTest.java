package com.evcharger.reservation.redis;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import org.junit.jupiter.api.Test;

class RedisLayoutTest {

  @Test
  void keysUseHashTagAndKeepByEnd() {
    assertEquals("ev:pile:{P1}:byStart", RedisKeys.byStart("P1"));
    assertEquals("ev:pile:{P1}:byEnd", RedisKeys.byEnd("P1"));
    assertEquals("ev:pile:{P1}:bookings", RedisKeys.bookings("P1"));
    assertEquals("ev:pile:{P1}:idem", RedisKeys.idempotency("P1"));
  }

  @Test
  void checkAndReserveScriptDoesTheThreeLookupsBeforeWriting() {
    String script = LuaScripts.load("lua/check_and_reserve.lua");
    assertNoCommandNamesInComments(script);

    int replay = script.indexOf("return { 2, existingId }");
    int step1 = callAt(script, "ZREVRANGEBYSCORE");
    int step2 = callAt(script, "ZRANGEBYSCORE");
    int step3 = script.indexOf("'(' .. ARGV[1]", step2);
    int compareLeft = script.indexOf("booking.e > qs", step1);
    int compareRight = script.indexOf("booking.s < qe", step2);
    int compareContained = script.indexOf("booking.e < qe", step3);
    int write = callAt(script, "HSET");
    int secondRange = script.indexOf("redis.call('ZRANGEBYSCORE'", step2 + 1);

    assertTrue(script.indexOf("unknown script mode") > 0);
    assertTrue(script.indexOf("unknown script mode") < step1);
    assertTrue(replay > 0 && replay < step1, "an identical idempotent request must return the existing reservation before the three-step check");
    assertTrue(step1 < compareLeft && compareLeft < step2);
    assertTrue(step2 < compareRight && compareRight < step3);
    assertTrue(secondRange > step2 && secondRange < write);
    assertTrue(step3 < compareContained && compareContained < write);

    String step1Call = lineAt(script, step1);
    String step2Call = lineAt(script, step2);
    String step3Call = lineAt(script, secondRange);
    assertTrue(step1Call.contains("KEYS[1]") && step1Call.contains("'-inf'"));
    assertTrue(step2Call.contains("KEYS[2]") && step2Call.contains("ARGV[2]") && step2Call.contains("'+inf'"));
    assertTrue(step3Call.contains("KEYS[1]") && step3Call.contains("'(' .. ARGV[1]") && step3Call.contains("'+inf'"));

    assertTrue(script.contains(":byEnd"));
    assertTrue(script.lastIndexOf("return 0") < write);
    assertTrue(script.contains("redis.call('ZADD', KEYS[1]"));
    assertTrue(script.contains("redis.call('ZADD', KEYS[2]"));
    assertTrue(script.contains("redis.call('ZREM', KEYS[1]"));
    assertTrue(script.contains("redis.call('ZREM', KEYS[2]"));
    assertTrue(script.contains("redis.call('HDEL', KEYS[3]"));
    assertTrue(script.contains("redis.error_reply"));
    assertFalse(script.contains("WITHSCORES"));
    assertFalse(script.contains("SCAN"));
    assertFalse(script.contains("redis.call('KEYS'"));
    assertFalse(script.contains("redis.call('DEL'"));
  }

  @Test
  void deleteScriptRemovesBothIndexesAndDropsDanglingMembers() {
    String script = LuaScripts.load("lua/delete.lua");
    assertNoCommandNamesInComments(script);
    int read = callAt(script, "HGET");
    int removeStart = script.indexOf("redis.call('ZREM', KEYS[1]");
    int removeEnd = script.indexOf("redis.call('ZREM', KEYS[2]");
    int missing = script.indexOf("return 0");
    assertTrue(read >= 0 && read < removeStart && removeStart < missing);
    assertTrue(removeEnd >= 0 && removeEnd < missing);
    assertEquals(2, count(script, "redis.call('ZREM', KEYS[1]"));
    assertEquals(2, count(script, "redis.call('ZREM', KEYS[2]"));
    assertTrue(script.contains("redis.call('HDEL', KEYS[3]"));
    assertTrue(script.contains("return -2"));
    assertTrue(script.contains("redis.error_reply"));
  }

  @Test
  void listScriptPagesAndDeletesExpiredFromBothIndexesAndTheBody() {
    String script = LuaScripts.load("lua/list.lua");
    assertNoCommandNamesInComments(script);
    int removeStart = script.indexOf("redis.call('ZREM', KEYS[1]");
    int removeEnd = script.indexOf("redis.call('ZREM', KEYS[2]");
    int removeBody = script.indexOf("redis.call('HDEL', KEYS[3]");
    int page = script.indexOf("redis.call('ZRANGE', KEYS[1], offset");
    assertTrue(removeStart > 0 && removeEnd > removeStart && removeBody > removeEnd);
    assertTrue(page > removeBody);
    assertTrue(script.contains("redis.error_reply"));
  }

  private static void assertNoCommandNamesInComments(String script) {
    String[] banned = {
      "ZREVRANGEBYSCORE",
      "ZRANGEBYSCORE",
      "ZRANGE",
      "ZREM",
      "ZADD",
      "HGET",
      "HSET",
      "HDEL",
      "WITHSCORES",
      "SCAN"
    };
    for (String line : script.split("\n", -1)) {
      String trimmed = line.stripLeading();
      if (!trimmed.startsWith("--")) {
        continue;
      }
      for (String token : banned) {
        assertFalse(trimmed.contains(token), "comments must not contain command names, so a string search does not hit a comment: " + token);
      }
    }
  }

  private static int callAt(String script, String command) {
    int at = script.indexOf("redis.call('" + command + "'");
    assertTrue(at >= 0, "missing call " + command);
    return at;
  }

  private static String lineAt(String script, int at) {
    int end = script.indexOf('\n', at);
    if (end < 0) {
      end = script.length();
    }
    return script.substring(at, end);
  }

  private static int count(String text, String token) {
    int found = 0;
    int from = 0;
    while (true) {
      int at = text.indexOf(token, from);
      if (at < 0) {
        return found;
      }
      found++;
      from = at + token.length();
    }
  }
}
