-- Drop reservations that have already ended, then return a page of the ones that remain, ordered by start time.
-- Cleanup removes the member from both sorted sets and removes the body.
-- KEYS[1] = ev:pile:{pileId}:byStart
-- KEYS[2] = ev:pile:{pileId}:byEnd
-- KEYS[3] = ev:pile:{pileId}:bookings
-- ARGV[1] = current time in milliseconds
-- ARGV[2] = offset
-- ARGV[3] = limit
-- Returns a flat array: id, body, id, body, and so on. The body format is start|end|owner.

local now = tonumber(ARGV[1])
local offset = tonumber(ARGV[2])
local limitCount = tonumber(ARGV[3])
if offset == nil or offset < 0 or limitCount == nil or limitCount < 1 then
  return redis.error_reply('paging parameters are invalid')
end

local guard = 0
while guard < 200 do
  guard = guard + 1
  local head = redis.call('ZRANGE', KEYS[1], 0, 0)
  if head[1] == nil then
    break
  end
  local body = redis.call('HGET', KEYS[3], head[1])
  if body == false or body == nil then
    return redis.error_reply('index and reservation body are inconsistent: ' .. head[1])
  end
  local endMs = tonumber(string.match(body, '^%-?%d+|(%-?%d+)|'))
  if endMs == nil then
    return redis.error_reply('reservation body cannot be parsed: ' .. head[1])
  end
  if now ~= nil and endMs <= now then
    redis.call('ZREM', KEYS[1], head[1])
    redis.call('ZREM', KEYS[2], head[1])
    redis.call('HDEL', KEYS[3], head[1])
  else
    break
  end
end

local ids = redis.call('ZRANGE', KEYS[1], offset, offset + limitCount - 1)
local out = {}
for _, id in ipairs(ids) do
  local body = redis.call('HGET', KEYS[3], id)
  if body == false or body == nil then
    return redis.error_reply('index and reservation body are inconsistent: ' .. id)
  end
  table.insert(out, id)
  table.insert(out, body)
end
return out
