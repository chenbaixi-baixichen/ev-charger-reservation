package com.evcharger.reservation.domain;

import java.util.List;
import java.util.Objects;

/**
 * In-memory reference for the three-step check. The comparisons match {@code check_and_reserve.lua}.
 * Stored reservations must have positive duration and must not overlap one another.
 * This class is not on the request path. It is a reference for the script rules.
 */
public final class ConflictChecker {

  private ConflictChecker() {}

  /** @return true when the slot can be reserved. Throws IllegalArgumentException when {@code qs >= qe}. */
  public static boolean available(List<Interval> existing, long qs, long qe) {
    Objects.requireNonNull(existing, "existing");
    if (qs >= qe) {
      throw new IllegalArgumentException("start must be less than end");
    }
    if (leftConflicts(existing, qs)) {
      return false;
    }
    if (rightConflicts(existing, qe)) {
      return false;
    }
    return !containedConflicts(existing, qs, qe);
  }

  /** Direct comparison: unavailable when any interval satisfies {@code start < qe && qs < end}. */
  public static boolean overlapsAny(List<Interval> existing, long qs, long qe) {
    for (Interval interval : existing) {
      if (interval.start() < qe && qs < interval.end()) {
        return true;
      }
    }
    return false;
  }

  // Step 1: latest start L among s <= qs. Conflict when L.end > qs.
  private static boolean leftConflicts(List<Interval> existing, long qs) {
    Interval chosen = null;
    for (Interval interval : existing) {
      if (interval.start() <= qs && (chosen == null || interval.start() > chosen.start())) {
        chosen = interval;
      }
    }
    return chosen != null && chosen.end() > qs;
  }

  // Step 2: earliest end R among e >= qe. Conflict when R.start < qe.
  private static boolean rightConflicts(List<Interval> existing, long qe) {
    Interval chosen = null;
    for (Interval interval : existing) {
      if (interval.end() >= qe && (chosen == null || interval.end() < chosen.end())) {
        chosen = interval;
      }
    }
    return chosen != null && chosen.start() < qe;
  }

  // Step 3: earliest start M among s > qs. Conflict when M.end < qe. This catches a reservation contained in the request.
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
