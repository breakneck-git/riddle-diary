-- Демон Trove на Kindle: дневник поднимает его при открытии и гасит при выходе жестом. Управляет им run.sh форка
-- (trove-kindle, kindle/run.sh): `daemon` при живом демоне сразу выходит, `stop` ждёт его конца до 40 с.
-- Поток интерфейса run.sh не ждёт: каждая команда уходит в фон. Итог проверки дневнику не нужен: демон не поднялся —
-- через CHECK_S его поднимет следующая (watch).
local daemon = {}

daemon.SCRIPT = "/mnt/us/trove-kindle/kindle/run.sh"
daemon.OUT = "/var/tmp/riddle-trove.log" -- что ответил run.sh на последнюю команду
daemon.CHECK_S = 60 -- открытый дневник проверяет демона раз в столько (watch)
daemon.STOP_S = 45 -- за это время stop кончается наверняка
local TURN_S = 2 * daemon.STOP_S -- дольше предыдущей команды не ждать: её могла убить нехватка памяти

local D = {}
D.__index = D

-- d: exec(cmd) (os.execute), exists(path), clock() -> монотонные секунды, log(строка)
function daemon.new(d)
  return setmetatable({ exec = d.exec, exists = d.exists, clock = d.clock, log = d.log, n = 0 }, D)
end

-- режимы run.sh подряд одной фоновой командой. Команды выполняются по очереди, в порядке вызова: run.sh сам от гонки
-- не защищён — stop раньше конца daemon отвечает «not running», и демон остаётся жить, а два daemon разом поднимают
-- два процесса. Очередь — файл-метка на команду: ставится до ухода в фон, снимается с её концом; следующая ждёт
-- метку предыдущей
-- Начало фоновой цепочки: закрыть всё, что оставил открытым KOReader (на Kindle fd 3 — /dev/kmsg, fd 11 — канал, который
-- держат koreader.sh и reader.lua), иначе демон держит их до конца. Номера — из /proc/self/fd (на Маке /dev/fd) самой
-- подоболочки. Двузначный номер старый busybox ash, как dash, читает словом и `>&-`: `exec 11` упал бы и оборвал
-- цепочку, поэтому такой закрывается, только если проба в подоболочке прошла; иначе остаётся открытым
local CLOSE_FDS = 'for f in /proc/self/fd/* /dev/fd/*; do n=${f##*/}; case $n in [3-9]|[1-9][0-9]*) ' ..
  '{ [ ${#n} -eq 1 ] || (eval "exec $n>&-") 2>/dev/null; } && eval "exec $n>&-";; esac; done; '

local function run(self, modes)
  local before = daemon.OUT .. "." .. self.n
  self.n = self.n + 1
  local mark = daemon.OUT .. "." .. self.n
  local calls = {}
  for i, mode in ipairs(modes) do calls[i] = "sh " .. daemon.SCRIPT .. " " .. mode .. "; " end
  self.exec("true >" .. mark .. "; ( " .. CLOSE_FDS .. "n=0; while [ -e " .. before .. " ] && [ $n -lt " .. TURN_S ..
    " ]; do sleep 1; n=$((n+1)); done; " .. table.concat(calls) .. "rm -f " .. mark .. ") </dev/null >" ..
    daemon.OUT .. " 2>&1 &")
end

-- демон должен работать. why: "open" | "resume" | "watch" — для строки лога. Проверки друг друга не ждут: run.sh
-- при живом демоне сразу выходит
function D:ensure(why)
  local now = self.clock()
  if not self.exists(daemon.SCRIPT) then return end
  -- недавний stop мог не дождаться конца процесса: daemon ответил бы «already running» про уходящий
  local stopping = self.stopped and now - self.stopped < daemon.STOP_S
  self.stopped = nil
  run(self, stopping and { "stop", "daemon" } or { "daemon" })
  self.log(string.format("riddle: trove daemon check (%s) in %d ms", why, (self.clock() - now) * 1000))
end

-- пока дневник открыт — проверка раз в CHECK_S, что бы ни было на экране. Простоя дневника она не ждёт: его может не
-- быть долго (последняя реплика стоит до касания), а убитый демон должен подняться за минуту. schedule(секунды, fn) —
-- таймер интерфейса. Новый watch гасит прежнюю цепочку таймеров, unwatch — любую; демона на устройстве нет —
-- таймер не ставится
function D:watch(schedule)
  if not self.exists(daemon.SCRIPT) then return end
  local chain = {}
  self.watching = chain
  local function tick()
    if self.watching ~= chain then return end
    self:ensure("watch")
    schedule(daemon.CHECK_S, tick)
  end
  schedule(daemon.CHECK_S, tick)
end

function D:unwatch()
  self.watching = nil
end

function D:stop()
  if not self.exists(daemon.SCRIPT) then return end
  self.stopped = self.clock()
  run(self, { "stop" })
  self.log("riddle: trove daemon stop")
end

return daemon
