-- Плагин main.lua на поддельной ФС и поддельном UIManager (как devwatch_spec.lua); runner — подделка по интерфейсу
-- riddle.worker (start/busy/cancel), riddle.sync — настоящий.
require("sqlite_shim")
local real_sync = require("riddle.sync")
local real_knowledge = require("riddle.knowledge")

local M = {}

local function fake_env(files, env)
  local fio = setmetatable({
    open = function(path, mode)
      if path:find("^/mnt/us/") or path:find("^/proc/") then
        if mode and mode:find("w") then
          -- запись: содержимое попадает в files[path] при close (как на диске); env.open_fails / env.write_fails —
          -- отказ открытия / записи (полный FAT)
          env.opened_for_write[#env.opened_for_write + 1] = path
          if env.open_fails then return nil, path .. ": No space left on device" end
          local buf = {}
          return { write = function(self, ...)
                     if env.write_fails then return nil, "No space left on device" end
                     for _, x in ipairs{ ... } do buf[#buf + 1] = tostring(x) end
                     return self
                   end,
                   close = function() files[path] = table.concat(buf) return true end }
        end
        if files[path] then return { close = function() end } end
        return nil, path .. ": No such file"
      end
      return io.open(path, mode)
    end,
  }, { __index = io })
  local fos = setmetatable({
    remove = function(path) files[path] = nil return true end,
    rename = function(from, to)
      if files[from] == nil then return nil, from .. ": No such file" end
      files[to], files[from] = files[from], nil
      return true
    end,
    time = function() return env.wall or 100000 end,
    execute = function(cmd) env.execs[#env.execs + 1] = cmd return 0 end, -- команды только записываются
  }, { __index = os })
  return fio, fos
end

-- поддельный runner по интерфейсу riddle.worker: start(kind, fn, opts) -> true | nil, err
local function fake_runner()
  local r = { jobs = {}, cancels = {} }
  function r:start(kind, fn, opts)
    if self.cur then return nil, "busy" end
    self.cur = { kind = kind, fn = fn, opts = opts }
    self.jobs[#self.jobs + 1] = self.cur
    return true
  end
  function r:busy() return self.cur and self.cur.kind or nil end
  function r:cancel(kind)
    self.cancels[#self.cancels + 1] = kind or "*"
    if self.cur and (not kind or self.cur.kind == kind) then self.cur = nil end
  end
  function r:done(payload, err)
    local job = self.cur
    self.cur = nil
    job.opts.on_done(payload, err)
  end
  return r
end

-- env: token, last_ok, now (монотонные секунды), wall (os.time, иначе 100000), store_fails, tasks_source, files
-- (файлы устройства), real_store (настоящий riddle.knowledge вместо подделки); env.execs — команды os.execute
function M.load_plugin(env)
  local LOG, widgets = {}, {}
  local runner = fake_runner()
  local opened = { n = 0 }
  local function log(...)
    local parts = {}
    for i = 1, select("#", ...) do parts[#parts + 1] = tostring((select(i, ...))) end
    LOG[#LOG + 1] = table.concat(parts, " ")
  end
  -- timers: каждая постановка с её задержкой { s, fn } — queue её не помнит
  local ui = { queue = {}, timers = {}, restarts = 0 }
  function ui:scheduleIn(s, fn)
    self.queue[#self.queue + 1] = fn
    self.timers[#self.timers + 1] = { s = s, fn = fn }
  end
  function ui:restartKOReader() self.restarts = self.restarts + 1 end
  function ui:nextTick() end
  function ui:show() end
  local stubs = {
    ["datastorage"] = {},
    ["luasettings"] = {},
    ["ui/uimanager"] = ui,
    ["ui/widget/container/widgetcontainer"] = { extend = function(_, o) return o end },
    ["libs/libkoreader-lfs"] = {},
    ["logger"] = { info = log, warn = log, err = log },
    ["ui/time"] = { monotonic = function() return env.now or 0 end, to_s = function(x) return x end,
                    to_ms = function(x) return x * 1000 end },
    ["riddle.app"] = { new_controller = function()
      return { on_sleep = function() end, seal = { closes_on_sleep = function() return false end } }
    end,
                       hosts = function() return {} end },
    ["riddle.config"] = { load = function()
      return { seal = { on = false }, notion_token = env.token, tasks_source = env.tasks_source }
    end },
    ["riddle.http"] = {},
    ["riddle.llm"] = { providers = function() return {} end },
    ["riddle.memory"] = { open = function() return {} end },
    ["riddle.worker"] = { koreader_sys = function() return {} end, new = function() return runner end,
                          rss_kb = function()
                            if env.rss_fails then error("rss boom") end
                            return env.parent_rss
                          end },
    ["riddle.sync"] = real_sync,
    ["riddle.knowledge"] = env.real_store and real_knowledge or {
      PATH = "/mnt/us/riddle/knowledge.sqlite3",
      open = function(path)
        if env.store_fails then error("no sqlite") end
        opened.n = opened.n + 1
        opened.path = path
        return { meta = function(_, k)
                   if env.meta_fails then error("disk I/O error") end
                   return k == "last_ok" and env.last_ok or nil
                 end,
                 stats = function()
                   opened.stats = (opened.stats or 0) + 1
                   if env.stats_fails then error("disk I/O error") end
                   return { docs = 7, chars = 100, collections = 2 }
                 end,
                 close = function() opened.closed = (opened.closed or 0) + 1 end }
      end,
    },
    ["riddle_diarywidget"] = { new = function(_, o) widgets[#widgets + 1] = o; return o end },
  }
  for name, mod in pairs(stubs) do package.loaded[name] = mod end
  package.loaded["riddlediary/state"] = nil
  local chunk = assert(loadfile("plugin/riddlediary.koplugin/main.lua"))
  local files = env.files or {}
  env.opened_for_write, env.execs = {}, {}
  local fio, fos = fake_env(files, env)
  local gc = {}
  local function spy_gc(opt, ...)
    gc[#gc + 1] = opt or "collect"
    return collectgarbage(opt == "restart" and "count" or opt, ...)
  end
  setfenv(chunk, setmetatable({ io = fio, os = fos, collectgarbage = spy_gc }, { __index = _G }))
  return { plugin = chunk(), runner = runner, LOG = LOG, widgets = widgets, opened = opened, ui = ui,
           gc = gc, files = files, env = env }
end

-- сколько строк лога содержат needle
function M.count(LOG, needle)
  local n = 0
  for _, line in ipairs(LOG) do if line:find(needle, 1, true) then n = n + 1 end end
  return n
end

return M
