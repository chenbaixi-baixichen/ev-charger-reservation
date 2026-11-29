# Review of the charger reservation scheme

Reviewed: `docs/scheme-for-review.md`, compared with `docs/redis-and-api.md`, `docs/correctness.md`, both Lua scripts, all Java code under `src/main` and `src/test`, and `EvReserve.lean`.

## 1. Overall verdict

**There are problems. I would not ship the current state. The decision algorithm itself is correct.**

- Under "positive duration + reservations on the same pile are pairwise non-overlapping", the three-step check is fully equivalent to comparing every interval. The comparison directions and boundaries agree in the Lean proof, in Lua, and in Java. On a single-instance Redis, as long as every write goes through these two scripts, a double booking does not appear. I found no defect in that part.
- The problems are outside the algorithm. The three most serious ones:
  1. **Once the data is inconsistent, the script silently decides "available".** When a ZSET has a member and the matching HASH is gone, the script skips that step. It does not report an error and it does not look at the next neighbor. A real conflict is allowed through, and the four endpoints cannot discover or clear this dirty data.
  2. **There is no authentication, no reservation ownership, and no bounds on input.** Anyone can list every reservation id on a pile and delete them one by one, and one request can occupy a pile's entire timeline.
  3. **Reservations only grow.** There is no cleanup and no TTL. The list endpoint returns the pile's entire history, and each reservation is one network round trip. The most obvious remedy (a TTL on the HASH) is exactly what triggers item 1.
- Separately, the `byEnd` ZSET and step 2 are redundant: the predecessor and successor on `byStart` alone give the same decision. The current design pays an extra query, an extra copy of the data, and an extra place that can disagree.

If this is only a single-machine demo or low-risk internal use, the current state can run. To treat it as a real reservation service, at least the two items marked "high" in section 2, and the first two items marked "medium", need to be handled first.

## 2. Problem list (by severity)

The "basis" on each item names the source. **Read from code** is taken directly from the documents and the source. **Checked by running** is a clean result I already had before I was asked to stop testing; the source and the limits are in section 4. **Inference** is derived from Redis's public behavior and was not verified.

### High

#### H1. When the index and the HASH disagree, the script allows the slot through, and the dirty data cannot be cleared through the API

- **Where**: `check_and_reserve.lua` lines 27–28, 36–37, and 46–47; `delete.lua` lines 9–12; `ReservationService.list` lines 72–75. Sections 5 and 7 of the scheme discuss skipping a missing hash only on list. They do not discuss the check hitting that case.
- **What is wrong**: each of the three steps takes one member from a ZSET, then reads the other endpoint with `HGET ev:res:{id}`. The test is written `if endMs and tonumber(endMs) > qs`. When `HGET` returns empty, that condition is simply false, and the script continues as if "this step has no neighbor". That dangling member occupies the `LIMIT 0 1` slot. The real neighbor is behind it and is never inspected.
- **Basis**:
  - Read from code: the three sites are written the same way, and none has an empty-value branch.
  - Checked by running (simulated Redis): the pile really has `[40,50]`, plus a dangling member whose HASH was deleted (it used to be `[20,30]`). Checking `[10,100]` returns available, creating `[10,100]` succeeds, and the list contains both `[10,100]` and `[40,50]`. That is step 3 being blocked. Steps 1 and 2 are the same: a real `[50,100]` plus a dangling `[70,80]` makes both requests `[75,120]` and `[10,75]` available. Removing only one reservation's member from `byEnd` and leaving the rest makes a real `[40,100]` available for request `[10,60]`.
  - Checked by running (pure Java exhaustive search): when the stored reservations already overlap, the three-step rule keeps missing cases. Endpoints from 0 to 6, 1,386 groups of two or three intervals that contain an overlap, and 49,896 requests: 2,292 real conflicts were judged available, and there was no false rejection the other way. One of the smallest examples: existing `[0,1]`, `[1,4]`, and `[2,3]`, request `[3,5]`. None of the three steps rejects, while `[1,4]` conflicts with the request. Once one overlap exists, later errors grow on their own.
- **When it happens**: not on the normal path. Both scripts run as a whole, and create and delete do not leave a half-written record. It happens when Redis is configured with an `allkeys-*` eviction policy and a single HASH or ZSET is evicted (the scheme does not require `noeviction`); when someone adds a TTL to the HASH in order to fix M1; when an operator `DEL`s by hand; when a migration or restore misses some keys; or when a reservation id is reused (section 8 of the scheme already admits the script does not check).
- **Consequence**: a double booking. And it cannot be repaired: deleting a dangling id returns 404 (`delete.lua` reads the HASH first, returns 0 when it cannot, and does not remove the ZSET member), and the list endpoint skips it and does not show it.
- **Suggestion**:
  1. When `HGET` is empty, do not skip. Return an error (`redis.error_reply`) or treat it as a conflict, so the problem is visible instead of allowed through.
  2. A more thorough fix removes the state "index present, body absent": put the other endpoint in a structure that belongs to the same pile (see the simpler layout in M2), and stop depending on an independent key outside the pile.
  3. State in the document that Redis must use `noeviction`, and provide an inspection script: walk `byStart` in order, check that adjacent intervals satisfy `end <= next start`, and check that the ZSET and the HASH match one to one.

#### H2. No authentication and no ownership, and the input has no bounds

- **Where**: `ReservationController` lines 43–52 (delete and list); `ReservationService.requirePile` lines 111–115 and `requireRange` lines 117–121; the HASH has only the three fields `pileId`, `start`, and `end` (scheme section 3); `pom.xml` has no security dependency. Scheme section 6 does not mention authentication, and it does not declare authentication out of scope.
- **What is wrong**:
  - A reservation has no "who booked it" field. Delete only checks that the reservation belongs to the pile on the path. List returns every reservation id on that pile, so any caller can list and then delete someone else's reservations one by one.
  - Time is checked only for `start < end`. There is no lower or upper bound, no maximum duration, and a time in the past is not rejected.
  - `pileId` is checked only for non-blank. A pile that does not exist can still be reserved, and any string creates a new group of keys.
- **Basis**:
  - Read from code: see the locations above.
  - Checked by running (simulated Redis + MockMvc): a `DELETE` with no credentials returns 204; a create with `start = Long.MIN_VALUE` and `end = Long.MAX_VALUE` returns 201; a create with a negative timestamp returns 201. Calling the service directly, after the timeline is filled, creating a normal range on the same pile conflicts, and a `pileId` of 4,000 characters is accepted.
- **Consequence**: a malicious or mistaken caller can clear any pile's reservations, occupy any pile permanently, or write keys into Redis without limit by using random `pileId`s.
- **Suggestion**: add an ownership field to the HASH and check the caller on delete; match `pileId` against registered piles and limit the character set and length; keep times inside the window the business allows (not earlier than now, a maximum duration, a furthest lead). That also fixes L1. Even if a gateway owns authentication, the ownership field and the input range still have to be enforced in this layer.

### Medium

#### M1. Reservations only grow, and list returns everything with one round trip per item

- **Where**: scheme section 5 "list" and section 7; `ReservationService.list` lines 63–83; neither Lua script has any expiry handling.
- **What is wrong**: a reservation that has already ended stays forever in both ZSETs and in its HASH. List uses `ZRANGE 0 -1` to take every member, then sends one `HMGET` per id.
- **Basis**: read from code. The scheme says "listing every member is O(log n + n)". That counts only the one `ZRANGE` command. It does not count the n network round trips after it. The pool's default maximum is 8 (see L4), so one long list holds a connection for a long time.
- **Consequence**: memory grows linearly with time. The check is still O(log n), but list gets slower as history grows, and the response body gets larger.
- **Suggestion**:
  - Periodically remove reservations that have ended. Under pairwise non-overlapping, order by start and order by end are the same order, so ended reservations are a prefix of `byStart`. Finding them does not need `byEnd`.
  - Add a time window and paging to list, and read in bulk with a pipeline or inside one script.
  - **Do not set a TTL on the HASH alone.** A HASH that expires while the ZSET member remains is the dangling state in H1.

#### M2. `byEnd` and step 2 are redundant

- **Where**: scheme sections 2, 3, and 4; `check_and_reserve.lua` lines 33–40 and line 55; `delete.lua` line 15. `docs/correctness.md` says "clause 3 is the only new check, and the first two keep the original algorithm", which shows the current three steps were patched onto the old two steps.
- **What is wrong**: `byStart` alone is enough. Change the rule to two clauses, and reject if either holds:
  1. Latest start `L` among `s <= qs`, if `L.e > qs`;
  2. Earliest start `M` among `s > qs`, if `M.s < qe`.

  Clause 2 compares the successor's start time. It covers both the current step 2 and the current step 3.
- **Basis**:
  - The proof is short. Soundness: when clause 2 holds, `qs < M.s < qe` and `M.s < M.e`, so `M.s < qe` and `qs < M.e`, and `M` conflicts with the request. Completeness: if a conflicting `I` has `I.s <= qs`, it is the same as case one of the original proof; otherwise `qs < I.s < qe`, the earliest successor `M` satisfies `M.s <= I.s < qe`, and clause 2 holds. This branch does not even need pairwise non-overlapping.
  - Checked by running (pure Java exhaustive search): all 75,025 pairwise non-overlapping reservation sets with endpoints from 0 to 12, and 7,877,625 requests, differ from interval-by-interval comparison by 0 under the two-step rule. 2 million random cases at real-scale timestamps also differ by 0.
  - Checked by running (Lean): in a temporary copy outside the project I added `Rejects2 ↔ SomeOverlap` on top of the original file's definitions, and it compiled. That lemma is not in the repository.
  - One point that has to be stated: step 2 cannot simply be deleted from the current script. In the exhaustive search, 458,256 requests are rejected only by step 2. Deleting step 2 requires changing step 3's comparison from `M.e < qe` to `M.s < qe` at the same time.
- **The extra cost**: every check pays one more ZSET query and one more `HGET`; every reservation pays one more ZSET entry, one more write, and one more delete; and there is one more copy that can disagree with the other two (the miss in H1 when `byEnd` lacks a member comes from this). Under the two-step rule, the successor step compares the ZSET score itself, so it does not even need `HGET`.
- **Do not treat the redundancy as a defense**: in the exhaustive search, when the invariant is broken, the three-step rule misses 2,292 times and the two-step rule misses 3,540 times. Three steps miss fewer, but both are wrong. That is not a reason to keep `byEnd`.
- **Suggestion**: one ZSET per pile (score = start, member = reservation id) plus one hash inside the pile (field = reservation id, value = `start:end`). The check reads only those two keys. Delete is `ZREM` plus `HDEL`. "Which pile this reservation belongs to" is decided by the key itself, so the ownership check in `delete.lua` is no longer needed. That layout also fixes the key-declaration problem in M3 and most of the source of H1.

#### M3. It can run only on a single-instance Redis. Moving to Cluster later means renaming keys and migrating data

- **Where**: `check_and_reserve.lua` lines 27, 36, and 46 build `ev:res:{id}` inside the script; the opening of the scheme says "the actual key names do not contain braces"; scheme sections 4 and 8; `RedisKeys.java`.
- **What is wrong**: the script touches keys that were not passed in `KEYS`, and the key names of one pile's two ZSETs and the reservation HASH have no hash tag, so they do not land in the same slot.
- **Basis**: the fact is read from code. The consequence is an inference and was not verified on Cluster. Under Cluster, three `KEYS` in different slots make `EVAL` fail with `CROSSSLOT`, and a key built inside the script is not guaranteed to be on this node. A managed Redis behind a proxy, or an ACL that authorizes by key, may also reject an undeclared key.
- **Consequence**: the scheme itself admits, in sections 4 and 8, "used as single-node Redis". That is honest. It does not write the consequence: this design can only scale up, and sharding later means changing key names and migrating all of the data.
- **Suggestion**: use a hash tag to bind one pile's keys to one slot (for example `ev:pile:{P1}:byStart`, where the braces are real characters), and use the in-pile HASH from M2, so every key the script touches appears in `KEYS`. Also, the document uses `{pileId}` both as a placeholder and as a statement that the actual name has no braces, which makes a reader think a hash tag is already in use. Use a different placeholder.

#### M4. Redis is the only store for reservations, and the scheme does not describe persistence or failover

- **Where**: the scheme throughout; `application.yml`; `RedisConfig.java`.
- **Basis**: read from code, there is no other store. The consequence is an inference. Redis's default AOF fsync once a second loses about the last second of writes. Replication to a replica is asynchronous, and a failover drops writes that were already acknowledged to the client.
- **Consequence**: a reservation that already returned 201 can disappear after a restart or a failover, and the same slot can then be booked by someone else. For the user that is a double booking. Script atomicity does not stop it.
- **Suggestion**: state the persistence configuration and the loss window that is acceptable; or treat a database as the source of truth, use Redis only as the check index, and provide a way to rebuild the index from the database.

#### M5. Create is not idempotent. A lost response leaves a reservation nobody claims

- **Where**: `ReservationService.create` lines 31–43; scheme section 6.2.
- **What is wrong**: the reservation id is newly generated by the server on every call. The request has no idempotency key.
- **Basis**:
  - Read from code: if the script succeeds but the response is not delivered (network timeout, Jedis read timeout), the client sees a failure.
  - Checked by running (simulated Redis): the same request body sent twice gets 409 the second time, and the pile has only one reservation. The worry that "a retry creates two reservations" does not hold.
  - Inference: when the first call actually succeeded, the client's retry gets 409 and the client thinks someone else took the slot; the first reservation has no owner and no TTL, so it keeps occupying the slot.
- **Suggestion**: let the client supply a reservation id or an idempotency key. In the script, check whether `KEYS[3]` already exists first: if it exists and the contents match, return success; if the contents differ, return an error. That also covers "the script does not reject an id that already exists", which section 8 of the scheme admits.

#### M6. The Lean proof holds, but the range it guarantees is smaller than the document reads

- **Where**: `EvReserve.lean` lines 34–52 (definitions) and lines 264–322 (the main theorem); scheme section 2, "machine-checked proof"; `ConflictChecker.java`.
- **What agrees**: the three clauses of `Rejects` match Lua one by one. `IsMaxStart` takes the greatest `L.s ≤ qs` and then requires `qs < L.e`, matching the closed upper bound `qs` on line 25 and the `> qs` on line 28. `IsMinEnd` takes the least `qe ≤ R.e` and then requires `R.s < qe`, matching the closed lower bound `qe` on line 34 and the `< qe` on line 37. `IsMinStartAfter` takes the least `qs < M.s` and then requires `M.e < qe`, matching the open interval `(qs` on line 44 and the `< qe` on line 47. The theorem's `qs < qe` matches line 20.
- **What is not covered** (read from code):
  1. The theorem takes "pairwise non-overlapping" as a premise. It does not prove that the premise still holds after a create. That step is easy (not rejecting is equivalent to intersecting no interval). I proved it in a temporary copy, but it is not in the repository.
  2. Nothing checks the premise at runtime. It is maintained only by "`check_and_reserve.lua` is the only write entry, and Redis runs the whole script". Any write that bypasses the script makes the theorem fail, and the script does not notice (see H1).
  3. The proof is about a list of integer intervals. Redis actually has two ZSETs plus several HASHes. Whether the three describe the same set of intervals is outside the proof. The branch where `HGET` returns empty is also outside it.
  4. Lean uses arbitrary-precision integers. Lua and the ZSET score use double-precision floating point (see L1).
  5. The theorem says "there exists an extreme that satisfies the condition". Redis takes some extreme. Equivalence needs the extreme to be unique. Lean proves only that start times are distinct (`start_injective`). Distinct end times are explained only in prose in `correctness.md`.
- **One more point**: `ConflictChecker` is referenced only by `ConflictCheckerTest`. The live check runs entirely in Lua. Passing the tests shows only that this Java is written correctly. It does not show that the Lua is written correctly.
- **Suggestion**: state accurately, in the scheme, what the proof covers: it proves the rule, not this Redis implementation. Add the invariant-preservation lemma to the Lean file. Either wire `ConflictChecker` into some real path (for example, compare it during inspection) or note in the document that it is only a reference implementation.

### Low

#### L1. Comparisons distort once a timestamp passes 2^53, and the scheme's "no precision loss" is not guaranteed by the code

- **Where**: scheme section 1; `check_and_reserve.lua` lines 18–19; `ReservationService.requireRange`.
- **Basis**: read from code, the API accepts any `long`. Checked by running (simulated Redis; Lua is interpreted by LuaJ, and whether the numeric behavior matches real Redis bit for bit was not verified; the floating-point rounding itself is determined by IEEE 754): `start = 2^53` and `end = 2^53 + 1` satisfy `start < end` in Java, become the same number in the script, return -1, and the client receives 400 with the message "start must be less than end", which does not match the facts. With an existing `[2^53, 2^53+4]`, creating `[2^53+3, 2^53+10]` succeeds, and the two intervals overlap by 1 millisecond in exact arithmetic.
- **Consequence**: a real millisecond timestamp is about 1.8e12, far from 2^53, so normal data does not hit this. The problem is only that the API does not reject this kind of input.
- **Suggestion**: the time-range check in H2 fixes it at the same time.
- **Also confirmed**: numeric comparison itself is fine. Both sides of the script use `tonumber` and then compare. What is passed to `ZADD`, `HSET`, and the range query is the original `ARGV` string. The script has no place that converts a number back to a string, so a large number does not become scientific notation.

#### L2. The script is missing a few defenses

- **Where**: `check_and_reserve.lua` line 52, lines 28/37/47, and line 53.
- **Basis**: read from code. The parentheses are checked by running (simulated Redis).
  - Any value of `ARGV[3]` other than `reserve` is treated as `check` and returns 1 (a mistyped mode returns 1 and writes no keys). Java treats 1 as a successful create. The mode is a hardcoded string today, so this is not hit, but a later change has no protection.
  - When `start` or `end` in the HASH is not a number, `tonumber` returns empty, the comparison throws a Lua error, and the API shows 500.
  - `KEYS[3]` is not checked for existence (creating the same id again on another pile overwrites the HASH with the later one, and the earlier pile's ZSET still holds that member). Section 8 of the scheme already states honestly that uniqueness relies only on `UUID.randomUUID()`. The collision probability of a random UUID can be ignored. This is only a missing cheap check.
- **Suggestion**: an unknown mode returns an error; `EXISTS KEYS[3]` before create; a non-numeric value returns an explicit error.

#### L3. A few HTTP behaviors differ from the document

- **Where**: scheme section 6; `TimeRangeRequest.java`; `ApiExceptionHandler.java`.
- **Basis**: read from code, checked by running (MockMvc).
  - The document says a time field "is a JSON number, not a string". In fact `"start":"100"` is accepted and returns 201; `100.9` is truncated to `100`; `1e3` is accepted.
  - A `Content-Type` that is not JSON returns 415 with an empty body, not the document's 400 plus `{"error": ...}`.
  - Only four exceptions are handled. Redis unavailable, a script error, and a non-numeric value in a HASH (`Long.parseLong` in `list`) become a 500 with no common format. The document does not list that.
- **Suggestion**: turn off both implicit coercions, or write them down in the document; add a fallback exception handler and write 415 and 500 into the document.
- **The status codes themselves match the document**: 200, 201, 204, 400, 404, and 409 matched section 6 in the cases I ran.

#### L4. Connection and deployment configuration is too thin

- **Where**: `RedisConfig.java` lines 13–22; `ReservationService.judge` lines 85–100; `application.yml`.
- **Basis**:
  - Read from code: only host, port, and database can be configured. There is no password, TLS, timeout, or pool parameter.
  - Checked by running: a `JedisPooled` built that way has a pool maximum of 8, and it waits forever when the connections are exhausted.
  - Read from code: every call sends the whole script with `EVAL` (the check script is 2,283 bytes). `EVALSHA` is not used.
  - `ZREVRANGEBYSCORE` and `ZRANGEBYSCORE` have been deprecated since Redis 6.2. They still work.
- **Suggestion**: make the pool, timeouts, and authentication configuration; call scripts with `EVALSHA` or Redis Functions.

#### L5. Wording in the documents

- **Where**: scheme sections 1, 5, and 8; `docs/redis-and-api.md`.
- Putting "the interval is closed on both ends" next to "sharing only one endpoint can be reserved" is a contradiction: the closed intervals `[08:00, 10:00]` and `[10:00, 12:00]` both contain the instant 10:00. The actual meaning is the half-open interval `[s, e)`. Writing it that way would be clearer. This is only wording. The implementation is consistent with itself.
- `redis-and-api.md` says "both writes are in the same Lua". There are actually three (one HASH and two ZSETs).
- The claim about list complexity is in M1.

### Test status (recorded only, as requested)

`ConflictCheckerTest` tests the Java reference implementation, which is not on the live path. `RedisLayoutTest` only matches strings in the Lua text. `indexOf("ZREVRANGEBYSCORE")` and `indexOf("ZRANGEBYSCORE")` hit the comments on script lines 24 and 33 first, not the commands. The repository has no test that executes Lua or the four endpoints. Section 8 of the scheme also states honestly that there was no live test against real Redis. I likewise did not run this against real Redis.

## 3. What was checked and had no problem

- **Algorithm equivalence.** `EvReserve.lean` compiles again, has no `sorry`, and the main theorem depends only on `propext` and `Quot.sound`. In the pure Java exhaustive search (endpoints 0 to 12, 7,877,625 requests) and in 2 million random cases, the three-step rule, the project's `ConflictChecker`, and interval-by-interval comparison differ by 0. The old algorithm with step 3 removed is wrong 837,522 times in the same exhaustive search, which matches what the document says.
- **Boundaries.** `<=` and `<`, `(qs`, and `>= qe` agree in the scheme, Lua, Java, and Lean. `start == end` is rejected once in the service and once in Lua. Negative timestamps compare correctly as numbers.
- **Whether the Redis structure supports an O(log n) check.** It does. Each step is one range query with `LIMIT 0 1` plus one `HGET`, and `n` is the number of reservations on that pile. It is more support than needed. See M2.
- **A write does not succeed only halfway** (on a single instance). Read from code: on create, `HSET` is the first write command, and if it fails nothing has been written yet. The keys of the two later `ZADD`s were already touched by ZSET read commands during the check, so a wrong type shows up before the write. The delete script stops in the middle only if the `byEnd` key was changed to another type from outside. Inference: once a script has started writing, Redis does not reject later write commands in the middle because memory is short.
- **Key crosstalk.** The prefixes `ev:pile:` and `ev:res:` differ, and the suffixes `:byStart` and `:byEnd` differ. Key construction is injective. A `pileId` that contains a colon or `:byStart` does not collide with another key. On the simulated Redis, 11 `pileId`s containing colons, spaces, newlines, braces, and Chinese characters did not interfere with one another.
- **Concurrency** (read from code, plus the public guarantee that "Redis runs a script as a whole"; no concurrent run was done). The gap between availability and create is handled by checking again on create, which section 8 of the document already states. Delete and create are whole scripts and do not interleave into a half-written state. List is not atomic, but what it returns is a subset of a `ZRANGE` result from one moment, and an overlap does not appear out of nowhere.
- **Delete.** A second delete returns 404. Deleting through another pile's path returns 404 and the data is unchanged. A conflicting create and a conflicting availability write no keys. The simulated Redis produced the same results.
- **Retry** does not create two reservations (see M5).
- **Id uniqueness** depends on `UUID.randomUUID()` (version 4, 122 random bits). A collision can be ignored.
- **Document and code correspond.** The command examples in section 4, the script arguments and return values in section 5, and the main status codes in section 6 match the code. The 9 clock-time examples in the table in section 2 matched one by one on the simulated Redis.

## 4. Sources of evidence, and their limits

All of the following was finished before the request to stop testing. Temporary code lived in a temporary directory outside the project and has been deleted. Nothing was left in the repository.

| Source | What was done | Result | Limit |
| --- | --- | --- | --- |
| Lean | Compiled the repository's `EvReserve.lean` with Lean 4.36.0; in a temporary copy, appended `#print axioms` and two lemmas (equivalence of the two-step rule, and create preserving the invariant) | All passed, no `sorry` | The two lemmas are not in the repository |
| The project's own tests | Ran `mvn test` in the project directory | All 18 tests passed (15 + 3) | This step regenerated the `target/` build directory |
| Pure Java exhaustive search and random comparison | A temporary project called the project's `ConflictChecker` and compared it with interval-by-interval comparison, the two-step rule, and the old two-step algorithm | The numbers are in H1, M2, and section 3 | Does not involve Lua or Redis |
| Simulated Redis | A temporary project ran the repository's two Lua scripts unchanged, plus `ReservationService` and the controller, on jedis-mock 1.1.21 (an in-process Redis protocol simulation; Lua is interpreted by LuaJ) | On the normal path: 610 reservation sets with endpoints 0 to 7, and 27,450 checks, differ from interval-by-interval comparison by 0; a random sequence of 9,000 creates, deletes, and checks differs by 0, and each step checked that the two ZSETs match the HASH. Results on the abnormal path are in the individual problems | **Not real Redis.** The fidelity of command semantics and Lua numeric behavior was not verified. This is only supporting evidence |

Results that were not used:

- **Mutation testing** (deliberately break Lua and see whether the repository's own tests notice). The first round was polluted by the build cache: the restored script was not copied back onto the classpath, and some results mixed in the previous mutation. A rerun with a checksum was not finished. This set of results is **not confirmed**, and this document does not cite it. The judgment about `RedisLayoutTest` in "Test status" in section 2 comes only from reading the code.
- **A concurrent-create test.** It was run once only in the polluted state above, and it is not used. Every conclusion about concurrency comes from reading.
