-- devtest "cycles=N exit=1 reopen=S": после выхода жестом дневник открывается снова через S секунд в том же процессе
-- KOReader — так приёмка проверяет ветку демона Trove `stop; daemon` (открытие раньше конца stop). Открывает колбэк
-- плагина reopen (main.lua даёт его только при devmode). Виджет здесь — двойник: exit закрывает его, как настоящий.
local t = require("t")

local clock = 0 -- с
local log = {}
local jobs = {} -- таймеры UIManager на виртуальных часах
local function stub(name, mod) package.preload[name] = function() return mod end end
stub("device", { screen = { shot = function() end } })
stub("ui/uimanager", { scheduleIn = function(_, delay, fn) jobs[#jobs + 1] = { at = clock + delay, fn = fn } end })
stub("logger", {
  info = function(...) log[#log + 1] = table.concat({ ... }, " ") end,
  warn = function(...) log[#log + 1] = "WARN " .. table.concat({ ... }, " ") end,
})
stub("ui/time", { monotonic = function() return clock end })
stub("libs/libkoreader-lfs", {})

local devtest = require("riddle.devtest")

-- проходит таймеры до limit секунд по порядку
local function run(limit)
  while true do
    local best
    for _, j in ipairs(jobs) do
      if not j.done and (not best or j.at < best.at) then best = j end
    end
    if not best or best.at > limit then return end
    best.done, clock = true, best.at
    best.fn()
  end
end

-- двойник виджета после прогона cycles=: остался testFinish; exit — как у виджета (закрыть, on_exit)
local function diary(reopen_s, with_reopen)
  clock, log, jobs = 0, {}, {}
  local Diary = { w = 600, closed = 0, opened = 0, exits = 0 }
  Diary.gd = { feedEvent = function() end }
  function Diary:exit()
    Diary.closed = Diary.closed + 1
    if self.on_exit then self.on_exit() end
  end
  devtest.install(Diary, { rssKB = function() return 0 end, RIDDLE_DIR = os.tmpname() })
  local d = setmetatable({
    test = { n = 1, answers = 1, exit = true, reopen = reopen_s, shot_dir = "/nowhere" },
    on_exit = function() Diary.exits = Diary.exits + 1 end,
    reopen = with_reopen and function() Diary.opened = Diary.opened + 1 end or nil,
  }, { __index = Diary })
  return d, Diary
end

local T = {}

function T.test_parse_reopen_needs_exit()
  t.eq(devtest.parseReopen("cycles=3 exit=1 reopen=7"), 7)
  t.eq(devtest.parseReopen("cycles=3 reopen=7"), nil, "без выхода жестом открывать нечего")
  t.eq(devtest.parseReopen("cycles=3 exit=1"), nil)
end

function T.test_exit_after_the_run_opens_the_diary_again_after_s_seconds()
  local d, Diary = diary(7, true)
  d:testFinish()
  d:exit() -- угол: удержание 3 с, затем жест выхода
  t.eq(Diary.closed, 1); t.eq(Diary.exits, 1, "демон гасится как при живом выходе")
  run(6.9)
  t.eq(Diary.opened, 0, "раньше срока не открывается")
  run(7)
  t.eq(Diary.opened, 1)
  local all = "\n" .. table.concat(log, "\n") .. "\n"
  t.ok(all:find("\nriddle: TEST reopen in 7 s\n", 1, true), all)
  t.ok(all:find("\nriddle: TEST reopen\n", 1, true), all)
  run(60)
  t.eq(Diary.opened, 1, "один раз")
end

-- живой выход без reopen= и выход при reopen= без колбэка плагина (нет devmode) дневник не открывают
function T.test_no_reopen_without_the_key_or_the_callback()
  for _, case in ipairs({ { nil, true }, { 7, false } }) do
    local d, Diary = diary(case[1], case[2])
    d:testFinish()
    d:exit()
    run(60)
    t.eq(Diary.opened, 0)
    t.eq(Diary.closed, 1)
  end
end

-- выход жестом без прогона devtest (владелец сам) — тоже без открытия
function T.test_plain_exit_does_not_reopen()
  local d, Diary = diary(7, true)
  d.test = nil
  d:exit()
  run(60)
  t.eq(Diary.opened, 0)
end

t.run(T)
