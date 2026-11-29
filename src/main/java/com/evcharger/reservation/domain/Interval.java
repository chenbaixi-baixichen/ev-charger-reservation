package com.evcharger.reservation.domain;

/** 一段闭区间，端点是毫秒时间戳。 */
public record Interval(long start, long end) {}
