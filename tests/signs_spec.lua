-- Знаки v2 (спека 2026-12-03-signs-v2): riddle.signs узнаёт знак по образцам руки владельца — «книге» { [имя] =
-- signs.entry(образцы) } — тем же glyph.match, что и ключ печати; порог знака — по разбросу его образцов, размер — по
-- большей стороне рамки. Необученный знак не срабатывает. Ложное срабатывание хуже пропуска: две доли ≤ 1 — знака нет.
local t = require("t")
local glyph = require("riddle.glyph")
local signs = require("riddle.signs")
local V = require("sign_variants")
local S = require("fixtures.sign_samples")
local R = require("fixtures.rose_strokes")
local TR = require("fixtures.triangle_strokes")
local O = require("fixtures.rose_owner")

local T = {}

-- наклон руки в пределах разброса образцов фикстуры (±3°): варианты дальше этого — дело калибровки (план, Task 6)
local TILT = 3

local book_of = S.book

function T.test_list_and_constants()
  t.eq(table.concat(signs.LIST, ","), "up,down,square,bolt,night,pin,yes,no,ask,maybe,thanks,wow")
  for _, name in ipairs(signs.LIST) do t.ok(signs.KIND[name], "вид знака " .. name) end
  for _, name in ipairs({ "up", "down", "square", "bolt", "night" }) do t.eq(signs.KIND[name], "control", name) end
  t.eq(signs.KIND.pin, "mode")
  for _, name in ipairs({ "yes", "no", "ask", "maybe", "thanks", "wow" }) do t.eq(signs.KIND[name], "answer", name) end
  t.eq(signs.N, 3)
  t.eq(signs.K, 1.25)
  t.eq(signs.LIMIT_MIN, 1.5)
  t.eq(signs.LIMIT_MAX, 2.5)
  t.eq(signs.SIZE, 100)
  t.eq(signs.SIZE_SHARE, 0.5)
  t.eq(signs.STRAY, 0.15)
  t.eq(signs.KEY_MARGIN, 1.0)
  t.eq(signs.MAX_STROKES, glyph.MAX_STROKES)
  for _, name in ipairs(signs.LIST) do t.eq(#S[name], signs.N, "образцов фикстуры " .. name) end
end

-- необученный знак не срабатывает: вшитых шаблонов нет
function T.test_untrained_never_fires()
  for _, book in ipairs({ {}, false }) do
    local name, best = signs.detect(S.up[1], book or nil)
    t.eq(name, false)
    t.eq(best, math.huge)
  end
  t.eq((signs.detect(S.up[1], book_of({ "down" }))), false, "обучен только ↓")
end

-- свой образец узнаётся по двум другим; варианты образца (место, размер, наклон в пределах разброса, порядок и
-- направление) — по всей книге
function T.test_own_samples_and_variants()
  local book = book_of()
  for _, name in ipairs(signs.LIST) do
    for i, d in ipairs(S[name]) do
      local rest = {}
      for j, o in ipairs(S[name]) do if j ~= i then rest[#rest + 1] = o end end
      t.eq((signs.detect(d, { [name] = signs.entry(rest) })), name, name .. " образец " .. i .. " по двум другим")
      for v, strokes in pairs(V.of(name, d, TILT)) do
        local got, share = signs.detect(strokes, book)
        t.eq(got, name, string.format("%s образец %d вариант %s (доля %.2f)", name, i, v, share))
      end
    end
  end
end

-- вариант знака a (с полным наклоном руки) не узнаётся знаком b, когда своего знака в книге нет
function T.test_never_other_sign()
  for _, a in ipairs(signs.LIST) do
    local others = {}
    for _, b in ipairs(signs.LIST) do if b ~= a then others[#others + 1] = b end end
    local book = book_of(others)
    for i, d in ipairs(S[a]) do
      for v, strokes in pairs(V.of(a, d)) do
        local got, share = signs.detect(strokes, book)
        t.eq(got, false, string.format("%s %d %s узнан как %s (доля %.2f)", a, i, v, tostring(got), share))
      end
    end
  end
end

-- порог: K × наибольшее расстояние образца до остальных, в пределах [LIMIT_MIN, LIMIT_MAX]
function T.test_limit_bounds()
  t.eq(signs.limit({ S.up[1], S.up[1], S.up[1] }), signs.LIMIT_MIN, "три одинаковых — нижний предел")
  t.eq(signs.limit({ S.up[1], S.bolt[1], S.night[1] }), signs.LIMIT_MAX, "три разных — верхний предел")
  local o = { dist = math.huge, size = 0 }
  for _, name in ipairs(signs.LIST) do
    local loo = 0
    for i, d in ipairs(S[name]) do
      local rest = {}
      for j, x in ipairs(S[name]) do if j ~= i then rest[#rest + 1] = x end end
      loo = math.max(loo, select(2, glyph.match(d, rest, o)))
    end
    local want = math.max(signs.LIMIT_MIN, math.min(signs.LIMIT_MAX, signs.K * loo))
    local got, got_loo = signs.limit(S[name])
    t.ok(math.abs(got - want) < 1e-9, string.format("%s: %.3f против %.3f", name, got, want))
    t.eq(got_loo, loo, "LOO вторым значением: " .. name)
  end
end

-- образец с другим числом штрихов с остальными не сравним (glyph.match -> math.huge): в LOO не берётся, порог — по
-- сравнимым парам, третьим значением — сколько пар несравнимы (живой лог 2026-12-05: «sign limit bolt=2.50 loo=inf» —
-- порог зажимался в LIMIT_MAX, и широкая молния ловила стрелки)
function T.test_limit_skips_incomparable()
  local two = { S.up[1][1], { p = { 300, 400, 460, 400 } } }
  local three = { S.up[1][1], { p = { 300, 400, 460, 400 } }, { p = { 300, 700, 460, 700 } } }
  local tilted = V.moved(S.up[1], 12, 1, 0, 0)
  local pair = select(2, glyph.match(S.up[1], { tilted }, { dist = math.huge, size = 0, measure = glyph.span }))
  local want = signs.K * pair
  t.ok(want > signs.LIMIT_MIN and want < signs.LIMIT_MAX, string.format("пара внутри пределов: %.3f", want))
  local limit, loo, bad = signs.limit({ S.up[1], two, tilted })
  t.ok(math.abs(limit - want) < 1e-9, string.format("порог из сравнимой пары: %.3f против %.3f", limit, want))
  t.ok(math.abs(loo - pair) < 1e-9, "LOO из сравнимой пары")
  t.eq(bad, 2, "две пары с двухштриховым несравнимы")
  limit, loo, bad = signs.limit({ S.up[1], two, three })
  t.eq(limit, signs.LIMIT_MIN, "сравнимых пар нет — нижний предел, не верхний")
  t.eq(loo, 0)
  t.eq(bad, 3)
  t.eq(select(3, signs.limit(S.up)), 0, "все сравнимы — несравнимых пар нет")
  local book = { up = signs.entry({ S.up[1], two, tilted }) }
  t.ok(math.abs(book.up.limit - want) < 1e-9, "запись книги — тот же порог")
end

-- ворота размера — по большей стороне рамки: половина самого мелкого образца, не меньше SIZE
function T.test_size_gate()
  local size = signs.size(S.up)
  local smallest = math.huge
  for _, d in ipairs(S.up) do smallest = math.min(smallest, glyph.span(d)) end
  t.eq(size, math.max(signs.SIZE, signs.SIZE_SHARE * smallest))
  local book = { up = signs.entry(S.up) }
  local span = glyph.span(S.up[1])
  t.eq((signs.detect(V.moved(S.up[1], 0, (size - 1) / span, 0, 0), book)), false, "меньше ворот на 1 px")
  t.eq((signs.detect(V.moved(S.up[1], 0, (size + 1) / span, 0, 0), book)), "up", "на 1 px больше ворот — знак")
  t.eq(signs.size({ V.moved(S.up[1], 0, 0.2, 0, 0) }), signs.SIZE, "не меньше SIZE")
end

-- узкие знаки: по меньшей стороне они мельче любых ворот, по большей — знак
function T.test_thin_signs_by_span()
  local narrow = { { p = { 380, 650, 380, 300, 350, 340, 380, 300, 410, 340 } } } -- ширина 60 px
  local book = { up = signs.entry({ narrow, V.moved(narrow, 2, 1.05, 20, 10), V.moved(narrow, -2, 0.95, -10, 5) }) }
  t.eq((signs.detect(V.moved(narrow, 0, 1, 50, 0), book)), "up", "↑ шириной 60 px")
  local bang = { { p = { 380, 200, 380, 500 } }, { p = { 378, 560, 382, 564 } } }
  local bbook = { wow = signs.entry({ bang, V.moved(bang, 2, 1.05, 20, 10), V.moved(bang, -2, 0.95, -10, 5) }) }
  local _, _, why = signs.detect(V.moved(bang, 0, 1, 40, 0), bbook)
  t.ok(why.wow, "«!» дошёл до облака")
end

-- «!» учили с точкой: черта без точки — не «!» (и не другой знак), с точкой — «!» (спека, «Решено» 8)
function T.test_bang_dot_kept()
  local book = book_of()
  local bar = { S.wow[1][1] }
  t.eq((signs.detect(V.moved(bar, 0, 1, 40, 0), book)), false, "«|» без точки")
  t.eq((signs.detect(V.moved(S.wow[1], 0, 1, 40, 0), book)), "wow", "«!» с точкой")
end

-- две доли ≤ 1 — знака нет, в why — оба имени
function T.test_ambiguous_is_no_sign()
  local book = { up = signs.entry(S.up), up2 = signs.entry(S.up) }
  local got, _, why = signs.detect(S.up[1], book)
  t.eq(got, false)
  t.ok(why.ambiguous and why.ambiguous:find("up", 1, true) and why.ambiguous:find("up2", 1, true),
    tostring(why.ambiguous))
end

-- несколько знаков в своём пороге (доля ≤ 1): побеждает ближайший по расстоянию, если следующий дальше него не меньше
-- чем в signs.CLEAR раз; иначе знака нет. Сравнивается само расстояние, не доля: у знаков разные пороги. Книга — по
-- одному образцу на знак (↑ с наклоном), порог у всех LIMIT_MAX — все в пороге
function T.test_clear_winner_among_hits()
  t.eq(signs.CLEAR, 1.5)
  local RAW = { dist = math.huge, size = 0, measure = glyph.span }
  local function at(deg)
    local d = V.moved(S.up[1], deg, 1, 0, 0)
    return d, select(2, glyph.match(S.up[1], { d }, RAW))
  end
  local function book(degs)
    local b = {}
    for name, deg in pairs(degs) do b[name] = { drawings = { (at(deg)) }, limit = signs.LIMIT_MAX, size = signs.SIZE } end
    return b
  end
  local _, d10 = at(10)
  local _, d15 = at(15)
  local _, d20 = at(20)
  t.ok(d20 >= signs.CLEAR * d10 and d20 < signs.CLEAR * d15 and d20 < signs.LIMIT_MAX,
    string.format("расстояния %.2f %.2f %.2f", d10, d15, d20))
  local got, _, why = signs.detect(S.up[1], book({ a = 10, b = 20 }))
  t.eq(got, "a", "вдвое ближе — победа")
  t.eq(why.ambiguous, nil)
  t.eq((signs.detect(S.up[1], book({ a = 10, b = 20, c = 20 }))), "a", "следующих двое — та же победа")
  got, _, why = signs.detect(S.up[1], book({ a = 15, b = 20 }))
  t.eq(got, false, "ближе меньше чем в CLEAR раз — знака нет")
  t.eq(why.ambiguous, "a,b")
end

-- живой лог 2026-12-10: стрелка ↓ владельца 6 раз из 7 «ambiguous=bolt,down» (down 0.49–0.72, bolt 0.58–0.69), а
-- молния от стрелки далеко (down 1.41–1.61). Молния обучена рыхло: образцы разные, один в два штриха — порог молнии
-- LIMIT_MAX, у тугой стрелки — LIMIT_MIN. Доля делит расстояние на свой порог, и широкий порог молнии делал её
-- «ближе», чем она есть: стрелка ближе к ↓ в 2,4 раза, а по долям — только в 1,4 (< CLEAR)
function T.test_wide_limit_does_not_steal_arrow()
  local function st(...) return { p = { ... } } end
  local hooked = { st(380, 300, 380, 640, 330, 560, 400, 700, 450, 620) } -- молния владельца, похожая на стрелку
  local wide = { st(500, 250, 300, 480, 480, 480, 280, 750) }
  local two = { st(460, 250, 320, 480, 440, 480), st(440, 480, 300, 750) }
  local book = { down = signs.entry(S.down), bolt = signs.entry({ hooked, wide, two }) }
  t.eq(book.down.limit, signs.LIMIT_MIN)
  t.eq(book.bolt.limit, signs.LIMIT_MAX)
  local arrow = V.moved(S.down[1], 9, 1, 0, 0)
  local _, _, why = signs.detect(arrow, book)
  t.ok(why.bolt <= 1 and why.bolt < signs.CLEAR * why.down,
    string.format("доли как в логе: down=%.2f bolt=%.2f", why.down, why.bolt))
  t.eq((signs.detect(arrow, book)), "down", "стрелка — ↓")
  t.eq((signs.detect(V.moved(S.down[1], 6, 1, 0, 0), book)), "down")
  t.eq((signs.detect(V.moved(S.bolt[1], 0, 1, 0, 0), book)), "bolt", "молния — молния")
  t.eq((signs.detect(S.square[1], book)), false, "чужой штрих — нет знака")
end

-- по доле первый один знак (широкий порог), по расстоянию другой ближе не меньше чем в CLEAR раз: побеждает ближний
function T.test_distance_beats_share()
  local RAW = { dist = math.huge, size = 0, measure = glyph.span }
  local near, far = V.moved(S.up[1], 10, 1, 0, 0), V.moved(S.up[1], 16, 1, 0, 0)
  local dn = select(2, glyph.match(S.up[1], { near }, RAW))
  local df = select(2, glyph.match(S.up[1], { far }, RAW))
  t.ok(df >= signs.CLEAR * dn, string.format("сценарий: %.2f и %.2f", dn, df))
  local got, _, why = signs.detect(S.up[1], {
    tight = { drawings = { near }, limit = signs.LIMIT_MIN, size = signs.SIZE },
    wide = { drawings = { far }, limit = signs.LIMIT_MAX, size = signs.SIZE },
  })
  t.ok(why.wide < why.tight and why.tight <= 1, string.format("по доле первый wide: %.3f %.3f", why.wide, why.tight))
  t.eq(got, "tight")
  t.eq(why.ambiguous, nil)
end

-- why — доля порога по каждому знаку, дошедшему до облака; best — наименьшая доля
function T.test_why_shares()
  local name, best, why = signs.detect(S.up[1], book_of())
  t.eq(name, "up")
  t.ok(why.up <= 1, "своя доля " .. tostring(why.up))
  t.ok(why.down > 1, "чужая доля " .. tostring(why.down))
  t.eq(best, why.up, "best — наименьшая доля")
end

-- чужие рисунки (фикстуры треугольника, розы, живые розы владельца, буквы и слова) — не знак; рисунки из ALIKE модуля
-- фикстур (квадрат одним штрихом у треугольника) — свой знак
function T.test_fixtures_not_signs()
  local book = book_of()
  local sets = { triangle_strokes = TR, rose_strokes = R, rose_owner = O }
  local n = 0
  for set, mod in pairs(sets) do
    for name, d in pairs(V.drawings(mod)) do
      n = n + 1
      local got, share = signs.detect(d, book)
      t.eq(got, (mod.ALIKE or {})[name] or false, string.format("%s.%s (доля %.2f)", set, name, share))
    end
  end
  t.ok(n > 80, "фикстур в матрице: " .. n)
end

-- обязательная пара спеки v1: одиночный крест розы — не ↓
function T.test_cross_only_not_down()
  local got, _, why = signs.detect(R.cross_only, book_of())
  t.eq(got, false)
  t.ok(not why.down or why.down > 1, "крест дальше порога ↓: " .. tostring(why.down))
end

-- мимо ворот: страница слов, пустая страница, мелкий росчерк — не знак
function T.test_gates_miss()
  local many = {}
  for i = 1, signs.MAX_STROKES + 1 do many[i] = { p = { i * 40, 300, i * 40 + 30, 500 } } end
  for label, strokes in pairs({ many = many, empty = {}, tiny = { { p = { 300, 300, 330, 340, 300, 380 } } } }) do
    local name, best = signs.detect(strokes, book_of())
    t.eq(name, false, label)
    t.eq(best, math.huge, label)
  end
end

-- контракт Diary:isSign: detect(strokes), CRITERIA, MAX_STROKES
function T.test_detector_contract()
  local det = signs.detector(book_of())
  t.eq(det.CRITERIA, signs.LIST)
  t.eq(det.MAX_STROKES, signs.MAX_STROKES)
  t.eq((det.detect(S.bolt[2])), "bolt")
  t.eq((signs.detector(nil).detect(S.bolt[2])), false, "без книги — не знак")
end

-- обучение (план, Task 3): рисунок -> вердикт; принятые рисунки acc не меняются, новый список — вторым значением
local function train_all(drawings, ctx)
  local acc, verdicts = {}, {}
  for i, d in ipairs(drawings) do verdicts[i], acc = signs.train(acc, d, ctx or {}) end
  return verdicts, acc
end

function T.test_train_three_alike_saved()
  local verdicts, acc = train_all(S.yes)
  t.eq(table.concat(verdicts, ","), "again,again,saved")
  t.eq(#acc, signs.N)
  for i = 1, signs.N do t.eq(acc[i], S.yes[i], "рисунок " .. i .. " принят как есть") end
end

function T.test_train_keeps_acc()
  local acc = { S.yes[1] }
  local verdict, acc2 = signs.train(acc, S.yes[2], {})
  t.eq(verdict, "again")
  t.eq(#acc, 1, "принятые не меняются")
  t.eq(#acc2, 2)
end

function T.test_train_triangle_taken()
  local verdict, acc2 = signs.train({}, TR.equilateral, {})
  t.eq(verdict, "taken")
  t.eq(#acc2, 0)
end

-- рисунок в пороге ключа печати с запасом — свой вердикт "key" (не «занят», как треугольник): в лог — расстояние до
-- ключа (живой лог 2026-12-10: молния владельца «taken» 19 раз из 21, причина в логе не видна)
function T.test_train_key_taken()
  local verdict, acc2, near = signs.train({}, S.up[1], { key = S.up })
  t.eq(verdict, "key", "рисунок совпал с ключом печати")
  t.eq(#acc2, 0)
  t.eq(near.key, 0, "расстояние до ключа")
  t.eq((signs.train({}, S.yes[1], { key = S.up })), "again", "далеко от ключа — принят")
end

-- разброс руки владельца и есть образец (лог Kindle 2026-12-04: второй ↑ 8 раз подряд «не похож», d 7–9): рисунок,
-- прошедший ворота и ключ, принимается всегда; третьим значением — числа для лога: наименьшее расстояние до принятых и
-- ворота промаха glyph.match ("count" — другое число штрихов, "dist" — дальше glyph.DIST, nil — похож)
function T.test_train_accepts_owner_spread()
  local drawings = { S.up[1], S.yes[1], S.maybe[1] } -- разные по форме
  local acc, verdicts, near = {}, {}, {}
  for i, d in ipairs(drawings) do verdicts[i], acc, near[i] = signs.train(acc, d, {}) end
  t.eq(table.concat(verdicts, ","), "again,again,saved")
  t.eq(#acc, signs.N)
  t.eq(near[1], nil, "первому сравнивать не с чем")
  t.ok(near[2].dist > glyph.DIST and near[2].dist < math.huge, "✓ после ↑: " .. tostring(near[2].dist))
  t.eq(near[2].gate, "dist")
  local _, _, alike = signs.train({ S.yes[1] }, S.yes[2], {})
  t.ok(alike.dist <= glyph.DIST, tostring(alike.dist))
  t.eq(alike.gate, nil, "похож — ворот промаха нет")
end

-- рисунок, несравнимый ни с одним принятым (другое число штрихов, glyph.match -> math.huge): обучение заново с него —
-- набор без сравнимых пар порог по ним не посчитает (живой лог 2026-12-10: bad=3, порог упал в LIMIT_MIN)
function T.test_train_incomparable_restarts()
  local acc = { S.up[1], S.yes[1] }
  local verdict, acc2, near = signs.train(acc, S.no[1], {})
  t.eq(verdict, "restart")
  t.eq(#acc2, 1)
  t.eq(acc2[1], S.no[1], "первый — новый рисунок")
  t.eq(#acc, 2, "принятые не меняются")
  t.eq(near.dist, math.huge)
  t.eq(near.gate, "count")
  t.eq((signs.train({ S.up[1], S.no[1] }, S.yes[1], {})), "saved", "сравним хоть с одним — принят")
end

function T.test_train_strokes()
  local many = {}
  for i = 1, signs.MAX_STROKES + 1 do many[i] = { p = { i * 40, 300, i * 40 + 30, 500 } } end
  t.eq((signs.train({}, many, {})), "strokes")
  t.eq((signs.train({}, {}, {})), "strokes", "пустая страница")
end

function T.test_train_size()
  local small = V.moved(S.yes[1], 0, (signs.SIZE - 10) / glyph.span(S.yes[1]), 0, 0)
  t.eq((signs.train({}, small, {})), "size")
end

-- ✓ с большей стороной 120 px: меньше glyph.SIZE (150), больше signs.SIZE (100) — обучается (ревью mvp)
function T.test_train_small_sign()
  local small = {}
  for i, d in ipairs(S.yes) do small[i] = V.moved(d, 0, 120 / glyph.span(d), 0, 0) end
  t.ok(glyph.span(small[1]) < glyph.SIZE and glyph.span(small[1]) > signs.SIZE, tostring(glyph.span(small[1])))
  local verdicts = train_all(small)
  t.eq(table.concat(verdicts, ","), "again,again,saved")
end

t.run(T)
