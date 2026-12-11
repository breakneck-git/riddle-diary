require("setupkoenv")
local ok, e = pcall(require, "socket.unix"); print("require socket.unix:", ok, ok and type(e) or (tostring(e):sub(1,200)))
local ok2, s = pcall(require, "socket"); print("require socket:", ok2, ok2 and s._VERSION or tostring(s):sub(1,120))
if ok2 then print("socket.unix field:", tostring(s.unix)) end
local ffi = require("ffi")
ffi.cdef[[
int socket(int, int, int); int close(int);
struct sockaddr_un_k { unsigned short sun_family; char sun_path[108]; };
int connect(int, const struct sockaddr_un_k *, unsigned int);
]]
local fd = ffi.C.socket(1, 1, 0); print("ffi socket(AF_UNIX,SOCK_STREAM) fd:", fd)
local a = ffi.new("struct sockaddr_un_k"); a.sun_family = 1; ffi.copy(a.sun_path, "/var/tmp/trove-kindle.sock")
local r = ffi.C.connect(fd, a, ffi.sizeof(a)); print("ffi connect (no daemon):", r, "errno", ffi.errno())
ffi.C.close(fd)
