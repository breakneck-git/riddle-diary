-- Настоящий unix-сокет для теста клиента (riddle.trove_socket): слушает дочерний процесс, берёт одно соединение и
-- ведёт его функцией теста. Сокет открыт ещё до fork, поэтому клиент не может прийти раньше сервера.
-- Только Mac, как и subprocess_shim (адрес — sockaddr_un macOS).
local ffi = require("ffi")
local shim = require("subprocess_shim")

ffi.cdef([[
int socket(int domain, int type, int protocol);
int bind(int fd, const void *addr, unsigned int len);
int listen(int fd, int backlog);
int accept(int fd, void *addr, void *len);
]])

local C = ffi.C
local sockaddr = ffi.typeof("struct { uint8_t len, family; char path[104]; }")

local server = {}
local live = {}

local Conn = {}
Conn.__index = Conn

-- строка запроса вместе с \n (короче — клиент закрыл раньше)
function Conn:line()
  local buf, parts = ffi.new("char[4096]"), {}
  while true do
    local n = tonumber(C.read(self.fd, buf, 4096))
    if n <= 0 then break end
    parts[#parts + 1] = ffi.string(buf, n)
    if parts[#parts]:find("\n", 1, true) then break end
  end
  return table.concat(parts)
end

function Conn:send(s)
  local sent = 0
  while sent < #s do
    local n = tonumber(C.write(self.fd, ffi.cast("const char *", s) + sent, #s - sent))
    if n <= 0 then return end
    sent = sent + n
  end
end

-- talk(conn) выполняется в дочернем; по её возврату соединение закрывается. -> путь сокета
function server.serve(talk)
  local path = os.tmpname()
  os.remove(path)
  local addr = sockaddr()
  assert(#path < ffi.sizeof(addr.path), "путь сокета длиннее адреса")
  addr.len, addr.family = ffi.sizeof(addr), 1
  ffi.copy(addr.path, path)
  local fd = C.socket(1, 1, 0)
  assert(C.bind(fd, addr, ffi.sizeof(addr)) == 0, "bind " .. path)
  assert(C.listen(fd, 1) == 0, "listen")
  local sys = shim.sys()
  local pid, out = sys.spawn(function()
    local conn = setmetatable({ fd = C.accept(fd, nil, nil) }, Conn)
    talk(conn)
    C.close(conn.fd)
  end)
  C.close(fd)
  live[#live + 1] = { path = path, pid = pid, out = out, sys = sys }
  return path
end

-- убить и собрать все серверы, убрать их сокеты
function server.stop()
  for _, s in ipairs(live) do
    -- kill — на каждом шаге: setpgid дочернего мог ещё не случиться к первому (как в riddle.worker)
    while not s.sys.done(s.pid) do s.sys.kill(s.pid) shim.sleep(0.005) end
    C.close(s.out)
    os.remove(s.path)
  end
  live = {}
end

return server
