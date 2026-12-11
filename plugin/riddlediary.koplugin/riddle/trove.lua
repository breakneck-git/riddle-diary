-- База Trove (trove.db) — локальная копия Notion, которую пишет демон trove-kindle. Здесь она только читается:
-- открыть на одно чтение, снять снимок одной транзакцией, закрыть.
-- Страницы снимка — в форме ответа Notion API, поэтому дальше с ними работают notion_text и остальной код.
local json = require("dkjson")
local sqlite = require("lua-ljsqlite3/init")
local iso = require("riddle.iso")
local nt = require("riddle.notion_text")

local trove = {}
trove.PATH = "/var/local/trove-kindle/trove.db"
-- схемы базы, которые читает этот код: границы правила форка readable (src/trove/db.py)
trove.MIN_READ = 9
trove.SCHEMA = 11
-- сколько ждать базу, занятую демоном: чтение идёт на потоке интерфейса
trove.BUSY_MS = 300
-- ответы Notion самой базе (sync_state.attempt_http), после которых её нет: закрыта от интеграции или удалена. Строки
-- форк при этом оставляет живыми, а коллекцию не отдаёт (src/trove/notion.py, GONE_STATUSES; catalog.py)
trove.GONE = { 403, 404 }
-- sync_state.attempt_error прохода, который прервала остановка демона: не сбой (src/trove/notion.py, STOPPED)
trove.STOPPED = "the sync was asked to stop"

-- псевдоколлекция страниц вне баз (src/trove/db.py, PAGES)
local PAGES = "pages"

local R = {}
R.__index = R

-- ошибка SQLite одной строкой: библиотека ставит впереди место в коде, а после текста — трассировку
local function reason(err)
  local line = tostring(err):match("^[^\n]*")
  return line:match("ljsqlite3%[.*$") or line
end

-- f(row) на каждую строку запроса; row переиспользуется, NULL — nil на своём месте
local function each(conn, sql_text, f)
  local stmt = conn:prepare(sql_text)
  local row = {}
  while stmt:step(row) do f(row) end
  stmt:close()
end

local function decode(text, what)
  local v = json.decode(text)
  if type(v) ~= "table" then error("bad json in " .. what, 0) end
  return v
end

-- база читается -> nil, иначе причина. Правило форка: схема не старее MIN_READ, а версия, которой она требует от
-- читателя (db_read_schema; писатель старше этой метки — сама схема), не новее SCHEMA
local function refusal(conn)
  local meta = {}
  each(conn, "SELECT key, value FROM sync_meta WHERE key IN ('db_schema', 'db_read_schema')", function(row)
    meta[row[1]] = tonumber(row[2])
  end)
  local found = meta.db_schema
  local needs = meta.db_read_schema or found
  if found and found >= trove.MIN_READ and needs <= trove.SCHEMA then return nil end
  return string.format("schema db=%s read=%s supported=%d..%d", tostring(found or "-"), tostring(needs or "-"),
    trove.MIN_READ, trove.SCHEMA)
end

-- -> R | nil, причина одной строкой
function trove.open(path)
  local ok, conn = pcall(sqlite.open, path, "ro")
  if not ok then return nil, reason(conn) end
  local read, err = pcall(function()
    conn:set_busy_timeout(trove.BUSY_MS)
    return refusal(conn)
  end)
  if read and not err then return setmetatable({ conn = conn }, R) end
  conn:close()
  return nil, reason(err)
end

function R:close()
  if self.conn then
    self.conn:close()
    self.conn = nil
  end
end

-- строка pages -> page формы Notion API. names — { [id свойства] = имя } схемы базы: свойство не из схемы
-- отбрасывается (так же — src/trove/flatten.py)
local function page_of(id, props_json, edited, gone, names)
  local properties = {}
  for prop_id, value in pairs(decode(props_json, "pages.props_json")) do
    if names[prop_id] then properties[names[prop_id]] = value end
  end
  return { object = "page", id = id, properties = properties, last_edited_time = edited, in_trash = gone }
end

-- f(id, имя коллекции, источник формы API) на каждый читаемый источник (и на PAGES), по id: баз в корзине и с
-- ответом trove.GONE здесь нет — единственное место этого отсева
local function each_source(conn, f)
  each(conn, "SELECT id, collection, schema_json FROM data_sources WHERE schema_json IS NOT NULL AND collection " ..
    "NOT IN (SELECT collection FROM sync_state WHERE attempt_http IN (" .. table.concat(trove.GONE, ", ") .. ")) " ..
    "ORDER BY id", function(row)
      local source = decode(row[3], "data_sources.schema_json")
      if not (source.in_trash or source.archived) then f(row[1], row[2], source) end
    end)
end

-- строк не в корзине — в items = { [id источника] = 0 … }; источника нет в items — не считается
local function count_rows(conn, items)
  each(conn, "SELECT data_source_id, COUNT(*) FROM pages WHERE gone_at IS NULL GROUP BY data_source_id", function(row)
    if items[row[1]] then items[row[1]] = tonumber(row[2]) end
  end)
end

local function read_sources(conn)
  local out = { sources = {}, items = {} }
  each_source(conn, function(id, slug, source)
    if slug == PAGES then return end
    out.sources[#out.sources + 1] = source
    out.items[id] = 0
  end)
  count_rows(conn, out.items)
  return out
end

-- когда коллекцию прочитали удачно, секунды эпохи | nil: позднее из проходов по правкам и полных — первый метки
-- полного не двигает, полный не двигает его метку (src/trove/sync/write.py)
local function read_at(state)
  local by_edits, whole = iso.epoch(state.success_at), iso.epoch(state.full_success_at)
  return by_edits and whole and math.max(by_edits, whole) or by_edits or whole
end

local function read_freshness(conn)
  local out = { docs = 0, collections = 0 }
  local items, slugs, states = {}, {}, {}
  each_source(conn, function(id, slug)
    items[id] = 0
    slugs[#slugs + 1] = slug
    if slug ~= PAGES then out.collections = out.collections + 1 end
  end)
  count_rows(conn, items)
  for _, n in pairs(items) do out.docs = out.docs + n end
  each(conn, "SELECT collection, success_at, full_success_at, attempt_at, attempt_error FROM sync_state", function(row)
    states[row[1]] = { success_at = row[2], full_success_at = row[3], attempt_at = row[4], err = row[5] }
  end)
  local oldest, unread = nil, false
  for _, slug in ipairs(slugs) do
    local state = states[slug] or {}
    local at = read_at(state)
    if at then oldest = math.min(oldest or at, at) else unread = true end
    if state.err and state.err ~= trove.STOPPED and not out.err then
      out.err, out.last_at = state.err, iso.epoch(state.attempt_at)
    end
  end
  if not unread then out.ok_at = oldest end
  return out
end

local function read_snapshot(conn)
  local snap = { sources = {}, rows = {}, loose = {}, titles = {}, bodies = {}, slugs = {}, versions = {},
    body_versions = {} }
  local names, pages_of = {}, {} -- по id источника: имена свойств; список, куда идут его страницы
  each_source(conn, function(id, slug, source)
    names[id] = {}
    for name, prop in pairs(source.properties or {}) do names[id][prop.id] = name end
    if slug == PAGES then
      pages_of[id] = snap.loose
      return
    end
    snap.sources[#snap.sources + 1] = source
    snap.slugs[id] = slug
    snap.rows[id] = {}
    pages_of[id] = snap.rows[id]
  end)
  each(conn, "SELECT id, data_source_id, props_json, last_edited_time, gone_at IS NOT NULL, version FROM pages " ..
    "ORDER BY id", function(row)
      local id, list = row[1], pages_of[row[2]]
      if not list then return end
      local page = page_of(id, row[3], row[4], row[5] == 1, names[row[2]])
      list[#list + 1] = page
      snap.versions[id] = row[6]
      -- название страницы из корзины не отдаётся: иначе живая тёзка стала бы неоднозначной
      if not page.in_trash then snap.titles[id] = nt.title(page) end
    end)
  each(conn, "SELECT page_id, markdown, body_version FROM bodies", function(row)
    snap.bodies[row[1]] = row[2]
    snap.body_versions[row[1]] = row[3]
  end)
  return snap
end

-- read(conn) одной читающей транзакцией: запись демона между запросами в результат не попадёт
local function in_tx(conn, read)
  conn:exec("BEGIN")
  local ok, v = pcall(read, conn)
  pcall(conn.exec, conn, "ROLLBACK") -- читающая транзакция: фиксировать нечего
  if not ok then error(reason(v), 0) end
  return v
end

-- вся база. ->
-- { sources = { источник формы API … }, rows = { [id источника] = { page … } }, loose = { page … } (вне баз),
--   slugs = { [id источника] = имя коллекции Trove }, titles, bodies (markdown), versions, body_versions — по id
--   страницы }. Базы в корзине или с ответом trove.GONE нет нигде, кроме bodies и body_versions (они — по всем
--   страницам); страница из корзины — в rows/loose с in_trash = true, в titles её нет.
-- Сбой чтения — error одной строкой
function R:snapshot()
  return in_tx(self.conn, read_snapshot)
end

-- только базы, без разбора страниц и тел -> { sources — как в снимке, items = { [id источника] = строк не в
-- корзине } }. Сбой чтения — error одной строкой
function R:sources()
  return in_tx(self.conn, read_sources)
end

-- свежесть базы для страницы состояния -> { ok_at — когда прочитана самая старая из коллекций (nil — не все ещё
-- прочитаны), last_at, err — когда и чем кончилась последняя попытка первой коллекции со сбоем, docs, collections —
-- сколько живых страниц и баз }; времена — секунды эпохи. Коллекции — те же, что в снимке. Сбой чтения — error одной
-- строкой
function R:freshness()
  return in_tx(self.conn, read_freshness)
end

-- базу по пути (nil — trove.PATH) открыть, прочитать методом R, закрыть. Любой сбой — error одной строкой
local function read_once(path, method)
  local reader, err = trove.open(path or trove.PATH)
  if not reader then error(err, 0) end
  local ok, v = pcall(reader[method], reader)
  reader:close()
  if not ok then error(v, 0) end
  return v
end

function trove.read(path)
  return read_once(path, "snapshot")
end

function trove.read_sources(path)
  return read_once(path, "sources")
end

function trove.read_freshness(path)
  return read_once(path, "freshness")
end

return trove
