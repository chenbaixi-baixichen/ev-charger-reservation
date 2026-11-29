package com.evcharger.reservation.service;

public class ReservationConflictException extends RuntimeException {

  public ReservationConflictException(String message) {
    super(message);
  }
}
