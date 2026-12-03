-- Книга знаков на устройстве (спека 2026-12-03-signs-v2, «Решено» 5): файл на знак <dir>/<имя>.lua в формате образца
-- ключа (seal.encode/decode), запись — seal.write (та же, что у ключа). Битый файл — знак не обучен, остальные работают.
local t = require("t")
local seal = require("riddle.seal")
local file = require("riddle.file")
local signs = require("riddle.signs")
local book = require("riddle.sign_book")
local S = require("fixtures.sign_samples")

local T = {}

local function tmpdir()
  local h = io.popen("mktemp -d")
  local dir = h:read("*l")
  h:close()
  return dir
end

local function put(path, s)
  local f = assert(io.open(path, "wb"))
  f:write(s)
  f:close()
end

function T.test_path()
  t.eq(book.path("/mnt/us/riddle/signs", "yes"), "/mnt/us/riddle/signs/yes.lua")
end

function T.test_save_load_roundtrip()
  local dir = tmpdir()
  t.eq(book.save(dir, "up", S.up, file.write_atomic), true)
  local b, broken = book.load(dir, signs.LIST)
  t.eq(#broken, 0)
  t.eq(seal.encode(b.up.drawings), seal.encode(S.up), "те же рисунки")
  t.eq(b.up.limit, signs.limit(b.up.drawings))
  t.eq(b.up.size, signs.size(b.up.drawings))
  t.eq(b.down, nil, "не записан — не обучен")
end

function T.test_absent_is_untrained()
  local b, broken = book.load(tmpdir(), signs.LIST)
  t.eq(next(b), nil)
  t.eq(#broken, 0)
end

-- битый, с кодом, не с N рисунками — только этот знак не обучен
function T.test_broken_file_only_that_sign()
  local dir = tmpdir()
  t.eq(book.save(dir, "up", S.up, file.write_atomic), true)
  put(book.path(dir, "down"), "return {{{p={1,2")
  put(book.path(dir, "bolt"), "return os.exit()")
  put(book.path(dir, "night"), seal.encode({ S.night[1], S.night[2] }))
  local b, broken = book.load(dir, signs.LIST)
  t.ok(b.up, "годный — обучен")
  t.eq(b.down, nil)
  t.eq(b.bolt, nil)
  t.eq(b.night, nil, "два рисунка вместо трёх")
  table.sort(broken)
  t.eq(table.concat(broken, ","), "bolt,down,night")
end

-- координата, которую формат не прочтёт обратно, не пишется (та же seal.write, что у ключа)
function T.test_save_refuses_exponent()
  local dir = tmpdir()
  local d = { { { p = { 0.00001, 0, 350, 0, 350, 350 } } }, S.up[2], S.up[3] }
  local ok, err = book.save(dir, "up", d, file.write_atomic)
  t.eq(ok, nil)
  t.eq(err, "encode")
  t.eq(io.open(book.path(dir, "up"), "rb"), nil, "файла нет")
end

-- сбой записи — ошибка наружу
function T.test_save_write_failure()
  local ok, err = book.save(tmpdir(), "up", S.up, function() return nil, "disk" end)
  t.eq(ok, nil)
  t.eq(err, "disk")
end

t.run(T)
