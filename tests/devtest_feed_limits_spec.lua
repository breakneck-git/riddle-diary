-- devtest feed= идёт к модели с пределами живого ответа (app: путь ответа, ANSWER_*), а не синхронными 4 с / 8 с:
-- иначе подача показывает отказы, которых владелец не увидит. Контроллер и цепочка настоящие, http — подделка, у которой
-- модель отвечает за ANSWER_S: попытка с потолком меньше — обрыв в ожидании ответа, как luasec ("wantread", "wait").
require("sqlite_shim")
local t = require("t")
local json = require("dkjson")
local stand = require("seal_stand")

local log = {}
local function stub(name, mod) package.preload[name] = function() return mod end end
local function put(...)
  local parts = {}
  for i = 1, select("#", ...) do parts[#parts + 1] = tostring((select(i, ...))) end
  log[#log + 1] = table.concat(parts, " ")
end
stub("device", { screen = {} })
stub("ui/uimanager", {})
stub("logger", { info = put, warn = put, err = put, dbg = function() end })
stub("ui/time", { monotonic = function() return 0 end, to_ms = function(x) return x end })
stub("libs/libkoreader-lfs", {
  dir = function(path)
    local list = {}
    for name in io.popen('ls "' .. path .. '"'):lines() do list[#list + 1] = name end
    local i = 0
    return function() i = i + 1; return list[i] end
  end,
  attributes = function() return nil end,
})

local app = require("riddle.app")
local devtest = require("riddle.devtest")

local DIR = os.tmpname()
os.remove(DIR)
os.execute('mkdir -p "' .. DIR .. '/devsamples" "' .. DIR .. '/samples"')
local f = io.open(DIR .. "/devsamples/a.png", "wb"); f:write("png"); f:close()

local Diary = {}
function Diary:schedule(_, fn) self.queue[#self.queue + 1] = fn end
devtest.install(Diary, { rssKB = function() return 0 end, RIDDLE_DIR = DIR })

local ANSWER_S = 5.5
local REPLY = "Ответ пришёл за пять секунд."

-- провайдеры как на устройстве: gemini-proxy (нативный формат), за ним ключ Gemini
local function feed(line)
  log = {}
  local env = { clock = 0, timeouts = {} }
  local deps = {
    cfg = { gemini_key = "km", seal = stand.none(), providers = { { name = "gemini-proxy",
      url = "https://proxy.example.dev", model = "m", format = "gemini", proxy_auth = "pa" } } },
    http = {
      post = function(_, _, _, timeout_s)
        env.timeouts[#env.timeouts + 1] = timeout_s
        if timeout_s < ANSWER_S then
          env.clock = env.clock + timeout_s
          return nil, "wantread", "wait"
        end
        env.clock = env.clock + ANSWER_S
        local text = json.encode({ read = "запись", reply = REPLY })
        return 200, json.encode({ candidates = { { content = { parts = { { text = text } } }, finishReason = "STOP" } } })
      end,
    },
    memory = require("riddle.memory").open(os.tmpname()),
    clock = function() return env.clock end,
    wall = function() return 1000 end,
    log = put,
    read_file = function() return "PNG" end,
    remove = function() end,
    file_mtime = function() return nil end,
    random = function() return 1 end,
    b64 = function(s) return s end,
  }
  local d = setmetatable({ controller = app.new_controller(deps), queue = {} }, { __index = Diary })
  d:testFeed(line)
  local guard = 0
  while #d.queue > 0 and guard < 50 do
    guard = guard + 1
    table.remove(d.queue, 1)()
  end
  env.all = table.concat(log, "\n")
  return env
end

local T = {}

function T.test_feed_waits_for_a_five_second_answer_like_the_live_path()
  local env = feed("feed=2 gap=1")
  t.eq(select(2, env.all:gsub("riddle: FEED %d/2 %d+ ms, seal [%a]+, png left [%a]+: " .. REPLY, "")), 2, env.all)
  t.ok(not env.all:find("budget", 1, true), env.all)
  t.eq(env.timeouts[1], app.ANSWER_PROXY_ATTEMPT_S, "потолок попытки gemini-proxy — живого пути")
end

t.run(T)
