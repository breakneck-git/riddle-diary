-- Шпаргалка знаков и обучение (спека 2026-12-03-signs-v2, «Решено» 3–5, 10; план, Task 3): строка «Знаки ›» страницы
-- состояния открывает шпаргалку, касание строки знака — обучение (три рисунка, файл знака, книга виджета), узнанный
-- знак‑ответ уходит модели текстом. Стенд — tests/diary_stand.lua.
local t = require("t")
local S = require("diary_stand")
local texts = require("riddle.texts")
local signs = require("riddle.signs")
local glyph = require("riddle.glyph")
local status = require("riddle.status")
local SS = require("fixtures.sign_samples")
local sign_book = require("riddle.sign_book")
local TF = require("fixtures.triangle_strokes")
local RF = require("fixtures.rose_strokes")

local run, count, diary, page_done = S.run, S.count, S.diary, S.page_done
local painted, painted_prefix, tmpdir, files = S.painted, S.painted_prefix, S.tmpdir, S.files
local dissolved, not_probe = S.dissolved, S.not_probe

local YES_DRAW = "Нарисуй «да / ок / готово / сделано» — 1 из 3"

local function tap(d, x, y)
  d:penDown(x, y)
  d:penUp()
end

local function tap_rect(d, r) tap(d, r.x + math.floor(r.w / 2), r.y + math.floor(r.h / 2)) end

-- печать открыта, каталог знаков свой, книга пуста
local function open_diary()
  local d = diary()
  d.controller.seal.open = true
  d.signs_dir = tmpdir()
  d.book = {}
  return d
end

local function open_status(d)
  page_done(d, S.strokes_of(TF, "equilateral"))
  run(30) -- режим — в свою очередь, после фразы на экране (приветствие ключа)
  assert(d.status, "страница состояния")
end

local function open_cheat(d)
  open_status(d)
  tap_rect(d, d.status.signs_rect)
  assert(d.cheat, "шпаргалка")
end

local function row(d, name)
  for i, n in ipairs(d.cheat.names) do if n == name then return d.cheat.rects[i] end end
  error("нет строки " .. name)
end

local function start_yes(d)
  open_cheat(d)
  tap_rect(d, row(d, "yes"))
end

local function draw(d, strokes)
  page_done(d, dissolved(strokes))
  run(1)
end

-- страница, ушедшая responder'у: { sign = } или путь PNG; saveSample — сколько раз звался
local function spy(d)
  local s = { got = {}, samples = 0 }
  d.responder = function(page) s.got[#s.got + 1] = page end
  local save = d.saveSample
  d.saveSample = function(...) s.samples = s.samples + 1 return save(...) end
  return s
end

local function exists(path)
  local f = io.open(path)
  if f then f:close() end
  return f ~= nil
end

local function overlap(a, b)
  return a.y < b.y + b.h and b.y < a.y + a.h
end

local T = {}

function T.test_status_row_opens_cheatsheet()
  local d = open_diary()
  open_status(d)
  t.ok(painted(d, "Знаки ›"), table.concat(d.painted, " | "))
  local pushes = #d.pushes
  tap_rect(d, d.status.signs_rect)
  t.eq(d.status, nil, "страница состояния закрыта")
  t.ok(d.cheat, "шпаргалка")
  t.ok(painted(d, "Знаки"), table.concat(d.painted, " | "))
  for _, name in ipairs(signs.LIST) do
    t.ok(painted_prefix(d, texts.signs[name].label), "строка " .. name)
  end
  t.eq(#d.cheat.rects, #signs.LIST)
  t.eq(#d.pushes, pushes + 1, "один push: дневник не мелькает")
  t.eq(d.pushes[#d.pushes], "full")
  t.eq(count("riddle: signs open (status)"), 1, table.concat(S.LOG, "\n"))
  local invites = d.invite
  tap(d, 700, 1000)
  t.eq(d.cheat, nil, "касание вне строк — назад в дневник")
  t.eq(d.invite, invites + 1, "первая строка чистой страницы")
  t.eq(#d.strokes, 0, "касание не оставило чернил")
  t.eq(count("riddle: signs close (touch)"), 1)
end

-- срез 1 целиком: обучить ✓ на шпаргалке → нарисовать ✓ → модель получила «да»
function T.test_train_yes_then_draw_reaches_model()
  local d = open_diary()
  d.devmode, d.rose_dir = true, tmpdir()
  start_yes(d)
  t.ok(d.training, "обучение")
  t.eq(d.training.name, "yes")
  t.ok(painted(d, YES_DRAW), table.concat(d.painted, " | "))
  draw(d, SS.yes[1])
  t.ok(painted(d, "Нарисуй «да / ок / готово / сделано» — 2 из 3"), table.concat(d.painted, " | "))
  draw(d, SS.yes[2])
  draw(d, SS.yes[3])
  t.ok(exists(d.signs_dir .. "/yes.lua"), "файл знака записан")
  t.ok(painted(d, "Запомнил."), table.concat(d.painted, " | "))
  t.eq(d.training, nil)
  t.ok(d.cheat, "снова шпаргалка")
  t.ok(d.book.yes, "книга виджета")
  t.ok(painted(d, texts.signs.yes.label .. " — " .. texts.sign_trained), table.concat(d.painted, " | "))
  tap(d, 700, 1000)
  t.eq(d.cheat, nil)
  local s = spy(d)
  draw(d, SS.yes[2])
  t.eq(#s.got, 1, "страница ушла модели")
  t.eq(type(s.got[1]), "table")
  t.eq(s.got[1].sign, "yes")
  t.eq(s.samples, 0, "PNG не рисовался")
  t.eq(count("riddle: sign yes"), 1, table.concat(S.LOG, "\n"))
end

-- Review Focus 4: на странице обучения треугольник, роза, слово — отказ причиной; ни страницы состояния, ни карты, ни
-- модели, ни файла штрихов devmode
function T.test_training_page_never_other_modes()
  local d = open_diary()
  d.devmode, d.rose_dir = true, tmpdir()
  start_yes(d)
  local probes = S.jobs_of(d, "probe") -- проба модели страницы состояния, с которой пришли
  local recorded = #files(d.rose_dir) -- треугольник, открывший страницу состояния
  draw(d, S.strokes_of(TF, "equilateral"))
  t.eq(d.status, nil, "треугольник не открыл страницу состояния")
  t.ok(painted(d, texts.key_taken), table.concat(d.painted, " | "))
  draw(d, S.strokes_of(RF, "rose_ccw"))
  t.eq(d.map, nil, "роза не открыла карту")
  local many = {}
  for i = 1, glyph.MAX_STROKES + 1 do many[i] = { p = { 100 + i * 60, 300, 130 + i * 60, 500 } } end
  draw(d, many)
  t.ok(painted(d, "Не больше четырёх штрихов."), table.concat(d.painted, " | "))
  run(120)
  t.eq(not_probe(d), 0, "модель не звалась")
  t.eq(S.jobs_of(d, "probe"), probes, "новой пробы нет")
  t.eq(d.inflight, 0)
  t.eq(#files(d.rose_dir), recorded, "страницы обучения файлом штрихов не пишутся")
  t.ok(d.training, "обучение идёт")
  t.eq(#d.training.acc, 0, "отказы не считаются")
end

function T.test_tiny_touch_leaves_training()
  local d = open_diary()
  start_yes(d)
  draw(d, SS.yes[1])
  d.page = { strokes = dissolved({ { p = { 300, 300, 304, 302 } } }), ink = { 300, 300, 304, 302 } }
  d:onPageDone()
  run(1)
  t.eq(d.training, nil)
  t.ok(d.cheat, "назад на шпаргалку")
  t.eq(#files(d.signs_dir), 0, "файла нет")
  t.eq(count("riddle: signs open (cancel)"), 1)
end

-- на время обучения шпаргалка не активна: касание в бывшей строке — штрих, не обучение другого знака и не выход
function T.test_training_strokes_not_cheatsheet_taps()
  local d = open_diary()
  open_cheat(d)
  local up = row(d, "up")
  tap_rect(d, row(d, "yes"))
  t.eq(d.cheat, nil)
  d:penDown(up.x + 10, up.y + 10)
  t.ok(d.cur, "штрих начат")
  t.eq(d.training.name, "yes")
end

-- обучение принимает три разных рисунка (разброс руки — образец): файл, книга, «Запомнил.»; фразы «не похоже» нет; в
-- лог — расстояние до принятых, ворота промаха и при записи порог с LOO — только числа
function T.test_train_owner_spread_saved()
  local d = open_diary()
  start_yes(d)
  draw(d, SS.yes[1])
  draw(d, SS.up[1])
  draw(d, SS.maybe[1])
  t.ok(exists(d.signs_dir .. "/yes.lua"), "файл знака записан")
  t.ok(d.book.yes, "книга виджета")
  t.ok(painted(d, "Запомнил."), table.concat(d.painted, " | "))
  t.ok(not painted(d, texts.key_retry), "фразы «не похоже» нет")
  t.eq(count("riddle: sign training yes again n=1"), 1, table.concat(S.LOG, "\n"))
  t.eq(count("riddle: sign training yes again n=2 d="), 1)
  t.eq(count("gate=dist"), 2)
  t.eq(count("riddle: sign training yes saved n=3 d="), 1, table.concat(S.LOG, "\n"))
  t.eq(count("riddle: sign limit yes="), 1)
  t.eq(count(" loo="), 1)
  t.eq(count(" bad=0"), 1, table.concat(S.LOG, "\n"))
end

-- живой лог 2026-12-10: молния сохранилась тремя несравнимыми образцами (bad=3) — экран сказал «Запомнил.». Рисунок,
-- несравнимый ни с одним принятым (другое число штрихов), начинает обучение заново: принятые уходят, он — первый, на
-- экране — почему и «2 из 3». Набор без сравнимых пар не сохраняется
function T.test_train_other_stroke_count_restarts()
  local d = open_diary()
  start_yes(d)
  draw(d, SS.yes[1])
  draw(d, SS.no[1]) -- два штриха против одного
  t.eq(#d.training.acc, 1, "принят только он")
  t.eq(d.painted[#d.painted - 1], texts.sign_restart, table.concat(d.painted, " | "))
  t.eq(d.painted[#d.painted], string.format(texts.sign_draw, texts.signs.yes.label, 2, 3))
  t.eq(count("riddle: sign training yes restart n=1 d=inf gate=count"), 1, table.concat(S.LOG, "\n"))
  draw(d, SS.no[2])
  draw(d, SS.no[3])
  t.ok(exists(d.signs_dir .. "/yes.lua"), "знак записан")
  t.eq(count(" bad=0"), 1, "все три сравнимы: " .. table.concat(S.LOG, "\n"))
end

function T.test_write_failure_keeps_book()
  local d = open_diary()
  d.write_sign = function() return nil, "disk" end
  start_yes(d)
  for i = 1, signs.N do draw(d, SS.yes[i]) end
  t.ok(painted(d, "Не вышло."), table.concat(d.painted, " | "))
  t.eq(d.book.yes, nil, "книга прежняя")
  t.ok(d.training, "обучение заново")
  t.eq(#d.training.acc, 0)
  t.eq(count("riddle: sign write failed disk"), 1, table.concat(S.LOG, "\n"))
end

-- строка модели переписана длинной ошибкой (3 строки): «Знаки ›» нарисована заново и не под ней
function T.test_model_row_keeps_signs_row()
  local d = open_diary()
  local paint = d.paintText
  d.paintText = function(self, text, top)
    local r = paint(self, text, top)
    r.h = 40 * math.ceil(#text / 60)
    return r
  end
  open_status(d)
  local before = 0
  for _, s in ipairs(d.painted) do if s == "Знаки ›" then before = before + 1 end end
  d.runner:done(nil, string.rep("ошибка ", 20))
  local after = 0
  for _, s in ipairs(d.painted) do if s == "Знаки ›" then after = after + 1 end end
  local model = d.status.rects[status.MODEL_ROW]
  t.ok(model.h >= 120, "строка модели в три строки: " .. model.h)
  t.eq(after, before + 1, "строка «Знаки ›» перерисована")
  t.ok(not overlap(d.status.signs_rect, model), "строки не пересекаются")
  t.ok(d.status.signs_rect.y + d.status.signs_rect.h <= d.h, "на странице")
end

-- узнанный знак‑ответ минует розу и проверку случайного касания
function T.test_answer_sign_skips_rose()
  local d = open_diary()
  d.book = SS.book()
  local roses = 0
  d.isRose = function() roses = roses + 1 return false end
  local s = spy(d)
  draw(d, SS.yes[1])
  t.eq(roses, 0, "роза не проверялась")
  t.eq(#s.got, 1)
  t.eq(s.got[1].sign, "yes")
end

-- Review Focus 2: печать закрылась по простою или устройство уснуло посреди обучения — режим закрыт, принятые
-- рисунки не записаны, на экране дневник
function T.test_seal_closes_training()
  local d = S.sealed({ key = true, minutes = 1 })
  d.signs_dir, d.book = tmpdir(), {}
  start_yes(d)
  draw(d, SS.yes[1])
  local invites = d.invite
  run(60)
  t.eq(d.training, nil)
  t.eq(d.cheat, nil)
  t.ok(not d.controller.seal_open, "печать закрыта")
  t.eq(#files(d.signs_dir), 0, "файла нет")
  t.eq(d.invite, invites + 1, "на экране дневник")
  t.eq(count("riddle: signs close (seal)"), 1, table.concat(S.LOG, "\n"))

  local d2 = open_diary()
  start_yes(d2)
  draw(d2, SS.yes[1])
  local pushes = #d2.pushes
  d2:onSuspend()
  t.eq(d2.training, nil)
  t.eq(d2.cheat, nil)
  t.eq(#files(d2.signs_dir), 0)
  t.eq(count("riddle: signs close (sleep)"), 1)
  t.eq(#d2.pushes, pushes, "во сне ничего не рисуется")
end

-- рисунок обучения — владелец у дневника: простой печати считается от него, как от отвеченной записи; без рисунков
-- срок истекает как обычно
function T.test_training_drawing_extends_seal()
  local d = S.sealed({ key = true, minutes = 1 })
  d.signs_dir, d.book = tmpdir(), {}
  start_yes(d)
  draw(d, SS.yes[1])
  run(50)
  draw(d, SS.yes[2])
  run(50)
  t.ok(d.controller.seal_open, "срок отсчитан от второго рисунка")
  t.ok(d.training, "обучение идёт")
  t.eq(#d.training.acc, 2)
  run(15)
  t.ok(not d.controller.seal_open, "без рисунков срок истёк")
  t.eq(d.training, nil)
  t.eq(#files(d.signs_dir), 0)
end

-- срок печати истёк, а таймер ещё не сработал (ревью mvp, M15/M18): рисунок обучения не продлевает её — печать и
-- обучение закрыты, файла нет
function T.test_training_drawing_past_deadline_closes()
  local d = S.sealed({ key = true, minutes = 1 })
  d.controller.deps.log = function(msg) S.LOG[#S.LOG + 1] = msg end
  d.signs_dir, d.book = tmpdir(), {}
  start_yes(d)
  draw(d, SS.yes[1])
  S.clock = S.clock + 120 -- без run: таймер виджета не успел
  page_done(d, dissolved(SS.yes[2]))
  t.ok(not d.controller.seal_open, "печать закрыта")
  t.eq(d.training, nil)
  t.eq(d.cheat, nil)
  t.eq(#files(d.signs_dir), 0, "файла знака нет")
  t.eq(count("riddle: seal closed by idle"), 1, table.concat(S.LOG, "\n"))
  t.eq(count("riddle: signs close (seal)"), 1)
end

-- ключ печати на странице обучения (ревью mvp, M6/M8): не переключает печать, а отказ «занят» — знак в пороге ключа
-- никогда бы не сработал (ключ проверяется первым)
function T.test_key_on_training_page_taken()
  local d = S.sealed({ key = true })
  d.signs_dir, d.book = tmpdir(), {}
  start_yes(d)
  draw(d, S.strokes_of(TF, "letter_a")) -- ключ стенда
  t.ok(d.controller.seal_open, "печать не закрылась")
  t.ok(d.training, "обучение идёт")
  t.eq(#d.training.acc, 0, "рисунок не принят")
  t.eq(d.painted[#d.painted - 1], texts.sign_key, table.concat(d.painted, " | "))
  t.eq(d.painted[#d.painted], string.format(texts.sign_draw, texts.signs.yes.label, 1, 3), "счётчик не сдвинулся")
  t.eq(count("riddle: sign training yes key n=0 key="), 1, table.concat(S.LOG, "\n"))
end

-- Review Focus 3: знак‑ответ, пока модель отвечает на прошлую страницу, — отказ «занят», как у страницы
function T.test_answer_sign_during_inflight_refused()
  local d = open_diary()
  d.book = SS.book()
  local s = spy(d)
  d.inflight = 1
  page_done(d, dissolved(SS.yes[1]))
  local busy = (d.answer and d.answer.kind == "busy") or (d.queue[1] and d.queue[1].kind == "busy")
  t.ok(busy, "отказ «занят»")
  t.eq(#s.got, 0, "responder не звался")
  t.eq(d.inflight, 1)
end

-- обученная булавка открывает шпаргалку — при открытой печати и под закрытой (спека, «Решено» 3, 10); модели нет
function T.test_pin_opens_cheatsheet()
  for _, open in ipairs({ true, false }) do
    local d = open_diary()
    d.controller.seal.open = open
    d.book = SS.book()
    local s = spy(d)
    draw(d, SS.pin[2])
    local label = open and "открытая печать" or "закрытая печать"
    t.ok(d.cheat, "шпаргалка: " .. label)
    t.eq(#s.got, 0, "модели нет: " .. label)
    t.eq(count("riddle: signs open (pin)"), 1, table.concat(S.LOG, "\n"))
    t.eq(d.controller.seal_open, open, "печать прежняя: " .. label)
  end
end

-- шпаргалка: первый образец обученного знака справа в его строке — только при открытой печати; под закрытой — только
-- подписи (спека, «Решено» 3)
function T.test_cheatsheet_samples_only_open_seal()
  for _, open in ipairs({ true, false }) do
    local d = open_diary()
    d.controller.seal.open = open
    d.book = SS.book({ "up", "pin", "yes" })
    local calls = {}
    d.paintSample = function(_, drawing, rect) calls[#calls + 1] = { drawing = drawing, rect = rect } end
    open_cheat(d)
    for _, name in ipairs(signs.LIST) do
      t.ok(painted_prefix(d, texts.signs[name].label), "подпись " .. name)
    end
    if open then
      t.eq(#calls, 3, "по образцу на обученный знак")
      for i, name in ipairs({ "up", "pin", "yes" }) do
        local c, r = calls[i], row(d, name)
        t.eq(c.drawing, d.book[name].drawings[1], "первый образец " .. name)
        t.eq(c.rect.y, r.y, "в строке " .. name)
        t.eq(c.rect.w, c.rect.h, "квадрат")
        t.ok(c.rect.x + c.rect.w <= d.w and c.rect.x > d.w / 2, "справа на странице " .. name)
      end
    else
      t.eq(#calls, 0, "под закрытой печатью рисунков нет")
    end
  end
end

-- образец вписан в свой квадрат (сторона чётная и нечётная): ни одна точка чернил не выходит за него, чернила есть
function T.test_paint_sample_fits_square()
  local d = open_diary()
  for _, rect in ipairs({ { x = 600, y = 300, w = 52, h = 52 }, { x = 601, y = 301, w = 51, h = 51 } }) do
    for _, name in ipairs(signs.LIST) do
      local dots = {}
      d.canvas = { paintRect = function(_, x, y, w, h) dots[#dots + 1] = { x, y, w, h } end }
      d:paintSample(SS[name][1], rect)
      t.ok(#dots > 0, "чернила " .. name)
      for _, p in ipairs(dots) do
        t.ok(p[1] >= rect.x and p[2] >= rect.y and p[1] + p[3] <= rect.x + rect.w and p[2] + p[4] <= rect.y + rect.h,
          string.format("%s: точка %d,%d вне квадрата %d", name, p[1], p[2], rect.w))
      end
    end
  end
end

-- каждый знак‑ответ уходит модели своим именем, без PNG
function T.test_each_answer_sign_text()
  local answers = {}
  for _, name in ipairs(signs.LIST) do
    if signs.KIND[name] == "answer" then answers[#answers + 1] = name end
  end
  t.eq(table.concat(answers, ","), "yes,no,ask,maybe,thanks,wow")
  for _, name in ipairs(answers) do
    local d = open_diary()
    d.book = SS.book()
    local s = spy(d)
    draw(d, SS[name][2])
    t.eq(#s.got, 1, "страница ушла модели: " .. name)
    t.eq(type(s.got[1]) == "table" and s.got[1].sign, name)
    t.eq(s.samples, 0, "PNG не рисовался: " .. name)
  end
end

-- люфт выбора (владелец 2026-12-04: «оч сложно коснуться знака»): касание чуть выше первой строки и чуть ниже последней
-- выбирает ближайшую; дальше запаса CFG.tap_slop_px от списка — выход
function T.test_cheat_tap_slop()
  local slop = S.Diary.CFG.tap_slop_px
  t.ok(slop and slop > 0, "запас в CFG")
  local d = open_diary()
  open_cheat(d)
  local first = row(d, signs.LIST[1])
  tap(d, 100, first.y - slop + 2)
  t.eq(d.training and d.training.name, signs.LIST[1], "над первой строкой — первая")

  d = open_diary()
  open_cheat(d)
  local name = signs.LIST[#signs.LIST]
  local last = row(d, name)
  tap(d, 100, last.y + last.h + slop - 2)
  t.eq(d.training and d.training.name, name, "под последней строкой — последняя")

  d = open_diary()
  open_cheat(d)
  last = row(d, name)
  tap(d, 100, last.y + last.h + slop + 5)
  t.eq(d.training, nil)
  t.eq(d.cheat, nil, "явно вне списка — выход")
end

-- «Знаки ›»: тот же выбор, что у строк шпаргалки, — запас CFG.tap_slop_px вокруг текста
function T.test_status_signs_row_slop()
  local slop = S.Diary.CFG.tap_slop_px
  local d = open_diary()
  open_status(d)
  local r = d.status.signs_rect
  tap(d, r.x + r.w + slop - 2, r.y + r.h + slop - 2)
  t.ok(d.cheat, "чуть ниже и правее — шпаргалка")

  d = open_diary()
  open_status(d)
  r = d.status.signs_rect
  tap(d, r.x + 5, r.y + r.h + slop + 5)
  t.eq(d.cheat, nil, "дальше запаса — нет шпаргалки")
  t.eq(d.status, nil, "страница закрыта, как раньше")
end

-- касание, выбравшее строку, и дальнейшее ведение пера не оставляют чернил: ни на шпаргалке, ни после «Знаки ›»
function T.test_choice_touch_leaves_no_ink()
  local function drag(d, x, y)
    d:penDown(x, y)
    for i = 1, 5 do d:penMove(x + i * 15, y + i * 3) end
    d:penUp()
  end
  local d = open_diary()
  open_status(d)
  local r = d.status.signs_rect
  drag(d, r.x + 5, r.y + 5)
  t.ok(d.cheat, "шпаргалка")
  t.eq(#d.strokes, 0, "после «Знаки ›» чернил нет")
  t.eq(d.page, nil)
  local y = row(d, "yes")
  drag(d, 100, y.y + 5)
  t.ok(d.training, "обучение")
  t.eq(#d.strokes, 0, "после выбора строки чернил нет")
  t.eq(d.page, nil)
  d.controller.seal.open = false
  d:openSigns("pin")
  drag(d, 100, row(d, "yes").y + 5)
  t.eq(#d.strokes, 0, "под закрытой печатью — тоже")
  t.eq(d.page, nil)
end

-- сырые события ядра (Diary:onRawTouch): касание id на slot 0 — down, ведение по points, отпускание
local function raw_touch(d, id, x, y, points)
  d.toScreen = function(_, a, b) return a, b end
  d.keepAwake = S.nop
  d:onRawTouch({ { slot = 0, id = id, x = x, y = y, timev = S.clock } })
  for _, p in ipairs(points or {}) do d:onRawTouch({ { slot = 0, id = id, x = p[1], y = p[2], timev = S.clock } }) end
  d:onRawTouch({ { slot = 0, id = -1, timev = S.clock } })
end

-- лог Kindle 2026-12-10: молния владельца «тремя рисунками в один штрих» сохранилась тремя несравнимыми образцами
-- (bad=3). Касание, выбравшее строку, в рисунок не попадает: три молнии одним штрихом — три образца по одному штриху
function T.test_train_by_touch_one_stroke_samples()
  local d = open_diary()
  open_cheat(d)
  local r = row(d, "bolt")
  raw_touch(d, 3, r.x + 5, r.y + 5, { { r.x + 6, r.y + 6 } })
  t.ok(d.training and d.training.name == "bolt", "обучение молнии")
  run(5)
  local p = SS.bolt[1][1].p
  for i = 1, 3 do
    local pts = {}
    for k = 3, #p, 2 do pts[#pts + 1] = { p[k] + i * 7, p[k + 1] } end
    raw_touch(d, 10 + i, p[1] + i * 7, p[2], pts)
    run(5)
  end
  t.ok(exists(d.signs_dir .. "/bolt.lua"), "знак записан: " .. table.concat(S.LOG, "\n"))
  local b = sign_book.load(d.signs_dir, { "bolt" })
  t.eq(#b.bolt.drawings, 3)
  for i, dr in ipairs(b.bolt.drawings) do t.eq(#dr, 1, "образец " .. i .. " — один штрих") end
  t.eq(count("bad=0"), 1, table.concat(S.LOG, "\n"))
end

-- лог Kindle 2026-12-04: одно касание «Знаки ›» открыло шпаргалку, закрыло её «касанием мимо» и оставило точку, которой
-- ответила модель. Касание, сменившее экран, съедается целиком до отпускания пера
function T.test_touch_opening_cheat_eaten_whole()
  local d = open_diary()
  open_status(d)
  local s = spy(d)
  local r = d.status.signs_rect
  local x, y = r.x + 5, r.y + 5
  raw_touch(d, 7, x, y, { { x, y }, { x + 1, y + 2 }, { x + 3, y + 4 } })
  t.ok(d.cheat, "шпаргалка открыта")
  t.eq(count("riddle: signs close"), 0, table.concat(S.LOG, "\n"))
  t.eq(#d.strokes, 0, "точки нет")
  t.eq(d.page, nil, "страницы нет")
  run(30)
  t.eq(#s.got, 0, "модели нет")
  t.ok(d.cheat, "шпаргалка на месте")
end

-- то же для выбора строки (обучение без точки на первой странице) и для закрытия страницы состояния касанием
function T.test_touch_changing_screen_leaves_no_dot()
  local d = open_diary()
  open_cheat(d)
  local r = row(d, "yes")
  S.clock = S.clock + 1 -- мимо защитной паузы после открытия
  raw_touch(d, 8, 100, r.y + 5, { { 100, r.y + 5 }, { 104, r.y + 9 } })
  t.ok(d.training, "обучение")
  t.eq(#d.strokes, 0, "на странице обучения точки нет")
  run(30)
  t.ok(d.training, "обучение не прервано случайным касанием")
  t.eq(count("riddle: signs open (cancel)"), 0, table.concat(S.LOG, "\n"))

  local d2 = open_diary()
  open_status(d2)
  local s = spy(d2)
  raw_touch(d2, 9, 600, 900, { { 600, 900 }, { 603, 905 } })
  t.eq(d2.status, nil, "страница закрыта")
  t.eq(#d2.strokes, 0, "точки нет")
  run(30)
  t.eq(#s.got, 0, "модели нет")
end

-- экран сменил таймер посреди касания (находка mvp к a63540b): перо на странице обучения, печать закрылась по простою —
-- хвост того же касания не становится штрихом в дневнике; ни страницы, ни ответа
function T.test_timer_screen_change_eats_touch_tail()
  local d = S.sealed({ key = true, minutes = 1 })
  d.signs_dir, d.book = tmpdir(), {}
  start_yes(d)
  local s = spy(d)
  d.toScreen = function(_, a, b) return a, b end
  d.keepAwake = S.nop
  local function ev(id, x, y) d:onRawTouch({ { slot = 0, id = id, x = x, y = y, timev = S.clock } }) end
  ev(20, 300, 300)
  ev(20, 310, 305)
  run(61)
  t.eq(d.training, nil, "печать закрыла обучение")
  t.ok(not d.controller.seal_open)
  ev(20, 320, 310)
  ev(20, 330, 315)
  ev(-1)
  t.eq(#d.strokes, 0, "хвост касания не штрих")
  t.eq(d.page, nil, "страницы нет")
  run(30)
  t.eq(#s.got, 0, "модели нет")
  d:penDown(400, 400) -- следующее касание — снова письмо
  t.eq(#d.strokes, 1)
end

-- касание не переживает сон: отпускание пера до сна могло не прийти, первое касание после пробуждения — письмо
function T.test_touch_not_eaten_after_sleep()
  local d = open_diary()
  d.toScreen = function(_, a, b) return a, b end
  d.keepAwake = S.nop
  d:onRawTouch({ { slot = 0, id = 30, x = 300, y = 300, timev = S.clock } })
  d:onSuspend()
  S.clock = S.clock + 60
  d:onResume()
  d:onRawTouch({ { slot = 0, id = 31, x = 400, y = 400, timev = S.clock } })
  t.eq(#d.strokes, 1, "касание после сна — штрих")
end

-- защитная пауза: новое касание раньше CFG.touch_guard_s после смены экрана касанием тоже съедается; позже — как обычно
function T.test_touch_guard_after_screen_change()
  local guard = S.Diary.CFG.touch_guard_s
  t.ok(guard and guard >= 0.3 and guard <= 0.4, "пауза в CFG: " .. tostring(guard))
  local d = open_diary()
  open_status(d)
  local r = d.status.signs_rect
  raw_touch(d, 10, r.x + 5, r.y + 5)
  t.ok(d.cheat)
  S.clock = S.clock + guard / 2
  raw_touch(d, 11, 700, 1000) -- вне строк: без паузы закрыло бы шпаргалку
  t.ok(d.cheat, "дребезг в паузе съеден")
  S.clock = S.clock + guard
  raw_touch(d, 12, 700, 1000)
  t.eq(d.cheat, nil, "после паузы касание вне строк — выход")
end

-- закрытая печать (лог 2026-12-04: четыре касания строк — молчаливый выход): на шпаргалке подсказка; касание строки
-- не закрывает её и не учит, а показывает подсказку заметно (вся шпаргалка заново); касание вне списка — выход
function T.test_closed_seal_hint()
  local d = open_diary()
  d.controller.seal.open = false
  open_cheat(d)
  t.ok(painted(d, texts.signs_sealed), table.concat(d.painted, " | "))
  local pushes = #d.pushes
  tap_rect(d, row(d, "yes"))
  t.ok(d.cheat, "шпаргалка осталась")
  t.eq(d.training, nil, "без обучения")
  t.ok(painted(d, texts.signs_sealed_tap), table.concat(d.painted, " | "))
  t.eq(#d.pushes, pushes + 1, "заметно: шпаргалка заново")
  t.eq(d.pushes[#d.pushes], "full")
  t.eq(count("riddle: signs open (sealed)"), 1, table.concat(S.LOG, "\n"))
  t.eq(count("riddle: signs close"), 0)
  local last = row(d, signs.LIST[#signs.LIST])
  tap(d, 100, last.y + last.h + S.Diary.CFG.tap_slop_px + 5)
  t.eq(d.cheat, nil, "вне списка — выход")

  local o = open_diary()
  open_cheat(o)
  t.ok(not painted(o, texts.signs_sealed), "при открытой печати подсказки нет")
end

-- в лог — имя, число, порог; ни одной координаты образцов
function T.test_log_has_no_coordinates()
  local d = open_diary()
  start_yes(d)
  for i = 1, signs.N do draw(d, SS.yes[i]) end
  t.eq(count("riddle: sign trained yes n=3 limit="), 1, table.concat(S.LOG, "\n"))
  local nums = {}
  for i = 1, signs.N do
    for _, st in ipairs(SS.yes[i]) do
      for _, v in ipairs(st.p) do nums[#nums + 1] = tostring(v) end
    end
  end
  for _, line in ipairs(S.LOG) do
    if line:find("sign", 1, true) then
      for _, n in ipairs(nums) do
        t.ok(not line:find("%f[%d]" .. n .. "%f[%D]"), "координата " .. n .. " в логе: " .. line)
      end
    end
  end
end

-- шпаргалка и обучение — режим: ни синхронизации простоя, ни хвоста, пока они на экране; закрыта — как после ответа
function T.test_no_idle_or_followup_while_signs_open()
  local d = diary({ load_key = require("seal_stand").load_key })
  d.signs_dir, d.book = tmpdir(), {}
  local idles = 0
  d.on_idle = function() idles = idles + 1 end
  d.controller.deps.memory = {
    use_persona = function() return true end, session = function() return 2, 1 end,
    entries = function() return { { role = "owner", text = "запись" }, { role = "diary", text = "ответ" } } end,
    set_summary = S.nop,
  }
  page_done(d, require("seal_stand").key_strokes(S.Diary.CFG.dissolve.steps)) -- страница-ключ: печать открыта
  t.ok(d.followup_task, "хвост назначен до страницы")
  d:openSigns("pin")
  idles = 0
  run(120)
  t.eq(S.jobs_of(d, "summary"), 0, "пока шпаргалка открыта, хвост не стартует")
  d:maybeIdle()
  t.eq(idles, 0, "и синхронизация")
  tap_rect(d, row(d, "yes"))
  t.ok(d.training)
  run(120)
  d:maybeIdle()
  t.eq(S.jobs_of(d, "summary"), 0, "и пока идёт обучение")
  t.eq(idles, 0)
  d:closeSigns("touch")
  run(120)
  t.eq(S.jobs_of(d, "summary"), 1, "закрыта: хвост ушёл")
  t.ok(idles > 0, "как после ответа")
end

t.run(T)
