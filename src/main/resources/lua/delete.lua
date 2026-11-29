-- Delete one reservation. If the owner does not match, delete nothing.
-- If the body is already gone but a sorted set still holds this member, remove the member from both sets.
-- KEYS[1] = ev:pile:{pileId}:byStart
-- KEYS[2] = ev:pile:{pileId}:byEnd
-- KEYS[3] = ev:pile:{pileId}:bookings
-- ARGV[1] = reservation id
-- ARGV[2] = owner
-- Returns 1 when deleted, 0 when absent, and -2 when the reservation does not belong to this caller.

local body = redis.call('HGET', KEYS[3], ARGV[1])
if body == false or body == nil then
  redis.call('ZREM', KEYS[1], ARGV[1])
  redis.call('ZREM', KEYS[2], ARGV[1])
  return 0
end

local owner = string.match(body, '^%-?%d+|%-?%d+|(.*)$')
if owner == nil then
  return redis.error_reply('reservation body cannot be parsed: ' .. ARGV[1])
end
if owner ~= ARGV[2] then
  return -2
end

redis.call('ZREM', KEYS[1], ARGV[1])
redis.call('ZREM', KEYS[2], ARGV[1])
redis.call('HDEL', KEYS[3], ARGV[1])
return 1
