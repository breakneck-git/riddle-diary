require("setupkoenv")
local ffi = require("ffi"); local socket = require("socket")
ffi.cdef[[
int socket(int, int, int); int close(int); int getuid(void);
struct sockaddr_un_k { unsigned short sun_family; char sun_path[108]; };
int connect(int, const struct sockaddr_un_k *, unsigned int);
long write(int, const void *, unsigned long); long read(int, void *, unsigned long);
]]
print("client uid:", ffi.C.getuid())
local req = '{"op":"list_templates","collection":"tasks"}\n'
local fd = ffi.C.socket(1, 1, 0)
local a = ffi.new("struct sockaddr_un_k"); a.sun_family = 1; ffi.copy(a.sun_path, "/var/tmp/trove-kindle.sock")
local t0 = socket.gettime()
local r = ffi.C.connect(fd, a, ffi.sizeof(a)); print("connect:", r, "errno", r ~= 0 and ffi.errno() or 0)
if r ~= 0 then os.exit(1) end
local t1 = socket.gettime()
print("write:", tonumber(ffi.C.write(fd, req, #req)), "of", #req)
local buf, parts = ffi.new("char[4096]"), {}
while true do
  local n = tonumber(ffi.C.read(fd, buf, 4096)); if n <= 0 then break end
  parts[#parts+1] = ffi.string(buf, n); if parts[#parts]:find("\n", 1, true) then break end
end
local t2 = socket.gettime(); ffi.C.close(fd)
local ans = table.concat(parts)
print("request:", (req:gsub("\n", "\\n")))
print("answer bytes:", #ans, "ends with newline:", ans:sub(-1) == "\n")
print("answer[1..300]:", ans:sub(1, 300))
print(string.format("connect %.1f ms, connect->answer %.1f ms", (t1-t0)*1000, (t2-t0)*1000))
