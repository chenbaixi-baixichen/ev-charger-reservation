# Charger reservation check and Redis scheme (for review)

After review, the three-step check and byEnd stay. Current behavior is defined by algorithm.md and docs/redis-and-api.md.

## Instructions for the reviewing AI

You are reviewing the charger reservation check and Redis scheme described in this file, `docs/scheme-for-review.md`. The review must be written to `docs/scheme-review.md` (the same directory as this file). Do not overwrite this scheme file, and do not write to any other path.

Write the review in English. Include at least: a verdict (pass / problems found), algorithm correctness, whether the Redis keys and member/score are enough for an O(log n) check, concurrency and invariants, boundaries and id uniqueness, and defects or improvements you find. If there is a problem, point at the matching section of this document.

The rest of this file describes the implementation that was in place, corresponding to `src/main/resources/lua/check_and_reserve.lua`, `src/main/resources/lua/delete.lua`, `docs/redis-and-api.md`, and `docs/correctness.md`. `{pileId}` and `{reservationId}` in key names are placeholders only. The actual key names do not contain braces. For example, pile `P1` and reservation `6f1c8a2e-3b64-4e1a-9c70-1d2f5a6b7c8d` correspond to `ev:pile:P1:byStart`, `ev:pile:P1:byEnd`, and `ev:res:6f1c8a2e-3b64-4e1a-9c70-1d2f5a6b7c8d`.

## 1. Problem

One reservation is for one charger. `pileId` on the path decides which group of keys is read. Reservations on other piles do not take part in this check.

Times are millisecond timestamps, Java `long` (Unix epoch millis). Examples in this document use milliseconds counted from `00:00` that day so they line up with clock times. A live request uses real epoch millis. The comparison rules are the same. A Redis ZSET score is a double. Integers below 2^53 (about 9.01e15) are exact. Millisecond timestamps are far below that bound, so a range query on the score does not lose precision.

Intervals are closed on both ends. An existing reservation is `[s, e]` and the request is `[qs, qe]`. They conflict if and only if:

```text
s < qe and qs < e
```

Sharing only one endpoint can be reserved. When `e == qs` or `s == qe`, the two strict inequalities do not both hold.

Every stored reservation must have `start < end` (positive duration). `qs >= qe` is an illegal request, and HTTP returns 400. It is neither "can be reserved" nor "cannot be reserved".

Existing reservations on the same pile must be pairwise non-conflicting: any two distinct reservations `A` and `B` satisfy `A.end <= B.start` or `B.end <= A.start`. The create endpoint's Lua maintains this invariant. See section 7.

## 2. The three-step check

Three neighbor lookups run over the reservations already stored on that pile. Any one step means the slot cannot be reserved. The slot can be reserved only when all three fail to reject.

1. Among reservations with `s <= qs`, take `L`, the one with the greatest start. If `L` exists and `L.end > qs`, it is a conflict.
2. Among reservations with `e >= qe`, take `R`, the one with the least end. If `R` exists and `R.start < qe`, it is a conflict.
3. Among reservations with `s > qs`, take `M`, the one with the least start. If `M` exists and `M.end < qe`, it is a conflict.

Step 3 catches a request that contains an existing reservation entirely: `qs < s` and `e < qe`. That reservation starts after `qs`, so it is not a step-1 candidate, and it ends before `qe`, so it is not a step-2 candidate.

Assume every interval has positive duration and reservations on the same pile are pairwise non-conflicting. Then these three rejection conditions hold if and only if some existing reservation conflicts with the request. A free interval is not marked occupied, and a conflicting interval is not marked available.

Soundness (when the check says unavailable, that neighbor really conflicts with the request) needs only positive duration and `qs < qe`:

- Step 1 yields `L.s <= qs < L.e`. Then `qs < qe` yields `L.s < qe`, so `L` conflicts with the request.
- Step 2 yields `R.s < qe <= R.e`. Then `qs < qe` yields `qs < R.e`, so `R` conflicts with the request.
- Step 3 yields `qs < M.s < M.e < qe`, so `M.s < qe` and `qs < M.e`.

Completeness splits a conflicting reservation `I` into three positions, and each position makes the matching step hold:

- `I.s <= qs`: intrusion from the left, and a reservation that covers the whole request. The greatest start `L` is `I`, and step 1 rejects.
- `qs < I.s` and `I.e >= qe`: the right end aligns (`I.e = qe`) or overhangs (`I.e > qe`). The least end `R` is `I`, and step 2 rejects.
- `qs < I.s` and `I.e < qe`: the request contains the whole reservation. The candidate sets of the first two steps do not include `I`. The least start `M` is either `I` itself or a reservation further left whose end is still below `qe`, and step 3 rejects.

Pairwise non-overlapping also implies that start times on one pile are distinct, and end times are distinct. An extreme, when it exists, is unique, so a neighbor lookup does not pick the wrong member among equal scores. The full induction and contradiction are in `docs/correctness.md`. The machine-checked proof is `EvReserve.lean` in the project root. The main theorem is `rejects_iff_overlap`. The old algorithm, after step 3 is removed, wrongly treats the "contained" example below as available. `oldRejects_misses_contained` in Lean fixes that counterexample.

The same three steps in memory are `ConflictChecker`. The comparison directions match Lua, and that class does not touch Redis. The live check runs in Lua.

### Clock-time examples

Every request below is `[10:00, 12:00]`. Counted from `00:00`, `10:00` is `36000000` milliseconds and `12:00` is `43200000` milliseconds.

| Clock time | Milliseconds |
| --- | --- |
| 08:00 | 28800000 |
| 09:00 | 32400000 |
| 10:00 | 36000000 |
| 10:30 | 37800000 |
| 11:30 | 41400000 |
| 12:00 | 43200000 |
| 13:00 | 46800000 |
| 14:00 | 50400000 |

| Existing reservation | Result | Which step |
| --- | --- | --- |
| `[09:00, 10:30]` | unavailable | Step 1. Intrudes from the left: `09:00 <= 10:00`, and `10:30 > 10:00` |
| `[09:00, 13:00]` | unavailable | Step 1. Covers the whole request: `09:00 <= 10:00`, and `13:00 > 10:00` |
| `[10:30, 12:00]` | unavailable | Step 2. Right end aligned: `12:00 >= 12:00`, and `10:30 < 12:00` |
| `[10:30, 13:00]` | unavailable | Step 2. Right end overhangs: `13:00 >= 12:00`, and `10:30 < 12:00` |
| `[10:30, 11:30]` | unavailable | Step 3. Contained entirely by the request: `10:30 > 10:00`, and `11:30 < 12:00` |
| `[08:00, 10:00]` | available | Touches only at the left endpoint `10:00`. Step 1 can find it, but `10:00 > 10:00` is false |
| `[12:00, 13:00]` | available | Touches only at the right endpoint `12:00`. Step 2 can find it, but `12:00 < 12:00` is false; step 3's `13:00 < 12:00` is also false |
| `[13:00, 14:00]` | available | Lies entirely to the right of the request. Step 2 can find it, but `13:00 < 12:00` is false; step 3's `14:00 < 12:00` is also false |
| empty pile | available | All three lookups find no neighbor |

Finding a neighbor is not enough. The other endpoint must still be compared. Touching at an endpoint, and lying entirely to the right, are found by some step, but the strict comparison on the other endpoint fails, so the slot can still be reserved.

The contained `[10:30, 11:30]` is why step 3 exists. `10:30 <= 10:00` is false, so step 1 has no such candidate. `11:30 >= 12:00` is false, so step 2 has no such candidate. The two intervals still conflict from `10:30` to `11:30`: `10:30 < 12:00` and `10:00 < 11:30`.

## 3. Redis keys, member, and score

Each pile owns two sorted sets. The member is the reservation id and the score is a millisecond timestamp. The reservation body lives in a hash. The scheme does not scan the whole database with `KEYS` or `SCAN`.

- ZSET `ev:pile:{pileId}:byStart`: score = `start`, member = `reservationId`
- ZSET `ev:pile:{pileId}:byEnd`: score = `end`, member = `reservationId`
- HASH `ev:res:{reservationId}`: fields `pileId`, `start`, `end`, all decimal strings

`start` and `end` returned to the client come from the strings in the hash. A ZSET score is only for ordering and neighbor lookup. The two ZSETs use the same UUID as the member for one reservation, so delete can remove that one id from both sides.

The pile id is in the ZSET key name. One `ZRANGEBYSCORE` or `ZREVRANGEBYSCORE` enters only that pile's sorted set. `n` in the complexity is the number of reservations on that pile, which is the number of members in this ZSET, not the number of reservations in the whole database. Reservations for pile `P1` and pile `P2` are not placed in the same skiplist.

The member is the reservation UUID, not the pile id. Members in one ZSET are unique: `ZADD` of a member that already exists only updates its score and does not add another reservation. If the member were the pile id, `ev:pile:P1:byStart` would forever contain only the one member `P1`, and that pile could keep only one reservation. A neighbor command also returns the member, and the next step builds `ev:res:{member}` to read the other endpoint, so the member must locate this reservation. It cannot be the pile id, and it cannot be the timestamp. The timestamp is already the score. The hash key still needs a stable reservation id.

The pile id and the reservation id cannot share one identifier, and two reservations cannot share one id.

- The pile id decides which ZSET is read. The reservation id decides which member that is, and which hash `ev:res:{reservationId}` that is. The hash key name does not contain the pile id.
- Once the two roles are folded into one string, either the ZSET cannot tell multiple reservations apart inside one pile, or different reservations write the same `ev:res:` key.
- If two reservations use the same id, the later `HSET` overwrites the earlier `pileId`, `start`, and `end`. A later `ZADD` of the same member on the same pile also leaves only one score. `ZREM` can remove only that one member.

The service generates the reservation id with `UUID.randomUUID()` before it calls Lua. The id is a globally unique string. `ev:res:{reservationId}` shares one key space across all piles. If an id were unique only inside one pile, another pile could still generate the same string, and the later hash would overwrite the earlier hash. Delete would then judge ownership from the `pileId` left in that hash. A UUID gives each reservation its own `ev:res:` key. The script itself does not check whether that key already exists. Uniqueness comes from the UUID, not from an existence check such as `SET NX`.

Under positive duration and pairwise non-overlapping, starts on one pile are distinct and ends are distinct, so each score in that pile's matching ZSET corresponds to one member. When scores are equal, Redis orders further by member lexicographically. The invariant makes the extremes used by the check independent of that order.

## 4. How the three steps become Redis commands

A ZSET is ordered by score on a skiplist. A range command with `LIMIT 0 1` locates the range boundary on the skiplist and then takes only 1 member. Redis complexity for `ZRANGEBYSCORE` is O(log N + M). Here M = 1, so it is O(log n). `ZREVRANGEBYSCORE` is the same. The following `HGET` reads one hash field and is O(1) relative to `n`. The three checks together are still O(log n), where `n` is the number of reservations on that pile. This is not "fetch every reservation on the pile and compare on the client".

| Step | Command | After the member is taken |
| --- | --- | --- |
| 1. Greatest start `L` among `s <= qs` | `ZREVRANGEBYSCORE ev:pile:{pileId}:byStart qs -inf LIMIT 0 1` | `HGET ev:res:{id} end`, compare `end > qs` |
| 2. Least end `R` among `e >= qe` | `ZRANGEBYSCORE ev:pile:{pileId}:byEnd qe +inf LIMIT 0 1` | `HGET ev:res:{id} start`, compare `start < qe` |
| 3. Least start `M` among `s > qs` | `ZRANGEBYSCORE ev:pile:{pileId}:byStart (qs +inf LIMIT 0 1` | `HGET ev:res:{id} end`, compare `end < qe` |

The upper bound `qs` in step 1 is closed. `ZREVRANGEBYSCORE` walks from high score to low score. The first member whose score does not exceed `qs` is `L`, the greatest start. The lower bound `qe` in step 2 is closed. `ZRANGEBYSCORE` walks from low score to high score. The first member whose score is not below `qe` is `R`, the least end. `(qs` in step 3 is a Redis open interval. It excludes members whose score equals `qs`, so the member taken is the least start strictly greater than `qs`.

The id in the command is known only after the ZSET returns, so Lua `HGET`s `'ev:res:' .. member` instead of putting every reservation hash into `KEYS` in advance. This is the usage on a single-node Redis (`localhost:6379`, database `0`).

In the commands below the pile is `P1` and the request is still `[10:00, 12:00]`, that is `qs = 36000000` and `qe = 43200000`.

Intrusion from the left, existing `[09:00, 10:30]` (start `32400000`, end `37800000`). Step 1 rejects, and the later two steps do not run:

```text
ZREVRANGEBYSCORE ev:pile:P1:byStart 36000000 -inf LIMIT 0 1
HGET ev:res:<that member> end
```

`end` is `37800000`. `37800000 > 36000000`, so this is a conflict.

Right end aligned, existing `[10:30, 12:00]` (start `37800000`, end `43200000`). When no reservation has start `<= 36000000`, step 1 is empty. Step 2:

```text
ZRANGEBYSCORE ev:pile:P1:byEnd 43200000 +inf LIMIT 0 1
HGET ev:res:<that member> start
```

`start` is `37800000`. `37800000 < 43200000`, so this is a conflict.

Contained entirely by the request, existing `[10:30, 11:30]` (start `37800000`, end `41400000`). Step 1's closed upper bound `36000000` does not reach `37800000`. Step 2's closed lower bound `43200000` does not reach `41400000`. Step 3:

```text
ZRANGEBYSCORE ev:pile:P1:byStart (36000000 +inf LIMIT 0 1
HGET ev:res:<that member> end
```

`end` is `41400000`. `41400000 < 43200000`, so this is a conflict.

Touching only at the left endpoint, existing `[08:00, 10:00]` (end `36000000`). Step 1 can return it, but `36000000 > 36000000` is false. Its end does not enter step 2, and its start does not enter step 3. None of the three rejects.

Entirely to the right, existing `[13:00, 14:00]` (start `46800000`, end `50400000`). Step 2 returns it because `50400000 >= 43200000`, but `46800000 < 43200000` is false. Step 3 also returns it because `46800000 > 36000000`, but `50400000 < 43200000` is false. The result is that the slot can be reserved.

## 5. Create, delete, and list

Availability and create share `src/main/resources/lua/check_and_reserve.lua`. Redis runs the whole script serially. Other commands do not land between the three lookups and the writes.

Script arguments:

- `KEYS[1]` = `ev:pile:{pileId}:byStart`
- `KEYS[2]` = `ev:pile:{pileId}:byEnd`
- `KEYS[3]` = `ev:res:{reservationId}`, passed and written only for `reserve`
- `ARGV[1]` = `qs` as decimal milliseconds
- `ARGV[2]` = `qe` as decimal milliseconds
- `ARGV[3]` = `check` or `reserve`
- `ARGV[4]` = `reservationId`, reserve only
- `ARGV[5]` = `pileId`, reserve only

If `qs` or `qe` cannot be converted to a number, or `qs >= qe`, the script returns `-1` and writes no keys. The service turns `-1` into HTTP 400. Java also rejects `start >= end` and an empty `pileId` before it calls Redis.

If any of the three lookups holds, the script does `return 0` before any write command.

When `ARGV[3] = check`, only these three steps run. There is no `HSET` or `ZADD`. `1` means the slot can be reserved and `0` means a conflict. An availability call passes only `KEYS[1]` and `KEYS[2]`.

When `ARGV[3] = reserve`, the same three steps run first. Writes happen only after all three pass, in a fixed order: the hash first, then the two sorted sets:

```text
HSET ev:res:{reservationId} pileId {pileId} start {qs} end {qe}
ZADD ev:pile:{pileId}:byStart {qs} {reservationId}
ZADD ev:pile:{pileId}:byEnd {qe} {reservationId}
```

Then it returns `1`. A conflict returns `0`, and at that point neither the hash nor the two ZSETs contain this reservation. Creating `[10:00, 12:00]` on an empty pile, with new UUID `<uuid>`, writes the following after the check passes:

```text
HSET ev:res:<uuid> pileId P1 start 36000000 end 43200000
ZADD ev:pile:P1:byStart 36000000 <uuid>
ZADD ev:pile:P1:byEnd 43200000 <uuid>
```

Delete uses `src/main/resources/lua/delete.lua` and also runs as one serial script. It reads the pile id from the hash first:

```text
HGET ev:res:{reservationId} pileId
```

If the field is missing, or the value is not the `pileId` on the path, it returns `0`. The service turns that into HTTP 404. It does not `ZREM` and it does not `DEL`. This blocks deleting the reservation through another pile's path: the hash key has no pile id, and a `DEL` that skipped the check would leave a dangling member in the original pile's ZSET.

After the reservation is confirmed to belong to this pile:

```text
ZREM ev:pile:{pileId}:byStart {reservationId}
ZREM ev:pile:{pileId}:byEnd {reservationId}
DEL ev:res:{reservationId}
```

It returns `1`. HTTP 204, with no response body.

List does not use Lua. It reads every reservation on the pile in ascending start order:

```text
ZRANGE ev:pile:{pileId}:byStart 0 -1
HMGET ev:res:{id} pileId start end
```

`ZRANGE` returns members from low score to high score. Under pairwise non-overlapping, and therefore distinct starts, that order is ascending `start`. If the hash for some id is already gone (for example a delete lands between `ZRANGE` and `HMGET`), that item is skipped. A record with missing fields is not returned to the client. No reservations produces an empty array. Listing every member is O(log n + n). That is the cost of the list endpoint. The availability endpoint still does only three `LIMIT 0 1` reads.

## 6. The four HTTP endpoints

The base is a local Spring Boot process. Requests and responses are JSON. Time fields are JSON numbers (`long` milliseconds), not strings and not ISO dates. The connection is in `src/main/resources/application.yml`: `localhost:6379`, database `0`.

The body of `400`, `404`, and `409` is `{"error": "<reason>"}`.

### 6.1 Availability

`POST /api/piles/{pileId}/availability`

```json
{"start": 36000000, "end": 43200000}
```

- `200`: `{"available": true}` or `{"available": false}`
- Missing `start` or `end`, a body that is not JSON with those two fields, an empty `pileId`, or `start >= end`: `400`
- A conflict with an existing reservation appears only as `available: false`. This endpoint does not return `409`

`36000000` and `43200000` are `10:00` and `12:00` counted from `00:00` that day.

This call takes the Lua `check` branch. It is read-only and does not write a reservation.

### 6.2 Create a reservation

`POST /api/piles/{pileId}/reservations`

The body is likewise `{"start": <long>, "end": <long>}`.

- `201`: `{"id": "<uuid>", "pileId": "<pileId>", "start": <long>, "end": <long>}`
- Conflict with an existing reservation: `409`, with the error `the time slot conflicts with an existing reservation`
- `start >= end`, a missing time field, or an empty `pileId`: `400`

The service generates a UUID first, then calls the same Lua with `reserve`. `0` maps to `409` and `1` maps to `201`.

### 6.3 Delete a reservation

`DELETE /api/piles/{pileId}/reservations/{id}`

- Success: `204`, no response body
- An empty id, an id that does not exist, or a hash `pileId` that does not equal the `pileId` on the path: `404`, with the error `reservation does not exist or does not belong to this charger`

### 6.4 List every reservation on a pile

`GET /api/piles/{pileId}/reservations`

- `200`: a JSON array in ascending `start` order. No reservations produces `[]`
- Each element has the same shape as a successful create: `{"id", "pileId", "start", "end"}`
- An empty `pileId`: `400`

## 7. Invariants and concurrency

After a successful create, reservations on the same pile keep two invariants:

1. Pairwise non-conflicting. Any two intervals `A` and `B` satisfy `A.end <= B.start` or `B.end <= A.start`. This is the same statement as "there is no `s < qe` and `qs < e`".
2. Positive duration. The written `start` and `end` satisfy `start < end`. `start >= end` is rejected before any write command.

The availability `check` does not write, so it does not change the invariants. Delete removes only one reservation that already belongs to that pile. The ones that remain were pairwise non-conflicting, and they stay pairwise non-conflicting after one is removed.

Concurrency relies on Lua atomicity, not on an application lock and not on the availability endpoint holding a place. While Redis runs `check_and_reserve.lua`, the three neighbor lookups and the following `HSET` and two `ZADD`s are one script. Another create or delete cannot slip in and write an overlapping reservation into the gap that was just checked. Of two concurrent creates, the script that runs second sees the ZSET and hash already written by the script that ran first, and returns `0` from its own three-step check.

`delete.lua` is also one serial script: the `pileId` check, the two `ZREM`s, and `DEL` are not interrupted in the middle by another script.

List's `ZRANGE` and the later `HMGET`s are not one script. If a delete happens between those round trips, list skips the id whose hash is already gone. That only affects whether this one list contains the record just deleted. It does not leave overlapping reservations on the pile.

## 8. Known boundaries

Sharing only an endpoint can be reserved. `[08:00, 10:00]` can sit against request `[10:00, 12:00]`, and `[12:00, 13:00]` can sit against the same request. The scheme treats contact at a closed endpoint as free. The conflict predicate uses strict inequalities.

The availability endpoint is read-only and does not hold a place. `POST .../availability` returning `available: true` only means the three lookups found no conflict at that moment. It does not write a hash or a ZSET. When the client later calls create, Lua checks again. If another create has written during that gap, the later create gets `409`. An availability result is not a hold and it is not a lock.

The local notes recorded that, at the time of that implementation, this machine had no Redis and no live API was exercised against it. Tests in the repository do not connect to Redis either. `ConflictCheckerTest` runs only the in-memory three-step check. `RedisLayoutTest` checks only key names, and the order in which commands appear in the Lua text (the three lookups first, and the conflict return is written before `HSET`; delete does `HGET`, then two `ZREM`s, then `DEL`). `application.yml` points at `localhost:6379` database `0`. This document does not record "already verified against a live Redis" as a checked fact.

Two further facts about boundaries, as the implementation actually is: when the check script reads an existing hash it concatenates `ev:res:` with the id returned by the ZSET, and those hashes are not all listed in `EVAL`'s `KEYS`, which is the single-node Redis usage; create does not reject an existing UUID inside the script, and hash keys not colliding depends on `UUID.randomUUID()`.

## 9. Implementation locations for comparison

If a review needs to check that this document did not start a second design, the correspondence is:

- Three-step check and writes: `src/main/resources/lua/check_and_reserve.lua`
- Delete: `src/main/resources/lua/delete.lua`
- Key names: `src/main/java/com/evcharger/reservation/redis/RedisKeys.java`
- Call pattern, UUID, and skipping a missing hash on list: `src/main/java/com/evcharger/reservation/service/ReservationService.java`
- HTTP status codes: `src/main/java/com/evcharger/reservation/web/ReservationController.java` and `ApiExceptionHandler.java`
- The same three steps in pure Java: `src/main/java/com/evcharger/reservation/domain/ConflictChecker.java`
- Proof: `docs/correctness.md` and `EvReserve.lean`
