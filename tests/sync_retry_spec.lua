-- Синхронизация, отменённая пером, перезапускается сама, когда перо затихло (Kindle 2026-12-03: sync start (stale),
-- через секунду worker sync cancelled — и до следующего сна ничего). Настоящие main.lua, виджет и riddle.worker;
-- подделаны KOReader, часы, fork/pipe (sys) и хранилище Notion.
local t = require("t")
local stand = require("seal_stand")
local controller = require("riddle.controller")
local TF = require("fixtures.triangle_strokes")
local json = require("dkjson")

local clock, timeline, LOG = 0, {}, {}
local nop = function() end

local function stub(name, mod) package.preload[name] = function() return mod end end

local function log(...)
  local parts = {}
  for i = 1, select("#", ...) do parts[#parts + 1] = tostring((select(i, ...))) end
  LOG[#LOG + 1] = table.concat(parts, " ")
end

local UIManager = {
  scheduleIn = function(_, s, fn) timeline[#timeline + 1] = { at = clock + s, fn = fn } end,
  unschedule = function(_, fn)
    for i = #timeline, 1, -1 do if timeline[i].fn == fn then table.remove(timeline, i) end end
  end,
  nextTick = function(self, fn) self:scheduleIn(0, fn) end,
  show = nop, setDirty = nop,
}

local bb_stub = { fill = nop, free = nop, paintRect = nop }
stub("ffi/blitbuffer", { COLOR_WHITE = 0xFF, COLOR_BLACK = 0, TYPE_BB8 = 1, new = function() return bb_stub end })
stub("device", { isKindle = function() return false end, screen = {} })
stub("ffi/freetype", {})
stub("ui/geometry", { new = function(_, o) return o end })
stub("ui/rendertext", {
  getGlyph = function() return { ax = 10, l = 0, t = 0, bb = { getWidth = function() return 0 end, getHeight = function() return 0 end } } end,
})
stub("ui/uimanager", UIManager)
stub("ui/widget/widget", { extend = function(_, o) return o end })
stub("ui/widget/container/widgetcontainer", { extend = function(_, o) return o end })
stub("logger", { info = log, warn = log, err = log, dbg = nop })
stub("ui/time", { monotonic = function() return clock end, to_ms = function(x) return x * 1000 end,
                  to_us = function(x) return x * 1e6 end, to_s = function(x) return x end })
stub("libs/libkoreader-lfs", { attributes = nop, dir = nop })
stub("datastorage", {})
stub("luasettings", {})

local Diary = require("riddle_diarywidget")
local worker = require("riddle.worker")

local function run(s)
  local stop = clock + s
  while true do
    local k
    for i, task in ipairs(timeline) do
      if task.at <= stop and (not k or task.at < timeline[k].at) then k = i end
    end
    if not k then break end
    local task = table.remove(timeline, k)
    clock = task.at
    task.fn()
  end
  clock = stop
end

local function count(needle)
  local n = 0
  for _, line in ipairs(LOG) do if line:find(needle, 1, true) then n = n + 1 end end
  return n
end

-- fork/pipe: дочерний не форкается, его вывод задаёт тест (sys.reply); sys.killed — кого убил runner
local function fake_sys()
  local sys = { procs = {}, killed = {} }
  function sys.spawn()
    sys.procs[#sys.procs + 1] = { dead = false }
    return #sys.procs, #sys.procs
  end
  function sys.done(pid) return sys.procs[pid].dead end
  function sys.has_data(fd) return sys.procs[fd].out ~= nil end
  function sys.read_all(fd)
    local s = sys.procs[fd].out or ""
    sys.procs[fd].out = nil
    return s
  end
  function sys.kill(pid)
    local p = sys.procs[pid]
    if not p.dead then
      p.dead = true
      sys.killed[#sys.killed + 1] = pid
    end
  end
  function sys.reply(pid, payload)
    local p = sys.procs[pid]
    p.out, p.dead = json.encode({ ok = payload }), true
  end
  return sys
end

local function ctl()
  return controller.new{
    cfg = { seal = stand.key() },
    read_file = function() return "PNG" end,
    b64 = function(s) return "B64" .. s end,
    remove = nop,
    now = function() return 1000 end,
    random = function() return 1 end,
    log = nop,
    llm_call = function() error("синхронный путь не должен вызываться") end,
    remote_fn = function() return function() return {} end end,
    absorb = function(payload) return payload.result, payload.err end,
  }
end

-- виджет, каким его строит плагин (o — runner, on_idle, on_close …), без экрана: поля init руками
local function widget(o)
  local d = {
    canvas = bb_stub, tasks = {}, queue = {}, asks = {}, inflight = 0, strokes = {}, epoch = 0, w = 758, h = 1024,
    prompt = { rect = { x = 0, y = 0, w = 0, h = 0 } },
    face_answer = { ftsize = { getHeightAndAscender = function() return 52, 40 end } },
    face_prompt = { ftsize = { getHeightAndAscender = function() return 52, 40 end } },
    stats = { frames = 0, frame_us = 0, frame_us_max = 0, sink_ticks = 0, sink_us = 0, sink_us_max = 0,
              ans_steps = 0, ans_us_max = 0, grey_px = 0, lost_ink = 0 },
  }
  for k, v in pairs(o) do d[k] = v end
  d.controller = ctl()
  setmetatable(d, { __index = Diary })
  d.renderRegion, d.markDirty, d.answerStep, d.showInvitation = nop, nop, nop, nop
  d.penNear = function() return false end
  d.countLostInk = function() return 0 end
  d.saveSample = function() return "/tmp/page.png" end
  -- страница состояния: без экрана; из фактов устройства нужна только связь (остальные — «—»)
  d.push = nop
  d.paintText = function(_, _, top) return { x = 0, y = top, w = 100, h = 40 } end
  d.statusSources = function() return { net = function() return "up" end } end
  d.responder = function(png, cb) d:respond(png, cb) end
  return d
end

-- дневник открыт плагином; env.last_ok — метка удачного чтения Notion (os.time плагина = 100000)
local function open_diary(env)
  clock, timeline, LOG = 0, {}, {}
  Diary.map_kept = nil
  local sys = fake_sys()
  local d
  local stubs = {
    ["riddle.app"] = { new_controller = function() return { on_sleep = nop } end, hosts = function() return {} end },
    ["riddle.memory"] = { open = function() return {} end },
    ["riddle.llm"] = { providers = function() return {} end },
    ["riddle.http"] = {},
    ["riddle.config"] = { load = function() return { seal = { on = false }, notion_token = "tok" } end },
    ["riddle.worker"] = { koreader_sys = function() return sys end, new = worker.new, rss_kb = nop },
    ["riddle.knowledge"] = { PATH = "/mnt/us/riddle/knowledge.sqlite3", open = function()
      return { meta = function() return env.last_ok end, close = nop }
    end },
    ["riddle_diarywidget"] = { new = function(_, o) d = widget(o) return d end },
  }
  local saved = {}
  for name, mod in pairs(stubs) do saved[name], package.loaded[name] = package.loaded[name], mod end
  package.loaded["riddlediary/state"] = nil
  local chunk = assert(loadfile("plugin/riddlediary.koplugin/main.lua"))
  local fio = setmetatable({ open = function(path, mode)
    if path:find("^/mnt/us/") or path:find("^/proc/") then return nil, path .. ": No such file" end
    return io.open(path, mode)
  end }, { __index = io })
  local fos = setmetatable({ time = function() return 100000 end }, { __index = os })
  setfenv(chunk, setmetatable({ io = fio, os = fos }, { __index = _G }))
  local plugin = chunk()
  plugin:openDiary()
  -- плагин берёт модули и позже (maybeSync, startSync): подделки живут до следующего открытия
  return d, sys, plugin, saved
end

-- росчерк, не похожий ни на знак, ни на случайное касание
local function write(d)
  d:penDown(100, 300)
  d:penMove(220, 340)
  d:penMove(380, 330)
  d:penUp()
end

-- знак пером по точкам фикстуры; hold — сколько перо стоит на бумаге в конце штриха
local function draw(d, strokes, hold)
  for _, st in ipairs(strokes) do
    local p = st.p
    d:penDown(p[1], p[2])
    for i = 3, #p, 2 do d:penMove(p[i], p[i + 1]) end
    run(hold)
    d:penUp()
  end
end

-- дописать страницу и получить ответ модели; ответ остаётся на экране (последний ждёт касания)
local function answered(d, sys)
  for _ = 1, 20 do
    if d.runner:busy() == "answer" then break end
    run(0.5)
  end
  t.eq(d.runner:busy(), "answer", "ответ в дочернем: " .. table.concat(LOG, "\n"))
  sys.reply(#sys.procs, { result = { read = "кто ты", reply = "Я дневник" } })
  run(1)
end

local T = {}

function T.test_sync_cut_by_the_pen_restarts_once_the_pen_is_quiet()
  local d, sys = open_diary{ last_ok = 100000 - 3600 }
  t.eq(d.runner:busy(), "sync", "открытие: метке час — sync идёт")
  run(1)
  write(d)
  t.eq(d.runner:busy(), nil, "перо отменило sync")
  t.eq(sys.killed[1], 1)
  run(2)
  t.eq(d.runner:busy(), nil, "страница ещё пишется — sync не стартует")
  run(1)
  answered(d, sys)
  run(30)
  t.eq(d.answer and d.answer.phase, "hold", "ответ стоит и ждёт касания")
  t.eq(d.runner:busy(), "sync", "перо затихло — sync идёт снова: " .. table.concat(LOG, "\n"))
  t.eq(count("riddle: worker sync cancelled"), 1)
  t.eq(count("riddle: sync start (stale)"), 2)
end

function T.test_repeated_touches_give_one_sync_at_a_time()
  local d, sys = open_diary{ last_ok = nil }
  write(d)
  run(0.5)
  write(d)
  run(0.5)
  write(d)
  answered(d, sys)
  run(30)
  t.eq(count("riddle: sync start (stale)"), 2, "открытие и один повтор: " .. table.concat(LOG, "\n"))
  d.on_idle()
  d:maybeIdle()
  run(30)
  t.eq(count("riddle: sync start (stale)"), 2, "идущий sync повтор не дублирует")
  -- и повторный sync перо отменяет и повторяет так же
  write(d)
  t.eq(d.runner:busy(), nil)
  run(3)
  answered(d, sys)
  run(30)
  t.eq(count("riddle: sync start (stale)"), 3, table.concat(LOG, "\n"))
  t.eq(d.runner:busy(), "sync")
  sys.reply(#sys.procs, { seen = 1, updated = 0, deleted = 0, chars = 0, ms = 9 })
  run(120)
  t.eq(count("riddle: sync done"), 1)
  t.eq(count("riddle: sync start"), 3, "удачный sync никто не повторяет")
end

-- проверка stale — та же: пока перо писало, метка стала свежей — запускать нечего
function T.test_retry_keeps_the_stale_check()
  local env = { last_ok = 100000 - 3600 }
  local d, sys = open_diary(env)
  write(d)
  env.last_ok = 100000 - 600
  answered(d, sys)
  run(60)
  t.eq(count("riddle: sync start"), 1, table.concat(LOG, "\n"))
  t.eq(d.runner:busy(), nil)
end

-- страница ждёт ответа без дочернего (связи ещё нет) — это не затишье: ответ тут же вытеснил бы sync
function T.test_no_retry_while_a_page_waits_for_its_answer()
  local d = open_diary{ last_ok = nil }
  local reply
  d.responder = function(_, cb) reply = cb end
  write(d)
  run(30)
  t.ok(reply, "страница ушла")
  t.eq(count("riddle: sync start"), 1, "ответ в пути — sync ждёт")
  reply("поздний ответ")
  run(30)
  t.eq(count("riddle: sync start"), 2, table.concat(LOG, "\n"))
end

-- стирание страницы (сон, карта, страница состояния) повтор не теряет
function T.test_retry_survives_a_wiped_page()
  local d = open_diary{ last_ok = nil }
  write(d)
  d:onSuspend()
  d:onResume()
  run(10)
  t.eq(d.runner:busy(), "sync", table.concat(LOG, "\n"))
  t.eq(count("riddle: sync start (stale)"), 2)
end

-- треугольник при идущем sync: пока тают его чернила, он стоит в очереди — это не затишье (ревью a86cea1: повтор
-- занимал runner раньше страницы состояния, и проба модели пропускалась). Попадёт ли опрос затишья в это окно, зависит
-- от того, когда перо поднято: перебран весь период опроса
function T.test_triangle_during_sync_probes_first_and_syncs_after()
  for tenth = 0, 14 do
    local d, sys = open_diary{ last_ok = nil }
    run(1)
    draw(d, TF.equilateral, tenth / 10)
    for _ = 1, 100 do
      if d.status then break end
      run(0.5)
    end
    local at = "перо поднято через " .. tenth / 10 .. " с: " .. table.concat(LOG, "\n")
    t.ok(d.status, at)
    t.eq(count("riddle: probe skipped"), 0, at)
    t.eq(d.runner:busy(), "probe", at)
    sys.reply(#sys.procs, { result = "ok" })
    run(10)
    t.eq(count("riddle: probe done"), 1, at)
    t.eq(count("riddle: sync start"), 1, "пока страница открыта, sync ждёт; " .. at)
    d:penDown(300, 500) -- касание закрывает страницу
    d:penUp()
    run(10)
    t.eq(d.status, nil, at)
    t.eq(d.runner:busy(), "sync", "страница закрыта — sync идёт; " .. at)
    t.eq(count("riddle: sync start (stale)"), 2, at)
  end
end

-- перо отменяет второй sync (по сну), пока ожидание после первой отмены ещё висит: ожидание остаётся одно, и после
-- неудачного повтора никто не запускает sync ещё раз
function T.test_second_cut_while_waiting_leaves_one_wait()
  local d, sys, plugin = open_diary{ last_ok = nil }
  write(d)
  d:onSuspend()
  plugin:onSuspend()
  t.eq(count("riddle: sync start (suspend)"), 1, table.concat(LOG, "\n"))
  d:onResume()
  write(d)
  t.eq(count("riddle: worker sync cancelled"), 2)
  answered(d, sys)
  run(30)
  t.eq(count("riddle: sync start (stale)"), 2, table.concat(LOG, "\n"))
  sys.reply(#sys.procs, { seen = 0, updated = 0, err = "offline" })
  run(60)
  t.eq(count("riddle: sync stopped: offline"), 1)
  t.eq(count("riddle: sync start (stale)"), 2, "второго ожидания нет: " .. table.concat(LOG, "\n"))
end

-- закрытый дневник повтор не запускает
function T.test_closed_diary_does_not_retry()
  local d = open_diary{ last_ok = nil }
  write(d)
  d:onCloseWidget()
  run(30)
  t.eq(count("riddle: sync start"), 1, table.concat(LOG, "\n"))
end

t.run(T)
