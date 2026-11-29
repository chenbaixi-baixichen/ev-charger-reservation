package com.evcharger.reservation.redis;

/**
 * 同一充电桩的键使用同一个 hash tag {@code {pileId}}，可以落在 Redis Cluster 的同一个槽。
 * 花括号是键名的一部分，不是文档占位符。
 */
public final class RedisKeys {

  private RedisKeys() {}

  public static String byStart(String pileId) {
    return "ev:pile:{" + pileId + "}:byStart";
  }

  public static String byEnd(String pileId) {
    return "ev:pile:{" + pileId + "}:byEnd";
  }

  public static String bookings(String pileId) {
    return "ev:pile:{" + pileId + "}:bookings";
  }

  public static String idempotency(String pileId) {
    return "ev:pile:{" + pileId + "}:idem";
  }
}
