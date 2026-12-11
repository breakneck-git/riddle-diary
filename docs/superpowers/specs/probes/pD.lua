require("setupkoenv")
local SQ3 = require("lua-ljsqlite3/init"); local json = require("rapidjson")
local db = SQ3.open("/var/local/trove-kindle/trove.db", "ro")
local function cols(t) local r = db:exec("PRAGMA table_info(" .. t .. ")"); local o = {}; for i = 1, #r[1] do o[#o+1] = r[2][i] end; return o end
local function enc(v) if v == nil then return "ABSENT" end; return json.encode(v) end
print("sqlite", db:rowexec("select sqlite_version()"), "journal_mode", db:rowexec("PRAGMA journal_mode"))
for _, t in ipairs{"data_sources", "sync_meta", "sync_state"} do print("columns " .. t .. ": " .. table.concat(cols(t), ", ")) end
print("== 1. parent / database_parent")
local r = db:exec("SELECT collection, schema_json FROM data_sources ORDER BY rowid")
local schemas = {}
for i = 1, #r[1] do
  local c, raw = r[1][i], r[2][i]
  local s = raw and json.decode(raw) or nil; schemas[c] = s
  if not s then print(c, "schema_json: NULL/empty") else
    local keys = {}; for k in pairs(s) do keys[#keys+1] = k end; table.sort(keys)
    print(c, "| top keys: " .. table.concat(keys, ",")); print("   parent=" .. enc(s.parent)); print("   database_parent=" .. enc(s.database_parent))
  end
end
print("== 2. properties of tasks, pokupki")
for _, c in ipairs{"tasks", "pokupki"} do
  local s = schemas[c]; print("-- " .. c)
  local names = {}; for n in pairs(s.properties or {}) do names[#names+1] = n end; table.sort(names)
  for _, n in ipairs(names) do
    local p = s.properties[n]; local line = "  " .. n .. " : " .. tostring(p.type)
    local body = p[p.type]
    if (p.type == "select" or p.type == "status" or p.type == "multi_select") and type(body) == "table" then
      local o = {}; for _, x in ipairs(body.options or {}) do o[#o+1] = x.name end
      line = line .. " | options: " .. table.concat(o, "; ")
      if p.type == "status" then
        if body.groups == nil then line = line .. " | groups: ABSENT" else
          local g = {}; for _, x in ipairs(body.groups) do g[#g+1] = x.name .. "(" .. #(x.option_ids or {}) .. " ids)" end
          line = line .. " | groups: " .. table.concat(g, "; ")
        end
      end
    end
    print(line)
  end
end
print("== 3. sync_meta, sync_state")
local m = db:exec("SELECT * FROM sync_meta WHERE key IN ('db_schema','db_read_schema')")
if m then for i = 1, #m[1] do print("  ", m[1][i], "=", tostring(m[2][i])) end else print("  no rows") end
local allk = db:exec("SELECT key FROM sync_meta ORDER BY 1"); local ks = {}; for i = 1, #allk[1] do ks[#ks+1] = allk[1][i] end; print("  all sync_meta keys: " .. table.concat(ks, ", "))
local st = db:exec("SELECT collection, success_at, full_success_at, data_rev FROM sync_state ORDER BY rowid")
for i = 1, #st[1] do print("  ", st[1][i], tostring(st[2][i]), tostring(st[3][i]), tostring(st[4][i])) end
db:close()
