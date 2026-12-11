-- Документы знания из снимка базы Trove (trove.lua, R:snapshot) и их разделы для промпта — чистыми функциями.
-- Правила те же, что у K:sections (knowledge.lua); равенство держит tests/trove_spec.lua.
local nt = require("riddle.notion_text")
local str = require("riddle.str")

local docs = {}

-- живые страницы снимка документами: { {id, source_id, source_title (nil — вне баз), title, edited, text, chars} … }
function docs.list(snap)
  local out = {}
  local function add(page, source_id, source_title)
    if page.in_trash then return end
    local text = nt.doc(source_title, page, snap.bodies[page.id], snap.titles)
    out[#out + 1] = { id = page.id, source_id = source_id, source_title = source_title,
      title = snap.titles[page.id], edited = page.last_edited_time, text = text, chars = str.utf8_len(text) }
  end
  for _, source in ipairs(snap.sources) do
    local title = nt.title(source)
    for _, page in ipairs(snap.rows[source.id]) do add(page, source.id, title) end
  end
  for _, page in ipairs(snap.loose) do add(page) end
  return out
end

-- текст без названия базы первой строкой: его уже назвал раздел
local function own_text(d)
  local title = d.source_title or ""
  if title ~= "" and (d.text == title or d.text:sub(1, #title + 1) == title .. "\n") then
    return (d.text:sub(#title + 1):gsub("^\n+", ""))
  end
  return d.text
end

-- раздел: базы по названию, вне баз — последним; внутри — по названию документа
local function by_section(a, b)
  if (a.source_title == nil) ~= (b.source_title == nil) then return b.source_title == nil end
  if a.source_title ~= b.source_title then return a.source_title < b.source_title end
  if a.source_id ~= b.source_id then return a.source_id < b.source_id end
  if a.title ~= b.title then return a.title < b.title end
  return a.id < b.id
end

local function by_fresh(a, b)
  if a.edited ~= b.edited then return a.edited > b.edited end
  return a.id < b.id
end

-- { [id] = true } недавно изменённых: документы целиком, пока сумма их знаков ≤ max_chars; не влезший
-- пропускается, следующие ещё могут влезть
local function recent_ids(list, max_chars)
  table.sort(list, by_fresh)
  local ids, total = {}, 0
  for _, d in ipairs(list) do
    if total + d.chars <= max_chars then
      ids[d.id] = true
      total = total + d.chars
    end
  end
  return ids
end

-- { {title (nil — вне баз), total = непустых документов в базе, docs = { {text, edited, title} … }} … }, знаков в
-- отобранных. max_chars — только недавно изменённое до порога; раздел, из которого ничего не отобрано, не отдаётся
function docs.sections(list, max_chars)
  local known = {} -- документ, где кроме названия базы одни пробелы, — не знание
  for _, d in ipairs(list) do
    if own_text(d):find("[^ \t\n\v\f\r]") then known[#known + 1] = d end
  end
  local chosen = max_chars and recent_ids(known, max_chars)
  table.sort(known, by_section)
  local all, total = {}, 0
  local sec, source_id
  for _, d in ipairs(known) do
    if not sec or d.source_id ~= source_id then
      source_id = d.source_id
      sec = { title = d.source_title ~= "" and d.source_title or nil, total = 0, docs = {} }
      all[#all + 1] = sec
    end
    sec.total = sec.total + 1
    if not chosen or chosen[d.id] then
      sec.docs[#sec.docs + 1] = { text = own_text(d), edited = d.edited, title = d.title }
      total = total + d.chars
    end
  end
  local out = {}
  for _, s in ipairs(all) do
    if #s.docs > 0 then out[#out + 1] = s end
  end
  return out, total
end

return docs
