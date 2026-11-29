package com.evcharger.reservation.web;

import com.evcharger.reservation.domain.Reservation;
import com.evcharger.reservation.service.BadRequestException;
import com.evcharger.reservation.service.ReservationService;
import java.util.List;
import org.springframework.http.HttpStatus;
import org.springframework.http.MediaType;
import org.springframework.http.ResponseEntity;
import org.springframework.web.bind.annotation.DeleteMapping;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.PathVariable;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestBody;
import org.springframework.web.bind.annotation.RequestHeader;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RequestParam;
import org.springframework.web.bind.annotation.RestController;

@RestController
@RequestMapping("/api/piles/{pileId}")
public class ReservationController {

  private final ReservationService reservations;

  public ReservationController(ReservationService reservations) {
    this.reservations = reservations;
  }

  @PostMapping(value = "/availability", consumes = MediaType.APPLICATION_JSON_VALUE)
  public AvailabilityResponse availability(
      @PathVariable String pileId, @RequestBody TimeRangeRequest request) {
    long[] range = requireRange(request);
    return new AvailabilityResponse(reservations.available(pileId, range[0], range[1]));
  }

  @PostMapping(value = "/reservations", consumes = MediaType.APPLICATION_JSON_VALUE)
  public ResponseEntity<Reservation> create(
      @PathVariable String pileId,
      @RequestHeader("X-Owner") String owner,
      @RequestHeader("Idempotency-Key") String idempotencyKey,
      @RequestBody TimeRangeRequest request) {
    long[] range = requireRange(request);
    Reservation created = reservations.create(pileId, range[0], range[1], owner, idempotencyKey);
    return ResponseEntity.status(HttpStatus.CREATED).body(created);
  }

  @DeleteMapping("/reservations/{id}")
  public ResponseEntity<Void> delete(
      @PathVariable String pileId,
      @PathVariable("id") String id,
      @RequestHeader("X-Owner") String owner) {
    reservations.delete(pileId, id, owner);
    return ResponseEntity.noContent().build();
  }

  @GetMapping("/reservations")
  public List<Reservation> list(
      @PathVariable String pileId,
      @RequestParam(defaultValue = "0") int offset,
      @RequestParam(defaultValue = "50") int limit) {
    return reservations.list(pileId, offset, limit);
  }

  private static long[] requireRange(TimeRangeRequest request) {
    if (request == null || request.start() == null || request.end() == null) {
      throw new BadRequestException("start and end must not be null");
    }
    return new long[] {request.start(), request.end()};
  }
}
