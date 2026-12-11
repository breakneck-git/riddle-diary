-- Демон Trove из дневника (riddle.trove_daemon): когда его поднять и погасить. Команды — только фоновые, поэтому их
-- порядок держит сама команда: последние тесты гоняют её настоящей оболочкой на подделке run.sh.
local t = require("t")
local daemon = require("riddle.trove_daemon")

local T = {}

local now, execs, log, script, D

local function fresh()
  now, execs, log, script = 1000, {}, {}, true
  D = daemon.new{
    exec = function(cmd) execs[#execs + 1] = cmd end,
    exists = function(path) return script and path == daemon.SCRIPT end,
    clock = function() return now end,
    log = function(line) log[#log + 1] = line end,
  }
end

-- место вызова run.sh в команде | nil
local function call(cmd, mode) return (cmd:find("sh " .. daemon.SCRIPT .. " " .. mode, 1, true)) end

function T.test_open_starts_in_background()
  fresh()
  D:ensure("open")
  t.eq(#execs, 1)
  t.ok(call(execs[1], "daemon") and execs[1]:match("&%s*$"), execs[1])
  t.eq(call(execs[1], "stop"), nil)
  t.ok(execs[1]:find("</dev/null >" .. daemon.OUT .. " 2>&1 &", 1, true), execs[1])
  t.eq(log[1], "riddle: trove daemon check (open) in 0 ms")
end

function T.test_idle_once_a_minute()
  fresh()
  D:ensure("open"); D:ensure("idle")
  t.eq(#execs, 1)
  now = now + 59
  D:ensure("idle")
  t.eq(#execs, 1)
  now = now + 1
  D:ensure("idle")
  t.eq(#execs, 2)
end

-- пробуждение и открытие минуты не ждут
function T.test_resume_and_open_are_not_paced()
  fresh()
  D:ensure("idle"); D:ensure("resume"); D:ensure("open")
  t.eq(#execs, 3)
end

-- stop ещё идёт: один daemon ответил бы «already running» про уходящий процесс
function T.test_open_right_after_exit_waits_for_the_old_one()
  fresh()
  D:ensure("open"); D:stop()
  now = now + 10
  D:ensure("open")
  t.eq(#execs, 3)
  local stop_at, start_at = call(execs[3], "stop"), call(execs[3], "daemon")
  t.ok(stop_at and start_at and stop_at < start_at, execs[3])
  -- подъём уже заказан: следующая проверка нового демона не гасит
  now = now + 5
  D:ensure("resume")
  t.eq(call(execs[4], "stop"), nil, execs[4])
end

function T.test_open_long_after_exit_only_starts()
  fresh()
  D:stop()
  now = now + daemon.STOP_S
  D:ensure("open")
  t.eq(call(execs[2], "stop"), nil, execs[2])
end

function T.test_stop()
  fresh()
  D:stop()
  t.eq(#execs, 1)
  t.ok(call(execs[1], "stop") and execs[1]:match("&%s*$"), execs[1])
  t.eq(call(execs[1], "daemon"), nil)
  t.eq(log[1], "riddle: trove daemon stop")
end

function T.test_no_script_no_exec()
  fresh()
  script = false
  D:ensure("open"); D:ensure("idle"); D:ensure("resume"); D:stop()
  t.eq(#execs, 0)
  t.eq(#log, 0)
end

-- настоящая оболочка: run.sh — подделка, которая пишет начало и конец каждого вызова и тянет его TAKES секунд
local TAKES = 0.3

-- f(D, slurp, log) с настоящим os.execute; slurp() — журнал вызовов, "stop< stop> " — начат и закончен
local function with_shell(f)
  local saved = { daemon.SCRIPT, daemon.OUT }
  local base = os.tmpname()
  daemon.SCRIPT, daemon.OUT = base .. ".sh", base .. ".log"
  local calls = base .. ".calls"
  local h = assert(io.open(daemon.SCRIPT, "w"))
  h:write("printf '%s< ' \"$1\" >>", calls, "\nsleep ", TAKES, "\nprintf '%s> ' \"$1\" >>", calls, "\n")
  h:close()
  local D2 = daemon.new{ exec = os.execute, clock = function() return 1000 end, log = function() end,
    exists = function(path) local x = io.open(path) if x then x:close() end return x ~= nil end }
  local function slurp()
    local x = io.open(calls)
    local s = x and x:read("*a") or ""
    if x then x:close() end
    return s
  end
  local ok, err = pcall(f, D2, slurp, base)
  os.execute("rm -f " .. base .. " " .. base .. ".*")
  daemon.SCRIPT, daemon.OUT = saved[1], saved[2]
  if not ok then error(err, 0) end
end

-- ждёт, пока журнал станет want (или 10 с) -> журнал
local function settled(slurp, want)
  for _ = 1, 100 do
    if slurp() == want then break end
    os.execute("sleep 0.1")
  end
  return slurp()
end

-- вышел сразу после открытия: stop раньше конца daemon нашёл бы «not running», и демон остался бы жить. И наоборот
function T.test_commands_run_one_after_another()
  with_shell(function(D2, slurp)
    D2:ensure("open"); D2:stop(); D2:ensure("open"); D2:stop()
    local want = "daemon< daemon> stop< stop> stop< stop> daemon< daemon> stop< stop> "
    t.eq(settled(slurp, want), want)
  end)
end

-- событие пробуждения приходит каждому экземпляру плагина: два daemon разом подняли бы два процесса
function T.test_two_resumes_do_not_start_together()
  with_shell(function(D2, slurp)
    D2:ensure("resume"); D2:ensure("resume")
    local want = "daemon< daemon> daemon< daemon> "
    t.eq(settled(slurp, want), want)
  end)
end

function T.test_exec_does_not_wait_and_leaves_no_marks()
  with_shell(function(D2, slurp, base)
    D2:ensure("open"); D2:ensure("resume")
    t.ok(not slurp():find(">", 1, true), "вернулись раньше конца первой команды: " .. slurp())
    settled(slurp, "daemon< daemon> daemon< daemon> ")
    os.execute("sleep 0.3")
    local p = assert(io.popen("ls " .. base .. "*"))
    local names = p:read("*a"):gsub(base:gsub("%p", "%%%0"), ""):gsub("%s+", " ")
    p:close()
    t.eq(names, " .calls .log .sh ", "меток очереди не осталось")
  end)
end

t.run(T)
