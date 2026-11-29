package com.evcharger.reservation.config;

import org.springframework.boot.context.properties.ConfigurationProperties;

@ConfigurationProperties(prefix = "reservation")
public class ReservationProperties {

  /** Maximum length of one reservation. Default is 24 hours. */
  private long maxDurationMs = 86_400_000L;

  /** How far ahead a reservation may start. Default is 30 days. */
  private long maxLeadMs = 2_592_000_000L;

  /** Allowed clock skew. A start earlier than now by more than this value is rejected. */
  private long clockSkewMs = 60_000L;

  public long getMaxDurationMs() {
    return maxDurationMs;
  }

  public void setMaxDurationMs(long maxDurationMs) {
    this.maxDurationMs = maxDurationMs;
  }

  public long getMaxLeadMs() {
    return maxLeadMs;
  }

  public void setMaxLeadMs(long maxLeadMs) {
    this.maxLeadMs = maxLeadMs;
  }

  public long getClockSkewMs() {
    return clockSkewMs;
  }

  public void setClockSkewMs(long clockSkewMs) {
    this.clockSkewMs = clockSkewMs;
  }
}
