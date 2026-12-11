-- Намерения записи (riddle.intent): ответ модели -> проверенный план записи или понятный отказ. Формы значений — те, что
-- берёт демон (T/src/trove/write_values.py); отправки здесь нет.
require("sqlite_shim")
local t = require("t")
local json = require("dkjson")
local SQ3 = require("lua-ljsqlite3/init")
local intent = require("riddle.intent")
local str = require("riddle.str")

local T = {}

-- база: props — имя -> тип или { тип, варианты }
local function base(title, slug, props)
  local properties = {}
  for name, spec in pairs(props) do
    local kind, options = spec, nil
    if type(spec) == "table" then
      kind, options = spec[1], {}
      for _, o in ipairs(spec[2]) do options[#options + 1] = { id = "opt-" .. o, name = o } end
    end
    properties[name] = { id = "id-" .. name, name = name, type = kind, [kind] = { options = options } }
  end
  return { id = "ds-" .. slug, title = title, slug = slug, schema = { object = "data_source", properties = properties } }
end

local function status(...) return { "status", { ... } } end
local function select(...) return { "select", { ... } } end
local function multi(...) return { "multi_select", { ... } } end

local SHOP = base("Покупки", "pokupki", { ["Название"] = "title", ["Статус"] = status("не куплено", "куплено"),
  ["Сколько"] = "number", ["Срок"] = "date", ["Теги"] = multi("еда", "дом"), ["Проект"] = "relation",
  ["Кому"] = "people", ["Чек"] = "files", ["Итог"] = "formula", ["Магазин"] = select("Угловой", "5"),
  ["Заметка"] = "rich_text", ["Срочно"] = "checkbox", ["Ссылка"] = "url", ["Почта"] = "email",
  ["Телефон"] = "phone_number" })
local HOME = base("Дом", "dom", { ["Имя"] = "title", ["Статус"] = status("есть", "нет") })
local BASES = { SHOP, HOME }

local MILK = { id = "p-milk", title = "Молоко", source_id = SHOP.id, version = "v1", body_version = "b1" }
local PAGES = {
  MILK,
  { id = "p-tea1", title = "Чай", source_id = SHOP.id, version = "v2" },
  { id = "p-tea2", title = "Чай", source_id = HOME.id, version = "v3" },
  { id = "p-ideas", title = "Идеи", source_id = "pages", version = "v4", body_version = "b4" },
}

local OFFSET = "+04:00" -- пояс устройства

local function check_update(props, offset)
  return intent.check({ op = "update", base = "Покупки", page = "Молоко", props = props }, BASES, PAGES, offset)
end

local function check_create(props, text)
  return intent.check({ op = "create", base = "Покупки", props = props, text = text }, BASES, PAGES)
end

-- значение свойства, каким оно уйдёт демону (после JSON)
local function sent(name, value)
  local p, r = check_update({ [name] = value }, OFFSET)
  t.ok(p, name .. ": отказ " .. tostring(r and r.code))
  return json.encode(p.properties[name]), p.changes[1].shown
end

local function refused(p, r, code, msg)
  t.ok(p == nil, (msg or code) .. ": ожидался отказ")
  t.eq(r.code, code, msg)
  return r
end

local function refusal(p, r)
  t.ok(p == nil and r, "ожидался отказ")
  return r
end

function T.test_create()
  local p = intent.check({ op = "create", base = "покупки", props = { ["название"] = "Молоко", ["Срок"] = "2026-12-12" } },
    { SHOP }, {})
  t.eq(p.op, "create_page")
  t.eq(p.slug, "pokupki")
  t.eq(p.base, "Покупки", "название базы — из схемы")
  t.eq(p.page, "Молоко")
  t.eq(p.page_id, nil)
  t.eq(p.properties["Название"], "Молоко", "имя свойства — из схемы")
  t.eq(p.properties["Срок"].start, "2026-12-12")
  t.eq(p.text, nil)
end

function T.test_create_text_goes_as_body()
  t.eq(check_create({ ["Название"] = "Молоко" }, " два пакета\n").text, "два пакета")
  t.eq(check_create({ ["Название"] = "Молоко" }, " \n").text, nil, "пустой текст — без тела")
end

-- на новой странице стирать нечего: null у статуса лишил бы её статуса по умолчанию
function T.test_create_skips_empty_values()
  local p = check_create({ ["Название"] = "Молоко", ["Статус"] = "", ["Срок"] = "", ["Теги"] = {} })
  t.eq(json.encode(p.properties), '{"Название":"Молоко"}')
  t.eq(#p.changes, 1)
end

function T.test_update()
  local p = check_update({ ["статус"] = "куплено", ["Сколько"] = 2 })
  t.eq(p.op, "update_page")
  t.eq(p.slug, "pokupki")
  t.eq(p.page, "Молоко")
  t.eq(p.page_id, "p-milk")
  t.eq(p.version, "v1")
  t.eq(#p.changes, 2)
  t.eq(p.changes[1].name .. "=" .. p.changes[1].shown, "Сколько=2", "по именам: порядок не скачет")
  t.eq(p.changes[2].name .. "=" .. p.changes[2].shown, "Статус=куплено")
end

function T.test_append()
  local p = intent.check({ op = "append", base = "Покупки", page = "молоко", text = "взять\n\nдва" }, BASES, PAGES)
  t.eq(p.op, "append_body")
  t.eq(p.page_id, "p-milk")
  t.eq(p.body_version, "b1")
  t.eq(p.text, "взять\n\nдва")
  t.eq(p.properties, nil)
end

-- страница вне баз: дописать можно, полей у неё нет
function T.test_loose_page_found_without_base()
  local p = intent.check({ op = "append", page = "идеи", text = "лампа" }, BASES, PAGES)
  t.eq(p.page_id, "p-ideas")
  t.eq(p.base, nil)
  local u, r = intent.check({ op = "update", page = "Идеи", props = { ["Статус"] = "куплено" } }, BASES, PAGES)
  refused(u, r, "no_prop")
  p = intent.check({ op = "append", base = "", page = "Идеи", text = "лампа" }, BASES, PAGES)
  t.eq(p.page_id, "p-ideas", "пустая база — как без неё")
end

function T.test_option_by_fold_and_unknown_option()
  t.eq(check_update({ ["Статус"] = "Куплено" }).properties["Статус"], "куплено")
  t.eq(check_update({ ["Магазин"] = " угловой " }).properties["Магазин"], "Угловой")
  t.eq(check_update({ ["Магазин"] = 5 }).properties["Магазин"], "5", "вариант-число модель пишет числом")
  local r = refusal(check_update({ ["Статус"] = "заказано" }))
  t.eq(r.code, "unknown_option")
  t.eq(r.prop, "Статус")
  t.eq(table.concat(r.arg, "|"), "не куплено|куплено", "отказ называет варианты схемы")
  t.eq(refusal(check_update({ ["Теги"] = { "еда", "сад" } })).code, "unknown_option", "один чужой из списка")
end

function T.test_two_pages_with_one_title_names_both()
  local p, r = intent.check({ op = "update", page = "Чай", props = { ["Статус"] = "куплено" } }, BASES, PAGES)
  refused(p, r, "many_pages")
  t.eq(table.concat(r.arg, "|"), "Покупки · Чай|Дом · Чай")
  p = intent.check({ op = "update", base = "Дом", page = "Чай", props = { ["Статус"] = "есть" } }, BASES, PAGES)
  t.eq(p.page_id, "p-tea2", "база названа — страница одна")
end

-- похожих бывает сотня: отказ называет первые и показывает, что это не все
function T.test_many_pages_list_is_capped()
  local pages = {}
  for i = 1, 40 do pages[i] = { id = "p" .. i, title = "Чай " .. i, source_id = SHOP.id } end
  local p, r = intent.check({ op = "append", page = "чай", text = "x" }, BASES, pages)
  refused(p, r, "many_pages")
  t.eq(#r.arg, intent.PAGES_MAX + 1)
  t.eq(r.arg[#r.arg], "…")
end

function T.test_refusals()
  local function go(one) return intent.check(one, BASES, PAGES) end
  local p, r = go({ op = "create", base = "Книги", props = { ["Название"] = "x" } })
  refused(p, r, "no_base")
  t.eq(r.base, "Книги", "отказ называет базу словами модели")
  t.eq(r.op, "create")
  p, r = go({ op = "create", props = { ["Название"] = "x" } })
  refused(p, r, "no_base", "create без базы")
  p, r = intent.check({ op = "create", base = "Покупки", props = { ["Название"] = "x" } }, { SHOP, SHOP }, {})
  refused(p, r, "no_base", "две базы с одним названием")
  t.eq(r.arg, "many", "почему база не нашлась")
  p, r = go({ op = "update", base = "Покупки", page = "Хлеб", props = { ["Статус"] = "куплено" } })
  refused(p, r, "no_page")
  t.eq(r.base .. "/" .. r.page, "Покупки/Хлеб")
  p, r = go({ op = "append", text = "x" })
  refused(p, r, "no_page", "страница не названа")
  p, r = check_update({ ["Цвет"] = "красный" })
  t.eq(refused(p, r, "no_prop").arg, "Цвет")
  p, r = check_update({ ["Сколько"] = "много" })
  t.eq(refused(p, r, "bad_value").arg, "Сколько")
  p, r = check_create({ ["Статус"] = "куплено" })
  refused(p, r, "no_title")
  p, r = check_create({ ["Название"] = " " })
  refused(p, r, "no_title", "название из пробелов")
  p, r = check_update({ ["Название"] = "" })
  refused(p, r, "no_title", "стереть название нельзя")
  p, r = check_update({})
  refused(p, r, "empty")
  p, r = check_update(nil)
  refused(p, r, "empty", "update без props")
  p, r = go({ op = "append", page = "Идеи", text = "  " })
  refused(p, r, "empty", "append без текста")
end

-- relation, people, files и вычисляемые поля: действие отклоняется целиком, а не уходит без этого поля
function T.test_unsupported_types_refuse_the_whole_action()
  for name, value in pairs({ ["Проект"] = "Кухня", ["Кому"] = "", ["Чек"] = {}, ["Итог"] = 5 }) do
    local p, r = check_create({ ["Название"] = "Молоко", [name] = value })
    t.eq(refused(p, r, "bad_type", name).arg, name)
    p, r = check_update({ ["Статус"] = "куплено", [name] = value })
    t.eq(refused(p, r, "bad_type", name).arg, name)
  end
end

function T.test_values_as_daemon_takes_them()
  local cases = {
    { "Название", 1984, '"1984"' }, { "Заметка", "две\nстроки", '"две\\nстроки"' },
    { "Сколько", 1.5, "1.5" }, { "Сколько", "-2", "-2" }, { "Сколько", " 1.5 ", "1.5" },
    { "Срочно", true, "true", "да" }, { "Срочно", false, "false", "нет" },
    { "Теги", { "Дом", "еда", "дом" }, '["дом","еда"]', "дом, еда" }, { "Теги", "еда", '["еда"]' },
    { "Ссылка", "https://x.y", '"https://x.y"' }, { "Почта", "a@b.c", '"a@b.c"' }, { "Телефон", "+7 900", '"+7 900"' },
    { "Срок", "2028-02-29", '{"start":"2028-02-29"}', "2028-02-29" },
    { "Срок", "2026-12-12 18:30", '{"start":"2026-12-12T18:30+04:00"}', "2026-12-12T18:30+04:00" },
    { "Срок", "2026-12-12T18:30:05", '{"start":"2026-12-12T18:30:05+04:00"}' },
    { "Срок", "2026-12-12T18:30:00+03:00", '{"start":"2026-12-12T18:30:00+03:00"}' },
    { "Срок", "2026-12-12T18:30Z", '{"start":"2026-12-12T18:30Z"}' },
    { "Срок", { start = "2026-12-12" }, '{"start":"2026-12-12"}' },
    { "Срок", { start = "2026-12-12", ["end"] = "" }, '{"start":"2026-12-12"}' },
  }
  for _, c in ipairs(cases) do
    local got, shown = sent(c[1], c[2])
    t.eq(got, c[3], c[1])
    if c[4] then t.eq(shown, c[4], c[1] .. ": показ") end
  end
  local p = check_update({ ["Срок"] = { start = "2026-12-12", ["end"] = "2026-12-14" } })
  t.eq(p.properties["Срок"].start .. "/" .. p.properties["Срок"]["end"], "2026-12-12/2026-12-14")
  t.eq(p.changes[1].shown, "2026-12-12 – 2026-12-14")
end

-- время без пояса Notion и демон считают UTC (write_values.py, _instant): дописывается пояс устройства; он неизвестен —
-- отказ, а не молчаливый сдвиг на несколько часов
function T.test_local_time_gets_device_offset()
  local p = check_update({ ["Срок"] = { start = "2026-12-12T10:00", ["end"] = "2026-12-12T14:00Z" } }, "-03:30")
  t.eq(p.properties["Срок"].start, "2026-12-12T10:00-03:30")
  t.eq(p.properties["Срок"]["end"], "2026-12-12T14:00Z", "свой пояс не тронут")
  for _, offset in ipairs({ false, "", "04:00", "+4", "Europe/Paris", "+25:00" }) do
    local n, r = check_update({ ["Статус"] = "куплено", ["Срок"] = "2026-12-12 18:30" }, offset or nil)
    t.eq(refused(n, r, "bad_value", "смещение " .. tostring(offset)).arg, "Срок")
  end
  t.eq(check_update({ ["Срок"] = "2026-12-12" }).properties["Срок"].start, "2026-12-12", "дате пояс не нужен")
  t.eq(check_update({ ["Срок"] = "2026-12-12T18:30Z" }).properties["Срок"].start, "2026-12-12T18:30Z")
  local c = intent.check({ op = "create", base = "Покупки", props = { ["Название"] = "x", ["Срок"] = "2026-12-12 18:30" } },
    BASES, {}, OFFSET)
  t.eq(c.properties["Срок"].start, "2026-12-12T18:30+04:00", "и у новой строки")
end

-- и конец диапазона: без пояса у него — тот же пояс устройства, что у начала
function T.test_range_end_gets_device_offset()
  local p, r = check_update({ ["Срок"] = { start = "2026-12-12T10:00", ["end"] = "2026-12-12 11:30" } }, OFFSET)
  t.ok(p, "отказ " .. tostring(r and r.code))
  t.eq(p.properties["Срок"].start, "2026-12-12T10:00+04:00")
  t.eq(p.properties["Срок"]["end"], "2026-12-12T11:30+04:00")
end

-- время сравнивается мигами, а не строками: у концов бывают разные пояса, свой и пояс устройства (+04:00)
function T.test_timed_range_must_not_end_before_it_starts()
  for _, c in ipairs({
    { "2026-12-12T10:00", "2026-12-12T09:00" },
    { "2026-12-12T10:00:05", "2026-12-12T10:00:04" },
    { "2026-12-12T10:00", "2026-12-11T23:00" },
    { "2026-12-12T10:00+03:00", "2026-12-12T11:00+05:00" }, -- 07:00Z и 06:00Z: строкой конец позже
    { "2026-12-12T10:00", "2026-12-12T09:30+04:00" }, -- пояс устройства против того же своего
    { "2026-12-12T07:00Z", "2026-12-12T10:00" }, -- 07:00Z и 06:00Z
    { "2026-12-12T23:30-03:30", "2026-12-13T02:59Z" }, -- 03:00Z и 02:59Z следующего дня
  }) do
    local p, r = check_update({ ["Срок"] = { start = c[1], ["end"] = c[2] } }, OFFSET)
    t.eq(refused(p, r, "bad_value", c[1] .. " – " .. c[2]).arg, "Срок")
  end
  for _, c in ipairs({
    { "2026-12-12T10:00", "2026-12-12T10:00" }, -- равные миги: пустой диапазон — не ошибка, как у дат без времени
    { "2026-12-12T10:00", "2026-12-12T06:00Z" }, -- тот же миг в другом поясе: строкой конец раньше
    { "2026-12-12T10:00+05:00", "2026-12-12T09:00+03:00" }, -- 05:00Z и 06:00Z: строкой конец раньше
    { "2026-12-12T10:00", "2026-12-12T10:00:01" }, -- секунды только у одного конца
    { "2026-12-31T23:30-03:30", "2027-01-01T03:00Z" }, -- тот же миг через границу года
    { "2026-12-12", "2026-12-12" },
  }) do
    local p, r = check_update({ ["Срок"] = { start = c[1], ["end"] = c[2] } }, OFFSET)
    t.ok(p, c[1] .. " – " .. c[2] .. ": отказ " .. tostring(r and r.code))
  end
end

-- dkjson пишет число через tostring (%.14g): длиннее ушло бы в Notion другим числом
function T.test_number_that_json_would_spoil()
  for _, v in ipairs({ 123456789012345, "123456789012345", 0.123456789012345 }) do
    local p, r = check_update({ ["Сколько"] = v })
    t.eq(refused(p, r, "bad_value", tostring(v)).arg, "Сколько")
  end
  t.eq(sent("Сколько", 12345678901234), "12345678901234")
  t.eq(sent("Сколько", 0.1), "0.1")
  t.eq(sent("Заметка", 123456789012345), '"123456789012345"', "в текст влезает")
  local p, r = check_update({ ["Заметка"] = 1234567890123456 })
  refused(p, r, "bad_value", "в тексте — тоже не порча")
end

-- от 16 цифр %.15g пишет число с порядком (1.23456789012345e+15): значение то же, но в тексте стояло бы не оно
function T.test_number_in_text_is_written_as_given_or_refused()
  for _, c in ipairs({ { 5, "5" }, { 1984, "1984" }, { 19.99, "19.99" }, { -7, "-7" }, { 0, "0" }, { 0.001, "0.001" },
    { 123456789012340, "123456789012340" }, { 999999999999999, "999999999999999" },
    { -999999999999999, "-999999999999999" } }) do
    for _, name in ipairs({ "Название", "Заметка" }) do t.eq(sent(name, c[1]), '"' .. c[2] .. '"', name) end
  end
  for _, v in ipairs({ 1000000000000000, 1234567890123450, -1234567890123450, 1234567890123456, 12345678901234500,
    1e20, 0.00001 }) do
    for _, name in ipairs({ "Название", "Заметка", "Магазин" }) do
      local p, r = check_update({ [name] = v })
      t.eq(refused(p, r, "bad_value", name .. " " .. string.format("%.17g", v)).arg, name)
    end
  end
  t.eq(sent("Заметка", "1234567890123450"), '"1234567890123450"', "строкой — как написано")
  -- число в поле-числе с порядком остаётся числом
  local got, shown = sent("Сколько", 1e15)
  t.eq(json.decode(got), 1e15)
  t.eq(shown, "1e+15")
end

function T.test_bad_values()
  local cases = {
    { "Сколько", true }, { "Сколько", "inf" }, { "Сколько", "nan" }, { "Сколько", "0x10" }, { "Сколько", math.huge },
    { "Срочно", "да" }, { "Срочно", "" }, { "Срочно", 1 },
    { "Название", {} }, { "Заметка", true }, { "Ссылка", 5 },
    { "Статус", { "куплено" } }, { "Теги", true }, { "Теги", { { "еда" } } }, { "Теги", { name = "еда" } },
    { "Срок", "завтра" }, { "Срок", "2026-02-29" }, { "Срок", "2026-13-01" }, { "Срок", "0000-01-01" },
    { "Срок", "2026-12-12T25:00" }, { "Срок", "2026-12-12T18:30+3" }, { "Срок", 20261212 }, { "Срок", {} },
    { "Срок", { start = "" } }, { "Срок", { start = "2026-12-12", ["end"] = "потом" } },
    { "Срок", { start = "2026-12-12", ["end"] = "2026-12-01" } },
    { "Срок", { start = "2026-12-12", ["end"] = "2026-12-14T10:00" } },
    { "Срок", { start = "2026-12-12T10:00", time_zone = "Europe/Paris" } },
  }
  for i, c in ipairs(cases) do
    local p, r = check_update({ [c[1]] = c[2] }, OFFSET)
    t.eq(refused(p, r, "bad_value", i .. " " .. c[1]).arg, c[1])
  end
end

function T.test_one_property_named_twice()
  local p, r = check_update({ ["Статус"] = "куплено", ["статус"] = "не куплено" })
  refused(p, r, "bad_value")
end

function T.test_empty_string_clears()
  for _, name in ipairs({ "Срок", "Статус", "Магазин", "Сколько", "Ссылка", "Почта", "Телефон" }) do
    local p = check_update({ [name] = "" })
    t.eq(p.properties[name], json.null, name)
    t.eq(p.changes[1].shown, "", name .. ": показ")
  end
  t.eq(sent("Заметка", ""), '""')
  t.eq(sent("Теги", ""), "[]", "пустой список — массив, не объект")
  t.eq(sent("Теги", {}), "[]")
end

function T.test_list_reads_actions()
  local raw = json.decode('[{"do":"create","base":"Покупки","props":{"Название":"Молоко"},"text":"два"},' ..
    '{"do":"append","page":"Идеи","text":"лампа"}]')
  local l, extra = intent.list(raw)
  t.eq(#l, 2)
  t.eq(extra, 0)
  t.eq(l[1].op, "create")
  t.eq(l[1].base, "Покупки")
  t.eq(l[1].props["Название"], "Молоко")
  t.eq(l[1].text, "два")
  t.eq(l[2].op, "append")
  t.eq(l[2].page, "Идеи")
  l = intent.list(raw[1])
  t.eq(#l, 1, "один объект вместо списка")
end

function T.test_list_tolerates_garbage()
  for i, raw in ipairs({ "", 5, true, {}, { {} }, { "x" } }) do
    local l, extra, unknown = intent.list(raw)
    t.eq(#l, 0, "случай " .. i)
    t.eq(extra, 0)
    t.eq(unknown, 0, "мусор — не действие: говорить не о чем")
  end
  t.eq(#intent.list(nil), 0)
  -- null в списке — дырка таблицы: действия после неё не теряются
  t.eq(#intent.list(json.decode('[null,"x",{"do":"append","page":"Идеи","text":"x"}]')), 1, "после null")
  local one = intent.list({ { ["do"] = "update", base = 5, page = {}, props = "x", text = false } })[1]
  local p, r = intent.check(one, BASES, PAGES)
  refused(p, r, "no_page", "мусор в полях — отказ, а не падение")
end

-- просили то, чего дневник не умеет: действие отброшено, но сосчитано — пишущему об этом скажут
function T.test_unknown_actions_are_counted()
  local l, extra, unknown = intent.list({ { ["do"] = "delete", page = "Молоко" }, { ["do"] = "append", page = "Идеи",
    text = "x" }, { ["do"] = 5 }, { page = "Молоко" }, {} })
  t.eq(#l, 1)
  t.eq(extra, 0)
  t.eq(unknown, 3, "чужое, не строка, без действия; пустой объект — мимо")
  l, extra, unknown = intent.list({ ["do"] = "delete", page = "Молоко" })
  t.eq(#l .. "/" .. extra .. "/" .. unknown, "0/0/1", "один объект вместо списка")
end

-- одно правило, в каком бы виде ни пришло: непустой объект без известного do — чужое действие, массив в списке — мусор
function T.test_unknown_is_an_object_without_a_known_action_whatever_the_form()
  for text, want in pairs({
    ['{"op":"delete"}'] = "0/1", ['[{"op":"delete"}]'] = "0/1",
    ['{"do":"delete"}'] = "0/1", ['[{"do":"delete"}]'] = "0/1",
    ['{"actions":[{"do":"append"}]}'] = "0/1",
    ['{"1":"x"}'] = "0/1", ['[{"1":"x"}]'] = "0/1",
    ['{"do":"append"}'] = "1/0", ['[{"do":"append"}]'] = "1/0",
    ['[["x"]]'] = "0/0", ['[[{"do":"append"}]]'] = "0/0", ['[[null,"x"]]'] = "0/0", ['["x"]'] = "0/0",
    ['[[]]'] = "0/0", ['[{}]'] = "0/0", ['{}'] = "0/0", ['[]'] = "0/0",
    ['[["x"],{"op":"delete"},{"do":"append"}]'] = "1/1",
  }) do
    local l, extra, unknown = intent.list(json.decode(text))
    t.eq(#l .. "/" .. unknown, want, text)
    t.eq(extra, 0, text)
  end
end

-- {"do":null}: dkjson отдаёт null как nil — объект приходит пустым, как {}, и он мусор, а не чужое действие
function T.test_do_null_is_an_empty_object()
  for _, text in ipairs({ '{"do":null}', '[{"do":null}]', '[{"do":null},{"do":"append","page":"Идеи","text":"x"}]' }) do
    local raw = json.decode(text)
    local l, extra, unknown = intent.list(raw)
    t.eq(unknown, 0, text)
    t.eq(extra, 0, text)
    t.eq(#l, text:find("append", 1, true) and 1 or 0, text)
  end
  t.eq(next((json.decode('{"do":null}'))), nil, "ключа do после разбора нет")
end

function T.test_more_than_ten()
  local twelve = {}
  for i = 1, 12 do twelve[i] = { ["do"] = "create", base = "Покупки", props = { ["Название"] = "Дело " .. i } } end
  local l, extra, unknown = intent.list(twelve)
  t.eq(intent.MAX, 10)
  t.eq(#l, 10)
  t.eq(l[10].props["Название"], "Дело 10", "остаются первые")
  t.eq(extra, 2)
  t.eq(unknown, 0, "сверх десяти — не чужое")
end

-- Профиль записи демона (write = ["*"]) пускает и replace_body, и delete_blocks, и update_block: сужает только этот
-- модуль. DAEMON_OPS — T/src/trove/profiles.py, OP_LEVEL, и revert; LOOSE_WORDS — как модель могла бы назвать удаление
local DAEMON_OPS = { "add_comment", "update_page", "update_page_destructive", "create_page", "append_body",
  "replace_body", "update_block", "delete_blocks", "apply_template", "apply_template_destructive", "trash_page",
  "restore_page", "update_schema", "update_schema_destructive", "update_database", "create_database",
  "trash_database", "restore_database", "list_views", "create_view", "update_view", "delete_view", "move_page",
  "revert" }
local LOOSE_WORDS = { "delete", "trash", "replace", "remove", "Create", "" }

function T.test_only_three_operations_can_come_out()
  local words = {}
  for _, list in ipairs({ DAEMON_OPS, LOOSE_WORDS }) do
    for _, op in ipairs(list) do words[#words + 1] = op end
  end
  for _, op in ipairs(words) do
    local body = { base = "Покупки", page = "Молоко", props = { ["Название"] = "x" }, text = "x" }
    body["do"] = op
    local l, _, unknown = intent.list({ body })
    t.eq(#l .. "/" .. unknown, "0/1", "список: " .. op)
    body["do"], body.op = nil, op
    t.eq(#intent.list({ body }), 0, "op вместо do: " .. op)
    local p, r = intent.check(body, BASES, PAGES)
    refused(p, r, "bad_op", "проверка: " .. op)
  end
  t.eq(refusal(intent.check({}, BASES, PAGES)).code, "bad_op", "без действия")
  local want = { create = "create_page", append = "append_body", update = "update_page" }
  for op, daemon in pairs(want) do
    -- чужие ключи намерения в план не попадают
    local one = intent.list({ { ["do"] = op, op = "trash_page", base = "Покупки", page = "Молоко",
      props = { ["Название"] = "x" }, text = "x", page_id = "чужой", slug = "чужой", allow_flatten = true,
      template = "x" } })[1]
    local p = intent.check(one, BASES, PAGES)
    t.eq(p.op, daemon)
    t.eq(p.slug, "pokupki")
    t.ok(p.page_id ~= "чужой" and p.allow_flatten == nil and p.template == nil, op .. ": лишние ключи")
  end
end

function T.test_schema_text()
  local s = intent.schema_text({ SHOP, HOME })
  t.eq(s, intent.schema_text({ SHOP, HOME }), "порядок полей постоянный (кэш провайдера)")
  local first = s:match("^[^\n]+")
  t.ok(first:find("Покупки: Название", 1, true), "поле-название первым: " .. first)
  t.ok(first:find("не куплено | куплено", 1, true), "варианты: " .. first)
  for _, name in ipairs({ "Проект", "Кому", "Чек", "Итог" }) do
    t.ok(not s:find(name, 1, true), "поле, которое не заполнить, модели не показано: " .. name)
  end
  for _, name in ipairs({ "Сколько", "Срок", "Теги", "Магазин", "Заметка", "Срочно", "Ссылка", "Почта", "Телефон" }) do
    t.ok(s:find(name, 1, true), "поле есть: " .. name)
  end
  t.ok(s:find("\nДом: ", 1, true), "вторая база — своей строкой")
  t.ok(not s:find("\n\n", 1, true), "раздел промпта не рвётся")
end

function T.test_schema_text_caps_options()
  local names = {}
  for i = 1, 30 do names[i] = "вариант" .. i end
  local s = intent.schema_text({ base("Б", "b", { ["Имя"] = "title", ["Вид"] = { "select", names } }) })
  t.ok(s:find("вариант" .. intent.OPTIONS_MAX, 1, true), s)
  t.ok(not s:find("вариант" .. (intent.OPTIONS_MAX + 1), 1, true), s)
  t.ok(s:find("…", 1, true), "видно, что показаны не все")
end

function T.test_schema_text_capped()
  local bases = {}
  for i = 1, 20 do
    local props = { ["Название"] = "title" }
    for j = 1, 15 do props["Длинное название поля номер " .. j] = "number" end
    bases[i] = base("Собрание-" .. i .. ".", "b" .. i, props)
  end
  local s = intent.schema_text(bases)
  t.ok(str.utf8_len(s) <= intent.SCHEMA_MAX_CHARS, "знаков: " .. str.utf8_len(s))
  for i = 1, 20 do t.ok(s:find("Собрание-" .. i .. ".", 1, true), "название базы " .. i) end
  t.ok(s:find("Длинное название поля номер 1", 1, true), "первые базы — с полями")
  -- сотни баз: и одни названия не влезают, потолок держится
  for i = 21, 400 do bases[i] = base("Собрание-" .. i .. ".", "b" .. i, { ["Название"] = "title" }) end
  t.ok(str.utf8_len(intent.schema_text(bases)) <= intent.SCHEMA_MAX_CHARS, "потолок при 400 базах")
  t.eq(intent.schema_text({}), "")
end

-- настоящая схема Trove (фикстура собрана кодом форка), а не подделка из этого файла; with_gone — и страницы из корзины
local function trove_fixture(with_gone)
  local conn = SQ3.open("tests/fixtures/trove/trove.db", "ro")
  local bases, pages = {}, {}
  local rows = conn:exec("SELECT id, collection, title, schema_json FROM data_sources WHERE id <> 'pages'")
  for i = 1, #rows[1] do
    bases[i] = { id = rows[1][i], slug = rows[2][i], title = rows[3][i], schema = json.decode(rows[4][i]) }
  end
  rows = conn:exec("SELECT id, data_source_id, version, props_json FROM pages" ..
    (with_gone and "" or " WHERE gone_at IS NULL"))
  for i = 1, #rows[1] do
    pages[i] = { id = rows[1][i], source_id = rows[2][i], version = rows[3][i],
      title = json.decode(rows[4][i]).title.title[1].plain_text }
  end
  conn:close()
  return bases, pages
end

function T.test_real_trove_schema()
  local bases, pages = trove_fixture()
  local s = intent.schema_text(bases)
  t.ok(s:find("Shopping: Name", 1, true) and s:find("To buy | Bought", 1, true), s)
  t.ok(not s:find("Project (", 1, true), "relation из схемы Tasks не показан: " .. s)
  local p = intent.check({ op = "create", base = "shopping", props = { Name = "Eggs", Status = "to buy", Qty = "10",
    Due = "2026-12-12", Tags = { "Food" }, Store = "market" } }, bases, pages)
  t.eq(p.slug, "shopping")
  t.eq(p.properties.Status, "To buy")
  t.eq(p.properties.Qty, 10)
  t.eq(p.properties.Store, "Market")
  t.eq(p.properties.Tags[1], "food")
  p = intent.check({ op = "update", page = "Milk", props = { Status = "Bought" } }, bases, pages)
  t.eq(p.page_id, "00000000-0003-4000-8000-000000000001")
  t.eq(#p.version, 64)
  local n, r = intent.check({ op = "update", page = "Tea", props = { Status = "Bought" } }, bases, pages)
  t.eq(#refused(n, r, "many_pages").arg, 2)
  n, r = intent.check({ op = "update", page = "Pack bags", props = { Project = "Flat" } }, bases, pages)
  refused(n, r, "bad_type")
end

-- живые страницы отбирает вызывающий (шапка intent.lua): признака корзины в списке нет, и без отбора страница из
-- корзины даёт план, а её живая тёзка — ложный many_pages
function T.test_trashed_page_is_the_callers_to_drop()
  local one = { op = "append", page = "Old soap", text = "x" }
  local bases, live = trove_fixture()
  local p, r = intent.check(one, bases, live)
  refused(p, r, "no_page", "поданы живые")
  local _, all = trove_fixture(true)
  t.eq(#all, #live + 1, "в фикстуре одна страница в корзине")
  t.eq(intent.check(one, bases, all).page_id, "00000000-0003-4000-8000-000000000005", "без отбора — план по корзине")
  all[#all + 1] = { id = "new", title = "Old soap", source_id = bases[1].id }
  p, r = intent.check(one, bases, all)
  refused(p, r, "many_pages", "тёзка в корзине")
end

t.run(T)
