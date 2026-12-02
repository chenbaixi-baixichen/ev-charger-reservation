# redis-order-reservation

A campus EV-charging reservation backend that detects time-slot conflicts
in O(log N) using Redis sorted sets.

## Background

Every new booking must be checked against existing orders for the same
charging station. A naive scan costs O(n) per request. This project stores
orders in a Redis ZSet + Hash structure and answers the conflict check with
a single range query: O(log N + k), where k is the tiny candidate set.

## How It Works

- ZSet `slots:{stationId}` — member: order ID, score: start timestamp.
  `ZRANGEBYSCORE` around the requested window returns only the orders
  that can possibly overlap.
- Hash `order:{id}` — order details (start, end, user, status).
- Adjacent slots (one ends exactly when another starts) are allowed.

## Tech Stack

Java 17 · Spring Boot 3 · Spring Data Redis · Redis 7 · JUnit 5

## Quick Start

```bash
docker run -d -p 6379:6379 redis:7
./mvnw spring-boot:run
```

Create a reservation:

```bash
curl -X POST http://localhost:8080/api/reservations \
  -H 'Content-Type: application/json' \
  -d '{"stationId":1,"start":"2026-12-01T10:00:00","end":"2026-12-01T11:00:00"}'
```

An overlapping request returns `409 Conflict`; an adjacent one succeeds.

## Testing

```bash
./mvnw test
```

Covers boundary overlap, adjacency, and cancellation releasing the slot.

## Roadmap

- [ ] Atomic check-and-book with a Lua script
- [ ] Distributed lock for multi-instance deployment
- [ ] Prometheus metrics endpoint
