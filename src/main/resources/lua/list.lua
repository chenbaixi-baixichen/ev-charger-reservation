-- 先清理已经结束的预约，再按开始时间分页返回仍然保留的预约。
-- 清理时同时摘掉两处有序集合里的成员和正文。
-- KEYS[1] = ev:pile:{pileId}:byStart
-- KEYS[2] = ev:pile:{pileId}:byEnd
-- KEYS[3] = ev:pile:{pileId}:bookings
-- ARGV[1] = 当前时间毫秒
-- ARGV[2] = offset
-- ARGV[3] = limit
-- 返回扁平数组：id、正文、id、正文……正文格式是 start|end|owner。

local now = tonumber(ARGV[1])
local offset = tonumber(ARGV[2])
local limitCount = tonumber(ARGV[3])
if offset == nil or offset < 0 or limitCount == nil or limitCount < 1 then
  return redis.error_reply('分页参数不合法')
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
    return redis.error_reply('索引与预约正文不一致: ' .. head[1])
  end
  local endMs = tonumber(string.match(body, '^%-?%d+|(%-?%d+)|'))
  if endMs == nil then
    return redis.error_reply('预约正文无法解析: ' .. head[1])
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
    return redis.error_reply('索引与预约正文不一致: ' .. id)
  end
  table.insert(out, id)
  table.insert(out, body)
end
return out
