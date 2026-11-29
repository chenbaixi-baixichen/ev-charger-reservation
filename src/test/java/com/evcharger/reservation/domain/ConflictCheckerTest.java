package com.evcharger.reservation.domain;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;

import java.util.List;
import java.util.stream.Stream;
import org.junit.jupiter.api.DisplayName;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.Arguments;
import org.junit.jupiter.params.provider.MethodSource;

/**
 * The request is fixed at 10:00–12:00. Times are milliseconds from 00:00 and match those clock times.
 */
class ConflictCheckerTest {

  private static final long HOUR_MS = 3_600_000L;
  private static final long MINUTE_MS = 60_000L;
  private static final long QS = at(10, 0);
  private static final long QE = at(12, 0);

  @Test
  @DisplayName("clock times convert to milliseconds from 00:00")
  void clockTimesAreMillisecondOffsetsFromMidnight() {
    assertEquals(28_800_000L, at(8, 0));
    assertEquals(32_400_000L, at(9, 0));
    assertEquals(36_000_000L, at(10, 0));
    assertEquals(37_800_000L, at(10, 30));
    assertEquals(41_400_000L, at(11, 30));
    assertEquals(43_200_000L, at(12, 0));
    assertEquals(46_800_000L, at(13, 0));
    assertEquals(50_400_000L, at(14, 0));
  }

  @ParameterizedTest(name = "{0}")
  @MethodSource("examples")
  void threeStepRule(String name, List<Interval> existing, boolean expected) {
    assertEquals(expected, ConflictChecker.available(existing, QS, QE), name);
    assertEquals(expected, !ConflictChecker.overlapsAny(existing, QS, QE), name);
  }

  @Test
  @DisplayName("start >= end is an illegal request and is not treated as available")
  void nonPositiveDurationIsIllegal() {
    assertThrows(IllegalArgumentException.class, () -> ConflictChecker.available(List.of(), QS, QS));
    assertThrows(IllegalArgumentException.class, () -> ConflictChecker.available(List.of(), QE, QS));
  }

  static Stream<Arguments> examples() {
    return Stream.of(
        Arguments.of("existing [09:00,10:30] intrudes from the left and is unavailable", List.of(slot(9, 0, 10, 30)), false),
        Arguments.of("existing [09:00,13:00] covers the request and is unavailable", List.of(slot(9, 0, 13, 0)), false),
        Arguments.of("existing [10:30,12:00] aligns on the right and is unavailable", List.of(slot(10, 30, 12, 0)), false),
        Arguments.of("existing [10:30,13:00] overhangs on the right and is unavailable", List.of(slot(10, 30, 13, 0)), false),
        Arguments.of("existing [10:30,11:30] is contained by the request and is unavailable", List.of(slot(10, 30, 11, 30)), false),
        Arguments.of("existing [08:00,10:00] touches only the left endpoint and is available", List.of(slot(8, 0, 10, 0)), true),
        Arguments.of("existing [12:00,13:00] touches only the right endpoint and is available", List.of(slot(12, 0, 13, 0)), true),
        Arguments.of("existing [13:00,14:00] lies entirely to the right and is available", List.of(slot(13, 0, 14, 0)), true),
        Arguments.of("empty pile is available", List.of(), true),
        Arguments.of(
            "touching on both sides, [08:00,10:00] and [12:00,13:00], is available",
            List.of(slot(8, 0, 10, 0), slot(12, 0, 13, 0)),
            true),
        Arguments.of(
            "step 1 must take the latest start: earlier [07:00,08:00] does not hide [09:00,10:30]",
            List.of(slot(7, 0, 8, 0), slot(9, 0, 10, 30)),
            false),
        Arguments.of(
            "step 2 must take the earliest end: [13:00,15:00] does not hide right-aligned [10:30,12:00]",
            List.of(slot(13, 0, 15, 0), slot(10, 30, 12, 0)),
            false),
        Arguments.of(
            "step 3 must take the earliest start: [13:00,14:00] does not hide contained [10:30,11:30]",
            List.of(slot(13, 0, 14, 0), slot(10, 30, 11, 30)),
            false));
  }

  private static Interval slot(int startHour, int startMinute, int endHour, int endMinute) {
    return new Interval(at(startHour, startMinute), at(endHour, endMinute));
  }

  private static long at(int hour, int minute) {
    return hour * HOUR_MS + minute * MINUTE_MS;
  }
}
