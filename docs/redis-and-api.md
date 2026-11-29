# 充电桩预约：数据怎么放，接口怎么调

这份说明和当前代码一致。冲突判定是三步。结束时间单独放在 `byEnd` 里，开始时间放在 `byStart` 里。第一次打开仓库，先看根目录的 [README.md](../README.md)；这里把键、脚本和接口写全。

时间是毫秒时间戳（Java `long`，从 1970-01-01 00:00:00 UTC 起算）。Redis 有序集合的分数是双精度浮点。小于 2^53−1 的整数可以精确表示，接口只接受这个范围内的时间戳。

## 怎样算冲突

已有预约是 `[s, e]`，请求是 `[qs, qe]`。两段冲突，当且仅当：

```text
s < qe 并且 qs < e
```

只共享一个端点可以预约。`e == qs` 或 `s == qe` 时，上面两个严格不等号不会同时成立。每段已经保存的预约都满足 `start < end`。请求如果 `qs >= qe`，HTTP 返回 400，不把它当成「可以预约」或「不能预约」。

同一根桩上已经保存的预约两两不重叠：任意两段 `A`、`B` 满足 `A.end <= B.start` 或 `B.end <= A.start`。新增脚本在写入之前做完判定，Redis 又把整段脚本一次执行完，所以正常路径上不会出现两段重叠。

## 三步判定

在这一根桩已有的预约里做三次邻居查找。任一步成立就拒绝。三次都不成立才可以预约。

1. 在 `s <= qs` 里取开始最晚的 `L`。若 `L` 存在且 `L.end > qs`，拒绝。
2. 在 `e >= qe` 里取结束最早的 `R`。若 `R` 存在且 `R.start < qe`，拒绝。
3. 在 `s > qs` 里取开始最早的 `M`。若 `M` 存在且 `M.end < qe`，拒绝。第 3 步专门抓「请求把已有预约整段包住」：这种预约的开始时间大于 `qs`，进不了第 1 步；结束时间小于 `qe`，进不了第 2 步。

三次查找都是有序集合上取 1 个成员，再读正文里的另一端。桩号为 `P1` 时，命令是：

| 步骤 | 命令 | 读到编号之后 |
| --- | --- | --- |
| 1 | `ZREVRANGEBYSCORE ev:pile:{P1}:byStart qs -inf LIMIT 0 1` | 读正文里的结束时间，比较是否 `> qs` |
| 2 | `ZRANGEBYSCORE ev:pile:{P1}:byEnd qe +inf LIMIT 0 1` | 读正文里的开始时间，比较是否 `< qe` |
| 3 | `ZRANGEBYSCORE ev:pile:{P1}:byStart (qs +inf LIMIT 0 1` | 读正文里的结束时间，比较是否 `< qe` |

第 1 步的上限 `qs` 是闭的，取不超过 `qs` 的最大开始时间。第 2 步的下限 `qe` 是闭的，取不小于 `qe` 的最小结束时间。第 3 步的 `(qs` 是开区间，不含开始时间正好等于 `qs` 的那条。

传给范围查询的是请求里的原始数字字符串，避免把很大的整数先转成浮点再转回字符串。比较大小时才把正文里的数字转成数值。正文缺失，或者开始、结束不是整数，脚本用 `redis.error_reply` 报错，不会把这一步当成「没有邻居」继续往下看。悬挂的成员占着「最近的一个」位置时，真正的邻居不会被静默跳过。

请求是 10:00–12:00 时：

| 已有预约 | 结果 | 原因 |
| --- | --- | --- |
| 09:00–10:30 | 不能约 | 第 1 步，左侧伸进 |
| 09:00–13:00 | 不能约 | 第 1 步，整段盖住请求 |
| 10:30–12:00 | 不能约 | 第 2 步，右端对齐 |
| 10:30–13:00 | 不能约 | 第 2 步，右端探出 |
| 10:30–11:30 | 不能约 | 第 3 步，被请求包住 |
| 08:00–10:00 | 能约 | 只在 10:00 相接 |
| 12:00–13:00 | 能约 | 只在 12:00 相接 |
| 13:00–14:00 | 能约 | 完全在请求右侧 |
| 空桩 | 能约 | 三次查找都没有邻居 |

纯 Java 的同一套三步在 `ConflictChecker`，比较方向和脚本一致，不访问 Redis。机器可检查的证明在项目根目录 `EvReserve.lean`，主定理是 `rejects_iff_overlap`，仍然是这三步。文字证明在 `docs/correctness.md`。

## Redis 里的键

花括号是键名的一部分，不是文档里的占位符。同一根桩的键因此落在同一个槽，脚本要访问的键都放进 `KEYS`。桩 `P1`、预约编号 `6f1c` 对应：

- `ev:pile:{P1}:byStart`
- `ev:pile:{P1}:byEnd`
- `ev:pile:{P1}:bookings`
- `ev:pile:{P1}:idem`

| 键 | 类型 | 内容 |
| --- | --- | --- |
| `ev:pile:{桩号}:byStart` | 有序集合 | score = 开始毫秒，member = 预约 id |
| `ev:pile:{桩号}:byEnd` | 有序集合 | score = 结束毫秒，member = 同一个预约 id |
| `ev:pile:{桩号}:bookings` | 哈希 | field = 预约 id，value = `开始毫秒\|结束毫秒\|owner` |
| `ev:pile:{桩号}:idem` | 哈希 | field = 幂等键，value = 预约 id |

桩号在键名里。正文不再拆成一把一把 `ev:res:预约id`，这样脚本不用在运行中拼出未声明的键。返回给客户端的开始、结束以 `bookings` 里的字符串为准；有序集合的分数只负责排序和找邻居。`owner` 是调用方标识，删除时要核对。

`idem` 不参与三步比较。它用来识别同一次新增尝试。

建议 Redis 使用 `noeviction`。正文被单独淘汰、有序集合里还留着成员时，判定会报错，不会放行。

## 脚本

三个脚本都在 `src/main/resources/lua/`。Java 用 `EVALSHA` 调用。Redis 返回 `NOSCRIPT` 时，服务重新 `SCRIPT LOAD` 再执行一次。未知的模式字符串不会被当成 `check`，脚本直接 `error_reply`。

### 判定和新增：`check_and_reserve.lua`

`KEYS` 的顺序固定为 `byStart`、`byEnd`、`bookings`、`idem`。

- `ARGV[1]` 开始毫秒，`ARGV[2]` 结束毫秒，`ARGV[3]` 是 `check` 或 `reserve`
- `ARGV[4]` 预约 id，`ARGV[5]` owner，`ARGV[7]` 幂等键，仅 `reserve`
- `ARGV[6]` 当前时间毫秒，用来清理已经结束的预约

执行顺序：

1. `qs` 或 `qe` 不是数字，或者 `qs >= qe`：返回 `-1`，不写任何键。服务层在调用前也会拒绝这种情况，并返回 400。
2. `ARGV[3]` 不是 `check` 也不是 `reserve`：`error_reply`。
3. 从 `byStart` 最前面清已经结束的预约，一次最多 200 条。每一条同时从 `byStart`、`byEnd` 和 `bookings` 删除。正文对不上或不是数字时 `error_reply`。
4. 仅 `reserve`：先看幂等键。同一个键、相同的开始、结束和 owner，返回 `{2, 已有预约 id}`，不再插入。内容不同则 `error_reply`，服务层把它转成 400，正文是 `幂等键已用于不同的预约`。这一步在三步判定之前，所以重复提交不会因为「和自己冲突」得到 409。幂等键还在、正文已经没了时，删掉这个过期的幂等记录，再继续后面的判定。
5. 按上一节做三步。任一步冲突就 `return 0`，此时还没有写入。
6. `check` 返回 `1`。`reserve` 在三步通过后写入：正文、`byStart`、`byEnd`，再记下幂等键，返回 `{1, 新 id}`。

`check` 的返回 `1` 表示可以预约，`0` 表示冲突。`0` 在新增接口上变成 HTTP 409。

### 删除：`delete.lua`

`KEYS` 是 `byStart`、`byEnd`、`bookings`。`ARGV[1]` 是预约 id，`ARGV[2]` 是 owner。

- 正文不在：从两个有序集合里摘掉这个成员（如果还在的话），返回 `0`。服务层把它转成 404。编号不会留在索引里。
- 正文在，但解析不出 owner：`error_reply`。
- owner 和 `ARGV[2]` 不同：返回 `-2`，不删任何东西。服务层把它转成 403。
- owner 相符：从 `byStart`、`byEnd` 和正文里一起删除，返回 `1`。HTTP 204。

### 查询：`list.lua`

`KEYS` 与删除相同。`ARGV[1]` 是当前时间，`ARGV[2]` 是 offset，`ARGV[3]` 是 limit。

先按上面的规则清理已经结束的预约（同样是三处一起删，正文缺失则报错），再按开始时间升序取一页：`ZRANGE byStart offset (offset + limit - 1)`。某一条的正文缺失时 `error_reply`，不把残缺记录返回去。返回值是扁平数组：id、正文、id、正文……服务层再拼成 JSON。

offset 为负或 limit 小于 1 时，脚本 `error_reply`。服务层另外限制 limit 最大 200，默认 offset 为 0、limit 为 50。

## HTTP 接口

基址是本机 Spring Boot，默认端口 8080。请求和响应都是 JSON。除了 204，错误响应都是 `{"error":"原因"}`，包括 415 和 500。

连接写在 `src/main/resources/application.yml`：主机、端口、数据库、密码、超时、连接池上限和等待时间。时间窗口是 `reservation.max-duration-ms`（默认 24 小时）、`reservation.max-lead-ms`（默认 30 天）、`reservation.clock-skew-ms`（默认 1 分钟）。

### 判定

`POST /api/piles/{pileId}/availability`

```json
{"start": 36000000, "end": 43200000}
```

- `200`：`{"available": true}` 或 `{"available": false}`
- 冲突只体现在 `available: false`，这个接口不返回 409
- 不需要 `X-Owner` 和 `Idempotency-Key`

`36000000` 和 `43200000` 是从当天 00:00 起算的 10:00 和 12:00，用来和测试里的钟点对齐。线上请求用真实的毫秒时间戳，比较规则相同。开始时间如果已经过去（超过允许的时钟偏差），判定接口同样返回 400。

### 新增

`POST /api/piles/{pileId}/reservations`

请求头：

- `Content-Type: application/json`
- `X-Owner`：1 到 64 个字符，字母、数字和 `.` `_` `@` `-`
- `Idempotency-Key`：字符集和长度与 `X-Owner` 相同

请求体仍是 `{"start": <整数>, "end": <整数>}`。

- `201`：`{"id","pileId","start","end","owner"}`。同一个幂等键、相同时间和同一个 owner 再次提交，也是 201，`id` 是已有的那条。
- `409`：`{"error":"该时段与已有预约冲突"}`
- `400`：时间、桩号、请求头不合法，或这个幂等键已经用于不同的预约

预约 id 由服务端用 UUID 生成。重复提交命中已有预约时，响应里的 id 是原来的那个，不是这次新生成、又被丢掉的那个。

### 删除

`DELETE /api/piles/{pileId}/reservations/{id}`

请求头要带 `X-Owner`。

- `204`：删掉了，没有正文
- `403`：`{"error":"只能删除自己的预约"}`
- `404`：编号不存在。如果正文已经没了、两个有序集合里还留着这个编号，接口在摘掉这两个成员之后仍然返回 404

### 查询

`GET /api/piles/{pileId}/reservations?offset=0&limit=50`

- `200`：JSON 数组，按开始时间升序。没有预约时是 `[]`
- 元素形状与新增成功时相同
- `400`：offset 为负，或 limit 不在 1 到 200 之间，或桩号不合法

## 输入限制

服务层在调用 Redis 之前检查：

- 桩号匹配 `[A-Za-z0-9_-]{1,64}`
- 开始和结束都在 `0` 到 `2^53-1` 之间，并且开始小于结束
- 时长不超过 `max-duration-ms`
- 开始时间不早于现在减去 `clock-skew-ms`
- 开始时间不晚于现在加上 `max-lead-ms`

Jackson 关掉了标量强制转换，也不接受用小数去填整数。`"start":"100"`、`100.9` 这类写法返回 400，正文是 JSON。`Content-Type` 不是 `application/json` 时返回 415，正文同样是 JSON。没有单独处理的异常返回 500，正文是 `{"error":"服务器内部错误"}`。Redis 客户端抛出的错误也是 500，`error` 字段里是异常信息，例如索引和正文不一致。

## 代码位置

- 三步判定（纯 Java）：`src/main/java/com/evcharger/reservation/domain/ConflictChecker.java`
- 单元测试：`src/test/java/com/evcharger/reservation/domain/ConflictCheckerTest.java`
- 键名与脚本文本测试：`src/test/java/com/evcharger/reservation/redis/RedisLayoutTest.java`
- 键名：`src/main/java/com/evcharger/reservation/redis/RedisKeys.java`
- 调用脚本、校验、`EVALSHA`：`src/main/java/com/evcharger/reservation/service/ReservationService.java`
- HTTP：`src/main/java/com/evcharger/reservation/web/ReservationController.java`、`ApiExceptionHandler.java`
- 连接池：`src/main/java/com/evcharger/reservation/config/RedisConfig.java`

`mvn test` 不连接 Redis。它核对内存里的三步规则，以及脚本里确实按 `byStart` / `byEnd` 做了这三步。连上真实 Redis 之后的接口行为，要用运行中的服务自己调一次。
