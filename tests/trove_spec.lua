-- Чтение trove.db (riddle.trove) и документы из снимка (riddle.notion_docs) против прежнего пути K:sections.
-- Фикстуры собраны кодом форка Trove (tests/fixtures/trove, FORK_SHA), одни и те же страницы лежат и в pages.json.
require("sqlite_shim")
local ffi = require("ffi")
local sqlite = require("lua-ljsqlite3/init")
local json = require("dkjson")
local t = require("t")
local shim = require("subprocess_shim")
local knowledge = require("riddle.knowledge")
local nt = require("riddle.notion_text")
local trove = require("riddle.trove")
local docs = require("riddle.notion_docs")

ffi.cdef("int getpid(void);")

local FIX = "tests/fixtures/trove/"
local MILK = "00000000-0003-4000-8000-000000000001"
local TEA = "00000000-0003-4000-8000-000000000003"
local TEA_TWIN = "00000000-0003-4000-8000-000000000004"
local SHOPPING = "00000000-0001-4000-8000-000000000001"
local IDEAS = "00000000-0006-4000-8000-000000000001"

local T = {}
local temps = {}

local function temp()
  local path = os.tmpname()
  temps[#temps + 1] = path
  return path
end

local function cleanup()
  for _, p in ipairs(temps) do
    for _, tail in ipairs({ "", "-wal", "-shm", "-journal" }) do os.remove(p .. tail) end
  end
end

local function slurp(path)
  local f = assert(io.open(path, "rb"))
  local s = f:read("*a")
  f:close()
  return s
end

local function copy(path)
  local to = temp()
  local f = assert(io.open(to, "wb"))
  f:write(slurp(path))
  f:close()
  return to
end

local function exists(path)
  local f = io.open(path, "rb")
  if f then f:close() end
  return f ~= nil
end

-- копия базы, в которой выполнен sql
local function changed(path, sql)
  local to = copy(path)
  local conn = sqlite.open(to, "rw")
  conn:exec(sql)
  conn:close()
  return to
end

local function copy_with_schema(path, found, needs)
  return changed(path, "UPDATE sync_meta SET value = '" .. found .. "' WHERE key = 'db_schema'; " ..
    (needs and "UPDATE sync_meta SET value = '" .. needs .. "' WHERE key = 'db_read_schema'"
      or "DELETE FROM sync_meta WHERE key = 'db_read_schema'"))
end

-- копия, чей писатель убит kill -9 сразу после записи: рядом остались -wal и -shm
local function killed_writer(path, sql)
  local sys = shim.sys()
  local pid, fd = sys.spawn(function()
    local conn = sqlite.open(path, "rw")
    conn:exec("PRAGMA journal_mode = WAL")
    conn:exec(sql)
    ffi.C.kill(ffi.C.getpid(), 9)
  end)
  sys.read_all(fd) -- конец трубы — процесса уже нет
  while not sys.done(pid) do ffi.C.usleep(1000) end
  return path
end

local function snap(path)
  local R = assert(trove.open(path))
  local s = R:snapshot()
  R:close()
  return s
end

local function by_title(list, title)
  for _, d in ipairs(list) do
    if d.title == title then return d end
  end
end

-- разделы строкой: порядок, тексты, свежесть, счётчики
local function flat(secs)
  local out = {}
  for _, s in ipairs(secs) do
    out[#out + 1] = "# " .. tostring(s.title) .. " " .. s.total
    for _, d in ipairs(s.docs) do out[#out + 1] = d.title .. "|" .. d.edited .. "|" .. d.text end
  end
  return table.concat(out, "\n")
end

-- прежний путь: страницы pages.json через put_source/put_doc, как sync.lua (collect и pass); страница из корзины
-- не документ и не название, тело — из body_of(id)
local function old_store(path, body_of)
  local all = json.decode(slurp(path))
  local K = knowledge.open(temp())
  local list, titles = {}, {}
  local function add(page, src)
    if page.in_trash then return end
    list[#list + 1] = { page = page, src = src }
    titles[page.id] = nt.title(page)
  end
  for _, p in ipairs(all.loose) do add(p) end
  for _, src in ipairs(all.sources) do
    K:put_source(src.id, nt.title(src))
    for _, p in ipairs(all.rows[src.id]) do add(p, src) end
  end
  for _, d in ipairs(list) do
    K:put_doc({ id = d.page.id, source_id = d.src and d.src.id, title = titles[d.page.id],
      edited = d.page.last_edited_time,
      text = nt.doc(d.src and nt.title(d.src), d.page, body_of and body_of(d.page.id) or "", titles) })
  end
  return K
end

local function same_at_all_caps(K, list)
  local secs, chars = docs.sections(list)
  local old, old_chars = K:sections()
  t.ok(#old > 0, "сценарий: прежний путь не пуст")
  t.eq(flat(secs), flat(old))
  t.eq(chars, old_chars)
  for _, cap in ipairs({ 30, 60, 120, 30000 }) do
    local a, an = docs.sections(list, cap)
    local b, bn = K:sections(cap)
    t.eq(flat(a), flat(b), "порог " .. cap)
    t.eq(an, bn, "знаков при пороге " .. cap)
  end
  K:close()
end

function T.test_sections_equal_old_path_without_bodies()
  same_at_all_caps(old_store(FIX .. "pages.json"), docs.list(snap(FIX .. "trove.db")))
end

function T.test_sections_equal_old_path_with_bodies()
  local s = snap(FIX .. "trove_bodies.db")
  same_at_all_caps(old_store(FIX .. "pages.json", function(id) return s.bodies[id] end), docs.list(s))
end

-- правила K:sections, которых нет в фикстуре: база без названия, документ только из названия базы, пробельный
-- документ, многобайтный текст, одинаковые названия баз и документов, документ без даты
function T.test_sections_equal_old_path_on_edge_documents()
  local list = {
    { id = "a", source_id = "s1", source_title = "Фильмы", title = "", edited = "2026-01-01", text = "Фильмы" },
    { id = "b", source_id = "s1", source_title = "Фильмы", title = "Брат", edited = "", text = "Фильмы\n\nБрат 2" },
    { id = "c", source_id = "s1", source_title = "Фильмы", title = "Брат", edited = "2026-01-03", text = "Фильмы\n \t\r\n" },
    { id = "d", source_id = "s2", source_title = "Фильмы", title = "Брат", edited = "2026-01-03", text = "Фильмы про всё" },
    { id = "i", source_id = "s1", source_title = "Фильмы", title = "Яма", edited = "2026-01-04", text = "Фильмы\nЯма" },
    { id = "e", source_id = "s3", source_title = "", title = "Я", edited = "2026-01-03", text = "Название: Я" },
    { id = "f", title = "Z", edited = "2026-01-05", text = string.rep("ё", 40) },
    { id = "g", title = "a", edited = "2026-01-02", text = "короткий" },
    { id = "h", title = "", edited = "2026-01-06", text = "" },
  }
  local K = knowledge.open(temp())
  for _, d in ipairs(list) do
    if d.source_id then K:put_source(d.source_id, d.source_title) end
    d.chars = require("riddle.str").utf8_len(d.text)
  end
  for _, d in ipairs(list) do K:put_doc(d) end
  same_at_all_caps(K, list)
end

function T.test_body_is_markdown_as_is()
  local one = by_title(docs.list(snap(FIX .. "trove_bodies.db")), "Ideas")
  t.eq(one.text, "Ideas\n\n- paint the door\n\n- buy a lamp\n")
  t.eq(one.source_id, nil, "страница вне баз")
  t.eq(one.chars, #one.text)
end

-- строка тела есть, текста нет: документ — как у страницы без тела
function T.test_empty_and_null_markdown_is_no_body()
  local bare = by_title(docs.list(snap(FIX .. "trove.db")), "Milk").text
  for _, value in ipairs({ "''", "NULL" }) do
    local list = docs.list(snap(changed(FIX .. "trove_bodies.db", "UPDATE bodies SET markdown = " .. value)))
    t.eq(#list, 11, value)
    t.eq(by_title(list, "Milk").text, bare, value)
    t.eq(by_title(list, "Ideas").text, "Ideas", value)
  end
end

function T.test_gone_page_is_no_document()
  local list = docs.list(snap(FIX .. "trove.db"))
  t.eq(#list, 11, "живые страницы фикстуры")
  t.eq(by_title(list, "Old soap"), nil)
end

-- живая тёзка страницы из корзины остаётся единственной и в документах, и в titles; строка базы помечена in_trash
function T.test_gone_twin_leaves_the_live_title_unique()
  local s = snap(changed(FIX .. "trove.db", "UPDATE pages SET gone_at = '2026-12-02' WHERE id = '" .. TEA_TWIN .. "'"))
  local named, live, trashed = 0, 0, {}
  for _, title in pairs(s.titles) do
    if title == "Tea" then named = named + 1 end
  end
  for _, d in ipairs(docs.list(s)) do
    if d.title == "Tea" then live = live + 1 end
  end
  for _, page in ipairs(s.rows[SHOPPING]) do trashed[page.id] = page.in_trash end
  t.eq(named, 1, "titles")
  t.eq(live, 1, "документы")
  t.eq(s.titles[TEA], "Tea")
  t.eq(trashed[TEA_TWIN], true)
  t.eq(trashed[TEA], false)
end

-- удалённая база: прежний путь (sync.lua, collect) не берёт ни её, ни её строк
function T.test_trashed_database_is_not_read()
  local s = snap(changed(FIX .. "trove.db",
    "UPDATE data_sources SET schema_json = json_set(schema_json, '$.in_trash', json('true')) WHERE id = '" ..
      SHOPPING .. "'"))
  t.eq(#s.sources, 2)
  t.eq(s.rows[SHOPPING], nil)
  t.eq(s.titles[MILK], nil)
  t.eq(by_title(docs.list(s), "Milk"), nil)
end

-- Notion ответил базе 403/404 (закрыта от интеграции или удалена): форк строки не трогает, только ставит
-- sync_state.attempt_http, и сам такую коллекцию не отдаёт (src/trove/catalog.py). Другой отказ или его нет — база есть
function T.test_database_refused_by_notion_is_not_read()
  for _, c in ipairs({ { "403", false }, { "404", false }, { "NULL", true }, { "500", true } }) do
    local s = snap(changed(FIX .. "trove.db",
      "UPDATE sync_state SET attempt_http = " .. c[1] .. " WHERE collection = 'shopping'"))
    local list = docs.list(s)
    t.eq(by_title(list, "Milk") ~= nil, c[2], c[1] .. ": документы")
    t.eq(#list, c[2] and 11 or 7, c[1] .. ": остальные документы на месте")
    t.eq(#s.sources, c[2] and 3 or 2, c[1] .. ": sources")
    t.eq(s.rows[SHOPPING] ~= nil, c[2], c[1] .. ": rows")
    t.eq(s.slugs[SHOPPING] ~= nil, c[2], c[1] .. ": slugs")
    t.eq(s.titles[MILK] ~= nil, c[2], c[1] .. ": titles")
  end
end

-- коллекция, о которой sync_state ещё ничего не знает, читается
function T.test_database_without_sync_state_is_read()
  local s = snap(changed(FIX .. "trove.db", "UPDATE sync_state SET collection = 'x' WHERE collection = 'shopping'"))
  t.ok(by_title(docs.list(s), "Milk"))
end

function T.test_snapshot_shape()
  local s = snap(FIX .. "trove_bodies.db")
  t.eq(#s.sources, 3, "страницы вне баз — не источник")
  t.eq(#s.loose, 2)
  t.eq(s.slugs[SHOPPING], "shopping")
  t.eq(s.titles[IDEAS], "Ideas")
  t.eq(#s.versions[MILK], 64)
  t.eq(#s.body_versions[MILK], 64)
  t.ok(s.versions[MILK] ~= s.body_versions[MILK], "версия страницы и версия тела — разные")
  local page = s.rows[SHOPPING][1]
  t.eq(page.object, "page")
  t.eq(page.id, MILK)
  t.eq(page.last_edited_time, "2026-12-01T09:50:00.000Z")
  t.eq(page.properties.Due.date.start, "2026-12-03", "свойство — по имени из схемы")
end

-- свойство, которого в схеме уже нет, отбрасывается
function T.test_property_out_of_schema_is_dropped()
  local s = snap(changed(FIX .. "trove.db",
    "UPDATE data_sources SET schema_json = json_remove(schema_json, '$.properties.Due') WHERE id = '" .. SHOPPING .. "'"))
  local props = s.rows[SHOPPING][1].properties
  t.eq(props.Due, nil); t.eq(props.sDue, nil)
  t.ok(not by_title(docs.list(s), "Milk").text:find("2026-12-03", 1, true))
end

-- правило форка readable(found, needs), src/trove/db.py
function T.test_schema_gate()
  for _, c in ipairs({ { 11, 5, true }, { 9, 5, true }, { 8, 5, false }, { 12, 11, true }, { 12, 12, false },
      { 11, nil, true }, { 12, nil, false } }) do
    local R, err = trove.open(copy_with_schema(FIX .. "trove.db", c[1], c[2]))
    t.eq(R ~= nil, c[3], c[1] .. "/" .. tostring(c[2]))
    if c[3] then
      R:close()
    else
      t.eq(err, "schema db=" .. c[1] .. " read=" .. (c[2] or c[1]) .. " supported=9..11")
    end
  end
end

-- писатель убит kill -9, рядом остались -wal и -shm; его запись видна, чтение ничего не пишет
function T.test_reads_database_left_in_wal()
  local path = killed_writer(copy(FIX .. "trove.db"), "UPDATE pages SET last_edited_time = 'later'")
  t.ok(exists(path .. "-wal"), "сценарий: WAL остался")
  local wal = slurp(path .. "-wal")
  local list = docs.list(snap(path))
  t.eq(#list, 11)
  t.eq(list[1].edited, "later", "запись из WAL видна")
  t.eq(slurp(path .. "-wal"), wal, "читатель WAL не тронул")
end

function T.test_absent_database_is_error_not_crash()
  local path = temp()
  os.remove(path)
  local R, err = trove.open(path)
  t.eq(R, nil)
  t.ok(err:find("unable to open", 1, true), err)
  t.ok(not err:find("\n", 1, true), "без трассировки: " .. err)
  t.ok(not exists(path), "база не создана")
end

function T.test_not_a_trove_database_is_error()
  for _, sql in ipairs({ "ALTER TABLE sync_meta RENAME TO other", "UPDATE sync_meta SET key = 'x_' || key" }) do
    local R, err = trove.open(changed(FIX .. "trove.db", sql))
    t.eq(R, nil, sql)
    t.ok(type(err) == "string" and not err:find("\n", 1, true), tostring(err))
  end
end

-- занятую базу ждём 300 мс: чтение — на потоке интерфейса, дольше нельзя
function T.test_open_sets_busy_timeout()
  local R = assert(trove.open(FIX .. "trove.db"))
  local ms = tonumber(R.conn:rowexec("PRAGMA busy_timeout"))
  R:close()
  t.eq(ms, 300)
end

-- отказ open (версия схемы, сбой запроса) закрывает соединение: читатель его не получает и закрыть не может
function T.test_refused_open_closes_connection()
  for _, path in ipairs({ copy_with_schema(FIX .. "trove.db", 12, 12),
      changed(FIX .. "trove.db", "ALTER TABLE sync_meta RENAME TO other") }) do
    local real_open, conns = sqlite.open, {}
    sqlite.open = function(...)
      conns[#conns + 1] = real_open(...)
      return conns[#conns]
    end
    local ok, R = pcall(trove.open, path)
    sqlite.open = real_open
    t.ok(ok and R == nil, "сценарий: отказ")
    t.eq(#conns, 1)
    t.ok(conns[1]._closed, "соединение закрыто")
  end
end

local ok, err = pcall(t.run, T)
cleanup()
if not ok then error(err) end
