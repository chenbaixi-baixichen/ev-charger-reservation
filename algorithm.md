# EV charger reservation

## API parameters

Times are millisecond timestamps: integers counted from 1970-01-01 00:00:00 UTC. Every response is JSON except a successful delete. The bodies of 400, 403, 404, and 409 are `{"error":"reason"}`.

`pileId` in the path must match `[A-Za-z0-9_-]{1,64}`. Otherwise the status is 400 and the body is `pileId may contain only letters, digits, underscores, and hyphens, length 1 to 64`.

`X-Owner` and `Idempotency-Key` must match `[A-Za-z0-9_.@-]{1,64}`. Otherwise the status is 400 and the body is `X-Owner may contain only letters, digits, and . _ @ -, length 1 to 64` (the other header uses the name `Idempotency-Key` in that sentence). If a header is missing, or the body cannot be parsed as two integer fields, the 400 body is `request body must be JSON containing integer start and end, plus the required headers`. Strings and fractional times are not coerced into integers.

Both POST endpoints require `Content-Type: application/json`. Otherwise the status is 415 and the body is `Content-Type must be application/json`.

### Check whether a slot can be reserved

`POST /api/piles/{pileId}/availability`

- Header: `Content-Type: application/json`
- Body: `start` and `end`, integer milliseconds
- No query parameters. `X-Owner` and `Idempotency-Key` are not read
- Success 200: `{"available": true}` or `{"available": false}`. When the range overlaps a reservation that has not ended, `available` is false and the status is 200
- 400: the pile id is invalid, or any rule under "Time and request body" below fails. The pile id is checked first, then the times
- This endpoint does not produce 403, 404, or 409

### Create a reservation

`POST /api/piles/{pileId}/reservations`

- Headers: `Content-Type: application/json`, `X-Owner`, `Idempotency-Key`
- Body: `start`, `end`
- No query parameters
- Success 201: `{"id","pileId","start","end","owner"}`. `id` is a server-generated UUID, `owner` is this request's `X-Owner`, and `start` and `end` are the milliseconds from this request
- The same `Idempotency-Key` already points at a reservation that is still present: if `start`, `end`, and `owner` all match, the response is still 201 and `id` is the original one; if any of them differs, the status is 400 and the body is `idempotency key was already used for a different reservation`. This step runs before the three-step check
- The reservation is already gone but the idempotency key remains: the script deletes that stale record, then checks and writes this request. A write is 201, and `id` is the one generated for this request
- 400 also covers the pile id, the format of the two headers, and "Time and request body". The characters of the two headers are checked only after the pile id and the times pass
- The 409 body is `the time slot conflicts with an existing reservation`. The script returns `0` when the three-step check fails. A bare integer `0`, and a list whose first element is `0`, both make create return 409

### List reservations

`GET /api/piles/{pileId}/reservations`

- No required headers and no body
- Query parameters: `offset` defaults to `0`, `limit` defaults to `50`
- Success 200: a JSON array ordered by start time, earliest first. Each item has the same fields as a successful create. When there are no records the body is `[]`
- Before the page is taken, reservations whose end is less than or equal to the current millisecond are removed from the earliest-start end, at most 200 per call. What remains is then paged by start time
- 400: the pile id is invalid, or `offset < 0`, or `limit` is not from 1 to 200. The paging body is `offset must not be negative, and limit must be between 1 and 200`. When both the pile id and the paging are invalid, the pile-id sentence is returned
- This endpoint does not produce 403, 404, or 409

### Delete a reservation

`DELETE /api/piles/{pileId}/reservations/{id}`

- Header: `X-Owner`
- No body and no query parameters
- Success 204, no body
- 400: the pile id is invalid, or `X-Owner` is missing or invalid. Those two checks run first
- 403: the reservation body is still present and its owner differs from `X-Owner`. The body is `you can delete only your own reservation`. Nothing is deleted
- 404: `id` is blank, or this pile has no such reservation. The body is `reservation does not exist or does not belong to this charger`. When the body is already gone but the sorted sets still contain this id, the member is removed from `byStart` and `byEnd` first, then 404 is returned
- This endpoint does not produce 409

### Time and request body

Availability and create check `start` and `end` before calling Redis:

- `start` or `end` is null: `start and end must not be null`
- Below 0 or above 2^53−1: `timestamps must be between 0 and 2^53-1`
- `start >= end`: `start must be less than end`
- `end - start` is greater than `reservation.max-duration-ms` (default 86400000, 24 hours): `reservation duration exceeds the limit`. A duration equal to that limit is accepted
- `start` is earlier than the current millisecond minus `reservation.clock-skew-ms` (default 60000): `cannot reserve a time that has already passed`. A start equal to this boundary is accepted
- `start` is later than the current millisecond plus `reservation.max-lead-ms` (default 2592000000, 30 days): `start is outside the advance booking window`. A start equal to this boundary is accepted

## Algorithm

An existing reservation is `[s, e]` and the request is `[qs, qe]`. Both intervals start strictly before they end. They conflict when `s < qe` and `qs < e`. When they share only one endpoint, those two strict inequalities do not both hold, so the slot can be reserved. Request `[10:00, 12:00]` and existing `[08:00, 10:00]` touch only at 10:00 and can be reserved. `qs >= qe` is rejected before these three steps, with HTTP 400.

Any one of the three steps rejects the request. Reservations already stored on the same pile do not overlap one another, so each step has at most one earliest or latest candidate.

1. The latest reservation whose start is not after the request start: among `s ≤ qs`, take the one with the latest start, and reject if `e > qs`. For request `[10:00, 12:00]` and existing `[09:00, 10:30]`, that reservation is the latest start that is not after 10:00, and its end 10:30 is after 10:00, so step 1 rejects.
2. The earliest reservation whose end is not before the request end: among `e ≥ qe`, take the one with the earliest end, and reject if `s < qe`. This step reads `byEnd`. Existing `[10:30, 12:00]` ends exactly at 12:00, and its start 10:30 is before 12:00, so step 2 rejects.
3. The earliest reservation that starts later: among `s > qs`, take the one with the earliest start, and reject if `e < qe`. Existing `[10:30, 11:30]` starts after 10:00 and ends at 11:30, which is before 12:00, so step 3 rejects. Its end is before 12:00, so it is outside the range step 2 considers.

Keys for one pile (the braces are part of the key name):

- `ev:pile:{pileId}:byStart`: a sorted set. The member is the reservation id and the score is the start millisecond. Steps 1 and 3 each take one member by start time.
- `ev:pile:{pileId}:byEnd`: a sorted set. The member is the same reservation id and the score is the end millisecond. Step 2 takes, by end time, the reservation with the earliest end.
- `ev:pile:{pileId}:bookings`: reservation bodies. The hash field is the reservation id and the value is `startMillis|endMillis|owner`. The other endpoint used in a comparison is read from here.

Before availability, create, and list search, reservations whose end is less than or equal to the current millisecond are removed from the lowest scores in `byStart`, and removed from `byEnd` and the body at the same time. At most 200 are removed per call.

## Path to the Lean proof

The proof is `EvReserve.lean` in the project root. The main theorem is `rejects_iff_overlap`: when stored reservations have positive duration, do not overlap one another, and `qs < qe`, the three rejection conditions above hold if and only if some reservation satisfies `s < qe` and `qs < e`.
