-- Правила баз (riddle.classes): когда спрашивать модель, что записать, что прочитать. Одно место на старый синк и
-- путь Trove; сквозное поведение старого синка держит sync_spec, запуск из плагина — trove_trigger_spec.
require("sqlite_shim")
local json = require("dkjson")
local t = require("t")
local knowledge = require("riddle.knowledge")
local classes = require("riddle.classes")

local function rt(s) return { { plain_text = s } } end

local function select_prop(name, options)
  local list = {}
  for i, o in ipairs(options) do list[i] = { id = "o" .. i, name = o } end
  return { id = name, name = name, type = "select", select = { options = list } }
end

-- две базы с вариантами (не по порядку id) и одна без них: её классифицировать нечем
local function sources(extra_option)
  return {
    { object = "data_source", id = "b", title = rt("Проекты"), properties = {
      ["Архив"] = { id = "x", name = "Архив", type = "checkbox", checkbox = {} } } },
    { object = "data_source", id = "a", title = rt("Дела"), properties = {
      ["Тип"] = select_prop("Тип", { "Новое", "Сделано", extra_option }) } },
    { object = "data_source", id = "c", title = rt("Фильмы"), properties = {
      ["Оценка"] = { id = "n", name = "Оценка", type = "number", number = {} } } },
  }
end

local ITEMS, DEPTH = { a = 5, b = 2, c = 9 }, { a = 1 }

local function schemas(extra_option)
  return classes.schemas(sources(extra_option), function(id) return ITEMS[id] end,
    function(src) return DEPTH[src.id] end)
end

local RES = { rules_by_id = {
  a = { tasks = true, closed_select = { prop = "Тип", options = { ["Сделано"] = true } } },
  b = { tasks = false, archive_checkbox = "Архив" },
}, pick_id = "a" }

local HOURS_6 = 6 * 3600

-- f(K) на пустой базе знаний во временном файле
local function with_store(f)
  local path = os.tmpname()
  local K = knowledge.open(path)
  local ok, err = pcall(f, K)
  K:close()
  os.remove(path)
  if not ok then error(err, 0) end
end

local T = {}

function T.test_schemas_by_id_with_count_and_depth()
  local list = schemas()
  t.eq(#list, 2, "база без status/select/checkbox не классифицируется")
  t.eq(list[1].id, "a"); t.eq(list[1].title, "Дела"); t.eq(list[1].items, 5); t.eq(list[1].depth, 1)
  t.eq(list[1].props[1].name, "Тип")
  t.eq(list[2].id, "b"); t.eq(list[2].items, 2)
  t.eq(list[2].depth, nil, "глубина неизвестна")
end

function T.test_due_once_per_schema()
  with_store(function(K)
    local state, hash = classes.state(K, schemas(), 1000)
    t.eq(state, "due")
    classes.save(K, hash, RES, 1000)
    t.eq((classes.state(K, schemas(), 2000)), "skip")
    t.eq((classes.state(K, schemas("Отменено"), 2000)), "due", "изменилась схема")
  end)
end

function T.test_nothing_to_classify()
  with_store(function(K) t.eq((classes.state(K, {}, 1000)), "none") end)
end

function T.test_failure_deferred_for_six_hours()
  with_store(function(K)
    local _, hash = classes.state(K, schemas(), 1000)
    classes.save(K, hash, nil, 1000)
    t.eq((classes.state(K, schemas(), 1000)), "deferred", "та же секунда")
    t.eq((classes.state(K, schemas(), 1000 + HOURS_6 - 1)), "deferred")
    t.eq((classes.state(K, schemas(), 1000 + HOURS_6)), "due")
    t.eq((classes.state(K, schemas(), 500)), "due", "часы ушли назад — не откладывать")
    t.eq((classes.state(K, schemas("Отменено"), 1001)), "due", "новая схема — сразу")
  end)
end

function T.test_saved_rules_are_read_back()
  with_store(function(K)
    classes.save(K, "h1", RES, 1000)
    local rules, pick = classes.stored(K)
    t.eq(pick, "a")
    t.eq(rules.a.tasks, true)
    t.eq(rules.a.closed_select.options["Сделано"], true)
    t.eq(rules.b.archive_checkbox, "Архив")
  end)
end

-- сбой оставляет прежние правила; следующая удача снимает метку сбоя, забытую базу и прежний выбор
function T.test_failure_keeps_rules_and_success_replaces_them()
  with_store(function(K)
    classes.save(K, "h1", RES, 1000)
    classes.save(K, "h2", nil, 2000)
    local rules, pick = classes.stored(K)
    t.ok(rules.a and rules.b, "правила прежние")
    t.eq(pick, "a")
    classes.save(K, "h2", { rules_by_id = { b = { tasks = false } } }, 3000)
    rules, pick = classes.stored(K)
    t.eq(rules.a, nil); t.eq(rules.b.tasks, false); t.eq(rules.b.archive_checkbox, nil)
    t.eq(pick, nil)
    t.eq(K:meta("cls_fail"), nil)
  end)
end

function T.test_empty_store_has_no_rules()
  with_store(function(K)
    local rules, pick = classes.stored(K)
    t.eq(next(rules), nil); t.eq(pick, nil)
  end)
end

-- часы: каждый вызов — на 0,25 с позже
local function ticking()
  local now = 10
  return function() now = now + 0.25 return now end
end

function T.test_ask_sends_schemas_and_parses_the_answer()
  local sent
  local res, logs, ms = classes.ask(function(messages)
    sent = messages[2].content
    return json.encode({ collections = { { c = "c1", tasks = true } }, pick = "c1" }), nil, { "строка" }
  end, schemas(), ticking())
  t.ok(sent:find("Дела", 1, true) and sent:find("Сделано", 1, true), sent)
  t.eq(res.rules_by_id.a.tasks, true)
  t.eq(res.pick_id, "a")
  t.eq(#logs, 1); t.eq(logs[1], "строка")
  t.eq(ms, 250)
end

function T.test_ask_failure_is_nil_not_error()
  for name, chat in pairs({
    ["сбой"] = function() return nil, "http 503", { "строка" } end,
    ["мусор"] = function() return "не знаю", nil, { "строка" } end,
    ["ошибка"] = function() error("boom") end,
  }) do
    local res, logs = classes.ask(chat, schemas(), ticking())
    t.eq(res, nil, name)
    t.eq(#logs, name == "ошибка" and 0 or 1, name)
  end
end

t.run(T)
