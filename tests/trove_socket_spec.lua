-- riddle.trove_socket: строка JSON в unix-сокет демона Trove и строка JSON обратно. Сервер — настоящий сокет в
-- дочернем процессе (tests/unix_server.lua). Исходов у вызова четыре: таблица, "too_big", "down", "lost".
local t = require("t")
local shim = require("subprocess_shim")
local server = require("unix_server")
local json = require("dkjson")
local sock = require("riddle.trove_socket")

local T = {}

local function call(path, request, timeout_s)
  local answer, err = sock.call(request or { op = "x" }, { path = path, timeout_s = timeout_s or 5 })
  server.stop()
  return answer, err
end

-- сервер, который дочитал запрос и отвечает кусками с паузой между ними
local function serve(...)
  local pieces = { ... }
  return server.serve(function(conn)
    conn:line()
    for i, piece in ipairs(pieces) do
      if i > 1 then shim.sleep(0.05) end
      conn:send(piece)
    end
  end)
end

function T.test_path_and_timeout_of_the_daemon()
  t.eq(sock.PATH, "/var/tmp/trove-kindle.sock")
  t.eq(sock.TIMEOUT_S, 120)
end

function T.test_answer_line()
  t.eq(call(serve('{"ok":true,"id":"x"}\n')).id, "x")
end

function T.test_answer_in_two_pieces()
  t.eq(call(serve('{"ok":', 'true}\n')).ok, true)
end

-- демон получает запрос одной строкой JSON: перевод строки внутри текста её не рвёт
function T.test_request_is_one_json_line()
  local path = server.serve(function(conn)
    local line = conn:line()
    local _, breaks = line:gsub("\n", "")
    conn:send(json.encode({ got = json.decode(line), breaks = breaks, last = line:sub(-1) }) .. "\n")
  end)
  local a = call(path, { op = "create_page", text = "раз\nдва" })
  t.eq(a.got.op, "create_page")
  t.eq(a.got.text, "раз\nдва")
  t.eq(a.breaks, 1)
  t.eq(a.last, "\n")
end

-- запрос больше буфера сокета уходит целиком: сервер читает его не сразу
function T.test_long_request()
  local path = server.serve(function(conn)
    shim.sleep(0.1)
    conn:send(json.encode({ size = #conn:line() }) .. "\n")
  end)
  local text = string.rep("я", 300000)
  t.eq(call(path, { text = text }).size, #json.encode({ text = text }) + 1)
end

function T.test_long_answer()
  local text = string.rep("б", 100000) -- 200 КБ
  t.eq(call(serve(json.encode({ text = text }) .. "\n")).text, text)
end

-- ответ кончается первым \n: конца соединения клиент не ждёт
function T.test_answer_does_not_wait_for_close()
  local path = server.serve(function(conn)
    conn:line()
    conn:send('{"ok":true}\n')
    shim.sleep(3)
  end)
  local t0 = shim.clock()
  t.eq(call(path).ok, true)
  t.ok(shim.clock() - t0 < 1, "ждал закрытия")
end

function T.test_no_socket_is_down()
  local answer, err = call("/nonexistent/s", nil, 1)
  t.eq(answer, nil)
  t.eq(err, "down")
end

-- файл сокета остался от убитого демона: соединения нет
function T.test_socket_nobody_listens_on_is_down()
  local path = serve("")
  local kept = path .. ".kept"
  os.rename(path, kept)
  server.stop()
  local _, err = call(kept, nil, 1)
  os.remove(kept)
  t.eq(err, "down")
end

-- путь длиннее адреса сокета не портит память
function T.test_path_over_the_address_is_down()
  t.eq(select(2, call("/" .. string.rep("x", 300), nil, 1)), "down")
end

function T.test_closed_without_line_is_lost()
  local answer, err = call(serve('{"ok":tr'))
  t.eq(answer, nil)
  t.eq(err, "lost")
end

-- ответ кончается переводом строки, а не обрывом: целый JSON без него — ещё не ответ
function T.test_whole_json_without_newline_is_lost()
  local answer, err = call(serve('{"ok":true}'))
  t.eq(answer, nil)
  t.eq(err, "lost")
end

-- предел строки у демона — 1 MiB вместе с \n: ровно столько уходит, на байт больше — отказ ещё до соединения
-- (сокета по этому пути нет, а исход — не "down")
function T.test_request_over_the_daemon_limit_is_not_sent()
  local function request(size) return { text = string.rep("x", size - #'{"text":""}\n') } end
  local path = server.serve(function(conn) conn:send(json.encode({ size = #conn:line() }) .. "\n") end)
  t.eq(call(path, request(1048576)).size, 1048576)
  local answer, err = call("/nonexistent/s", request(1048577), 1)
  t.eq(answer, nil)
  t.eq(err, "too_big")
end

-- демон закрыл соединение, не прочитав запрос: запись в такой сокет не убивает процесс сигналом SIGPIPE
function T.test_closed_before_the_request_is_read_is_lost()
  local path = server.serve(function() end)
  t.eq(select(2, call(path, { text = string.rep("x", 1000000) })), "lost")
end

function T.test_silence_is_lost_by_deadline()
  local path = server.serve(function(conn) conn:line() shim.sleep(5) end)
  local t0 = shim.clock()
  t.eq(select(2, call(path, nil, 0.2)), "lost")
  local took = shim.clock() - t0
  t.ok(took >= 0.19 and took < 1, "прошло " .. took)
end

-- срок один на весь вызов: куски ответа его не продлевают
function T.test_trickle_is_lost_by_deadline()
  local path = server.serve(function(conn)
    conn:line()
    for _ = 1, 40 do conn:send(" ") shim.sleep(0.05) end
  end)
  local t0 = shim.clock()
  t.eq(select(2, call(path, nil, 0.3)), "lost")
  t.ok(shim.clock() - t0 < 1, "срок продлён")
end

-- и на отправку: демон принял соединение, но не читает
function T.test_request_nobody_reads_is_lost_by_deadline()
  local path = server.serve(function() shim.sleep(5) end)
  local t0 = shim.clock()
  t.eq(select(2, call(path, { text = string.rep("x", 1000000) }, 0.2)), "lost")
  t.ok(shim.clock() - t0 < 1, "повис на отправке")
end

function T.test_not_json_is_lost()
  t.eq(select(2, call(serve("oops\n"))), "lost")
end

function T.test_json_that_is_no_table_is_lost()
  t.eq(select(2, call(serve("true\n"))), "lost")
end

-- каждый исход закрывает свой дескриптор: следующий открытый файл получает тот же номер
function T.test_every_outcome_closes_the_socket()
  local ffi = require("ffi")
  local function next_fd()
    local fd = ffi.C.socket(1, 1, 0)
    ffi.C.close(fd)
    return fd
  end
  local before = next_fd()
  call(serve('{"ok":true}\n'))
  call(serve(""))
  call("/nonexistent/s", nil, 1)
  t.eq(next_fd(), before)
end

t.run(T)
