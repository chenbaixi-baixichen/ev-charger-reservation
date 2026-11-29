package com.evcharger.reservation.config;

import org.springframework.boot.context.properties.ConfigurationProperties;

@ConfigurationProperties(prefix = "reservation")
public class ReservationProperties {

  /** 单次预约允许的最长时长，默认 24 小时。 */
  private long maxDurationMs = 86_400_000L;

  /** 最多可以提前多久预约，默认 30 天。 */
  private long maxLeadMs = 2_592_000_000L;

  /** 允许的时钟偏差。开始时间早于当前时间超过这个值则拒绝。 */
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
