-- Знаки v2 (спека 2026-12-03-signs-v2): рисунок пером -> имя знака по образцам руки владельца, как ключ печати.
-- «Книга» — { [имя] = signs.entry(образцы) }: образцы владелец рисует сам на шпаргалке (riddle.sign_book хранит их на
-- устройстве). Вшитых шаблонов нет: необученный знак не срабатывает — рука владельца была от шаблонов v1 в 3.7–4.5
-- порога (живой прогон 2026-12-03). Один распознаватель на все знаки — glyph.match; порог знака — по разбросу его
-- образцов, размер — по большей стороне рамки (glyph.span). Ложное срабатывание хуже пропуска: две доли ≤ 1 — знака
-- нет. Чистые функции без KOReader.
local glyph = require("riddle.glyph")

local signs = {}

-- знаки в порядке строки лога и шпаргалки
signs.LIST = { "up", "down", "square", "bolt", "night", "pin", "yes", "no", "ask", "maybe", "thanks", "wow" }
-- вид знака (Diary:onPageDone): управление устройством (riddle.control); режим — булавка открывает шпаргалку; ответ —
-- странице уходит текст вместо PNG
signs.KIND = { up = "control", down = "control", square = "control", bolt = "control", night = "control",
               pin = "mode",
               yes = "answer", no = "answer", ask = "answer", maybe = "answer", thanks = "answer", wow = "answer" }
-- образцов на знак (обучение на шпаргалке)
signs.N = 3
-- порог знака: K × наибольшее расстояние образца до остальных, не ниже LIMIT_MIN и не выше LIMIT_MAX. Не glyph.DIST
-- (3.0): на 3.0 чужие фигуры уже проходят (крест розы против ↓ 2.97, ↑ против молнии 2.94 на синтетике v1), свои пары
-- ключа — до 2.22. Числа — до калибровки по руке владельца (спека, ASSUMPTION 1)
signs.K = 1.25
signs.LIMIT_MIN = 1.5
signs.LIMIT_MAX = 2.5
-- несколько знаков в своём пороге: ближайший побеждает, если следующий дальше не меньше чем в CLEAR раз (живой лог
-- 2026-12-05: обученная ↑ владельца 0.25–0.43 против молнии 0.83–0.97 — «два знака сразу» 7 раз подряд); иначе знака нет
signs.CLEAR = 1.5
-- ворота размера по большей стороне рамки: не меньше SIZE px и не меньше SIZE_SHARE самого мелкого образца
signs.SIZE = 100
signs.SIZE_SHARE = 0.5
-- допуск лишнего штриха: штрих короче STRAY большей стороны рамки страницы (точка, засечка) пробуется отбросить
-- (спека, «Решено» 8; план, Task 5)
signs.STRAY = 0.15
-- обучение: рисунок знака дальше от ключа печати, чем glyph.DIST + KEY_MARGIN, — живой вариант знака не попадёт в
-- порог ключа, который проверяется первым (спека, «Решено» 4; план, Task 3)
signs.KEY_MARGIN = 1.0
-- штрихов у знака не больше (ворота glyph.match)
signs.MAX_STROKES = glyph.MAX_STROKES

-- сравнение без своего порога и ворот размера: расстояние как есть
local RAW = { dist = math.huge, size = 0, measure = glyph.span }

-- образцы -> порог знака, наибольшее расстояние образца до остальных (LOO), сколько пар образцов несравнимы (оба —
-- для лога обучения). Несравнимое (другое число штрихов, glyph.match -> math.huge) в LOO не берётся: иначе порог
-- зажимается в LIMIT_MAX (живой лог 2026-12-05: «sign limit bolt=2.50 loo=inf», молния ловила стрелки). Сравнимых пар
-- нет — LOO 0, порог LIMIT_MIN (узко)
function signs.limit(drawings)
  local loo, bad = 0, 0
  for i, d in ipairs(drawings) do
    local rest = {}
    for j, o in ipairs(drawings) do
      if j ~= i then rest[#rest + 1] = o end
      if j > i and select(2, glyph.match(d, { o }, RAW)) == math.huge then bad = bad + 1 end
    end
    local _, dist = glyph.match(d, rest, RAW)
    if dist < math.huge then loo = math.max(loo, dist) end
  end
  return math.max(signs.LIMIT_MIN, math.min(signs.LIMIT_MAX, signs.K * loo)), loo, bad
end

-- образцы -> ворота размера знака, px большей стороны рамки
function signs.size(drawings)
  local smallest = math.huge
  for _, d in ipairs(drawings) do smallest = math.min(smallest, glyph.span(d)) end
  return math.max(signs.SIZE, signs.SIZE_SHARE * smallest)
end

-- образцы -> запись книги: образцы, порог, ворота размера (считаются здесь, в файл не пишутся)
function signs.entry(drawings)
  return { drawings = drawings, limit = (signs.limit(drawings)), size = signs.size(drawings) }
end

-- рисунок, книга | nil -> имя знака с долей порога ≤ 1 | false, наименьшая доля (math.huge — ни один знак не дошёл до
-- облака), доли { [имя] = расстояние / порог } по знакам, дошедшим до облака. Доля ≤ 1 — рисунок в пороге знака.
-- Из двух и больше таких знак — ближайший по расстоянию, если следующий дальше не меньше чем в CLEAR раз; иначе знака
-- нет, why.ambiguous = "a,b". Выбор — по расстоянию, не по доле: у знаков разные пороги, и широкий порог рыхло
-- обученного знака делал его «ближе» тугого (живой лог 2026-12-10: ↓ «ambiguous=bolt,down» 6 раз из 7)
function signs.detect(strokes, book)
  local best, why, hits, dist = math.huge, {}, {}, {}
  for name, e in pairs(book or {}) do
    local _, d = glyph.match(strokes, e.drawings, { dist = math.huge, size = e.size, measure = glyph.span })
    if d < math.huge then
      why[name] = d / e.limit
      best = math.min(best, why[name])
      if why[name] <= 1 then hits[#hits + 1], dist[name] = name, d end
    end
  end
  if #hits > 1 then
    table.sort(hits, function(a, b) return dist[a] < dist[b] end)
    local first, second = dist[hits[1]], dist[hits[2]]
    if second > first and second >= signs.CLEAR * first then return hits[1], best, why end -- ничья (0 и 0) — не победа
    table.sort(hits)
    why.ambiguous = table.concat(hits, ",")
    return false, best, why
  end
  return hits[1] or false, best, why
end

-- обучение на шпаргалке: принятые рисунки (не меняются), новый рисунок, ctx { key = рисунки ключа печати | nil } ->
-- вердикт, принятые после него, near | nil. Вердикт: "strokes" | "size" | "taken" — ворота glyph.fits по мере знаков;
-- "key" — рисунок в пороге ключа с запасом KEY_MARGIN (ключ проверяется первым и переключил бы печать), near.key —
-- расстояние до ключа; "restart" — рисунок не сравним ни с одним принятым (другое число штрихов): принятые уходят, он
-- первый (набор без сравнимых пар порога не даёт — живой лог 2026-12-10, bad=3); иначе
-- принят: "again" — нужен ещё, "saved" — набралось N. На сходство с принятыми не проверяется: разброс руки владельца и
-- есть образец (лог Kindle 2026-12-04: второй ↑ владельца от первого — 7–9, «не похож» 8 раз подряд); порог знака
-- считается по нему (signs.limit). near — только для лога: { dist = наименьшее расстояние до принятых (math.huge — не
-- сравнимы), gate = ворота промаха glyph.match по glyph.DIST: "count" | "dist" | nil — похож }; nil — принятых нет
function signs.train(acc, strokes, ctx)
  local ok, why = glyph.fits(strokes, { measure = glyph.span, size = signs.SIZE })
  if not ok then return why, acc end
  local key = ctx and ctx.key
  if key then
    local hit, d = glyph.match(strokes, key, { dist = glyph.DIST + signs.KEY_MARGIN, measure = glyph.span, size = 0 })
    if hit then return "key", acc, { key = d } end
  end
  local near
  if #acc > 0 then
    local _, dist, gate = glyph.match(strokes, acc, { measure = glyph.span, size = 0 })
    near = { dist = dist, gate = gate }
    if dist == math.huge then return "restart", { strokes }, near end
  end
  local acc2 = {}
  for i, d in ipairs(acc) do acc2[i] = d end
  acc2[#acc2 + 1] = strokes
  return #acc2 < signs.N and "again" or "saved", acc2, near
end

-- книга -> распознаватель в контракте Diary:isSign (как riddle.triangle и riddle.rose): detect, CRITERIA, MAX_STROKES
function signs.detector(book)
  return {
    detect = function(strokes) return signs.detect(strokes, book) end,
    CRITERIA = signs.LIST,
    MAX_STROKES = signs.MAX_STROKES,
  }
end

return signs
