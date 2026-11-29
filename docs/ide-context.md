# Context for a new IDE chat

This note is for an assistant that has not seen the original conversation. After reading it, work in this repository can continue. The user communicates in Simplified Chinese, and replies should be in Simplified Chinese.

Project path: `C:\Users\Administrator\Projects\ev-charger-reservation`

Do not change business code that this handoff does not name. Do not commit or push unless the user explicitly asks in that turn.

## What the project is

This is reservation for electric-vehicle chargers. The question is whether one time range can be reserved on one pile.

Every time is a millisecond timestamp. An existing reservation is the closed interval `[s, e]`, and the request is `[qs, qe]`. They conflict if and only if `s < qe` and `qs < e`. Sharing only one endpoint can be reserved. `start` must be less than `end`.

## The design that is already fixed

The user explicitly requires the three-step check. Do not collapse it to two steps, and do not delete `byEnd`. Any one of the three steps is a conflict:

1. Take the latest start `L` among `s ≤ qs`. If `L.end > qs`, it is a conflict. Use the sorted set `byStart`. The command is `ZREVRANGEBYSCORE`.
2. Take the earliest end `R` among `e ≥ qe`. If `R.start < qe`, it is a conflict. Use the sorted set `byEnd`. The command is `ZRANGEBYSCORE`.
3. Take the earliest start `M` among `s > qs`. If `M.end < qe`, it is a conflict. Use the open range `(qs` on `byStart`. This step catches a request that contains an existing reservation entirely.

Reservations already stored on the same pile do not overlap one another, so each step has at most one earliest or latest candidate.

On Redis, each pile has:

- `byStart`: the score is the start time and the member is the reservation id.
- `byEnd`: the score is the end time and the member is the same reservation id.
- The reservation body. The other endpoint used in a comparison is read from the body.

The key names already written (the braces are part of the key name, so one pile lands in one Cluster slot) are:

- `ev:pile:{pileId}:byStart`
- `ev:pile:{pileId}:byEnd`
- `ev:pile:{pileId}:bookings` (hash; the field is the reservation id and the value is `startMillis|endMillis|owner`)
- `ev:pile:{pileId}:idem` (idempotency)

The pile id is in the key name. The reservation id is a global UUID. Do not mix it with the pile id.

Create must check in Lua before it writes, so concurrent requests do not double-book. If the body is missing or is not numeric, the script must report an error. It must not treat that as "no neighbor" and allow the slot.

Endpoints:

- `POST /api/piles/{pileId}/availability`: check only, write nothing. Overlap with an existing reservation returns 200 with `available` false.
- `POST /api/piles/{pileId}/reservations`: requires headers `X-Owner` and `Idempotency-Key`. A conflict returns 409.
- `DELETE /api/piles/{pileId}/reservations/{id}`: requires `X-Owner`. A mismatched owner returns 403.
- `GET /api/piles/{pileId}/reservations`: query parameters `offset` and `limit`.

`AvailabilityResponse.java` is only the record that returns JSON. It is not the endpoint itself. The HTTP entry is `ReservationController.java`. Status codes, error bodies, idempotency, and the time bounds follow the "API parameters" section of `algorithm.md`.

## Where the code is

- HTTP entry: `src/main/java/com/evcharger/reservation/web/ReservationController.java`
- Availability JSON: `src/main/java/com/evcharger/reservation/web/AvailabilityResponse.java`
- Reference implementation of the three-step check (pure Java, for tests and comparison): `src/main/java/com/evcharger/reservation/domain/ConflictChecker.java`
- The live three-step logic is Lua: `src/main/resources/lua/check_and_reserve.lua`. There are also `list.lua` and `delete.lua`.
- Key names: `src/main/java/com/evcharger/reservation/redis/RedisKeys.java`
- Proof: `EvReserve.lean` in the project root. The main theorem is `rejects_iff_overlap`: when stored reservations have positive duration, do not overlap one another, and `qs < qe`, the three rejection conditions hold if and only if some reservation satisfies `s < qe` and `qs < e`.

## Where the documents are

`algorithm.md` has exactly three sections. Do not split out further top-level sections: API parameters, algorithm, and the path to the Lean proof.

Four further notes:

- `docs/redis-and-api.md`
- `docs/scheme-for-review.md`
- `docs/scheme-review.md`
- `docs/correctness.md`

## What is not finished

Local `main` is committed at `d9dec93`. `gh` is not logged in, and the repository has not been pushed to GitHub. Do not log in for the user, and do not push on your own. When the user comes back, they need to open a new terminal and run, in order:

```text
gh auth login
gh repo create ev-charger-reservation --private --source=. --remote=origin --push
```

Environment:

- Git 2.56.1 and GitHub CLI 2.106.0 are installed.
- JDK 17: `C:\Users\Administrator\.jdks\jdk-17.0.21.1+2`
- Maven: `C:\Users\Administrator\.jdks\apache-maven-3.9.9\bin\mvn.cmd`
- This machine has no Redis. `mvn test` does not connect to Redis. The latest run had 19 tests passing.
- The Extension Pack for Java was being installed separately. After it is installed, reopen the window to get Java syntax highlighting.

## What the user has explicitly rejected

The review once said that step 2 and `byEnd` are redundant. The user did not follow that simplification and has rejected it.

Do not propose deleting `byEnd` again. Do not collapse the three steps into two. Do not delete step 2.
