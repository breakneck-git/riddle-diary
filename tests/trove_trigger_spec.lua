-- main.lua с флагом trove_read: старый синк не запускается, базы классифицируются при смене их схемы. Плагин — на
-- стенде plugin_stand; trove.db (копия фикстуры), knowledge.sqlite3 и правила (riddle.classes) — настоящие.
require("sqlite_shim")
local ffi = require("ffi")
local t = require("t")
local diaries = require("diary_stand") -- до plugin_stand: виджет берёт свои заглушки KOReader
local shim = require("subprocess_shim")
local sqlite = require("lua-ljsqlite3/init")
local stand = require("plugin_stand")
local classes = require("riddle.classes")
local knowledge = require("riddle.knowledge")
local daemon = require("riddle.trove_daemon")
local trove = require("riddle.trove")

ffi.cdef("int getpid(void);")

local FLAG = "/mnt/us/riddle/trove_read"
local TASKS = "00000000-0001-4000-8000-000000000002"
local RES = { rules_by_id = { [TASKS] = { tasks = true, project = "Project" } }, pick_id = TASKS }
local DROP_STORE_OPTION = "UPDATE data_sources SET schema_json = " ..
  "json_remove(schema_json, '$.properties.Store.select.options[1]') WHERE collection = 'shopping'"

local count = stand.count
local temps = {}

local function temp()
  local path = os.tmpname()
  temps[#temps + 1] = path
  return path
end

local function exec(path, sql)
  local conn = sqlite.open(path, "rw")
  conn:exec(sql)
  conn:close()
end

-- плагин с флагом; trove.db — своя копия (sql — правка до запуска), базы знаний ещё нет
local function flagged(env, sql)
  trove.PATH, knowledge.PATH = temp(), temp()
  os.remove(knowledge.PATH)
  local from, to = assert(io.open("tests/fixtures/trove/trove.db", "rb")), assert(io.open(trove.PATH, "wb"))
  to:write(from:read("*a"))
  from:close(); to:close()
  if sql then exec(trove.PATH, sql) end
  env.real_store = true
  env.now = env.now or 1000
  env.files = env.files or { [FLAG] = "" }
  return stand.load_plugin(env)
end

-- простой виджета через s секунд
local function idle(p, s, cut)
  p.env.now = p.env.now + s
  p.widgets[1].on_idle(cut)
end

local function meta(k)
  local K = knowledge.open(knowledge.PATH)
  local v = K:meta(k)
  K:close()
  return v
end

local function kinds(p)
  local out = {}
  for i, job in ipairs(p.runner.jobs) do out[i] = job.kind end
  return table.concat(out, " ")
end

-- задание раннера, выполненное с подделкой цепочки моделей: reply — ответ remote_fn. -> payload, вызов цепочки
local function run_job(job, reply)
  local real_app, call = package.loaded["riddle.app"], nil
  package.loaded["riddle.app"] = { chain = function()
    return {
      mask = function(s) return (s:gsub("KEY", "***")) end,
      remote_fn = function(_, messages, want_json, opts)
        call = { messages = messages, want_json = want_json, opts = opts }
        return function() return reply end
      end,
    }
  end }
  local ok, out = pcall(job.fn)
  package.loaded["riddle.app"] = real_app
  t.ok(ok, tostring(out))
  return out, call
end

-- f(wifi) с подделкой NetworkMgr KOReader: wifi.on — модуль включён, wifi.up — есть адрес
local function with_wifi(wifi, f)
  package.loaded["ui/network/manager"] = { isWifiOn = function() return wifi.on end,
    isConnected = function() return wifi.up end }
  local ok, err = pcall(f, wifi)
  package.loaded["ui/network/manager"] = nil
  if not ok then error(err, 0) end
end

local T = {}

function T.test_flag_stops_old_sync()
  local p = flagged{ token = "tok" }
  p.plugin:openDiary()
  p.runner:done({ res = RES, logs = {}, ms = 5 })
  idle(p, 61)
  idle(p, 1, true)
  p.plugin:onSuspend()
  t.eq(kinds(p), "classify", "ни одного sync: открытие, простой, простой после пера, сон")
  t.eq(count(p.LOG, "sync start"), 0)
end

function T.test_without_flag_only_old_sync()
  local p = flagged{ token = "tok", files = {} }
  p.plugin:openDiary()
  t.eq(kinds(p), "sync")
  p.runner:done({ seen = 0 })
  idle(p, 61)
  p.runner.cur = nil
  p.plugin:onSuspend()
  t.eq(kinds(p), "sync sync sync")
end

-- ни флага, ни токена: базу Trove никто не просил читать
function T.test_without_flag_and_token_nothing_starts()
  local p = flagged{ files = {} }
  p.plugin:openDiary()
  idle(p, 61)
  t.eq(#p.runner.jobs, 0)
end

-- контроллер, синк и классификация не расходятся: флаг читается один раз за жизнь процесса
function T.test_flag_is_read_once_per_process()
  local p = flagged{ token = "tok", files = {} }
  p.plugin:openDiary()
  p.runner:done({ seen = 0 })
  p.env.files[FLAG] = ""
  p.plugin:onSuspend()
  t.eq(kinds(p), "sync sync")
end

-- токен Notion классификации не нужен: схемы — из trove.db
function T.test_classify_starts_on_changed_schema_only()
  local p = flagged{ token = nil }
  p.plugin:openDiary()
  t.eq(kinds(p), "classify")
  t.eq(count(p.LOG, "riddle: classify start (open)"), 1, table.concat(p.LOG, "\n"))
  p.runner:done({ res = RES, logs = {}, ms = 5 })
  idle(p, 61)
  t.eq(#p.runner.jobs, 1, "схемы те же")
  exec(trove.PATH, "UPDATE pages SET last_edited_time = 'later'; UPDATE data_sources SET title = 'x'")
  idle(p, 61)
  t.eq(#p.runner.jobs, 1, "правка страниц схему не меняет")
  exec(trove.PATH, DROP_STORE_OPTION)
  idle(p, 59)
  t.eq(#p.runner.jobs, 1, "не чаще раза в минуту")
  idle(p, 1)
  t.eq(kinds(p), "classify classify")
  t.eq(count(p.LOG, "riddle: classify start (idle)"), 1, table.concat(p.LOG, "\n"))
end

-- проверка идёт на потоке интерфейса раз в минуту: свойства и тела страниц она не разбирает. Битый JSON в каждой
-- странице ей не мешает — ни когда схемы те же, ни когда изменились
function T.test_check_does_not_parse_pages()
  local p = flagged{}
  p.plugin:openDiary()
  p.runner:done({ res = RES, logs = {}, ms = 5 })
  exec(trove.PATH, "UPDATE pages SET props_json = '{'")
  idle(p, 61)
  t.eq(#p.runner.jobs, 1)
  exec(trove.PATH, DROP_STORE_OPTION)
  idle(p, 61)
  t.eq(kinds(p), "classify classify")
  t.eq(count(p.LOG, "riddle: classify check failed"), 0, table.concat(p.LOG, "\n"))
end

-- базу закрыли в Notion (403/404) — набор схем другой
function T.test_classify_starts_when_a_database_is_refused()
  for _, http in ipairs({ 403, 404 }) do
    local p = flagged{}
    p.plugin:openDiary()
    p.runner:done({ res = RES, logs = {}, ms = 5 })
    exec(trove.PATH, "UPDATE sync_state SET attempt_http = " .. http .. " WHERE collection = 'shopping'")
    idle(p, 61)
    t.eq(kinds(p), "classify classify", http)
  end
end

function T.test_classify_result_saved_by_parent()
  local p = flagged{}
  p.plugin:openDiary()
  t.eq(meta("cls_hash"), nil, "до ответа хэша нет")
  p.runner:done({ res = RES, logs = { "riddle: llm host -> 200" }, ms = 812 })
  t.ok(meta("cls_hash"))
  local K = knowledge.open(knowledge.PATH)
  local rules, pick = classes.stored(K)
  K:close()
  t.eq(rules[TASKS].project, "Project"); t.eq(pick, TASKS)
  local log = table.concat(p.LOG, "\n")
  t.eq(count(p.LOG, "riddle: llm host -> 200"), 1, log)
  t.eq(count(p.LOG, "riddle: classify ok candidates=1 pick=yes in 812 ms"), 1, log)
  for _, w in ipairs({ "Tasks", "Shopping", "Project", TASKS }) do t.ok(not log:find(w, 1, true), "в логе: " .. w) end
end

-- сбой (модель не ответила, дочерний упал или вышел срок): прежних правил не трогаем, повтор — через 6 часов
function T.test_classify_failure_is_deferred()
  for _, c in ipairs({ { payload = { logs = {}, ms = 9 } }, { err = "timeout" } }) do
    local p = flagged{}
    p.plugin:openDiary()
    p.runner:done(c.payload, c.err)
    t.eq(meta("cls_hash"), nil)
    t.ok(meta("cls_fail"), "метка сбоя")
    t.eq(count(p.LOG, "riddle: classify fail "), 1, table.concat(p.LOG, "\n"))
    idle(p, 61)
    t.eq(#p.runner.jobs, 1, "не раньше срока")
  end
end

-- сети нет: задание не запускается и проверку не тратит, с сетью — при ближайшем простое
function T.test_no_network_starts_nothing_until_it_is_back()
  for _, up in ipairs({ { on = false, up = false }, { on = true, up = false } }) do
    with_wifi(up, function(wifi)
      local p = flagged{}
      p.plugin:openDiary()
      idle(p, 61)
      t.eq(#p.runner.jobs, 0)
      wifi.on, wifi.up = true, true
      idle(p, 1)
      t.eq(kinds(p), "classify")
      t.eq(meta("cls_fail"), nil)
    end)
  end
end

-- адрес есть, а сеть молчит: сбой посреди задания сетевой — метки нет, следующая проверка спрашивает снова
function T.test_network_failure_is_not_a_model_failure()
  for _, err in ipairs({ "gemini: offline", "gemini: dns: timeout" }) do
    local p = flagged{}
    p.plugin:openDiary()
    p.runner:done((run_job(p.runner.jobs[1], { err = err, logs = { "llm " .. err } })))
    t.eq(meta("cls_fail"), nil, err)
    t.eq(count(p.LOG, "llm " .. err), 1, "причина — в логе")
    idle(p, 61)
    t.eq(kinds(p), "classify classify", err)
  end
end

-- модель ответила отказом или мусором: метка, повтор той же схемы — не раньше RETRY_S
function T.test_model_failure_waits_retry_s()
  for name, reply in pairs({ ["отказ"] = { err = "gemini: http 503", logs = {} },
                             ["мусор"] = { result = { text = "не знаю" }, logs = {} } }) do
    local p = flagged{}
    p.plugin:openDiary()
    p.runner:done((run_job(p.runner.jobs[1], reply)))
    t.ok(meta("cls_fail"), name)
    p.env.wall = 100000 + classes.RETRY_S - 1
    idle(p, 61)
    t.eq(#p.runner.jobs, 1, name)
    p.env.wall = 100000 + classes.RETRY_S
    idle(p, 61)
    t.eq(#p.runner.jobs, 2, name)
  end
end

-- ответ вытеснил классификацию: это не сбой модели, спросить снова при следующем простое
function T.test_preempted_classify_is_asked_again()
  local p = flagged{}
  p.plugin:openDiary()
  p.runner:done(nil, "cancelled")
  t.eq(meta("cls_fail"), nil)
  idle(p, 61)
  t.eq(kinds(p), "classify classify")
end

-- занятый раннер проверку не тратит: освободился — она идёт сразу
function T.test_busy_runner_is_not_asked()
  local p = flagged{}
  p.runner.cur = { kind = "answer" }
  p.plugin:openDiary()
  t.eq(#p.runner.jobs, 0)
  p.runner.cur = nil
  idle(p, 1)
  t.eq(kinds(p), "classify")
end

-- правила записать не удалось: ответ потерян, но модель не спрашиваем заново каждую минуту
function T.test_failed_save_does_not_ask_every_minute()
  local p = flagged{}
  p.plugin:openDiary()
  local real = classes.save
  classes.save = function() error("ljsqlite3[full] database or disk is full", 0) end
  local ok, err = pcall(p.runner.done, p.runner, { res = RES, logs = {}, ms = 5 })
  classes.save = real
  t.ok(ok, tostring(err))
  t.eq(count(p.LOG, "riddle: classify not saved"), 1, table.concat(p.LOG, "\n"))
  idle(p, 61)
  t.eq(#p.runner.jobs, 1)
  idle(p, 6 * 3600)
  t.eq(#p.runner.jobs, 2, "через 6 часов — снова")
end

-- классифицировать нечего — базы знаний не заводим
function T.test_nothing_to_classify_creates_no_store()
  local p = flagged({}, "UPDATE sync_state SET attempt_http = 403")
  p.plugin:openDiary()
  t.eq(#p.runner.jobs, 0)
  t.eq(io.open(knowledge.PATH), nil)
end

function T.test_absent_trove_database_is_quiet()
  local p = flagged{ token = "tok" }
  os.remove(trove.PATH)
  p.plugin:openDiary()
  t.ok(p.widgets[1], "дневник открылся")
  t.eq(#p.runner.jobs, 0, "и старый синк не подменяет")
  t.eq(count(p.LOG, "riddle: classify check failed"), 1, table.concat(p.LOG, "\n"))
end

-- дочерний: цепочка моделей из конфига, ответ разобран, логи замаскированы; в базу он не пишет
function T.test_child_asks_the_chain_and_writes_nothing()
  local p = flagged{}
  p.plugin:openDiary()
  t.eq(#p.runner.jobs, 1, "задание есть")
  local out, call = run_job(p.runner.jobs[1], {
    result = { text = '{"collections":[{"c":"c2","tasks":true}],"pick":"c2"}' }, logs = { "llm KEY" } })
  t.eq(out.res.pick_id, TASKS)
  t.eq(out.logs[1], "llm ***")
  t.eq(type(out.ms), "number")
  t.eq(call.want_json, false); t.eq(call.opts.max_tokens, 1500); t.eq(call.opts.temperature, 0)
  local sent = call.messages[2].content
  t.ok(sent:find('"title":"Shopping","items":4', 1, true), "строка из корзины сосчитана: " .. sent)
  t.ok(not sent:find("Milk", 1, true), "строк в запросе нет")
  t.eq(meta("cls_hash"), nil)
end

-- демон Trove -------------------------------------------------------------------------------------------------

-- плагин, у которого есть run.sh демона; on — с флагом trove_read
local function with_daemon(on, sql)
  return flagged({ files = { [daemon.SCRIPT] = "", [FLAG] = on and "" or nil } }, sql)
end

-- режимы run.sh по порядку вызовов; каждая команда уходит в фон
local function modes(p)
  local out = {}
  for _, cmd in ipairs(p.env.execs) do
    t.ok(cmd:match("&%s*$"), "не в фоне: " .. cmd)
    for mode in cmd:gmatch("run%.sh (%a+)") do out[#out + 1] = mode end
  end
  return table.concat(out, " ")
end

-- таймеры проверки демона, что стоят сейчас: каждый раз в CHECK_S -> сколько прошло
local function watch_tick(p)
  local due = {}
  for i = #p.ui.timers, 1, -1 do
    if p.ui.timers[i].s == daemon.CHECK_S then table.insert(due, 1, table.remove(p.ui.timers, i).fn) end
  end
  for _, fn in ipairs(due) do fn() end
  return #due
end

-- демон нужен и для записи: флаг чтения его не касается, токена и сети проверка не ждёт. Простоя она не ждёт тоже:
-- после подачи последняя реплика стоит до касания, и простой не наступает (приёмка на Kindle: убитый демон не
-- поднялся за 3 минуты)
function T.test_open_and_a_minute_keep_the_daemon_up_with_the_flag_and_without()
  for _, on in ipairs({ true, false }) do
    local p = with_daemon(on)
    p.plugin:openDiary()
    t.eq(modes(p), "daemon", "открытие")
    t.eq(count(p.LOG, "riddle: trove daemon check (open) in 0 ms"), 1, table.concat(p.LOG, "\n"))
    idle(p, 60)
    t.eq(modes(p), "daemon", "простой демона не трогает")
    t.eq(watch_tick(p), 1, "одна проверка в минуту")
    t.eq(modes(p), "daemon daemon", "минута прошла, касаний не было")
    t.eq(count(p.LOG, "riddle: trove daemon check (watch)"), 1)
    t.eq(watch_tick(p), 1, "и следующая")
    t.eq(modes(p), "daemon daemon daemon")
  end
end

-- закрытый дневник демона не проверяет: его поднимает следующее открытие
function T.test_closed_diary_stops_the_watch()
  local p = with_daemon(true)
  p.plugin:openDiary()
  p.widgets[1].on_close()
  t.eq(watch_tick(p), 1)
  t.eq(modes(p), "daemon")
  t.eq(watch_tick(p), 0, "таймер не ставится снова")
end

function T.test_no_daemon_on_the_device_is_quiet()
  local p = flagged{}
  p.plugin:openDiary()
  p.plugin:onResume()
  p.widgets[1].on_exit()
  t.eq(#p.env.execs, 0)
  t.eq(count(p.LOG, "trove daemon"), 0, table.concat(p.LOG, "\n"))
end

function T.test_resume_checks_the_daemon_only_with_the_diary_open()
  local p = with_daemon(true)
  p.plugin:onResume()
  t.eq(modes(p), "", "дневник закрыт")
  p.plugin:openDiary()
  p.plugin:onResume()
  t.eq(modes(p), "daemon daemon")
  t.eq(count(p.LOG, "riddle: trove daemon check (resume)"), 1)
end

-- настоящий виджет с колбэками плагина: выход жестом гасит демона, закрытие без жеста (перезапуск KOReader) — нет
function T.test_exit_gesture_stops_daemon_but_restart_does_not()
  for _, gesture in ipairs({ true, false }) do
    local p = with_daemon(true)
    p.plugin:openDiary()
    local d = diaries.diary()
    d.unhookInput, d.restoreAutosuspend = diaries.nop, diaries.nop
    d.on_exit, d.on_close = p.widgets[1].on_exit, p.widgets[1].on_close
    if gesture then d:exit() end -- UIManager:close у стенда пуст: виджет закрывает следующая строка
    d:onCloseWidget()
    t.eq(modes(p), gesture and "daemon stop" or "daemon")
    t.eq(count(p.LOG, "riddle: trove daemon stop"), gesture and 1 or 0)
    p.plugin:openDiary()
    t.eq(modes(p), gesture and "daemon stop stop daemon" or "daemon daemon", "открыт снова")
  end
end

-- devtest reopen=: выход жестом и открытие снова раньше конца stop -> одной цепочкой `stop; daemon`. Колбэк открытия
-- плагин даёт виджету только при devmode
function T.test_reopen_after_exit_is_devmode_only_and_restarts_the_daemon()
  local p = flagged({ files = { [daemon.SCRIPT] = "", [FLAG] = "", ["/mnt/us/riddle/devmode"] = "" } })
  p.plugin:openDiary()
  local w = p.widgets[1]
  t.eq(type(w.reopen), "function")
  w.on_exit(); w.on_close()
  w.reopen()
  t.eq(#p.widgets, 2, "дневник открыт снова")
  t.eq(modes(p), "daemon stop stop daemon")
  p = with_daemon(true)
  p.plugin:openDiary()
  t.eq(p.widgets[1].reopen, nil, "без devmode колбэка нет")
end

-- база, чей писатель убит посреди большой записи без WAL: рядом горячий -journal, и на одно чтение её не открыть
local function killed_mid_write(path)
  local sys = shim.sys()
  local pid, fd = sys.spawn(function()
    local conn = sqlite.open(path, "rw")
    conn:exec("PRAGMA journal_mode = DELETE; PRAGMA cache_size = 1; BEGIN IMMEDIATE; CREATE TABLE junk(x); " ..
      "UPDATE pages SET last_edited_time = 'lost'; WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n " ..
      "WHERE i < 200) INSERT INTO junk SELECT hex(randomblob(2000)) FROM n")
    ffi.C.kill(ffi.C.getpid(), 9)
  end)
  sys.read_all(fd)
  while not sys.done(pid) do ffi.C.usleep(1000) end
end

-- такую базу чинит только писатель, то есть сам демон: отказ чтения не мешает его поднять
function T.test_unreadable_database_does_not_keep_the_daemon_down()
  local p = with_daemon(true)
  killed_mid_write(trove.PATH)
  local R, err = trove.open(trove.PATH)
  t.eq(R, nil, "сценарий: база не читается")
  t.ok(err:find("readonly database", 1, true), err)
  p.plugin:openDiary()
  t.eq(modes(p), "daemon")
  t.ok(not pcall(p.widgets[1].trove_facts), "страница состояния: отказ, не пустые числа")
  watch_tick(p)
  t.eq(modes(p), "daemon daemon")
  exec(trove.PATH, "BEGIN IMMEDIATE; COMMIT") -- демон поднялся и открыл базу на запись
  t.eq(p.widgets[1].trove_facts().docs, 11, "дальше она читается")
end

-- страница состояния: с флагом — свежесть trove.db, без него — прежние источники
function T.test_status_facts_come_from_trove_with_the_flag_only()
  local p = with_daemon(true)
  p.plugin:openDiary()
  local f = p.widgets[1].trove_facts()
  t.eq(f.docs, 11); t.eq(f.collections, 3); t.eq(type(f.ok_at), "number")
  p = with_daemon(false)
  p.plugin:openDiary()
  t.eq(p.widgets[1].trove_facts, nil)
end

local paths = { trove.PATH, knowledge.PATH }
local ok, err = pcall(t.run, T)
trove.PATH, knowledge.PATH = paths[1], paths[2]
for _, p in ipairs(temps) do os.remove(p) end
if not ok then error(err, 0) end
