-- Намерения записи: поле "write" ответа модели (prompt.WRITE_FORMAT) -> проверенный план записи или понятный отказ.
-- Чистые функции: ни файлов, ни сокета. Правила значений повторяют демон Trove (T/src/trove/write_values.py), чтобы
-- отказать словами, а не кодом; последнее слово — за ним.
-- bases = { {id, title, slug, schema}… }, schema — объект data source Notion; pages = { {id, title, source_id, version,
-- body_version}… }, у страницы вне баз source_id не из bases.
local json = require("dkjson")
local notion_text = require("riddle.notion_text")
local str = require("riddle.str")
local tasks = require("riddle.tasks")

local intent = {}

intent.MAX = 10 -- намерений в одном ответе
intent.SCHEMA_MAX_CHARS = 3000 -- список баз в промпте, знаков
intent.OPTIONS_MAX = 12 -- вариантов одного поля в промпте и в отказе
intent.PAGES_MAX = 5 -- подошедших страниц в отказе many_pages

-- действие модели -> операция демона. Других операций из намерения не получается: профиль записи (write = ["*"])
-- пускает и replace_body, и delete_blocks, — держит только эта таблица
local OPS = { create = "create_page", append = "append_body", update = "update_page" }

-- первые n значений списка строк; остались ещё — последним "…"
local function head(list, n)
  local out = {}
  for i = 1, math.min(#list, n) do out[i] = list[i] end
  if #list > n then out[n + 1] = "…" end
  return out
end

-- имена вариантов select, status, multi_select по схеме
local function option_names(prop)
  local spec = prop[prop.type]
  local out = {}
  for _, o in ipairs(type(spec) == "table" and type(spec.options) == "table" and spec.options or {}) do
    if type(o) == "table" and type(o.name) == "string" then out[#out + 1] = o.name end
  end
  return out
end

-- элемент list, названный name: точное равенство, затем единственное равенство tasks.fold -> элемент | nil
local function by_name(list, name)
  local found, n
  for _, have in ipairs(list) do
    if have == name then return have end
    if tasks.fold(have) == tasks.fold(name) then found, n = have, (n or 0) + 1 end
  end
  return n == 1 and found or nil
end

local function finite(v)
  return type(v) == "number" and v == v and v ~= math.huge and v ~= -math.huge
end

-- строка или число строкой (год, вариант «5» модель пишет числом) | nil
local function text_of(v)
  if type(v) == "string" then return str.trim(v) end
  if finite(v) then return string.format("%.15g", v) end
end

-- Значение свойства по типу: read(value, prop) -> что уйдёт демону, как показать ("" — значение стирается) |
-- nil, nil, код отказа, arg. Пустая строка стирает: демон ждёт null (у текста — "", у списка — []).
local function read_text(v)
  v = text_of(v)
  if v then return v, v end
  return nil, nil, "bad_value"
end

local function read_title(v)
  v = text_of(v)
  if not v then return nil, nil, "bad_value" end
  v = str.one_line(v)
  if v == "" then return nil, nil, "no_title" end
  return v, v
end

local function read_string(v)
  if type(v) ~= "string" then return nil, nil, "bad_value" end
  v = str.trim(v)
  return v ~= "" and v or json.null, v
end

local function read_number(v)
  if type(v) == "string" then
    v = str.trim(v)
    if v == "" then return json.null, "" end
    -- только десятичная запись: tonumber берёт и "0x10", и "inf", и "nan"
    v = v:match("^[+-]?%d+%.?%d*$") and tonumber(v)
  end
  if finite(v) then return v, text_of(v) end
  return nil, nil, "bad_value"
end

local function read_checkbox(v)
  if type(v) ~= "boolean" then return nil, nil, "bad_value" end
  return v, notion_text.bool(v)
end

local function read_option(v, prop)
  v = text_of(v)
  if not v then return nil, nil, "bad_value" end
  if v == "" then return json.null, "" end
  local names = option_names(prop)
  local name = by_name(names, v)
  if not name then return nil, nil, "unknown_option", head(names, intent.OPTIONS_MAX) end
  return name, name
end

local function read_options(v, prop)
  if type(v) ~= "table" then
    v = text_of(v)
    if not v then return nil, nil, "bad_value" end
    v = v ~= "" and { v } or {}
  end
  -- объект вместо списка и null внутри списка — не список имён
  local n = 0
  for _ in pairs(v) do n = n + 1 end
  if n ~= #v then return nil, nil, "bad_value" end
  local out, seen = setmetatable({}, { __jsontype = "array" }), {}
  for _, one in ipairs(v) do
    local name, _, code, arg = read_option(one, prop)
    if not name then return nil, nil, code, arg end
    if name ~= json.null and not seen[name] then
      seen[name] = true
      out[#out + 1] = name
    end
  end
  return out, table.concat(out, ", ")
end

local MONTH_DAYS = { 31, 29, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 }

-- "ГГГГ-ММ-ДД" и, если есть, время "T18:30[:00][Z|+03:00]" (пробел вместо T — тоже) -> ISO 8601, есть ли время | nil
local function moment(v)
  if type(v) ~= "string" then return nil end
  v = str.trim(v)
  local y, m, d, rest = v:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)(.*)$")
  if not y then return nil end
  y, m, d = tonumber(y), tonumber(m), tonumber(d)
  if y < 1 or m < 1 or m > 12 or d < 1 or d > MONTH_DAYS[m] then return nil end
  if m == 2 and d == 29 and not (y % 4 == 0 and (y % 100 ~= 0 or y % 400 == 0)) then return nil end
  if rest == "" then return v, false end
  local hour, min, tail = rest:match("^[T ](%d%d):(%d%d)(.*)$")
  if not hour or tonumber(hour) > 23 or tonumber(min) > 59 then return nil end
  local sec, zone = tail:match("^:(%d%d)(.*)$")
  if sec and tonumber(sec) > 59 then return nil end
  zone = zone or tail
  if zone ~= "" and zone ~= "Z" then
    local zh, zm = zone:match("^[+-](%d%d):(%d%d)$")
    if not zh or tonumber(zh) > 23 or tonumber(zm) > 59 then return nil end
  end
  return v:sub(1, 10) .. "T" .. rest:sub(2), true
end

local function read_date(v)
  if type(v) == "string" then
    if str.trim(v) == "" then return json.null, "" end
    v = { start = v }
  end
  if type(v) ~= "table" then return nil, nil, "bad_value" end
  -- чужой ключ (time_zone) молча не отбрасывается: без него дата значит другое
  for k in pairs(v) do
    if k ~= "start" and k ~= "end" then return nil, nil, "bad_value" end
  end
  local start, timed = moment(v.start)
  if not start then return nil, nil, "bad_value" end
  local out = { start = start }
  if v["end"] ~= nil and v["end"] ~= "" then
    local stop, stop_timed = moment(v["end"])
    -- порядок сверяется у дат без времени: у времени с разными поясами строки не сравнить
    if not stop or stop_timed ~= timed or (not timed and stop < start) then return nil, nil, "bad_value" end
    out["end"] = stop
  end
  return out, notion_text.date(out)
end

-- Типы, которые дневник заполняет; остальных (relation, people, files, вычисляемые) модель не видит, названо такое —
-- отказ bad_type. hint — подсказка в списке для модели; nil — вместо неё варианты
local TYPES = {
  title = { hint = "название", read = read_title },
  rich_text = { hint = "текст", read = read_text },
  number = { hint = "число", read = read_number },
  checkbox = { hint = "true или false", read = read_checkbox },
  date = { hint = "дата", read = read_date },
  url = { hint = "ссылка", read = read_string },
  email = { hint = "почта", read = read_string },
  phone_number = { hint = "телефон", read = read_string },
  select = { read = read_option },
  status = { read = read_option },
  multi_select = { many = true, read = read_options },
}

-- свойства базы по схеме -> { имя -> свойство }, имена: поле-название первым, остальные по алфавиту (pairs без порядка
-- менял бы промпт от ответа к ответу, а с ним и кэш провайдера)
local function properties(base)
  local schema = base and base.schema
  local props = type(schema) == "table" and type(schema.properties) == "table" and schema.properties or {}
  local names = {}
  for name, p in pairs(props) do
    if type(p) == "table" then names[#names + 1] = name end
  end
  table.sort(names, function(a, b)
    local ta, tb = props[a].type == "title", props[b].type == "title"
    if ta ~= tb then return ta end
    return a < b
  end)
  return props, names
end

local function schema_line(base)
  local props, names = properties(base)
  local parts = {}
  for _, name in ipairs(names) do
    local kind = TYPES[props[name].type]
    local hint = kind and kind.hint
    if kind and not hint then
      local options = head(option_names(props[name]), intent.OPTIONS_MAX)
      for i, o in ipairs(options) do options[i] = str.one_line(o) end
      -- вариантов нет — заполнять нечем
      if #options > 0 then hint = (kind.many and "одно или несколько: " or "") .. table.concat(options, " | ") end
    end
    if hint then parts[#parts + 1] = str.one_line(name) .. " (" .. hint .. ")" end
  end
  local title = str.one_line(base.title)
  return title, #parts > 0 and (title .. ": " .. table.concat(parts, ", ")) or title
end

-- Базы с полями и вариантами для промпта, по строке на базу, не длиннее SCHEMA_MAX_CHARS: не поместившаяся с полями —
-- одним названием; не влезли и названия — хвост списка не показан
function intent.schema_text(bases)
  local lines, full, left = {}, {}, intent.SCHEMA_MAX_CHARS + 1 -- +1: у первой строки перевода строки нет
  for _, base in ipairs(bases) do
    local title, line = schema_line(base)
    if title ~= "" then
      local need = str.utf8_len(title) + 1
      if need > left then break end
      lines[#lines + 1], full[#full + 1] = title, line
      left = left - need
    end
  end
  for i, line in ipairs(full) do
    local more = str.utf8_len(line) - str.utf8_len(lines[i])
    if more <= left then
      lines[i] = line
      left = left - more
    end
  end
  return table.concat(lines, "\n")
end

local function string_or_nil(v)
  if type(v) == "string" and v:find("%S") then return v end
end

-- поле write ответа (llm.parse, как есть) -> { {op, base, page, props, text}… } (≤ MAX), сколько сверх отброшено.
-- Мусор и чужие действия — мимо; из намерения берутся только эти поля. Один объект вместо списка — список из него
function intent.list(raw)
  local out, extra = {}, 0
  if type(raw) ~= "table" then return out, extra end
  if raw["do"] ~= nil then raw = { raw } end
  -- maxn, не ipairs: null в списке — дырка таблицы, за ней могут быть ещё действия
  for i = 1, table.maxn(raw) do
    local one = raw[i]
    if type(one) == "table" and OPS[one["do"]] then
      if #out < intent.MAX then
        out[#out + 1] = { op = one["do"], base = string_or_nil(one.base), page = string_or_nil(one.page),
          props = type(one.props) == "table" and one.props or nil, text = string_or_nil(one.text) }
      else
        extra = extra + 1
      end
    end
  end
  return out, extra
end

-- страница по названию: в базе base, а без неё — среди всех -> page | nil, "none" | "many", подошедшие
local function find_page(pages, base, title)
  if not base then return tasks.match_title(pages, title) end
  local own = {}
  for _, p in ipairs(pages) do
    if p.source_id == base.id then own[#own + 1] = p end
  end
  return tasks.match_title(own, title)
end

-- свойства намерения по схеме базы -> { имя -> значение }, changes | nil, отказ (refuse — из intent.check).
-- creating — новая страница: стирать в ней нечего, а null лишил бы её статуса по умолчанию — пустые не уходят
local function read_props(given, base, creating, refuse)
  local props, names = properties(base)
  local asked = {}
  for name in pairs(given or {}) do asked[#asked + 1] = tostring(name) end
  table.sort(asked)
  local values, changes = {}, {}
  for _, word in ipairs(asked) do
    local name = by_name(names, word)
    if not name then return refuse("no_prop", word, word) end
    local kind = TYPES[props[name].type]
    if not kind then return refuse("bad_type", name, name) end
    -- одно поле двумя ключами («Статус» и «статус»): какое из значений верное, неизвестно
    if values[name] ~= nil then return refuse("bad_value", name, name) end
    local value, shown, code, arg = kind.read(given[word], props[name])
    if shown == nil then return refuse(code, name, arg or name) end
    if not (creating and shown == "") then
      values[name] = value
      changes[#changes + 1] = { name = name, shown = shown }
    end
  end
  return values, changes
end

-- намерение (intent.list) по схеме баз и страницам -> план | nil, отказ.
-- план: op — операция демона, slug и base — база (у страницы вне баз — nil), page — название страницы, page_id, version,
-- body_version (у create — nil), properties и changes = { {name, shown}… } (у append — нет свойств, changes пуст), text.
-- отказ: { code, op, base, page, prop, arg }; op — действие модели, base и page — найденные, иначе словами модели; code:
-- no_base (arg — "none" | "many"), no_page, many_pages (arg — список «база · название»), no_prop, bad_type, bad_value
-- (arg — поле), unknown_option (prop — поле, arg — список вариантов), no_title, empty, bad_op
function intent.check(one, bases, pages)
  local op = OPS[one.op]
  local base_title, page_title = one.base, one.page
  local function refuse(code, prop, arg)
    return nil, { code = code, op = one.op, base = base_title, page = page_title, prop = prop, arg = arg }
  end
  if not op then return refuse("bad_op") end

  local base
  if string_or_nil(one.base) or op == "create_page" then
    local why
    base, why = tasks.match_title(bases, one.base)
    if not base then return refuse("no_base", nil, why) end
    base_title = base.title
  end

  local page
  if op ~= "create_page" then
    local why, found
    page, why, found = find_page(pages, base, one.page)
    if not page and why == "many" then
      local titles = {}
      for _, b in ipairs(bases) do titles[b.id] = b.title end
      local list = {}
      for i, p in ipairs(found) do
        local of = titles[p.source_id]
        list[i] = (of and (of .. " · ") or "") .. p.title
      end
      return refuse("many_pages", nil, head(list, intent.PAGES_MAX))
    elseif not page then
      return refuse("no_page")
    end
    page_title = page.title
    for _, b in ipairs(bases) do
      if b.id == page.source_id then base, base_title = b, b.title end
    end
  end

  local text = op ~= "update_page" and str.trim(one.text) or ""
  local values, changes = nil, {}
  if op == "append_body" then
    if text == "" then return refuse("empty") end
  else
    values, changes = read_props(one.props, base, op == "create_page", refuse)
    if not values then return nil, changes end
    if op == "create_page" then
      local props, names = properties(base)
      page_title = names[1] and props[names[1]].type == "title" and values[names[1]] or nil
      if not page_title then return refuse("no_title") end
    elseif #changes == 0 then
      return refuse("empty")
    end
  end
  return { op = op, slug = base and base.slug, base = base and base.title, page = page_title,
    page_id = page and page.id, version = page and page.version, body_version = page and page.body_version,
    properties = values, text = text ~= "" and text or nil, changes = changes }
end

return intent
