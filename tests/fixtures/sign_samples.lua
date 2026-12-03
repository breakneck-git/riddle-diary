-- Синтетические «образцы владельца» для знаков v2 (план 2026-12-03-signs-v2, Task 1): по знаку signs.N = 3 рисунка, как
-- их дало бы обучение на шпаргалке, — одна форма, чуть другие место, размер и наклон. Рисунок — список штрихов
-- { p = { x1, y1, … } }, экранные px; точки — вершины ломаной (glyph передискретизует её по длине).
-- Формы — бывшие шаблоны v1 (riddle/sign_shapes.lua, 3adb695); ночь — звезда одним штрихом (спека, «Решено» 1).
local V = require("sign_variants")

local function stroke(...) return { p = { ... } } end

-- пятиконечная звезда одним штрихом: вершины через одну, центр (cx, cy), радиус r
local function star(cx, cy, r)
  local p = {}
  for i = 0, 5 do
    local a = math.rad(-90 + i * 144)
    p[#p + 1], p[#p + 2] = cx + r * math.cos(a), cy + r * math.sin(a)
  end
  return { { p = p } }
end

local BASE = {
  up = { stroke(380, 700, 380, 300, 300, 400, 380, 300, 460, 400) },
  down = { stroke(380, 300, 380, 700, 300, 600, 380, 700, 460, 600) },
  square = { stroke(200, 300, 550, 300, 550, 650, 200, 650, 200, 300) },
  bolt = { stroke(460, 250, 320, 480, 440, 480, 300, 750) },
  night = star(380, 500, 200),
  yes = { stroke(250, 480, 340, 620, 520, 300) }, -- галочка одним штрихом
}

-- три рисунка одной руки: как есть; сдвинут и чуть крупнее с наклоном вправо; сдвинут и чуть мельче с наклоном влево
local M = {}
for name, d in pairs(BASE) do
  M[name] = { d, V.moved(d, 3, 1.08, 40, 30), V.moved(d, -3, 0.92, -30, -20) }
end

-- книга знаков из этих образцов (signs.entry), как её даёт обучение: names — имена знаков (nil — signs.LIST).
-- Одно место для tests/signs_spec.lua и стенда виджета (tests/status_page_spec.lua)
function M.book(names)
  local signs = require("riddle.signs")
  local b = {}
  for _, name in ipairs(names or signs.LIST) do b[name] = signs.entry(M[name]) end
  return b
end

return M
