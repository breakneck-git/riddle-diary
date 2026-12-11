-- Клиент unix-сокета демона Trove: строка JSON туда, строка JSON обратно, одно соединение — один вызов
-- (trove-kindle, src/trove/sync/write_socket.py). Вызов блокирует процесс до timeout_s: звать в дочернем
-- (riddle.worker). В LuaSocket KOReader unix-сокетов нет, поэтому ffi.
-- Имена C — с псевдонимом, структуры — без имени: объявления не сталкиваются с ffi/posix_h KOReader, и модуль можно
-- загрузить второй раз.

local ffi = require("ffi")
local json = require("dkjson")

ffi.cdef([[
int riddle_socket(int domain, int type, int protocol) __asm__("socket");
int riddle_fcntl(int fd, int cmd, ...) __asm__("fcntl");
int riddle_connect(int fd, const void *addr, unsigned int len) __asm__("connect");
int riddle_poll(void *fds, unsigned long count, int timeout_ms) __asm__("poll");
long riddle_send(int fd, const void *buf, size_t len, int flags) __asm__("send");
long riddle_read(int fd, void *buf, size_t len) __asm__("read");
int riddle_close(int fd) __asm__("close");
int riddle_clock_gettime(int clock, void *ts) __asm__("clock_gettime");
]])

local C = ffi.C
local OSX = ffi.os == "OSX"

local AF_UNIX, SOCK_STREAM = 1, 1
local F_SETFL = 4
local POLLIN, POLLOUT = 1, 4
local EINTR = 4
local EAGAIN = OSX and 35 or 11
local O_NONBLOCK = OSX and 0x4 or 0x800
local MSG_NOSIGNAL = OSX and 0x80000 or 0x4000 -- демон закрыл соединение: EPIPE вместо SIGPIPE, который убил бы процесс
local CLOCK_MONOTONIC = OSX and 6 or 1 -- не настенные часы: NTP при подъёме Wi-Fi их двигает
local CHUNK = 4096

local sockaddr_un = ffi.typeof(OSX and "struct { uint8_t len, family; char path[104]; }"
  or "struct { unsigned short family; char path[108]; }")
local pollfd = ffi.typeof("struct { int fd; short events, revents; }")
local timespec = ffi.typeof("struct { long sec, nsec; }")

local sock = {}

sock.PATH = "/var/tmp/trove-kindle.sock"
sock.TIMEOUT_S = 120 -- столько ждёт ответа клиент форка (ANSWER_TIMEOUT_S, src/trove/write_access.py)
sock.MAX_REQUEST = 1048576 -- длиннее строку (вместе с \n) демон не берёт (MAX_REQUEST, src/trove/sync/write_socket.py)

local function monotonic_s()
  local ts = timespec()
  C.riddle_clock_gettime(CLOCK_MONOTONIC, ts)
  return tonumber(ts.sec) + tonumber(ts.nsec) / 1e9
end

-- ждать готовности fd (events) не дольше срока -> true | false: срок вышел. Обрыв покажет сам send или read
local function wait(fd, events, deadline)
  local p = pollfd(fd, events, 0)
  while true do
    local left = deadline - monotonic_s()
    if left <= 0 then return false end
    if C.riddle_poll(p, 1, math.ceil(left * 1000)) > 0 then return true end
  end
end

-- send и read не блокируют: «не готов» и прерванный сигналом — ждать дальше, остальное — обрыв
local function again()
  local e = ffi.errno()
  return e == EAGAIN or e == EINTR
end

local function send_all(fd, s, deadline)
  local p, sent = ffi.cast("const char *", s), 0
  while sent < #s do
    if not wait(fd, POLLOUT, deadline) then return false end
    local n = tonumber(C.riddle_send(fd, p + sent, #s - sent, MSG_NOSIGNAL))
    if n > 0 then sent = sent + n elseif not again() then return false end
  end
  return true
end

-- ответ до первого \n -> строка без него | nil
local function read_line(fd, deadline)
  local buf, parts = ffi.new("char[?]", CHUNK), {}
  while wait(fd, POLLIN, deadline) do
    local n = tonumber(C.riddle_read(fd, buf, CHUNK))
    if n == 0 then return nil end
    if n > 0 then
      local piece = ffi.string(buf, n)
      local nl = piece:find("\n", 1, true)
      parts[#parts + 1] = nl and piece:sub(1, nl - 1) or piece
      if nl then return table.concat(parts) end
    elseif not again() then
      return nil
    end
  end
end

-- -> fd | nil. Не блокирует: очередь соединений демона полна — отказ сразу, как у клиента форка
local function connect(path)
  local addr = sockaddr_un()
  if #path >= ffi.sizeof(addr.path) then return nil end
  if OSX then addr.len = ffi.sizeof(addr) end
  addr.family = AF_UNIX
  ffi.copy(addr.path, path)
  local fd = C.riddle_socket(AF_UNIX, SOCK_STREAM, 0)
  if fd < 0 then return nil end
  if C.riddle_fcntl(fd, F_SETFL, ffi.cast("int", O_NONBLOCK)) == 0
    and C.riddle_connect(fd, addr, ffi.sizeof(addr)) == 0 then
    return fd
  end
  C.riddle_close(fd)
end

-- request — таблица; opts: path, timeout_s (по умолчанию PATH, TIMEOUT_S; срок — на весь вызов).
-- -> таблица ответа (и отказ демона, { ok = false, code = … }, — тоже ответ) | nil, err:
--   "too_big" — запрос длиннее MAX_REQUEST, ничего не отправлено;
--   "down" — соединения нет, ничего не отправлено;
--   "lost" — запрос мог уйти, полного ответа нет: запись могла состояться
function sock.call(request, opts)
  opts = opts or {}
  local line = json.encode(request) .. "\n"
  if #line > sock.MAX_REQUEST then return nil, "too_big" end
  local deadline = monotonic_s() + (opts.timeout_s or sock.TIMEOUT_S)
  local fd = connect(opts.path or sock.PATH)
  if not fd then return nil, "down" end
  local raw = send_all(fd, line, deadline) and read_line(fd, deadline)
  C.riddle_close(fd)
  local answer = raw and json.decode(raw)
  if type(answer) ~= "table" then return nil, "lost" end
  return answer
end

return sock
