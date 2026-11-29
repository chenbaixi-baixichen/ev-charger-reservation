package com.evcharger.reservation.domain;

import java.util.List;
import java.util.Objects;

/**
 * 线上三步判定的参照实现，比较方向和 {@code check_and_reserve.lua} 一致。
 * 已有预约需为正时长且两两不冲突。它不在请求路径上，用来和脚本规则对照。
 */
public final class ConflictChecker {

  private ConflictChecker() {}

  /** @return 可以预约时为 true。{@code qs >= qe} 时抛出 IllegalArgumentException。 */
  public static boolean available(List<Interval> existing, long qs, long qe) {
    Objects.requireNonNull(existing, "existing");
    if (qs >= qe) {
      throw new IllegalArgumentException("start 必须小于 end");
    }
    if (leftConflicts(existing, qs)) {
      return false;
    }
    if (rightConflicts(existing, qe)) {
      return false;
    }
    return !containedConflicts(existing, qs, qe);
  }

  /** 朴素对照：有任意一段满足 {@code start < qe && qs < end} 则不可预约。 */
  public static boolean overlapsAny(List<Interval> existing, long qs, long qe) {
    for (Interval interval : existing) {
      if (interval.start() < qe && qs < interval.end()) {
        return true;
      }
    }
    return false;
  }

  // 第 1 步：s <= qs 中开始最晚的 L，若 L.end > qs 则冲突。
  private static boolean leftConflicts(List<Interval> existing, long qs) {
    Interval chosen = null;
    for (Interval interval : existing) {
      if (interval.start() <= qs && (chosen == null || interval.start() > chosen.start())) {
        chosen = interval;
      }
    }
    return chosen != null && chosen.end() > qs;
  }

  // 第 2 步：e >= qe 中结束最早的 R，若 R.start < qe 则冲突。
  private static boolean rightConflicts(List<Interval> existing, long qe) {
    Interval chosen = null;
    for (Interval interval : existing) {
      if (interval.end() >= qe && (chosen == null || interval.end() < chosen.end())) {
        chosen = interval;
      }
    }
    return chosen != null && chosen.start() < qe;
  }

  // 第 3 步：s > qs 中开始最早的 M，若 M.end < qe 则冲突。抓住被请求整段包住的预约。
  private static boolean containedConflicts(List<Interval> existing, long qs, long qe) {
    Interval chosen = null;
    for (Interval interval : existing) {
      if (interval.start() > qs && (chosen == null || interval.start() < chosen.start())) {
        chosen = interval;
      }
    }
    return chosen != null && chosen.end() < qe;
  }
}
