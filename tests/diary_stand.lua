-- Стенд виджета дневника (перенесён из tests/status_page_spec.lua, план 2026-12-03-signs-v2, Task 3): заглушки
-- KOReader, часы, поддельный runner, контроллер настоящий на поддельных deps, холст с журналом текстов и обновлений.
-- Состояние стенда — поля модуля: S.clock (часы, можно двигать), S.timeline (отложенные задачи), S.LOG (лог).
-- Модуль один на процесс spec-файла: diary() сбрасывает часы, очередь и лог.
require("sqlite_shim") -- riddle.sync тянет хранилище
local stand = require("seal_stand")
local controller = require("riddle.controller")

local S = { clock = 0, timeline = {}, LOG = {} }

local function stub(name, mod) package.preload[name] = function() return mod end end

local nop = function() end
local bb_stub = { fill = nop, free = nop, paintRect = nop }
S.nop, S.bb_stub = nop, bb_stub
stub("ffi/blitbuffer", { COLOR_WHITE = 0xFF, COLOR_BLACK = 0, TYPE_BB8 = 1, new = function() return bb_stub end })
stub("device", { isKindle = function() return false end, screen = {} })
stub("ffi/freetype", {})
stub("ui/geometry", { new = function(_, o) return o end })
stub("ui/rendertext", {
  getGlyph = function() return { ax = 10, l = 0, t = 0, bb = { getWidth = function() return 0 end, getHeight = function() return 0 end } } end,
})
stub("ui/uimanager", {
  scheduleIn = function(_, s, fn) S.timeline[#S.timeline + 1] = { at = S.clock + s, fn = fn } end,
  unschedule = function(_, fn)
    for i = #S.timeline, 1, -1 do if S.timeline[i].fn == fn then table.remove(S.timeline, i) end end
  end,
  nextTick = function(self, fn) self:scheduleIn(0, fn) end,
  setDirty = nop, close = nop,
})
stub("ui/widget/widget", { extend = function(_, o) return o end })
stub("logger", {
  info = function(...)
    local parts = {}
    for i = 1, select("#", ...) do parts[#parts + 1] = tostring((select(i, ...))) end
    S.LOG[#S.LOG + 1] = table.concat(parts, " ")
  end,
  warn = nop, err = nop, dbg = nop,
})
stub("ui/time", { monotonic = function() return S.clock end, to_ms = function(x) return x * 1000 end,
                  to_us = function(x) return x * 1e6 end, to_s = function(x) return x end })
stub("libs/libkoreader-lfs", { attributes = nop, dir = nop, mkdir = nop })

local Diary = require("riddle_diarywidget")
S.Diary = Diary
-- образцы знаков v2 (план 2026-12-03-signs-v2): книга виджета в стенде — все знаки обучены
local SS = require("fixtures.sign_samples")
local SIGN_BOOK = SS.book()

function S.run(s)
  local stop = S.clock + s
  while true do
    local k
    for i, task in ipairs(S.timeline) do
      if task.at <= stop and (not k or task.at < S.timeline[k].at) then k = i end
    end
    if not k then break end
    local task = table.remove(S.timeline, k)
    S.clock = task.at
    task.fn()
  end
  S.clock = stop
end

function S.count(needle)
  local n = 0
  for _, line in ipairs(S.LOG) do if line:find(needle, 1, true) then n = n + 1 end end
  return n
end

function S.fake_runner()
  local r = { started = 0, cancels = {}, jobs = {} }
  function r:start(kind, fn, opts)
    self.started = self.started + 1
    self.cur = { kind = kind, fn = fn, opts = opts }
    self.jobs[#self.jobs + 1] = self.cur
    return true
  end
  function r:busy() return self.cur and self.cur.kind or nil end
  function r:cancel(kind)
    self.cancels[#self.cancels + 1] = kind or "*"
    if self.cur and (not kind or self.cur.kind == kind) then self.cur = nil end
  end
  function r:done(payload, err, i)
    local job = self.jobs[i or #self.jobs]
    if self.cur == job then self.cur = nil end
    job.opts.on_done(payload, err)
  end
  return r
end

-- extra — свои deps поверх стенда (образец ключа: load_key, write_key)
function S.ctl(extra)
  local deps = {
    cfg = { seal = stand.key() },
    memory = nil,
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
  for k, v in pairs(extra or {}) do deps[k] = v end
  return controller.new(deps)
end

function S.reply(read, text) return { result = { read = read, reply = text } } end

-- здоровое устройство: все источники отвечают, поломок нет
S.NOW = 1763500000
function S.healthy()
  local NOW = S.NOW
  return {
    read = function(path)
      if path == "/proc/net/tcp" then
        return "  sl  local_address rem_address   st\n   0: 00000000:08AE 00000000:0000 0A 00000000:00000000\n"
      end
      if path == "/proc/meminfo" then return "MemFree: 25380 kB\nBuffers: 40272 kB\nCached: 100212 kB\n" end
      if path == "/proc/uptime" then return "2208707.90 285648.98" end
    end,
    build = function() return "21171e3" end,
    power = function() return { pct = 88, charging = false } end,
    net = function() return "up" end,
    wifi = function() return { essid = "home", ip = "192.0.2.220" } end,
    disk = function() return { free_kb = 784000, total_kb = 1360000 } end,
    sync_last = function() return { at = NOW - 60 } end,
    store = function() return { ok_at = NOW - 60, docs = 3, collections = 1 } end,
    now = function() return NOW end,
  }
end

-- подсветка устройства для знаков управления: уровень, шкала 25, журнал установок
function S.fake_light(level)
  local l = { level = level, max = 25, sets = {} }
  l.get = function() return l.level end
  l.set = function(n) l.sets[#l.sets + 1] = n; l.level = n end
  return l
end

-- виджет с холстом; печать закрыта; тексты страницы — в d.painted, обновления экрана — в d.pushes
function S.diary(extra)
  S.clock, S.timeline, S.LOG = 0, {}, {}
  Diary.map_kept = nil
  local d = setmetatable({
    canvas = bb_stub, tasks = {}, queue = {}, asks = {}, inflight = 0, strokes = {}, epoch = 0, w = 758, h = 1024,
    prompt = { rect = { x = 0, y = 0, w = 0, h = 0 } },
    face_answer = { ftsize = { getHeightAndAscender = function() return 52, 40 end } },
    stats = { frames = 0, frame_us = 0, frame_us_max = 0, sink_ticks = 0, sink_us = 0, sink_us_max = 0,
              ans_steps = 0, ans_us_max = 0, grey_px = 0, lost_ink = 0 },
    controller = S.ctl(extra),
    runner = S.fake_runner(),
    revealed = {},
  }, { __index = Diary })
  d.face_prompt = d.face_answer
  d.renderRegion = nop
  d.penNear = function() return false end
  d.countLostInk = function() return 0 end
  d.saveSample = function() return "/tmp/page.png" end
  d.revealAnswer = function(self, text, ...)
    self.revealed[#self.revealed + 1] = text
    return Diary.revealAnswer(self, text, ...)
  end
  d.responder = function(png, cb) d:respond(png, cb) end
  d.steps, d.invite = 0, 0
  d.answerStep = function() d.steps = d.steps + 1 end
  d.showInvitation = function() d.invite = d.invite + 1 end
  d.pushes, d.push_rects = {}, {}
  d.push = function(_, x, y, w, h, mode)
    d.pushes[#d.pushes + 1] = mode
    d.push_rects[#d.push_rects + 1] = { x = x, y = y, w = w, h = h }
  end
  d.painted = {}
  d.paintText = function(_, text, top)
    d.painted[#d.painted + 1] = text
    return { x = 0, y = top, w = 100, h = 40 }
  end
  d.paintTexts = function(self, list)
    local out = {}
    for i, it in ipairs(list) do out[i] = self:paintText(it[1], it[2], it[3]) end
    return out
  end
  d.statusSources = function() return S.healthy() end
  local night = { on = false, toggles = 0 }
  night.get = function() return night.on end
  night.toggle = function() night.toggles = night.toggles + 1; night.on = not night.on end
  local wifi = { on = true, sets = {} }
  wifi.get = function() return wifi.on end
  wifi.set = function(v) wifi.sets[#wifi.sets + 1] = v end
  d.refreshes = 0
  d.dev = { light = S.fake_light(5), night = night, wifi = wifi, refresh = function() d.refreshes = d.refreshes + 1 end }
  d.controlSources = function() return d.dev end
  d.controller.seal.open = false
  d.book = SIGN_BOOK
  return d
end

-- рисунок фикстуры (список штрихов { p = }) чернилами, уже растворёнными: очередь страницы не ждёт их
function S.dissolved(strokes)
  local out = {}
  for i, st in ipairs(strokes) do out[i] = { p = st.p, lvl = Diary.CFG.dissolve.steps } end
  return out
end

function S.strokes_of(F, name) return S.dissolved(F[name]) end

-- печать по своим правилам raw (config.parse_seal), ключ — буква «а» фикстуры треугольника; страница-ключ открыла её.
-- Часы контроллера — часы стенда плюс S.slept (сон уводит их вперёд, таймеры во сне не идут)
function S.sealed(raw)
  local TF = require("fixtures.triangle_strokes")
  S.slept = 0
  local d = S.diary({ cfg = { seal = stand.rules(raw) }, load_key = function() return { TF.letter_a, TF.letter_a } end,
                      now = function() return 1000 + math.floor(S.clock) + S.slept end })
  S.page_done(d, S.strokes_of(TF, "letter_a"))
  assert(d.controller.seal_open, "ключ открыл печать")
  return d
end

function S.page_done(d, strokes)
  d.page = { strokes = strokes or {}, ink = { 10, 200, 100, 260 } }
  d:onPageDone()
end

-- задачи раннера этого вида (проба модели страницы — "probe")
function S.jobs_of(d, kind)
  local n = 0
  for _, job in ipairs(d.runner.jobs) do if job.kind == kind then n = n + 1 end end
  return n
end

-- задачи раннера, кроме пробы модели: ответ, хвост, синхронизация
function S.not_probe(d) return #d.runner.jobs - S.jobs_of(d, "probe") end

function S.painted(d, text)
  for _, s in ipairs(d.painted) do if s == text then return true end end
  return false
end

function S.painted_prefix(d, prefix)
  for _, s in ipairs(d.painted) do if s:sub(1, #prefix) == prefix then return true end end
  return false
end

function S.tmpdir()
  local h = io.popen("mktemp -d")
  local dir = h:read("*l")
  h:close()
  return dir
end

function S.files(dir)
  local out = {}
  local h = io.popen('ls "' .. dir .. '"')
  for name in h:lines() do out[#out + 1] = name end
  h:close()
  return out
end

return S
