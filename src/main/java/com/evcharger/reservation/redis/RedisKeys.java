package com.evcharger.reservation.redis;

/**
 * Keys for one charger share the hash tag {@code {pileId}}, so they can land in the same Redis Cluster slot.
 * The braces are part of the key name. They are not documentation placeholders.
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
