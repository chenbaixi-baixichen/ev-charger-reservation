-- 判定与新增。同一根桩的键都带 hash tag，花括号是键名的一部分，脚本用到的键全部由 KEYS 传入。
-- KEYS[1] = ev:pile:{pileId}:byStart   按开始时间排序，成员是预约 id
-- KEYS[2] = ev:pile:{pileId}:byEnd     按结束时间排序，成员是同一个预约 id
-- KEYS[3] = ev:pile:{pileId}:bookings  正文，字段是预约 id，值是 start|end|owner
-- KEYS[4] = ev:pile:{pileId}:idem      幂等键到预约 id
-- ARGV[1] = 请求开始毫秒
-- ARGV[2] = 请求结束毫秒
-- ARGV[3] = check 或 reserve
-- ARGV[4] = 预约 id，仅 reserve
-- ARGV[5] = owner，仅 reserve
-- ARGV[6] = 当前时间毫秒，用来清理已经结束的预约
-- ARGV[7] = 幂等键，仅 reserve
--
-- 三步，任一步成立就拒绝：
-- 1. 开始时间不晚于请求开始的预约里，开始最晚的一条。它的结束时间如果晚于请求开始，拒绝。
-- 2. 结束时间不早于请求结束的预约里，结束最早的一条。它的开始时间如果早于请求结束，拒绝。
-- 3. 开始时间严格晚于请求开始的预约里，开始最早的一条。它的结束时间如果早于请求结束，拒绝。
--    第 3 步用来抓住「请求把已有预约整段包住」。
--
-- 返回：
--   1            只查询，并且可以预约
--   0            冲突
--   -1           开始时间大于或等于结束时间
--   {1, id}      已经写入
--   {2, id}      同一个幂等键、相同时间和 owner，返回已有预约
-- 正文缺失或不是数字时直接报错，不把这一步当成没有邻居。

local qs = tonumber(ARGV[1])
local qe = tonumber(ARGV[2])
local now = tonumber(ARGV[6])
if qs == nil or qe == nil or qs >= qe then
  return -1
end

local mode = ARGV[3]
if mode ~= 'check' and mode ~= 'reserve' then
  return redis.error_reply('未知脚本模式: ' .. tostring(mode))
end

local function readBooking(id)
  local body = redis.call('HGET', KEYS[3], id)
  if body == false or body == nil then
    return nil, 'missing'
  end
  local s, e, owner = string.match(body, '^(%-?%d+)|(%-?%d+)|(.*)$')
  s = tonumber(s)
  e = tonumber(e)
  if s == nil or e == nil or owner == nil then
    return nil, 'bad'
  end
  return { s = s, e = e, owner = owner }, nil
end

local function fail(id, reason)
  if reason == 'missing' then
    return redis.error_reply('索引与预约正文不一致: ' .. id)
  end
  return redis.error_reply('预约正文无法解析: ' .. id)
end

local function drop(id)
  redis.call('ZREM', KEYS[1], id)
  redis.call('ZREM', KEYS[2], id)
  redis.call('HDEL', KEYS[3], id)
end

local guard = 0
while guard < 200 do
  guard = guard + 1
  local head = redis.call('ZRANGE', KEYS[1], 0, 0)
  if head[1] == nil then
    break
  end
  local booking, reason = readBooking(head[1])
  if booking == nil then
    return fail(head[1], reason)
  end
  if now ~= nil and booking.e <= now then
    drop(head[1])
  else
    break
  end
end

local id = ARGV[4]
local owner = ARGV[5]
local idem = ARGV[7]
if mode == 'reserve' then
  if id == nil or id == '' or owner == nil or owner == '' or idem == nil or idem == '' then
    return redis.error_reply('新增缺少预约 id、归属或幂等键')
  end
  local existingId = redis.call('HGET', KEYS[4], idem)
  if existingId and existingId ~= '' then
    local booking, reason = readBooking(existingId)
    if booking == nil and reason == 'missing' then
      redis.call('HDEL', KEYS[4], idem)
    elseif booking == nil then
      return fail(existingId, reason)
    elseif booking.s == qs and booking.e == qe and booking.owner == owner then
      return { 2, existingId }
    else
      return redis.error_reply('幂等键已用于不同的预约')
    end
  end
end

local left = redis.call('ZREVRANGEBYSCORE', KEYS[1], ARGV[1], '-inf', 'LIMIT', 0, 1)
if left[1] ~= nil then
  local booking, reason = readBooking(left[1])
  if booking == nil then
    return fail(left[1], reason)
  end
  if booking.e > qs then
    return 0
  end
end

local right = redis.call('ZRANGEBYSCORE', KEYS[2], ARGV[2], '+inf', 'LIMIT', 0, 1)
if right[1] ~= nil then
  local booking, reason = readBooking(right[1])
  if booking == nil then
    return fail(right[1], reason)
  end
  if booking.s < qe then
    return 0
  end
end

local covered = redis.call('ZRANGEBYSCORE', KEYS[1], '(' .. ARGV[1], '+inf', 'LIMIT', 0, 1)
if covered[1] ~= nil then
  local booking, reason = readBooking(covered[1])
  if booking == nil then
    return fail(covered[1], reason)
  end
  if booking.e < qe then
    return 0
  end
end

if mode == 'check' then
  return 1
end

if redis.call('HEXISTS', KEYS[3], id) == 1 then
  return redis.error_reply('预约 id 已存在')
end

redis.call('HSET', KEYS[3], id, ARGV[1] .. '|' .. ARGV[2] .. '|' .. owner)
redis.call('ZADD', KEYS[1], ARGV[1], id)
redis.call('ZADD', KEYS[2], ARGV[2], id)
redis.call('HSET', KEYS[4], idem, id)
return { 1, id }
