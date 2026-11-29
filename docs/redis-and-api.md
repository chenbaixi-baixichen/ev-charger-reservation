# EV charger reservation: how the data is stored, and how to call the API

This note matches the current code. Conflict detection is three steps. End times live in `byEnd`, and start times live in `byStart`. On a first look at the repository, read [algorithm.md](../algorithm.md) in the root. This file spells out the keys, the scripts, and the API.

Times are millisecond timestamps (Java `long`, counted from 1970-01-01 00:00:00 UTC). A Redis sorted-set score is a double. Integers below 2^53−1 are exact, and the API accepts only timestamps in that range.

## How a conflict is decided

An existing reservation is `[s, e]` and the request is `[qs, qe]`. The two intervals conflict if and only if:

```text
s < qe and qs < e
```

Sharing only one endpoint can be reserved. When `e == qs` or `s == qe`, the two strict inequalities do not both hold. Every stored reservation satisfies `start < end`. If the request has `qs >= qe`, HTTP returns 400. That request is neither "can be reserved" nor "cannot be reserved".

Reservations already stored on the same pile do not overlap one another: any two intervals `A` and `B` satisfy `A.end <= B.start` or `B.end <= A.start`. The create script finishes the check before it writes, and Redis runs the whole script in one go, so the normal path does not store two overlapping intervals.

## The three-step check

Three neighbor lookups run over the reservations already stored on this pile. Any one step rejects the request. The slot can be reserved only when all three fail to reject.

1. Take the latest start `L` among `s <= qs`. If `L` exists and `L.end > qs`, reject.
2. Take the earliest end `R` among `e >= qe`. If `R` exists and `R.start < qe`, reject.
3. Take the earliest start `M` among `s > qs`. If `M` exists and `M.end < qe`, reject. Step 3 catches a request that contains an existing reservation entirely: that reservation starts after `qs`, so it is not a step-1 candidate, and it ends before `qe`, so it is not a step-2 candidate.

Each lookup takes one member from a sorted set, then reads the other endpoint from the body. For pile `P1` the commands are:

| Step | Command | After the id is read |
| --- | --- | --- |
| 1 | `ZREVRANGEBYSCORE ev:pile:{P1}:byStart qs -inf LIMIT 0 1` | Read the end from the body and compare it with `> qs` |
| 2 | `ZRANGEBYSCORE ev:pile:{P1}:byEnd qe +inf LIMIT 0 1` | Read the start from the body and compare it with `< qe` |
| 3 | `ZRANGEBYSCORE ev:pile:{P1}:byStart (qs +inf LIMIT 0 1` | Read the end from the body and compare it with `< qe` |

The upper bound `qs` in step 1 is closed: it takes the greatest start that does not exceed `qs`. The lower bound `qe` in step 2 is closed: it takes the least end that is not below `qe`. The `(qs` in step 3 is an open bound: it excludes a reservation whose start is exactly `qs`.

The range query receives the original decimal string from the request, so a large integer is not converted to floating point and back to a string. Numbers in the body are converted to numeric values only when they are compared. If the body is missing, or the start or end is not an integer, the script calls `redis.error_reply`. It does not treat that step as "no neighbor" and continue. A dangling member occupies the "nearest one" slot, so the real neighbor is not skipped in silence.

For a request of 10:00–12:00:

| Existing reservation | Result | Reason |
| --- | --- | --- |
| 09:00–10:30 | unavailable | Step 1, intrudes from the left |
| 09:00–13:00 | unavailable | Step 1, covers the whole request |
| 10:30–12:00 | unavailable | Step 2, right end aligned |
| 10:30–13:00 | unavailable | Step 2, right end overhangs |
| 10:30–11:30 | unavailable | Step 3, contained by the request |
| 08:00–10:00 | available | Touches only at 10:00 |
| 12:00–13:00 | available | Touches only at 12:00 |
| 13:00–14:00 | available | Entirely to the right of the request |
| empty pile | available | All three lookups find no neighbor |

The same three steps in pure Java are `ConflictChecker`. The comparison directions match the script, and that class does not touch Redis. The machine-checked proof is `EvReserve.lean` in the project root. The main theorem is `rejects_iff_overlap`, and it is still these three steps. The written proof is `docs/correctness.md`.

## Keys in Redis

The braces are part of the key name. They are not placeholders in this document. Keys for one pile therefore land in the same slot, and every key a script touches is passed in `KEYS`. Pile `P1` and reservation id `6f1c` correspond to:

- `ev:pile:{P1}:byStart`
- `ev:pile:{P1}:byEnd`
- `ev:pile:{P1}:bookings`
- `ev:pile:{P1}:idem`

| Key | Type | Contents |
| --- | --- | --- |
| `ev:pile:{pileId}:byStart` | sorted set | score = start milliseconds, member = reservation id |
| `ev:pile:{pileId}:byEnd` | sorted set | score = end milliseconds, member = the same reservation id |
| `ev:pile:{pileId}:bookings` | hash | field = reservation id, value = `startMillis\|endMillis\|owner` |
| `ev:pile:{pileId}:idem` | hash | field = idempotency key, value = reservation id |

The pile id is in the key name. Bodies are no longer split into separate `ev:res:{reservationId}` keys, so a script does not build an undeclared key at runtime. The start and end returned to the client come from the strings in `bookings`. Sorted-set scores are only for ordering and neighbor lookup. `owner` identifies the caller and is checked on delete.

`idem` does not take part in the three-step comparison. It recognizes one create attempt.

Use Redis `noeviction`. If a body is evicted on its own while a sorted set still holds the member, the check reports an error and does not allow the slot.

## Scripts

All three scripts are under `src/main/resources/lua/`. Java calls them with `EVALSHA`. When Redis returns `NOSCRIPT`, the service runs `SCRIPT LOAD` again and executes once more. An unknown mode string is not treated as `check`. The script calls `error_reply` directly.

### Check and create: `check_and_reserve.lua`

`KEYS` is fixed as `byStart`, `byEnd`, `bookings`, `idem`.

- `ARGV[1]` is the start in milliseconds, `ARGV[2]` is the end in milliseconds, and `ARGV[3]` is `check` or `reserve`
- `ARGV[4]` is the reservation id, `ARGV[5]` is the owner, and `ARGV[7]` is the idempotency key, reserve only
- `ARGV[6]` is the current time in milliseconds, used to drop reservations that have already ended

Order of execution:

1. `qs` or `qe` is not a number, or `qs >= qe`: return `-1` and write no keys. The service also rejects this case before the call and returns 400.
2. `ARGV[3]` is neither `check` nor `reserve`: `error_reply`.
3. Drop reservations that have already ended, starting at the front of `byStart`, at most 200 per call. Each one is removed from `byStart`, `byEnd`, and `bookings` together. A body that does not match, or is not numeric, is an `error_reply`.
4. Reserve only: look at the idempotency key first. The same key with the same start, end, and owner returns `{2, existing reservation id}` and does not insert. Different contents are an `error_reply`, which the service turns into 400 with body `idempotency key was already used for a different reservation`. This step is before the three-step check, so a repeat submit does not get 409 from "conflicting with itself". If the idempotency key is still present but the body is gone, that stale idempotency record is deleted and the later check continues.
5. Run the three steps from the previous section. Any conflict does `return 0`, and nothing has been written yet.
6. `check` returns `1`. `reserve`, after all three steps pass, writes the body, `byStart`, and `byEnd`, records the idempotency key, and returns `{1, new id}`.

For `check`, `1` means the slot can be reserved and `0` means a conflict. `0` becomes HTTP 409 on the create endpoint.

### Delete: `delete.lua`

`KEYS` is `byStart`, `byEnd`, and `bookings`. `ARGV[1]` is the reservation id and `ARGV[2]` is the owner.

- Body absent: remove this member from both sorted sets if it is still there, and return `0`. The service turns that into 404. The id does not stay in the indexes.
- Body present, but the owner cannot be parsed: `error_reply`.
- Owner differs from `ARGV[2]`: return `-2` and delete nothing. The service turns that into 403.
- Owner matches: delete from `byStart`, `byEnd`, and the body together, and return `1`. HTTP 204.

### List: `list.lua`

`KEYS` matches delete. `ARGV[1]` is the current time, `ARGV[2]` is the offset, and `ARGV[3]` is the limit.

First drop reservations that have already ended, under the same rule (the same three places, and a missing body is an error). Then take one page in ascending start order: `ZRANGE byStart offset (offset + limit - 1)`. A missing body is an `error_reply`. A partial record is not returned. The return value is a flat array: id, body, id, body, and so on. The service turns that into JSON.

A negative offset or a limit below 1 is an `error_reply`. The service also caps limit at 200. The defaults are offset 0 and limit 50.

## HTTP API

The base is a local Spring Boot process, default port 8080. Requests and responses are JSON. Except for 204, every error response is `{"error":"reason"}`, including 415 and 500.

The connection is in `src/main/resources/application.yml`: host, port, database, password, timeout, pool maximum, and wait time. The time window is `reservation.max-duration-ms` (default 24 hours), `reservation.max-lead-ms` (default 30 days), and `reservation.clock-skew-ms` (default 1 minute).

### Availability

`POST /api/piles/{pileId}/availability`

```json
{"start": 36000000, "end": 43200000}
```

- `200`: `{"available": true}` or `{"available": false}`
- A conflict appears only as `available: false`. This endpoint does not return 409
- `X-Owner` and `Idempotency-Key` are not required

`36000000` and `43200000` are 10:00 and 12:00 counted from 00:00 that day, so they line up with the clock times in the tests. A live request uses a real millisecond timestamp. The comparison rules are the same. If the start has already passed, beyond the allowed clock skew, the availability endpoint also returns 400.

### Create

`POST /api/piles/{pileId}/reservations`

Headers:

- `Content-Type: application/json`
- `X-Owner`: 1 to 64 characters, letters, digits, and `.` `_` `@` `-`
- `Idempotency-Key`: the same character set and length as `X-Owner`

The body is still `{"start": <integer>, "end": <integer>}`.

- `201`: `{"id","pileId","start","end","owner"}`. Submitting the same idempotency key, the same times, and the same owner again is also 201, and `id` is the existing one.
- `409`: `{"error":"the time slot conflicts with an existing reservation"}`
- `400`: the time, pile id, or headers are invalid, or this idempotency key was already used for a different reservation

The reservation id is a UUID generated by the server. When a repeat submit hits an existing reservation, the id in the response is the original one, not the id generated for this call and then discarded.

### Delete

`DELETE /api/piles/{pileId}/reservations/{id}`

The request must send `X-Owner`.

- `204`: deleted, no body
- `403`: `{"error":"you can delete only your own reservation"}`
- `404`: the id does not exist. If the body is already gone but both sorted sets still hold the id, the endpoint still returns 404 after removing those two members

### List

`GET /api/piles/{pileId}/reservations?offset=0&limit=50`

- `200`: a JSON array in ascending start order. No reservations produces `[]`
- Each element has the same shape as a successful create
- `400`: offset is negative, limit is not from 1 to 200, or the pile id is invalid

## Input limits

The service checks these before it calls Redis:

- The pile id matches `[A-Za-z0-9_-]{1,64}`
- Start and end are both between `0` and `2^53-1`, and start is less than end
- The duration does not exceed `max-duration-ms`
- The start is not earlier than now minus `clock-skew-ms`
- The start is not later than now plus `max-lead-ms`

Jackson has scalar coercion turned off, and it does not accept a fraction in an integer field. Values such as `"start":"100"` and `100.9` return 400 with a JSON body. A `Content-Type` other than `application/json` returns 415, also with a JSON body. An exception with no specific handler returns 500 and body `{"error":"internal server error"}`. An error thrown by the Redis client is also 500, and the `error` field is the exception message, for example an index that does not match the body.

## Where the code is

- Three-step check (pure Java): `src/main/java/com/evcharger/reservation/domain/ConflictChecker.java`
- Unit tests: `src/test/java/com/evcharger/reservation/domain/ConflictCheckerTest.java`
- Key-name and script-text tests: `src/test/java/com/evcharger/reservation/redis/RedisLayoutTest.java`
- Key names: `src/main/java/com/evcharger/reservation/redis/RedisKeys.java`
- Script calls, validation, and `EVALSHA`: `src/main/java/com/evcharger/reservation/service/ReservationService.java`
- HTTP: `src/main/java/com/evcharger/reservation/web/ReservationController.java` and `ApiExceptionHandler.java`
- Connection pool: `src/main/java/com/evcharger/reservation/config/RedisConfig.java`

`mvn test` does not connect to Redis. It checks the three-step rule in memory, and it checks that the scripts really do those three steps with `byStart` and `byEnd`. Behavior against a live Redis server has to be exercised on a running service.
