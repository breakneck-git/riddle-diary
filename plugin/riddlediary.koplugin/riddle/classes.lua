-- Правила толкования баз Notion: когда спрашивать модель (classify.lua), что записать и что прочитать — одно место на
-- старый синк (sync.lua) и путь Trove (main.lua, app.lua). Живут в meta базы знаний (knowledge.lua): "cls:<id базы>" —
-- правила, "cls_pick" — выбранная моделью база дел, "cls_hash" — хэш схем, по которым они получены.
-- Модель спрашивают, только когда хэш схем изменился. Сбой (нет ответа, мусор, ошибка) — прежние правила, хэш не
-- пишется; метка "cls_fail" = "<хэш> <время>": та же схема повторяется не чаще раза в RETRY_S, новая — сразу; удача
-- метку стирает.
local json = require("dkjson")
local classify = require("riddle.classify")
local notion_tasks = require("riddle.notion_tasks")
local nt = require("riddle.notion_text")

local classes = {}
classes.RETRY_S = 6 * 3600 -- сбой классификации той же схемы — повтор не чаще раза в 6 ч
classes.MAX_LOGS = 20 -- строк лога цепочки в payload дочернего (потолок worker.MAX_PAYLOAD)
classes.MAX_LOG_CHARS = 300

-- схемы баз для модели: { {id, title, items, depth, props} … } по id; база без status/select/checkbox не входит.
-- count_of(id) — строк в базе, depth_of(src) — глубина (nil — неизвестна)
function classes.schemas(sources, count_of, depth_of)
  local out = {}
  for _, src in ipairs(sources) do
    local sch = notion_tasks.schema(src)
    if sch then
      out[#out + 1] = { id = src.id, title = nt.title(src), items = count_of(src.id), depth = depth_of(src),
        props = sch.props }
    end
  end
  table.sort(out, function(a, b) return a.id < b.id end)
  return out
end

-- -> "none" (классифицировать нечего) | "skip" (правила уже по этим схемам) | "deferred" (их сбой был меньше RETRY_S
-- назад) | "due" (спросить модель), хэш схем (при "none" — nil)
function classes.state(K, schemas, now)
  if #schemas == 0 then return "none" end
  local hash = notion_tasks.schema_hash(schemas)
  if K:meta("cls_hash") == hash then return "skip", hash end
  local fail_hash, fail_at = (K:meta("cls_fail") or ""):match("^(%S+) (%d+)$")
  local since = fail_at and now - tonumber(fail_at)
  -- метка из будущего (часы ушли назад) — не откладывать: иначе ожидание растёт на величину отскока
  if fail_hash == hash and since >= 0 and since < classes.RETRY_S then return "deferred", hash end
  return "due", hash
end

-- спросить модель; chat(messages) -> text | nil, err, logs (строки уже через mask цепочки); clock — секунды.
-- -> { rules_by_id, pick_id } | nil (сбой, ошибка chat — тоже), logs, ms, причина сбоя chat как есть (без маски) | nil
function classes.ask(chat, schemas, clock)
  local t0 = clock()
  local ok, text, err, lines = pcall(chat, classify.messages(schemas))
  local ms = math.floor((clock() - t0) * 1000 + 0.5)
  if not ok then text, err, lines = nil, text, nil end
  local logs = {}
  for i, line in ipairs(type(lines) == "table" and lines or {}) do
    if i > classes.MAX_LOGS then break end
    logs[i] = tostring(line):sub(1, classes.MAX_LOG_CHARS)
  end
  return (classify.parse(text, schemas)), logs, ms, err
end

-- итог ask: удача — правила, выбор и хэш одной транзакцией (обрыв не оставляет смеси); res = nil — метка сбоя
function classes.save(K, hash, res, now)
  if not res then
    K:set_meta("cls_fail", hash .. " " .. now)
    return
  end
  K:tx(function()
    for id, r in pairs(res.rules_by_id) do K:set_meta("cls:" .. id, json.encode(r)) end
    for id in pairs(K:meta_prefix("cls:")) do
      if not res.rules_by_id[id] then K:delete_meta("cls:" .. id) end
    end
    if res.pick_id then K:set_meta("cls_pick", res.pick_id) else K:delete_meta("cls_pick") end
    K:delete_meta("cls_fail")
    K:set_meta("cls_hash", hash)
  end)
end

-- правила последней удачи -> rules_by_id, pick_id | nil
function classes.stored(K)
  local rules_by_id = {}
  for id, v in pairs(K:meta_prefix("cls:")) do
    local ok, r = pcall(json.decode, v)
    if ok and type(r) == "table" then rules_by_id[id] = r end
  end
  return rules_by_id, K:meta("cls_pick")
end

-- строка лога классификации: только исход и числа.
-- st = { classify = "ok" | "skip" | "fail", candidates, pick (bool), classify_ms, classify_deferred }
function classes.line(st)
  return string.format("riddle: classify %s candidates=%d pick=%s in %d ms%s", tostring(st.classify),
    tonumber(st.candidates) or 0, st.pick and "yes" or "no", tonumber(st.classify_ms) or 0,
    st.classify_deferred and " deferred" or "")
end

return classes
