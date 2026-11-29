-- 删除一条预约。owner 不符时不删除。
-- 正文已经不在、但有序集合里还留着这个成员时，把两边的成员都摘掉。
-- KEYS[1] = ev:pile:{pileId}:byStart
-- KEYS[2] = ev:pile:{pileId}:byEnd
-- KEYS[3] = ev:pile:{pileId}:bookings
-- ARGV[1] = 预约 id
-- ARGV[2] = owner
-- 返回 1 已删除，0 不存在，-2 不属于该调用者。

local body = redis.call('HGET', KEYS[3], ARGV[1])
if body == false or body == nil then
  redis.call('ZREM', KEYS[1], ARGV[1])
  redis.call('ZREM', KEYS[2], ARGV[1])
  return 0
end

local owner = string.match(body, '^%-?%d+|%-?%d+|(.*)$')
if owner == nil then
  return redis.error_reply('预约正文无法解析: ' .. ARGV[1])
end
if owner ~= ARGV[2] then
  return -2
end

redis.call('ZREM', KEYS[1], ARGV[1])
redis.call('ZREM', KEYS[2], ARGV[1])
redis.call('HDEL', KEYS[3], ARGV[1])
return 1
