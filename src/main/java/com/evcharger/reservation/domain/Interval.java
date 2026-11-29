package com.evcharger.reservation.domain;

/** One closed interval. The endpoints are millisecond timestamps. */
public record Interval(long start, long end) {}
