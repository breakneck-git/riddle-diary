-- Время Notion (riddle.iso): ISO 8601 -> секунды UTC. Модуль без зависимостей: им пользуются и «чистые» модули.
local t = require("t")
local iso = require("riddle.iso")

local T = {}

function T.test_epoch()
  t.eq(iso.epoch("2026-10-25T10:00:00.000Z"), 1792922400)
  t.eq(iso.epoch("2026-10-25T13:00:00.000+03:00"), 1792922400)
  t.eq(iso.epoch("2026-10-25T07:30:00-02:30"), 1792922400)
  t.eq(iso.epoch("2024-02-29T00:00:00Z"), 1709164800)
  for _, bad in ipairs({ "мусор", "2026-10-25", "2026-10-25T10:00:00", "" }) do t.eq(iso.epoch(bad), nil, bad) end
  t.eq(iso.epoch(nil), nil)
end

-- диапазон времени сверяется мигами, и для этого намерения не тянут ни синк, ни базу знаний с SQLite
function T.test_intent_compares_times_without_sync_and_sqlite()
  local intent = require("riddle.intent")
  local base = { id = "ds", title = "Покупки", slug = "pokupki", schema = { object = "data_source", properties = {
    ["Срок"] = { id = "due", name = "Срок", type = "date", date = {} } } } }
  local page = { id = "p", title = "Молоко", source_id = "ds", version = "v1" }
  local function check(start, stop)
    return intent.check({ op = "update", base = "Покупки", page = "Молоко",
      props = { ["Срок"] = { start = start, ["end"] = stop } } }, { base }, { page }, "+04:00")
  end
  t.ok(check("2026-12-12T10:00", "2026-12-12T11:00"))
  local plan, refusal = check("2026-12-12T10:00+03:00", "2026-12-12T11:00+05:00")
  t.eq(plan, nil); t.eq(refusal.code, "bad_value")
  for _, name in ipairs({ "riddle.sync", "riddle.knowledge", "lua-ljsqlite3/init" }) do
    t.eq(package.loaded[name], nil, name)
  end
end

t.run(T)
