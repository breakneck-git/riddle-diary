-- devtest seal=<страницы>: знак печати пером без человека. Фигуры — своя синтетика (фикстуры тестов на устройство не
-- уезжают); здесь закреплено то, чего от них ждёт чек-лист на Kindle: A и A2 — один знак, B — другой, tiny — мелкий,
-- но не случайное касание, ни одна не треугольник и не роза. Режим работает с отдельным образцом (app.test_key_path).
-- Виджет в прогоне — упрощённый двойник: штрихи из feedEvent собираются в страницу, через idle_s тишины страница
-- получает ответ по своему виду (знак A — фраза, треугольник — страница состояния), время — виртуальные часы.
require("sqlite_shim") -- riddle.app тянет хранилище
local t = require("t")
local glyph = require("riddle.glyph")
local triangle = require("riddle.triangle")
local rose = require("riddle.rose")
local png = require("riddle.png")
local seal = require("riddle.seal")
local app = require("riddle.app")
local stand = require("seal_stand")

local clock = 0 -- мс
local log = {}
local jobs = {}
local function stub(name, mod) package.preload[name] = function() return mod end end
stub("device", { screen = {} })
stub("ui/uimanager", { scheduleIn = function(_, delay, fn)
  jobs[#jobs + 1] = { at = clock + delay * 1000, fn = fn }
end })
stub("logger", {
  info = function(...) log[#log + 1] = table.concat({ ... }, " ") end,
  warn = function(...) log[#log + 1] = "WARN " .. table.concat({ ... }, " ") end,
  err = function(...) log[#log + 1] = "ERROR " .. table.concat({ ... }, " ") end,
})
stub("ui/time", { monotonic = function() return clock end, to_ms = function(x) return x end })
stub("libs/libkoreader-lfs", {
  dir = function(path)
    local list = {}
    for name in io.popen('ls "' .. path .. '" 2>/dev/null'):lines() do list[#list + 1] = name end
    local i = 0
    return function() i = i + 1; return list[i] end
  end,
  attributes = function() return nil end,
})

local devtest = require("riddle.devtest")

local IDLE_MS = 2500 -- CFG.idle_s виджета
local PHRASE = "Печать открыта, входи."

local function lines(prefix)
  local out = {}
  for _, l in ipairs(log) do
    if l:find(prefix, 1, true) then out[#out + 1] = l end
  end
  return out
end

local function fig(name) return devtest.sealFigure(name) end

-- key_path — путь образца у контроллера двойника; по умолчанию тестовый, как у контроллера, собранного при testmode.
-- ctl — настоящий контроллер вместо двойника: страница идёт в его key_page, как у виджета
local function newDiary(dir, key_path, ctl)
  clock, log, jobs = 0, {}, {}
  local Diary = { canvas = {}, status_opened = 0, fed = 0,
                  controller = ctl or { key_path = key_path or app.TEST_KEY_PATH } }
  function Diary:schedule(delay, fn)
    jobs[#jobs + 1] = { at = clock + delay * 1000, fn = fn }
    return jobs[#jobs]
  end
  function Diary:cancel(job) if job then job.dead = true end end
  function Diary:run(limit_ms)
    while true do
      local best
      for _, j in ipairs(jobs) do
        if not j.dead and not j.done and (not best or j.at < best.at) then best = j end
      end
      if not best or best.at > limit_ms then return end
      best.done, clock = true, best.at
      best.fn()
    end
  end
  function Diary:closeStatus() Diary.status = nil end
  function Diary:onSuspend() Diary:closeStatus() end
  function Diary:revealAnswer(text, _, _, kind)
    Diary.answer = { phase = "hold", kind = kind }
    Diary.shown = text
  end
  -- знак A — одна фраза; треугольник — страница состояния; остальное молчит (мелочь, чужой знак)
  local sample = fig("A")
  local page, cur, page_task = {}, nil, nil
  local function pageDone()
    local pg = page
    page = {}
    if ctl then
      local phrase = ctl:key_page(pg)
      if phrase then Diary:schedule(1, function() Diary:revealAnswer(phrase, 0, ctl.seal_open, "key") end) end
      return
    end
    if triangle.detect(pg) then
      Diary:schedule(1, function() Diary.status = {} Diary.status_opened = Diary.status_opened + 1 end)
    elseif glyph.match(pg, { sample }) then
      Diary:schedule(1, function() Diary:revealAnswer(PHRASE, 0, true, "key") end)
    end
  end
  Diary.gd = { feedEvent = function(_, tevs)
    for _, tev in ipairs(tevs) do
      Diary.fed = Diary.fed + 1
      if tev.id == -1 then
        cur = nil
        Diary:cancel(page_task)
        if #page > 0 then page_task = Diary:schedule(IDLE_MS / 1000, pageDone) end
      else
        if not cur then
          cur = { p = {} }
          page[#page + 1] = cur
          Diary:cancel(page_task)
        end
        cur.p[#cur.p + 1], cur.p[#cur.p + 2] = tev.x, tev.y
      end
    end
  end }
  devtest.install(Diary, { rssKB = function() return 0 end, RIDDLE_DIR = dir })
  return Diary
end

local function tmpdir()
  local dir = os.tmpname()
  os.remove(dir)
  os.execute('mkdir -p "' .. dir .. '"')
  return dir
end

local function start(content, key_path, ctl)
  local dir = tmpdir()
  local f = io.open(dir .. "/testmode", "w"); f:write(content); f:close()
  return newDiary(dir, key_path, ctl), dir
end

local T = {}

-- фигуры: что обещает чек-лист
function T.test_A_and_A2_are_one_sign()
  local ok, d = glyph.match(fig("A2"), { fig("A") })
  t.ok(ok, "A2 совпадает с образцом A, расстояние " .. tostring(d))
  t.ok(glyph.match(fig("A"), { fig("A2") }), "и наоборот")
end

function T.test_B_is_another_sign()
  local ok, d = glyph.match(fig("B"), { fig("A") })
  t.eq(ok, false, "B не совпадает с A, расстояние " .. tostring(d))
  t.ok(d > 2 * glyph.DIST, "заметно другой, не на грани допуска: " .. tostring(d))
end

function T.test_A_A2_B_fit_the_key_and_are_neither_triangle_nor_rose()
  for _, name in ipairs({ "A", "A2", "B" }) do
    local s = fig(name)
    local fits, why = glyph.fits(s)
    t.eq(fits, true, name .. " годится в знак: " .. tostring(why))
    t.ok(not triangle.detect(s), name .. " не треугольник")
    t.ok(not rose.detect(s), name .. " не роза")
    t.ok(#s <= 2, name .. ": штрихов 1–2")
  end
end

function T.test_tiny_is_under_glyph_SIZE_but_no_accidental_touch()
  local fits, why = glyph.fits(fig("tiny"))
  t.eq(fits, false)
  t.eq(why, "size")
  -- рамка PNG страницы, как виджет считает sampleBox: поля 8 px, масштаб 2 (CFG.sample_scale)
  local p = fig("tiny")[1].p
  local x0, y0, x1, y1 = math.huge, math.huge, -math.huge, -math.huge
  for i = 1, #p - 1, 2 do
    x0, y0 = math.min(x0, p[i]), math.min(y0, p[i + 1])
    x1, y1 = math.max(x1, p[i]), math.max(y1, p[i + 1])
  end
  local w, h = math.floor((x1 - x0 + 16) / 2) + 1, math.floor((y1 - y0 + 16) / 2) + 1
  t.eq(png.tiny(w, h), false, string.format("PNG %dx%d — не случайное касание", w, h))
end

function T.test_triangle_page_is_a_triangle()
  t.ok(triangle.detect(fig("triangle")))
end

function T.test_figures_are_deterministic_and_A2_is_not_a_copy_of_A()
  t.eq(table.concat(fig("A")[1].p, ","), table.concat(fig("A")[1].p, ","))
  t.ok(table.concat(fig("A")[1].p, ",") ~= table.concat(fig("A2")[1].p, ","), "A2 — дрожание, не копия")
end

function T.test_parseSeal_reads_the_testmode_line()
  t.eq(table.concat(devtest.parseSeal("seal=A,B,A2,triangle,tiny"), "|"), "A|B|A2|triangle|tiny")
  t.eq(table.concat(devtest.parseSeal("exit=1 seal=A"), "|"), "A")
  t.eq(devtest.parseSeal("rose=3"), nil)
  t.eq(devtest.parseSeal("cycles=3"), nil)
end

-- отдельный образец в тестовом режиме
function T.test_testmode_seal_takes_its_own_key_path()
  t.ok(app.test_key_path("seal=A,B") ~= seal.KEY_PATH, "в testmode образец — не ключ владельца")
  t.eq(app.test_key_path("seal=A,B"), app.TEST_KEY_PATH)
  t.eq(app.test_key_path("exit=1 seal=A"), app.TEST_KEY_PATH)
  t.eq(app.TEST_KEY_PATH, "/mnt/us/riddle/test/seal_key.lua")
end

function T.test_other_testmodes_and_no_testmode_keep_the_owners_key()
  t.eq(app.test_key_path("rose=2"), nil)
  t.eq(app.test_key_path("cycles=3 exit=1"), nil)
  t.eq(app.test_key_path(nil), nil)
  t.eq(app.test_key_path(""), nil)
end

local function controller(key_path)
  return app.new_controller{
    cfg = { seal = stand.key() },
    memory = nil,
    http = { post = function() error("сеть не нужна") end },
    clock = function() return 0 end,
    wall = function() return 1000 end,
    log = function() end,
    read_file = function() return "PNG" end,
    remove = function() end,
    file_mtime = function() return nil end,
    random = function() return 1 end,
    key_path = key_path,
  }
end

function T.test_controller_takes_the_path_it_is_given_and_defaults_to_the_owners()
  t.ok(controller(app.test_key_path("seal=A")).key_path ~= seal.KEY_PATH, "в testmode — не путь владельца")
  t.eq(controller(app.test_key_path("seal=A")).key_path, app.TEST_KEY_PATH)
  t.eq(controller(app.test_key_path("rose=1")).key_path, seal.KEY_PATH, "без seal= — образец владельца")
  t.eq(controller(app.test_key_path(nil)).key_path, seal.KEY_PATH, "без testmode — образец владельца")
end

function T.test_the_sample_is_written_to_the_test_path_not_the_owners()
  local dir = tmpdir()
  local path = dir .. "/test/seal_key.lua"
  os.execute('mkdir -p "' .. dir .. '/test"')
  local ctl = controller(path)
  t.eq(ctl:key_page(fig("A")), require("riddle.texts").key_again)
  t.eq(ctl:key_page(fig("A2")), require("riddle.texts").key_saved)
  t.ok(io.open(path, "r"), "образец лёг в тестовый путь")
end

-- прогон страниц
function T.test_seal_run_logs_every_page_with_its_phrase()
  local Diary, dir = start("seal=A,B,A2,triangle,tiny")
  Diary:maybeStartTest()
  Diary:run(30 * 60 * 1000)
  local all = table.concat(log, "\n")
  t.eq(#lines("riddle: devtest seal start pages=5"), 1, all)
  t.eq(lines("riddle: devtest seal page A ->")[1], "riddle: devtest seal page A -> " .. PHRASE, all)
  t.eq(lines("riddle: devtest seal page B ->")[1], "riddle: devtest seal page B -> nil", all)
  t.eq(lines("riddle: devtest seal page A2 ->")[1], "riddle: devtest seal page A2 -> " .. PHRASE, all)
  t.eq(lines("riddle: devtest seal page triangle ->")[1], "riddle: devtest seal page triangle -> nil", all)
  t.eq(lines("riddle: devtest seal page tiny ->")[1], "riddle: devtest seal page tiny -> nil", all)
  t.eq(#lines("riddle: devtest seal done pages=5"), 1, all)
  t.eq(Diary.status_opened, 1, "треугольник открыл страницу состояния")
  t.eq(Diary.status, nil, "и режим закрыл её сам")
  t.eq(io.open(dir .. "/testmode", "r"), nil, "testmode одноразовый")
  local order = {}
  for _, l in ipairs(lines("riddle: devtest seal page ")) do order[#order + 1] = l:match("page (%S+) %->") end
  t.eq(table.concat(order, ","), "A,B,A2,triangle,tiny", "порядок — как в сценарии")
end

function T.test_phrase_is_cut_to_the_first_words()
  local Diary = start("seal=A")
  Diary:maybeStartTest()
  local reveal = Diary.revealAnswer
  Diary.revealAnswer = function(self, _, ...) return reveal(self, "один два три четыре пять шесть семь", ...) end
  Diary:run(10 * 60 * 1000)
  t.eq(lines("riddle: devtest seal page A ->")[1], "riddle: devtest seal page A -> один два три четыре пять")
end

function T.test_log_has_names_and_phrases_not_strokes()
  local Diary = start("seal=A,tiny")
  Diary:maybeStartTest()
  Diary:run(10 * 60 * 1000)
  t.ok(#lines("riddle: devtest seal page") == 2, table.concat(log, "\n"))
  for _, l in ipairs(lines("riddle: devtest seal")) do
    t.ok(not l:find("%d+,%d+"), "в строке нет координат: " .. l)
  end
end

function T.test_unknown_page_draws_nothing()
  local Diary = start("seal=A,oops")
  Diary:maybeStartTest()
  Diary:run(10 * 60 * 1000)
  t.eq(#lines("ERROR riddle: devtest seal unknown page oops"), 1, table.concat(log, "\n"))
  t.eq(#lines("riddle: devtest seal start"), 0)
  t.eq(#lines("riddle: devtest seal page"), 0, "ни одной страницы не нарисовано")
end

-- контроллер собирается раз за процесс: testmode, записанный после запуска, застаёт контроллер на ключе владельца —
-- режим «задать ключ» писал бы его файл
function T.test_controller_on_the_owners_key_draws_nothing()
  local Diary = start("seal=A,A2", seal.KEY_PATH)
  Diary:maybeStartTest()
  Diary:run(30 * 60 * 1000)
  t.eq(Diary.fed, 0, "ни одного события пера")
  t.eq(#lines("ERROR riddle: devtest seal: контроллер на ключе владельца"), 1, table.concat(log, "\n"))
  t.eq(#lines("riddle: devtest seal start"), 0)
end

function T.test_no_controller_draws_nothing()
  local Diary = start("seal=A")
  Diary.controller = nil
  Diary:maybeStartTest()
  Diary:run(30 * 60 * 1000)
  t.eq(Diary.fed, 0)
  t.eq(#lines("ERROR riddle: devtest seal: контроллер на ключе владельца"), 1)
end

function T.test_controller_on_the_test_key_runs()
  local Diary = start("seal=A", app.TEST_KEY_PATH)
  Diary:maybeStartTest()
  Diary:run(30 * 60 * 1000)
  t.ok(Diary.fed > 0, "перо рисовало")
  t.eq(#lines("riddle: devtest seal done pages=1"), 1, table.concat(log, "\n"))
  t.eq(#lines("ERROR"), 0)
end

function T.test_sleep_aborts_the_run()
  local Diary = start("seal=A,B,A")
  Diary:maybeStartTest()
  Diary:run(10 * 1000)
  Diary.slept = 1
  Diary:run(30 * 60 * 1000)
  t.eq(#lines("riddle: devtest seal aborted (sleep)"), 1, table.concat(log, "\n"))
  t.eq(#lines("riddle: devtest seal done"), 0)
end

-- seal= и feed= в одной строке: знак открывает печать, записи набора идут при открытой печати. Контроллер настоящий
-- (key_page, печать, on_page), файлы образца ключа — таблица: видно, к каким путям он обращался --------------------

local KNOWN = "МЕТКА-ЗНАНИЕ из Notion"

-- o: keys — файлы образцов { [путь] = текст }, rules — правила печати, answer_s — сколько идёт ответ модели, open —
-- печать открыта знаком A ещё до прогона
local function sealFeed(line, o)
  o = o or {}
  local env = { keys = o.keys or {}, paths = {}, asked = {}, sent = {} }
  local function wall() return 1000 + clock / 1000 end
  env.ctl = require("riddle.controller").new{
    cfg = { whose = "Том Реддл из «Методов рационального мышления»", seal = o.rules or stand.key() },
    key_path = app.test_key_path(line),
    load_key = function(path)
      env.paths[path] = true
      if not env.keys[path] then return nil, "absent" end
      return seal.decode(env.keys[path])
    end,
    write_key = function(path, text) env.paths[path] = true; env.keys[path] = text; return true end,
    memory = require("riddle.memory").open(os.tmpname()),
    knowledge_text = function() return KNOWN end,
    llm_call = function(messages)
      env.asked[#env.asked + 1] = require("dkjson").encode(messages):find("МЕТКА-ЗНАНИЕ", 1, true) ~= nil
      clock = clock + (o.answer_s or 2) * 1000
      return { read = "запись", reply = "ответ", needs_data = false }
    end,
    read_file = function(path)
      local f = assert(io.open(path, "rb"))
      local s = f:read("*a")
      f:close()
      env.sent[#env.sent + 1] = s
      return s
    end,
    b64 = function(s) return s end,
    remove = function() end,
    now = wall,
    lore_path = "/nonexistent/lore.md",
    file_mtime = function() return nil end,
    random = function() return 1 end,
    log = function(msg) log[#log + 1] = msg end,
  }
  local Diary, dir = start(line, nil, env.ctl)
  os.execute('mkdir -p "' .. dir .. '/devsamples/notion" "' .. dir .. '/samples"')
  for i = 1, 5 do
    local f = io.open(string.format("%s/devsamples/notion/%02d.png", dir, i), "wb"); f:write("N" .. i); f:close()
  end
  env.Diary = Diary
  if o.open then
    env.ctl:key_page(fig("A"))
    t.eq(env.ctl.seal_open, true, "печать открыта до прогона")
  end
  Diary:maybeStartTest()
  Diary:run(60 * 60 * 1000)
  env.all = table.concat(log, "\n")
  return env
end

local LINE = "seal=A,A2 feed=5 set=notion"

-- образец уже записан прошлым прогоном — знаком name
local function saved(name)
  return { [app.TEST_KEY_PATH] = seal.encode({ fig(name), fig(name) }) }
end

local function all_known(env, n)
  t.eq(#env.asked, n, env.all)
  for i, known in ipairs(env.asked) do t.eq(known, true, "запись " .. i .. " ушла модели со знанием") end
end

function T.test_seal_and_feed_open_the_seal_then_feed_the_set()
  local env = sealFeed(LINE)
  all_known(env, 5)
  t.eq(table.concat(env.sent, ","), "N1,N2,N3,N4,N5", "образцы набора по порядку")
  t.eq(#lines("riddle: seal opened by key") + #lines("riddle: seal key saved"), 2, env.all)
  t.eq(#lines("ms, seal open,"), 5, env.all)
  t.eq(#lines("riddle: needs_data="), 0, "строка закрытой печати не пишется")
  t.eq(#lines("riddle: FEED done 5 requests"), 1, env.all)
  t.eq(#lines("ERROR"), 0, env.all)
end

-- один seal=, без feed=: на открытой печати прогон не кончается — рисуются все страницы списка
function T.test_seal_alone_draws_every_page_whatever_the_seal()
  local env = sealFeed("seal=A,A2,B,A", { keys = saved("A") })
  local order = {}
  for _, l in ipairs(lines("riddle: devtest seal page ")) do order[#order + 1] = l:match("page (%S+) %->") end
  t.eq(table.concat(order, ","), "A,A2,B,A", env.all)
  t.eq(#lines("riddle: devtest seal done pages=4"), 1, env.all)
  t.eq(#lines("riddle: seal opened by key"), 2, "первая A открыла, A2 закрыла, последняя A открыла")
  t.eq(#env.asked, 0, "записей нет")
  t.eq(#lines("riddle: FEED"), 0, env.all)
end

-- второй прогон: образец с прошлого раза есть, первый же знак открывает. Второй закрыл бы её обратно — не рисуется
function T.test_seal_and_feed_again_with_the_saved_key()
  local env = sealFeed(LINE, { keys = saved("A") })
  all_known(env, 5)
  t.eq(#lines("riddle: devtest seal page "), 1, env.all)
end

function T.test_seal_and_feed_close_the_seal_in_the_end()
  local env = sealFeed(LINE) -- правила on_sleep нет: сон в конце подачи печать не закрыл бы
  t.eq(env.ctl.seal_open, false, env.all)
  t.eq(#lines("riddle: seal closed by key"), 1, env.all)
end

-- правило on_sleep: печать закрыл уже сон в конце подачи — знак после него открыл бы её снова
function T.test_seal_closed_by_the_last_sleep_is_not_opened_again_by_the_sign()
  local env = sealFeed(LINE, { keys = saved("A"), rules = stand.rules({ key = true, on_sleep = true }) })
  all_known(env, 5)
  t.eq(env.ctl.seal_open, false, env.all)
  t.eq(#lines("riddle: seal opened by key"), 1, env.all)
  t.eq(#lines("riddle: seal closed by sleep"), 1, env.all)
  t.eq(#lines("riddle: seal closed by key"), 0, env.all)
end

function T.test_seal_and_feed_leave_the_owners_key_alone()
  local env = sealFeed(LINE, { keys = { [seal.KEY_PATH] = "ключ владельца" } })
  all_known(env, 5)
  t.eq(env.paths[seal.KEY_PATH], nil, "не прочитан и не записан")
  t.eq(env.keys[seal.KEY_PATH], "ключ владельца")
  t.ok(env.keys[app.TEST_KEY_PATH], "образец лёг в тестовый путь")
end

-- testmode записан после запуска: контроллер на ключе владельца — ни знака, ни записей
function T.test_seal_and_feed_on_the_owners_key_do_nothing()
  local got = {}
  local ctl = { key_path = seal.KEY_PATH, on_sleep = function() end, on_page = function(_, p) got[#got + 1] = p end }
  local dir = tmpdir()
  os.execute('mkdir -p "' .. dir .. '/devsamples/notion" "' .. dir .. '/samples"')
  for _, p in ipairs({ "/testmode", "/devsamples/notion/1.png" }) do
    local f = io.open(dir .. p, "w"); f:write(LINE); f:close()
  end
  local Diary = newDiary(dir, nil, ctl)
  Diary:maybeStartTest()
  Diary:run(30 * 60 * 1000)
  t.eq(Diary.fed, 0)
  t.eq(#got, 0)
  t.eq(#lines("ERROR riddle: devtest seal: контроллер на ключе владельца"), 1, table.concat(log, "\n"))
end

-- самое короткое правило простоя (1 минута) и самый долгий ответ синхронного пути (app.BUDGET_S): отсчёт идёт от
-- каждой отвеченной записи, пяти записей с обычной паузой хватает
function T.test_seal_stays_open_for_five_slow_answers_under_the_shortest_rule()
  local env = sealFeed(LINE, { rules = stand.rules({ key = true, minutes = 1 }), answer_s = app.BUDGET_S })
  all_known(env, 5)
  t.eq(#lines("riddle: FEED done 5 requests"), 1, env.all)
end

-- печать закрылась посреди подачи: остаток не подаётся и печать не продлевается
function T.test_feed_stops_when_the_seal_closes()
  local env = sealFeed(LINE .. " gap=90", { rules = stand.rules({ key = true, minutes = 1 }) })
  all_known(env, 1)
  t.eq(#lines("ERROR riddle: FEED stopped at 2/5: seal closed"), 1, env.all)
  t.eq(#lines("riddle: FEED done"), 0, env.all)
end

-- прошлый прогон оборвался и оставил печать открытой, новый testmode подан без перезапуска процесса: знаки не рисуются
-- (первый закрыл бы её), но закрытие по простою подача видит так же
function T.test_feed_stops_when_a_seal_left_open_closes()
  local env = sealFeed(LINE .. " gap=90", { open = true, keys = saved("A"),
    rules = stand.rules({ key = true, minutes = 1 }) })
  t.eq(env.Diary.fed, 0, "ни одного события пера")
  all_known(env, 1)
  t.eq(#lines("ERROR riddle: FEED stopped at 2/5: seal closed"), 1, env.all)
  t.eq(#lines("riddle: FEED done"), 0, env.all)
end

-- и голый feed=: начат при открытой печати — при закрытой не продолжается
function T.test_plain_feed_under_an_open_seal_stops_when_it_closes()
  local env = sealFeed("feed=5 set=notion gap=90", { open = true, keys = { [seal.KEY_PATH] = saved("A")[app.TEST_KEY_PATH] },
    rules = stand.rules({ key = true, minutes = 1 }) })
  all_known(env, 1)
  t.eq(#lines("ERROR riddle: FEED stopped at 2/5: seal closed"), 1, env.all)
end

-- последнее слово строки FEED done — печать, какой её оставил прогон
function T.test_feed_done_names_the_state_of_the_seal()
  local owners = { [seal.KEY_PATH] = saved("A")[app.TEST_KEY_PATH] }
  local sleeps = stand.rules({ key = true, on_sleep = true })
  for _, c in ipairs({
    { "locked", LINE, {}, "закрыта тем же знаком" },
    { "open", LINE, { open = true, keys = saved("A") }, "открыта до прогона — и осталась" },
    { "open", LINE, { rules = stand.none() }, "печати нет" },
    { "locked", "feed=5 set=notion", { keys = owners }, "закрыта всё время" },
    { "open", "feed=5 set=notion", { open = true, keys = owners }, "без правила on_sleep сон её не закрыл" },
    { "locked", "feed=5 set=notion", { open = true, keys = owners, rules = sleeps }, "закрыта сном" },
  }) do
    local env = sealFeed(c[2], c[3])
    local done = lines("riddle: FEED done 5 requests")
    t.eq(#done, 1, c[4] .. "\n" .. env.all)
    t.eq(done[1]:match(", seal (%w+)$"), c[1], c[4])
    t.eq(env.ctl.seal_open, c[1] == "open", c[4] .. ": и на деле")
  end
end

-- печать не открылась (в тестовом пути — образец другого знака): записи не подаются, в логе — что делать
function T.test_seal_that_did_not_open_feeds_nothing()
  local env = sealFeed(LINE, { keys = saved("B") })
  t.eq(#env.asked, 0)
  t.eq(env.ctl.seal_open, false)
  t.eq(#lines("ERROR riddle: devtest seal+feed: seal did not open"), 1, env.all)
  t.ok(env.all:find(app.TEST_KEY_PATH, 1, true), "назван файл образца")
end

-- печати нет в конфиге: данные открыты, знак был бы сообщением модели — не рисуется
function T.test_seal_and_feed_without_a_seal_just_feed()
  local env = sealFeed(LINE, { rules = stand.none() })
  t.eq(env.Diary.fed, 0)
  all_known(env, 5)
end

-- кривая строка: отказ в лог до первого штриха
function T.test_bad_seal_and_feed_lines_draw_and_feed_nothing()
  for line, why in pairs({
    ["seal=A,A2 feed=5"] = "set=",
    ["seal=A,A2 feed=5 set=../x"] = "set=",
    ["seal=A,A2 feed=5 set=nope"] = "nope",
    ["seal=A,A2 feed= set=notion"] = "feed=",
    ["seal= feed=5 set=notion"] = "seal=",
    ["feed=5 set=notion seal=A,A2"] = "before",
    ["seal=A,oops feed=5 set=notion"] = "oops",
  }) do
    local env = sealFeed(line)
    t.eq(env.Diary.fed, 0, line .. ": ни одного события пера")
    t.eq(#env.asked, 0, line .. ": ни одной записи")
    local err = lines("ERROR riddle: devtest seal")
    t.eq(#err, 1, line .. "\n" .. env.all)
    t.ok(err[1]:find(why, 1, true), line .. ": " .. err[1])
  end
end

t.run(T)
