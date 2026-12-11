-- devmode: открытая страница состояния пишет в лог свои строки о синхронизации и счёте документов и баз — приёмка
-- видит их без снимка экрана. Только эти строки: в них числа и виды (класс ошибки — фраза riddle.status), ни названий
-- баз, ни сети, ни текста ошибки. Строки — те же, что на странице (status.lines по фактам открытия).
local t = require("t")

local log = {}
local function stub(name, mod) package.preload[name] = function() return mod end end
stub("device", { screen = {} })
stub("ui/uimanager", { scheduleIn = function() end })
stub("logger", {
  info = function(...) log[#log + 1] = table.concat({ ... }, " ") end,
  warn = function(...) log[#log + 1] = "WARN " .. table.concat({ ... }, " ") end,
})
stub("ui/time", { monotonic = function() return 0 end })
stub("libs/libkoreader-lfs", {})

local devtest = require("riddle.devtest")
local status = require("riddle.status")

local FACTS = {
  at = 100000, net = "up", essid = "HomeNet-7", ip = "192.0.2.10", build = "b-1",
  sync = { ok_at = 100000 - 300, last_at = 100000 - 60, err = "http 404: Could not find database Secret Plans" },
  notion = { docs = 1234, collections = 3 },
}

-- двойник виджета: openStatus кладёт facts в self.status, как настоящий; opens=false — страница не открылась
local function diary(opens)
  log = {}
  local Diary = {}
  function Diary:openStatus(why)
    if opens then self.status = { facts = FACTS, why = why } end
  end
  devtest.install(Diary, { rssKB = function() return 0 end, RIDDLE_DIR = os.tmpname() })
  return setmetatable({}, { __index = Diary })
end

local T = {}

function T.test_open_status_logs_its_sync_and_notion_rows()
  local d = diary(true)
  d:openStatus("triangle")
  local rows = status.lines(FACTS).rows
  local want = {}
  for _, r in ipairs(rows) do
    if r:find("^Синхронизация: ") or r:find("^Notion: ") then want[#want + 1] = "riddle: TEST status " .. r end
  end
  t.eq(#want, 2, "сценарий: обе строки есть на странице")
  local got = {}
  for _, l in ipairs(log) do
    if l:find("riddle: TEST status ", 1, true) then got[#got + 1] = l end
  end
  t.eq(table.concat(got, "\n"), table.concat(want, "\n"))
  t.ok(got[2]:find("1 234 документа, 3 базы", 1, true), got[2])
  local all = table.concat(log, "\n")
  for _, secret in ipairs({ "Secret", "HomeNet", "192.0.2.10", "Could not find" }) do
    t.ok(not all:find(secret, 1, true), "в логе нет «" .. secret .. "»: " .. all)
  end
end

function T.test_status_that_did_not_open_logs_nothing()
  local d = diary(false)
  d:openStatus("triangle")
  t.eq(#log, 0, table.concat(log, "\n"))
end

t.run(T)
