# 充电桩预约判定与 Redis 方案（供审核）

审核后仍保留三步判定和 byEnd，当前行为以 README.md 和 docs/redis-and-api.md 为准。

## 给审核 AI 的指令

你在审核本文件 `docs/scheme-for-review.md` 描述的充电桩预约判定与 Redis 方案。审核意见必须写入 `docs/scheme-review.md`（与本文件同目录）。不要覆盖本方案文件，不要写到别的路径。

审核文档用中文，至少包括：结论（通过 / 有问题）、算法正确性、Redis 键与 member/score 是否足够支撑 O(log n) 判定、并发与不变量、边界与 id 唯一性、发现的缺陷或可改进点。有问题要指出本文相应小节。

下文按已经落地的实现描述，对应 `src/main/resources/lua/check_and_reserve.lua`、`src/main/resources/lua/delete.lua`、`docs/redis-and-api.md` 和 `docs/correctness.md`。键名里的 `{pileId}`、`{reservationId}` 只是占位符，实际键名不含花括号。例如桩 `P1`、预约 `6f1c8a2e-3b64-4e1a-9c70-1d2f5a6b7c8d` 对应 `ev:pile:P1:byStart`、`ev:pile:P1:byEnd`、`ev:res:6f1c8a2e-3b64-4e1a-9c70-1d2f5a6b7c8d`。

## 1. 问题

一次预约只针对一个充电桩。路径上的 `pileId` 决定读哪一组键。其他桩的预约不参与这次判定。

时间是毫秒时间戳，类型是 Java `long`（Unix epoch millis）。本文例子为了和钟点对齐，使用从当天 `00:00` 起算的毫秒；线上请求使用真实 epoch millis，比较规则相同。Redis 的 ZSET score 是双精度浮点。小于 2^53（约 9.01e15）的整数可以精确表示，毫秒时间戳远小于这个上限，用 score 做范围查询不会丢精度。

区间是左闭右闭。已有预约记为 `[s, e]`，请求记为 `[qs, qe]`。冲突当且仅当：

```text
s < qe 且 qs < e
```

只共享一个端点可以预约。`e == qs` 或 `s == qe` 时，上面两个严格不等号不会同时成立。

每段已保存的预约必须 `start < end`（正时长）。`qs >= qe` 是非法请求，HTTP 返回 400。它既不是「可以预约」，也不是「不可预约」。

同一桩上已有的预约必须两两不冲突：任意两段不同的预约 `A`、`B` 满足 `A.end <= B.start` 或 `B.end <= A.start`。这个不变量由新增接口的 Lua 维护，见第 7 节。

## 2. 三步判定

在该桩已有预约里做三次邻居查找。任一步成立就不可预约。三条都不成立才可以预约。

1. 在 `s <= qs` 的预约里取开始时间最大的 `L`。若 `L` 存在且 `L.end > qs`，冲突。
2. 在 `e >= qe` 的预约里取结束时间最小的 `R`。若 `R` 存在且 `R.start < qe`，冲突。
3. 在 `s > qs` 的预约里取开始时间最小的 `M`。若 `M` 存在且 `M.end < qe`，冲突。

第 3 步专门抓「请求把已有预约整段包住」：`qs < s` 且 `e < qe`。这种预约的开始时间大于 `qs`，进不了第 1 步的候选；结束时间小于 `qe`，进不了第 2 步的候选。

在「每段都是正时长」并且「同一桩预约两两不冲突」的前提下，这三条拒绝条件成立，当且仅当存在一段已有预约与请求冲突。因此空闲时段不会被判成占用，冲突时段也不会被判成可预约。

可靠性（判成不可预约时，该邻居确实与请求冲突）只需要正时长和 `qs < qe`：

- 第 1 步得到 `L.s <= qs < L.e`。再由 `qs < qe` 得到 `L.s < qe`，所以 `L` 与请求冲突。
- 第 2 步得到 `R.s < qe <= R.e`。再由 `qs < qe` 得到 `qs < R.e`，所以 `R` 与请求冲突。
- 第 3 步得到 `qs < M.s < M.e < qe`，所以 `M.s < qe` 且 `qs < M.e`。

完备性按冲突预约 `I` 的位置分成三类，每一类都会让对应的那一步成立：

- `I.s <= qs`：左侧伸进，以及整段盖住请求。开始时间最大的 `L` 就是 `I`，第 1 步拒绝。
- `qs < I.s` 且 `I.e >= qe`：右端对齐（`I.e = qe`）和右端探出（`I.e > qe`）。结束时间最小的 `R` 就是 `I`，第 2 步拒绝。
- `qs < I.s` 且 `I.e < qe`：被请求整段包住。前两步的候选集都不含 `I`。开始时间最小的 `M` 要么就是 `I`，要么是更靠左、结束时间仍小于 `qe` 的一段，第 3 步拒绝。

两两不冲突还推出同一桩上的开始时间互不相同，结束时间也互不相同。极值若存在就是唯一的，邻居查找不会在相同 score 里挑错一条。完整归纳和反证在 `docs/correctness.md`。机器可检查的证明在项目根目录 `EvReserve.lean`，主定理是 `rejects_iff_overlap`。旧算法去掉第 3 步后，会把下面的「被包住」例子误判为可预约；Lean 里的 `oldRejects_misses_contained` 固定了这个反例。

纯内存的同一套三步在 `ConflictChecker`，比较方向与 Lua 一致，不访问 Redis。线上判定走 Lua。

### 时刻例子

下面每一个请求都是 `[10:00, 12:00]`。从 `00:00` 起算时，`10:00` 是 `36000000` 毫秒，`12:00` 是 `43200000` 毫秒。

| 钟点 | 毫秒 |
| --- | --- |
| 08:00 | 28800000 |
| 09:00 | 32400000 |
| 10:00 | 36000000 |
| 10:30 | 37800000 |
| 11:30 | 41400000 |
| 12:00 | 43200000 |
| 13:00 | 46800000 |
| 14:00 | 50400000 |

| 已有预约 | 结果 | 哪一步 |
| --- | --- | --- |
| `[09:00, 10:30]` | 不可预约 | 第 1 步。左侧伸进：`09:00 <= 10:00`，且 `10:30 > 10:00` |
| `[09:00, 13:00]` | 不可预约 | 第 1 步。整段盖住请求：`09:00 <= 10:00`，且 `13:00 > 10:00` |
| `[10:30, 12:00]` | 不可预约 | 第 2 步。右端对齐：`12:00 >= 12:00`，且 `10:30 < 12:00` |
| `[10:30, 13:00]` | 不可预约 | 第 2 步。右端探出：`13:00 >= 12:00`，且 `10:30 < 12:00` |
| `[10:30, 11:30]` | 不可预约 | 第 3 步。被请求整段包住：`10:30 > 10:00`，且 `11:30 < 12:00` |
| `[08:00, 10:00]` | 可以预约 | 只在左端点 `10:00` 相接。第 1 步能找到它，但 `10:00 > 10:00` 不成立 |
| `[12:00, 13:00]` | 可以预约 | 只在右端点 `12:00` 相接。第 2 步能找到它，但 `12:00 < 12:00` 不成立；第 3 步的 `13:00 < 12:00` 也不成立 |
| `[13:00, 14:00]` | 可以预约 | 完全落在请求右侧。第 2 步能找到它，但 `13:00 < 12:00` 不成立；第 3 步的 `14:00 < 12:00` 也不成立 |
| 空桩 | 可以预约 | 三次查找都没有邻居 |

找到邻居还不够，必须再比较另一端。端点相接和完全落在右侧都会被某一步找到，但另一端的严格比较失败，所以仍然可以预约。

被包住的 `[10:30, 11:30]` 是第 3 步存在的原因。`10:30 <= 10:00` 不成立，第 1 步没有这名候选。`11:30 >= 12:00` 不成立，第 2 步没有这名候选。两段时间却在 `10:30` 到 `11:30` 上冲突：`10:30 < 12:00` 且 `10:00 < 11:30`。

## 3. Redis 键、member 与 score

每个桩独占两个有序集合。成员是预约 id，score 是毫秒时间戳。预约正文放在哈希里。不使用 `KEYS` 或 `SCAN` 扫全库。

- ZSET `ev:pile:{pileId}:byStart`：score = `start`，member = `reservationId`
- ZSET `ev:pile:{pileId}:byEnd`：score = `end`，member = `reservationId`
- HASH `ev:res:{reservationId}`：字段 `pileId`、`start`、`end`，值都是十进制字符串

`start` / `end` 以哈希里的字符串为准返回给客户端。ZSET 的 score 只负责排序和邻居查找。两个 ZSET 的 member 是同一条预约的同一个 UUID，删除时才能用这一个 id 从两边同时摘掉。

桩号放在 ZSET 的键名里。一次 `ZRANGEBYSCORE` / `ZREVRANGEBYSCORE` 只进入这一桩自己的有序集合。复杂度里的 `n` 是该桩的预约条数，也就是这个 ZSET 的成员个数，不是全库预约条数。桩 `P1` 和桩 `P2` 的预约不会排进同一个跳表。

member 是预约 UUID，不是桩号。同一个 ZSET 里 member 唯一：对已存在的 member 再 `ZADD`，只会更新它的 score，不会新增一条预约。假如 member 用桩号，`ev:pile:P1:byStart` 里永远只有一个 member `P1`，这个桩就只能留下一条预约。邻居命令返回的也是 member，随后要拼出 `ev:res:{member}` 去读另一端，所以 member 必须能定位到这一条预约，而不能是桩号，也不能是时间戳。时间戳已经放在 score 里；哈希键还需要一个稳定的预约 id。

桩号和预约 id 不能共用同一个标识，两条预约也不能共用同一个 id。

- 桩号决定读哪一个 ZSET。预约 id 决定 ZSET 里的哪一个 member，以及 `ev:res:{reservationId}` 这一条哈希。哈希键名里没有桩号。
- 两个角色合成一个字符串之后，要么 ZSET 无法在桩内区分多条预约，要么不同预约写进同一个 `ev:res:` 键。
- 两条预约若使用同一个 id，后一次 `HSET` 会覆盖前一条的 `pileId`、`start`、`end`；同一桩上后一次 `ZADD` 同一个 member 也只会留下一个 score。`ZREM` 同样只能摘掉这一个 member。

预约 id 由服务层在调用 Lua 之前用 `UUID.randomUUID()` 生成，是全局唯一的字符串。`ev:res:{reservationId}` 在所有桩之间共用一个键空间。id 若只在某个桩内部唯一，另一个桩仍可能生成同一个字符串，后写入的哈希会盖掉先写入的哈希；删除时还会按哈希里剩下的那个 `pileId` 做归属判断。UUID 使每条预约占用独立的 `ev:res:` 键。脚本本身不检查这个键是否已经存在，唯一性来自 UUID，不来自 `SET NX` 一类的存在检查。

在正时长和两两不冲突之下，同一桩的 start 互不相同，end 也互不相同，所以每个 score 在该桩的对应 ZSET 里只对应一个 member。Redis 在 score 相同时会再按 member 字典序排序；不变量使判定用到的极值不依赖这个次序。

## 4. 三步如何落到 Redis 命令

ZSET 按 score 升序排在跳表上。带 `LIMIT 0 1` 的范围命令先用跳表定位区间边界，再只取 1 个 member。Redis 对 `ZRANGEBYSCORE` 的复杂度是 O(log N + M)，这里 M = 1，因此是 O(log n)。`ZREVRANGEBYSCORE` 同样。随后 `HGET` 读哈希里的一个字段，相对 `n` 是 O(1)。三次判定合起来仍是 O(log n)，`n` 是该桩预约条数。这不是把该桩预约全部取回再在客户端比较。

| 步骤 | 命令 | 取到 member 之后 |
| --- | --- | --- |
| 1. `s <= qs` 中 start 最大的 `L` | `ZREVRANGEBYSCORE ev:pile:{pileId}:byStart qs -inf LIMIT 0 1` | `HGET ev:res:{id} end`，比较 `end > qs` |
| 2. `e >= qe` 中 end 最小的 `R` | `ZRANGEBYSCORE ev:pile:{pileId}:byEnd qe +inf LIMIT 0 1` | `HGET ev:res:{id} start`，比较 `start < qe` |
| 3. `s > qs` 中 start 最小的 `M` | `ZRANGEBYSCORE ev:pile:{pileId}:byStart (qs +inf LIMIT 0 1` | `HGET ev:res:{id} end`，比较 `end < qe` |

第 1 步的上限 `qs` 是闭的。`ZREVRANGEBYSCORE` 从高分往低分走，第一个 score 不超过 `qs` 的 member 就是开始时间最大的 `L`。第 2 步的下限 `qe` 是闭的。`ZRANGEBYSCORE` 从低分往高分走，第一个 score 不小于 `qe` 的 member 就是结束时间最小的 `R`。第 3 步的 `(qs` 是 Redis 开区间，不含 score 等于 `qs` 的成员，所以取到的是严格大于 `qs` 的最小 start。

命令里的 id 要等 ZSET 返回才知道，因此 Lua 用 `'ev:res:' .. member` 去 `HGET`，而不是事先把每条预约的哈希放进 `KEYS`。这是单机 Redis（`localhost:6379`，数据库 `0`）上的用法。

下面命令里的桩是 `P1`，请求仍是 `[10:00, 12:00]`，也就是 `qs = 36000000`、`qe = 43200000`。

左侧伸进，已有 `[09:00, 10:30]`（start `32400000`，end `37800000`）。第 1 步就能拒绝，后面两步不会再执行：

```text
ZREVRANGEBYSCORE ev:pile:P1:byStart 36000000 -inf LIMIT 0 1
HGET ev:res:<该 member> end
```

`end` 为 `37800000`，`37800000 > 36000000`，判定为冲突。

右端对齐，已有 `[10:30, 12:00]`（start `37800000`，end `43200000`）。没有任何 start `<= 36000000` 的预约时，第 1 步为空。第 2 步：

```text
ZRANGEBYSCORE ev:pile:P1:byEnd 43200000 +inf LIMIT 0 1
HGET ev:res:<该 member> start
```

`start` 为 `37800000`，`37800000 < 43200000`，判定为冲突。

被请求整段包住，已有 `[10:30, 11:30]`（start `37800000`，end `41400000`）。第 1 步的闭区间上限 `36000000` 够不着 `37800000`。第 2 步的闭区间下限 `43200000` 够不着 `41400000`。第 3 步：

```text
ZRANGEBYSCORE ev:pile:P1:byStart (36000000 +inf LIMIT 0 1
HGET ev:res:<该 member> end
```

`end` 为 `41400000`，`41400000 < 43200000`，判定为冲突。

只在左端点相接，已有 `[08:00, 10:00]`（end `36000000`）。第 1 步能返回它，但 `36000000 > 36000000` 不成立。它的 end 不进入第 2 步，它的 start 不进入第 3 步。三次都不拒绝。

完全在右侧，已有 `[13:00, 14:00]`（start `46800000`，end `50400000`）。第 2 步会返回它，因为 `50400000 >= 43200000`，但 `46800000 < 43200000` 不成立。第 3 步也会返回它，因为 `46800000 > 36000000`，但 `50400000 < 43200000` 不成立。结果是可以预约。

## 5. 新增、删除、查询

判定和新增共用 `src/main/resources/lua/check_and_reserve.lua`。Redis 串行执行整段脚本，其他命令不会插在三次查找和写入之间。

脚本参数：

- `KEYS[1]` = `ev:pile:{pileId}:byStart`
- `KEYS[2]` = `ev:pile:{pileId}:byEnd`
- `KEYS[3]` = `ev:res:{reservationId}`，只有 `reserve` 传入并写入
- `ARGV[1]` = `qs` 的十进制毫秒
- `ARGV[2]` = `qe` 的十进制毫秒
- `ARGV[3]` = `check` 或 `reserve`
- `ARGV[4]` = `reservationId`，仅 `reserve`
- `ARGV[5]` = `pileId`，仅 `reserve`

`qs` 或 `qe` 无法转成数字，或者 `qs >= qe` 时，脚本返回 `-1`，任何键都不写。服务层把 `-1` 转成 HTTP 400。Java 在调用 Redis 之前也会拒绝 `start >= end` 和空的 `pileId`。

三次查找的任一步成立，脚本在写命令之前 `return 0`。

`ARGV[3] = check` 时只做这三步，不执行 `HSET` / `ZADD`。返回 `1` 表示可以预约，返回 `0` 表示冲突。判定调用只传入 `KEYS[1]` 和 `KEYS[2]`。

`ARGV[3] = reserve` 时先做同一三步。三步都通过之后才写入，顺序固定为先哈希、再两个有序集合：

```text
HSET ev:res:{reservationId} pileId {pileId} start {qs} end {qe}
ZADD ev:pile:{pileId}:byStart {qs} {reservationId}
ZADD ev:pile:{pileId}:byEnd {qe} {reservationId}
```

然后返回 `1`。冲突时返回 `0`，此时哈希和两个 ZSET 都还没有这次预约。以空桩新增 `[10:00, 12:00]`、新 UUID 为 `<uuid>` 为例，通过判定后的写入是：

```text
HSET ev:res:<uuid> pileId P1 start 36000000 end 43200000
ZADD ev:pile:P1:byStart 36000000 <uuid>
ZADD ev:pile:P1:byEnd 43200000 <uuid>
```

删除使用 `src/main/resources/lua/delete.lua`，同样整段串行执行。先读哈希里的桩号：

```text
HGET ev:res:{reservationId} pileId
```

字段缺失，或值不等于路径上的 `pileId`，返回 `0`。服务层把它转成 HTTP 404，不执行 `ZREM`，也不 `DEL`。这一步挡住用别的桩的路径删掉这条预约：哈希键不带桩号，若跳过核对就 `DEL`，会留下原桩 ZSET 里的悬空 member。

确认属于这个桩之后：

```text
ZREM ev:pile:{pileId}:byStart {reservationId}
ZREM ev:pile:{pileId}:byEnd {reservationId}
DEL ev:res:{reservationId}
```

返回 `1`，HTTP 204，没有响应体。

查询不用 Lua。按开始时间升序读出该桩全部预约：

```text
ZRANGE ev:pile:{pileId}:byStart 0 -1
HMGET ev:res:{id} pileId start end
```

`ZRANGE` 按 score 从小到大返回 member。在两两不冲突、因而 start 互不相同的前提下，这个顺序就是 `start` 升序。某个 id 的哈希已经不在（例如删除刚好发生在 `ZRANGE` 和 `HMGET` 之间）时，这一条跳过，不把缺字段的记录返回给客户端。没有预约时返回空数组。列出全部成员是 O(log n + n)，这是查询接口的代价；判定接口仍然只做三次 `LIMIT 0 1`。

## 6. 四个 HTTP 接口

基址是本机 Spring Boot。请求和响应都是 JSON。时间字段是 JSON 数字（`long` 毫秒），不是字符串，也不是 ISO 日期。连接写在 `src/main/resources/application.yml`：`localhost:6379`，数据库 `0`。

`400`、`404`、`409` 的响应体是 `{"error": "<原因>"}`。

### 6.1 可否预约

`POST /api/piles/{pileId}/availability`

```json
{"start": 36000000, "end": 43200000}
```

- `200`：`{"available": true}` 或 `{"available": false}`
- 缺少 `start` / `end`，请求体不是包含这两个字段的 JSON，`pileId` 为空，或 `start >= end`：`400`
- 与已有预约冲突只体现在 `available: false`。这个接口不返回 `409`

`36000000` 和 `43200000` 对应当天 `00:00` 起算的 `10:00` 和 `12:00`。

这个调用走 Lua 的 `check` 分支，只读，不写入预约。

### 6.2 新增预约

`POST /api/piles/{pileId}/reservations`

请求体同样是 `{"start": <long>, "end": <long>}`。

- `201`：`{"id": "<uuid>", "pileId": "<pileId>", "start": <long>, "end": <long>}`
- 与已有预约冲突：`409`，错误信息为「该时段与已有预约冲突」
- `start >= end`，或缺少时间字段，或 `pileId` 为空：`400`

服务层先生成 UUID，再以 `reserve` 调用同一段 Lua。返回 `0` 映射为 `409`，返回 `1` 映射为 `201`。

### 6.3 删除预约

`DELETE /api/piles/{pileId}/reservations/{id}`

- 成功：`204`，没有响应体
- id 为空、id 不存在，或该预约的哈希 `pileId` 不等于路径上的 `pileId`：`404`，错误信息为「预约不存在或不属于该充电桩」

### 6.4 查询某桩的全部预约

`GET /api/piles/{pileId}/reservations`

- `200`：JSON 数组，按 `start` 升序。没有预约时是 `[]`
- 元素形状与新增成功时相同：`{"id", "pileId", "start", "end"}`
- `pileId` 为空：`400`

## 7. 不变量与并发

新增成功之后，同一桩上的预约保持两条不变量：

1. 两两不冲突。任意两段 `A`、`B` 满足 `A.end <= B.start` 或 `B.end <= A.start`。这和「不存在 `s < qe` 且 `qs < e`」是同一件事。
2. 正时长。写入的 `start`、`end` 满足 `start < end`。`start >= end` 在写命令之前就被拒绝。

判定接口的 `check` 不写入，因此不改变不变量。删除只摘掉已经属于该桩的一条，剩下的预约原来两两不冲突，删掉一条之后仍然两两不冲突。

并发靠 Lua 的原子性，不靠应用层锁，也不靠判定接口占位。Redis 执行 `check_and_reserve.lua` 时，三次邻居查找和随后的 `HSET`、两次 `ZADD` 是同一段脚本。另一个新增或删除不会插进来，把刚刚判过的空档又写上一条重叠预约。两个并发新增里，后执行的那段脚本会看见先执行的那段已经写入的 ZSET 和哈希，于是在自己的三步判定里返回 `0`。

`delete.lua` 也是整段串行：核对 `pileId`、两次 `ZREM`、`DEL` 不会被另一个脚本从中间打断。

查询的 `ZRANGE` 和后续多次 `HMGET` 不是同一个脚本。删除若发生在这两次往返之间，查询跳过已经没有哈希的 id。这只影响这一次列表是否包含刚删掉的记录，不在桩上留下重叠预约。

## 8. 已知边界

只共享端点可以预约。`[08:00, 10:00]` 与请求 `[10:00, 12:00]` 可以前后相接，`[12:00, 13:00]` 与同一个请求也可以相接。方案把闭区间的端点接触当成空闲，冲突谓词用的是严格不等号。

判定接口只读，不预留。`POST .../availability` 返回 `available: true` 只说明当时三次查找都没发现冲突，不会写下哈希或 ZSET。客户端之后再调用新增时，Lua 会重新判定。这段间隔里若有别的新增已经写入，后到的新增得到 `409`。可用性结果不是占位，也不是锁。

本机说明里记录过：实现当时本机没有 Redis，没有做在线接口联调。仓库里的测试也不连接 Redis。`ConflictCheckerTest` 只跑内存里的三步判定；`RedisLayoutTest` 只核对键名，以及 Lua 文本中命令的出现顺序（先三次查找，冲突返回写在 `HSET` 之前；删除先 `HGET` 再两次 `ZREM` 再 `DEL`）。`application.yml` 指向 `localhost:6379` 数据库 `0`。本文不把「已经对在线 Redis 联调通过」写成已验证事实。

另外两件和边界有关、实现里就是这样的事：判定脚本读已有哈希时把 `ev:res:` 和 ZSET 返回的 id 拼起来，这些哈希没有全部列入 `EVAL` 的 `KEYS`，按单机 Redis 使用；新增不在脚本里拒绝已经存在的 UUID，哈希键不冲突依赖 `UUID.randomUUID()`。

## 9. 对照用的实现位置

审核时若要核对本文没有另起一套设计，对应关系如下。

- 三步判定与写入：`src/main/resources/lua/check_and_reserve.lua`
- 删除：`src/main/resources/lua/delete.lua`
- 键名：`src/main/java/com/evcharger/reservation/redis/RedisKeys.java`
- 调用方式、UUID、查询时跳过缺失哈希：`src/main/java/com/evcharger/reservation/service/ReservationService.java`
- HTTP 状态码：`src/main/java/com/evcharger/reservation/web/ReservationController.java`、`ApiExceptionHandler.java`
- 同一套三步的纯 Java：`src/main/java/com/evcharger/reservation/domain/ConflictChecker.java`
- 证明：`docs/correctness.md`、`EvReserve.lean`
