-- Availability check and create. Keys for one pile carry a hash tag. The braces are part of the key name. Every key the script uses is passed in KEYS.
-- KEYS[1] = ev:pile:{pileId}:byStart   sorted by start time, member is the reservation id
-- KEYS[2] = ev:pile:{pileId}:byEnd     sorted by end time, member is the same reservation id
-- KEYS[3] = ev:pile:{pileId}:bookings  body, field is the reservation id, value is start|end|owner
-- KEYS[4] = ev:pile:{pileId}:idem      idempotency key to reservation id
-- ARGV[1] = request start, milliseconds
-- ARGV[2] = request end, milliseconds
-- ARGV[3] = check or reserve
-- ARGV[4] = reservation id, reserve only
-- ARGV[5] = owner, reserve only
-- ARGV[6] = current time in milliseconds, used to drop reservations that have already ended
-- ARGV[7] = idempotency key, reserve only
--
-- Three steps. Any one step is enough to reject:
-- 1. Among reservations whose start is not after the request start, take the latest start. Reject if its end is after the request start.
-- 2. Among reservations whose end is not before the request end, take the earliest end. Reject if its start is before the request end.
-- 3. Among reservations whose start is strictly after the request start, take the earliest start. Reject if its end is before the request end.
--    Step 3 catches a request that contains an existing reservation entirely.
--
-- Returns:
--   1            check only, and the slot can be reserved
--   0            conflict
--   -1           start is greater than or equal to end
--   {1, id}      written
--   {2, id}      same idempotency key, same times and owner; return the existing reservation
-- A missing body, or a body that is not numeric, is an error. That step is not treated as having no neighbor.

local qs = tonumber(ARGV[1])
local qe = tonumber(ARGV[2])
local now = tonumber(ARGV[6])
if qs == nil or qe == nil or qs >= qe then
  return -1
end

local mode = ARGV[3]
if mode ~= 'check' and mode ~= 'reserve' then
  return redis.error_reply('unknown script mode: ' .. tostring(mode))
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
    return redis.error_reply('index and reservation body are inconsistent: ' .. id)
  end
  return redis.error_reply('reservation body cannot be parsed: ' .. id)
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
    return redis.error_reply('create is missing reservation id, owner, or idempotency key')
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
      return redis.error_reply('idempotency key was already used for a different reservation')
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
  return redis.error_reply('reservation id already exists')
end

redis.call('HSET', KEYS[3], id, ARGV[1] .. '|' .. ARGV[2] .. '|' .. owner)
redis.call('ZADD', KEYS[1], ARGV[1], id)
redis.call('ZADD', KEYS[2], ARGV[2], id)
redis.call('HSET', KEYS[4], idem, id)
return { 1, id }
