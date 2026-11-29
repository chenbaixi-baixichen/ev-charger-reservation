package com.evcharger.reservation.domain;

/** One reservation. start and end are millisecond timestamps, and start is less than end. owner identifies the caller. */
public record Reservation(String id, String pileId, long start, long end, String owner) {}
