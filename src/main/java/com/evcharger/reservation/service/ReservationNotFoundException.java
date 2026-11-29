package com.evcharger.reservation.service;

public class ReservationNotFoundException extends RuntimeException {

  public ReservationNotFoundException(String message) {
    super(message);
  }
}
