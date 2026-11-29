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
 * 请求固定为 10:00–12:00。时间是从 00:00 起算的毫秒，和钟点一一对应。
 */
class ConflictCheckerTest {

  private static final long HOUR_MS = 3_600_000L;
  private static final long MINUTE_MS = 60_000L;
  private static final long QS = at(10, 0);
  private static final long QE = at(12, 0);

  @Test
  @DisplayName("钟点换算成从 00:00 起算的毫秒")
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
  @DisplayName("start >= end 是非法请求，不能当成可预约")
  void nonPositiveDurationIsIllegal() {
    assertThrows(IllegalArgumentException.class, () -> ConflictChecker.available(List.of(), QS, QS));
    assertThrows(IllegalArgumentException.class, () -> ConflictChecker.available(List.of(), QE, QS));
  }

  static Stream<Arguments> examples() {
    return Stream.of(
        Arguments.of("已有 [09:00,10:30] 左侧伸进，不可预约", List.of(slot(9, 0, 10, 30)), false),
        Arguments.of("已有 [09:00,13:00] 整段盖住，不可预约", List.of(slot(9, 0, 13, 0)), false),
        Arguments.of("已有 [10:30,12:00] 右端对齐，不可预约", List.of(slot(10, 30, 12, 0)), false),
        Arguments.of("已有 [10:30,13:00] 右端探出，不可预约", List.of(slot(10, 30, 13, 0)), false),
        Arguments.of("已有 [10:30,11:30] 被请求包住，不可预约", List.of(slot(10, 30, 11, 30)), false),
        Arguments.of("已有 [08:00,10:00] 只在左端点相接，可以预约", List.of(slot(8, 0, 10, 0)), true),
        Arguments.of("已有 [12:00,13:00] 只在右端点相接，可以预约", List.of(slot(12, 0, 13, 0)), true),
        Arguments.of("已有 [13:00,14:00] 完全落在右侧，可以预约", List.of(slot(13, 0, 14, 0)), true),
        Arguments.of("空桩，可以预约", List.of(), true),
        Arguments.of(
            "左右都只相接 [08:00,10:00] 与 [12:00,13:00]，可以预约",
            List.of(slot(8, 0, 10, 0), slot(12, 0, 13, 0)),
            true),
        Arguments.of(
            "第 1 步必须取开始最晚者：更早的 [07:00,08:00] 不掩盖 [09:00,10:30]",
            List.of(slot(7, 0, 8, 0), slot(9, 0, 10, 30)),
            false),
        Arguments.of(
            "第 2 步必须取结束最早者：[13:00,15:00] 不掩盖右端对齐的 [10:30,12:00]",
            List.of(slot(13, 0, 15, 0), slot(10, 30, 12, 0)),
            false),
        Arguments.of(
            "第 3 步必须取开始最早者：[13:00,14:00] 不掩盖被包住的 [10:30,11:30]",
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
