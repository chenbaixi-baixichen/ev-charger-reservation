package com.evcharger.reservation.domain;

/** 一条预约。start、end 是毫秒时间戳，且 start 小于 end。owner 是调用方标识。 */
public record Reservation(String id, String pileId, long start, long end, String owner) {}
