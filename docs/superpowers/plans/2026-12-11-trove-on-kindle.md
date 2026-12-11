# Дневник на локальном Trove — план реализации

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** дневник читает Notion из базы Trove на Kindle, пишет в Notion через сокет демона Trove по просьбе пишущего
и больше не синхронизирует Notion сам.

**Architecture:** `riddle/trove.lua` коротко открывает `trove.db` на чтение и отдаёт снимок в том виде, который уже
понимают `notion_text` и `notion_tasks`. Запись: модель кладёт намерения в поле `write` ответа, дочерний процесс
`worker` (вид `write`) сверяет их со схемой базы и шлёт строкой JSON в сокет; правки существующих страниц ждут знака
`yes`. Демоном управляет `riddle/trove_daemon.lua` через `run.sh` форка. Старый синк работает, пока новый путь не
проверен на устройстве, и удаляется отдельной задачей.

**Tech Stack:** Lua (LuaJIT, ffi), плагин KOReader, `lua-ljsqlite3`, `dkjson`; форк Trove — Python ≥ 3.11, pytest.

**Spec:** `docs/superpowers/specs/2026-12-11-trove-on-kindle-design.md` (4442a75).

Обозначения: P = `plugin/riddlediary.koplugin`, T = `~/code/trove-kindle` (6561256), W = `P/riddle_diarywidget.lua`.
«Уровень 3» — нужен сисадмин: файлы или настройки на самом Kindle вне плагина.

## Global Constraints

- В `trove.db` пишет только демон; дневник открывает её `"ro"`: открыл, прочитал, закрыл. Родитель закрывает
  своё соединение до `fork`, дочерний процесс открывает своё.
- Годность схемы — правило форка (T/src/trove/db.py:229-232): `9 <= db_schema` и `(db_read_schema или db_schema) <= 11`.
- Порог сводки прежний: до 30000 знаков целиком, иначе недавнее (P/riddle/knowledge.lua:11).
- Намерений в ответе не больше 10. `create` уходит сразу; `append` и `update` — только после знака `yes`.
- Подтверждение решает код по знаку, не модель. Ожидание одно и только в памяти.
- Профиль записи `diary`: `write = ["*"]`, без `delete`, `admin`, `create_options`.
- Тела включаются, если после полного синка на `/var/local` свободно ≥ 16 МБ (16384 кБ) и VmHWM демона ≤ 27 МБ (27648 кБ).
- Пути: база `/var/local/trove-kindle/trove.db`, сокет `/var/tmp/trove-kindle.sock`, запуск
  `/mnt/us/trove-kindle/kindle/run.sh` (T/kindle/kindle.toml:19,27; T/kindle/README.md:33-34).
- В лог — числа, виды и коды; ни названий, ни текстов, ни токена (правило P/main.lua:136).
- Промпт без новых данных (`ctx.write == nil`) — байт в байт прежний: его держат `tests/prompt_spec.lua` и
  `tests/fixtures/methods_prompts.lua`.
- Тесты: один файл — `LUA_PATH="plugin/riddlediary.koplugin/?.lua;tests/vendor/?.lua;tests/?.lua;;"
  DYLD_LIBRARY_PATH="$(brew --prefix sqlite)/lib" luajit tests/<имя>.lua` (ниже — «запустить `<имя>`»); перед коммитом —
  `sh tests/run.sh`, конец `N specs, OK`. Форк — `uv run pytest tests/<файл>`, перед коммитом
  `uv run python tools/full_test_run.py`, `uv run ruff check`, `uv run mypy` (T/README.md:704-709).
- Коммит в `main` своего клона, без push. Деплой плагина — оркестратор, раскладка форка — уровень 3.

## Review Focus

Пять случаев, которые спека подразумевает, но не называет тестом. Тест каждого — в задаче-владельце.

1. **Запись закончилась, когда показать исход некому** (сон, выход, закрытая печать): исход не теряется и показан при
   следующей открытой печати — Task 8.
2. **«Да» нарисовано раньше, чем показано, что изменится** (текст подтверждения ещё в очереди или проявляется):
   правка не уходит — Task 9.
3. **Новая страница во время идущей записи**: ответ ждёт конца записи, а не падает с `busy` — Task 6.
4. **Демон убит `kill -9`, база осталась в WAL**: чтение работает — Task 2.
5. **Длинный список намерений обрывает ответ модели по потолку токенов** (сейчас 200, P/riddle/llm.lua:13; обрезок —
   сбой, llm.lua:271): список из 10 строк проходит — Task 7.

## Порядок

| # | Задача | Репозиторий | Ждёт | Параллельно с |
|---|---|---|---|---|
| 1 | Тестовая `trove.db` | trove-kindle | — | 5, 6, 7, 13 |
| 2 | Сводка из `trove.db` | дневник | 1 | 5, 6, 7, 13 |
| 3 | Задачи и классификация из `trove.db` | дневник | 2 | 5, 6, 7, 13 |
| 4 | Жизнь демона, страница состояния | дневник | 3 | 5, 6 (после слияния W), 7, 13 |
| 5 | Профиль записи | trove-kindle, **уровень 3** | — | 1–4, 6, 7, 13 |
| 6 | Клиент сокета, вид `write` | дневник | — | 1–3, 5, 7, 13 |
| 7 | Намерения: промпт, разбор, проверка | дневник | — | 1–6, 13 |
| 8 | `create` | дневник | 2, 4, 6, 7 (на устройстве — 5) | 11, 13 |
| 9 | Подтверждение и `update` | дневник | 8 | 11, 13 |
| 10 | `append` | дневник | 9 | 11, 13 |
| 11 | Тела по замеру | trove-kindle, **уровень 3** | 2 на устройстве | 8–10, 13 |
| 12 | Удаление старого синка | дневник | 3, 4, 10, 11 и приёмка на устройстве; **стоп-точка** | — |
| 13 | Пачка: тест знаков | дневник | — | всё, кроме 12 |

Строго подряд: 2 → 3 → 4 → 8 → 9 → 10 → 12 — они правят `app.lua`, `main.lua`, W и `controller.lua`.
Задача 6 правит W в одном месте (`Diary:respond`), задача 4 — в трёх других: вливать по очереди.

**Переключатель на время перехода** — файл-флаг `/mnt/us/riddle/trove_read` (как `devmode`, P/main.lua:27). Нет файла —
сводка и задачи идут по старому пути, старый синк работает. Есть файл — всё из `trove.db`, старый синк не запускается.
Так у ключей `cls*` всегда один писатель, а владелец до приёмки не теряет тексты страниц. Флаг исчезает в Task 12.

---

### Task 1: Тестовая `trove.db` для дневника

**Репозиторий trove-kindle.** Результат: одна команда создаёт маленькую базу текущей схемы и те же страницы в виде API.

**Files:**
- Create: `T/kindle/diary_fixture.py`, `T/tests/test_diary_fixture.py`
- Create (копии в дневнике): `tests/fixtures/trove/{trove.db,trove_bodies.db,pages.json,FORK_SHA}`

**Interfaces:**
- Produces: `python3 kindle/diary_fixture.py <каталог>` пишет три файла; в Python — `build(out: Path) -> None`.
- `pages.json`: `{"sources": [<data source>…], "rows": {"<source id>": [<page>…]}, "loose": [<page>…], "bodies": {"<page id>": "<markdown>"}}`;
  `<page>` — объект API: `object, id, properties{имя: {id, type, …}}, last_edited_time, in_trash`.

Образец — `T/examples/make_demo_db.py:140-400`: те же `write.ensure_source`, `store_schema`, `upsert_page`,
`record_success`. Закрывать `db.close_writer` (T/src/trove/db.py:563), а не `conn.close()`: иначе файл останется в WAL.
Данные — английские и выдуманные, id начинаются с восьми нулей (T/tests/test_synthetic_guard.py). Время — константа
`2026-12-01T10:00:00.000Z`, чтобы повтор давал те же данные.

Содержимое:

| collection | Название | Свойства | Строки |
|---|---|---|---|
| `shopping` | Shopping | Name title, Status status (To buy, Bought; группа Complete — Bought), Qty number, Due date, Tags multi_select (food, home), Store select (Corner, Market) | Milk, Bread (Bought), Tea, Tea (две с одним названием), Old soap (`gone_at`) |
| `tasks` | Tasks | Name title, Status status (Open, Done; Complete — Done), Project relation → projects, Due date | Call the plumber, Pack bags, Renew pass (Done) |
| `projects` | Projects | Name title, Archived checkbox | Trip, Flat |
| `pages` | — (псевдоколлекция, db.py:139-161) | title | Ideas, Packing list |

У `shopping` и `tasks` `database_parent = {"type": "page_id", "page_id": …}`, у `projects` — `workspace`.
Тела (только `trove_bodies.db` и `pages.json`): Milk — `two litres\n`, Ideas — `- paint the door\n\n- buy a lamp\n` (как отдаёт `body.render` форка: пустая строка между блоками, `\n` в конце; тело идёт в сводку как есть).

- [ ] **Step 1: Падающий тест**

```python
def test_the_fixture_is_a_database_a_reader_opens(tmp_path: Path) -> None:
    build(tmp_path)
    conn = db.open_reader(tmp_path / "trove.db")
    assert conn.execute("PRAGMA journal_mode").fetchone()[0] == "delete"
    meta = dict(conn.execute("SELECT key, value FROM sync_meta WHERE key LIKE 'db_%schema'").fetchall())
    assert meta["db_schema"] == str(db.SCHEMA_VERSION)
    live = conn.execute("SELECT count(*) FROM pages WHERE gone_at IS NULL").fetchone()[0]
    assert live == 11
    assert conn.execute("SELECT count(*) FROM bodies").fetchone()[0] == 0

def test_the_json_holds_the_same_pages_under_property_names(tmp_path: Path) -> None:
    # каждая страница trove.db есть в pages.json, свойства равны после перевода id -> имя по schema_json
    ...

def test_bodies_are_in_the_second_file_alone(tmp_path: Path) -> None:
    build(tmp_path)
    conn = db.open_reader(tmp_path / "trove_bodies.db")
    assert {r["markdown"] for r in conn.execute("SELECT markdown FROM bodies")} == {
        "two litres\n", "- paint the door\n\n- buy a lamp\n"}
```

Второй тест: для каждой строки `pages` собрать `{имя: props[schema[имя]["id"]]}` и сравнить с `properties` из JSON.

- [ ] **Step 2:** `uv run pytest tests/test_diary_fixture.py` → FAIL: файла `kindle/diary_fixture.py` нет
  (`kindle` — не пакет; модуль грузится по пути, как в `T/tests/test_demo_db.py:35`).
- [ ] **Step 3:** написать `build(out)` и `__main__`.
- [ ] **Step 4:** тот же запуск → PASS; затем полный прогон, ruff, mypy (`kindle` уже в `files` mypy, T/pyproject.toml).
- [ ] **Step 5:** коммит в форке `feat(kindle): script makes the diary's test database`; запустить скрипт, положить три файла и
  `FORK_SHA` (одна строка — sha этого коммита) в клон дневника, коммит `test(trove): фикстура базы Trove`.

**Критерий:** тесты зелёные; `git -C T show --stat` — два файла; в дневнике `FORK_SHA` равен sha коммита форка.
**Тестер на Kindle:** не нужен.

---

### Task 2: Сводка для модели из `trove.db`

Результат: с флагом `trove_read` раздел знания в запросе собран из базы Trove и совпадает с прежним на тех же страницах.

**Files:**
- Create: `P/riddle/trove.lua`, `P/riddle/notion_docs.lua`, `tests/trove_spec.lua`
- Modify: `P/riddle/app.lua:137-185` (`knowledge_text`), `:436-441` (описание `d`); `P/main.lua:85` (рядом с `devmode`)
- Test: `tests/trove_spec.lua`, `tests/app_spec.lua`

**Interfaces:**
- Consumes: фикстуры Task 1.
- Produces:
  - `trove.PATH`, `trove.MIN_READ = 9`, `trove.SCHEMA = 11`, `trove.BUSY_MS = 300`
  - `trove.open(path) -> R | nil, err`; `err`: `"schema db=<n> read=<n> supported=9..11"` либо текст SQLite
  - `R:snapshot() -> snap` — одной читающей транзакцией:
    `{ sources = {<data source из schema_json>…}, rows = {[source_id] = {page…}}, loose = {page…}, titles = {[page_id] = строка},
    bodies = {[page_id] = markdown}, slugs = {[source_id] = collection}, versions = {[page_id] = version},
    body_versions = {[page_id] = body_version} }`
  - `R:close()`
  - `trove.GONE = { 403, 404 }` — ответы Notion самой базе (`sync_state.attempt_http`), после которых её нет. Такая коллекция в
    снимок не попадает (нет в `sources`, `rows`, `slugs`, `titles`); `bodies` и `body_versions` — по всем страницам, в том числе
    закрытых баз и корзины: наличие id там не значит, что страница доступна. Страница из корзины — в `rows`/`loose` с
    `in_trash = true`, в `titles` её нет
  - `notion_docs.list(snap) -> { {id, source_id, source_title, title, edited, text, chars}… }`
  - `notion_docs.sections(list, max_chars | nil) -> sections, chars` — форма `K:sections` (P/riddle/knowledge.lua:342-396)
  - `app.knowledge_text(d)`: новые поля `d.trove` (bool), `d.trove_path`; результат прежний — `sections, mode, nil, tasks_ctx`

Как устроено:
- `page = { object = "page", id, properties, last_edited_time, in_trash = gone_at ~= nil }`. Имя свойства — по
  `schema_json.properties[имя].id`; id, которого нет в схеме, отбрасывается (так же — T/src/trove/flatten.py:175-177).
- Источник с `collection = "pages"` в `sources` не попадает, его строки — `loose` (db.py:39).
- Текст документа — существующий `nt.doc(source_title | nil, page, body, titles)` (P/riddle/notion_text.lua:146); страницы
  с `in_trash` документов не дают.
- `sections` — правило `K:sections` и `recent_ids` чистой функцией: порядок, срез названия базы, отбор по свежести,
  пустые документы исключены. SQL-двойник живёт до Task 12; равенство держит тест.
- С `d.trove` база `knowledge.sqlite3` для текста не открывается и проверки `notion_token` нет. `trove.open` вернул ошибку —
  `nil` и строка `riddle: trove read off: <err>`. К прежним строкам `knowledge small/recent` добавить ` via=trove`.
- `tasks_ctx` в этой задаче — прежний, из `knowledge.sqlite3`.

- [ ] **Step 1: Падающие тесты** (`tests/trove_spec.lua`)

```lua
local FIX = "tests/fixtures/trove/"

-- разделы строкой: порядок, тексты, свежесть, счётчики
local function flat(secs)
  local out = {}
  for _, s in ipairs(secs) do
    out[#out + 1] = "# " .. tostring(s.title) .. " " .. s.total
    for _, d in ipairs(s.docs) do out[#out + 1] = d.title .. "|" .. d.edited .. "|" .. d.text end
  end
  return table.concat(out, "\n")
end

-- прежний путь: страницы pages.json через put_source/put_doc, как P/riddle/sync.lua:270-278, тело пустое
function T.test_sections_equal_old_path_without_bodies()
  local K, list = old_store(FIX .. "pages.json"), docs.list(snap(FIX .. "trove.db"))
  t.eq(flat((docs.sections(list))), flat((K:sections())))
  for _, cap in ipairs({ 30, 60, 120, 30000 }) do
    local a, an = docs.sections(list, cap)
    local b, bn = K:sections(cap)
    t.eq(flat(a), flat(b), "порог " .. cap)
    t.eq(an, bn)
  end
end

function T.test_body_is_markdown_as_is()
  local one = by_title(docs.list(snap(FIX .. "trove_bodies.db")), "Ideas")
  t.eq(one.text, "Ideas\n\n- paint the door\n\n- buy a lamp\n")
end

function T.test_gone_page_is_no_document()
  t.eq(by_title(docs.list(snap(FIX .. "trove.db")), "Old soap"), nil)
end

-- правило форка readable(found, needs), db.py:229-232
function T.test_schema_gate()
  for _, c in ipairs({ { 11, 5, true }, { 9, 5, true }, { 8, 5, false }, { 12, 11, true }, { 12, 12, false },
      { 11, nil, true }, { 12, nil, false } }) do
    local R, err = trove.open(copy_with_schema(FIX .. "trove.db", c[1], c[2]))
    t.eq(R ~= nil, c[3], c[1] .. "/" .. tostring(c[2]))
    if not c[3] then t.ok(err:find("schema db=" .. c[1], 1, true), err) end
  end
end

-- Review Focus 4: писатель убит kill -9, рядом остались -wal и -shm
function T.test_reads_database_left_in_wal()
  local path = killed_writer(copy(FIX .. "trove.db"), "UPDATE pages SET synced_at = 'later'")
  t.ok(exists(path .. "-wal"), "сценарий: WAL остался")
  t.ok(#docs.list(snap(path)) > 0)
end

function T.test_absent_database_is_error_not_crash()
  local R, err = trove.open("/nonexistent/trove.db")
  t.eq(R, nil)
  t.ok(type(err) == "string")
end
```

`killed_writer` — дочерний процесс через `subprocess_shim`: `PRAGMA journal_mode=WAL`, запись, `kill(getpid(), 9)`.
На Mac чтение такого файла в режиме `"ro"` проверено 11.12.2026 пробой с `tests/vendor/lua-ljsqlite3`: строка прочитана, запись
отвергнута как `readonly`.

В `tests/app_spec.lua`: `test_knowledge_from_trove` (с `d.trove = true`, `d.trove_path = FIX`, без `notion_token` — `mode == "small"`,
в логе `via=trove`); `test_trove_bad_schema_turns_knowledge_off` (`nil`, в логе обе версии);
`test_without_flag_old_path` (`d.trove = nil` — прежний результат).

- [ ] **Step 2:** запустить `trove_spec` → FAIL `module 'riddle.trove' not found`; `app_spec` → новые тесты FAIL.
- [ ] **Step 3:** написать `trove.lua`, `notion_docs.lua`, ветку в `app.knowledge_text`; `trove = flag_present("trove_read")` в `main.lua`.
- [ ] **Step 4:** запустить оба → PASS, затем весь набор.
- [ ] **Step 5:** коммит `feat(trove): сводка для модели из trove.db под флагом trove_read`.

**Критерий:** тест равенства зелёный на всех порогах; без флага поведение прежнее.
**Тестер на Kindle:** 1) без флага и с флагом по 5 записей с вопросом по данным Notion; улики — строки
`riddle: knowledge … via=trove` и ответ со сведениями. 2) Время — строка `riddle: prompt built in N ms` (P/riddle/controller.lua,
сборка `_begin`): медиана с флагом и без. 3) Чтение во время тика: в `daemon.log` идёт проход, в логе дневника нет
`trove read off`.

**Развилка по замеру (спека, «Чтение»):** медиана с флагом больше медианы без флага → до Task 3 сделать кэш готового списка
`notion_docs.list` в памяти процесса. Ключ — `SELECT group_concat(collection || ':' || data_rev) FROM (SELECT * FROM sync_state
ORDER BY collection)`: `data_rev` двигает любое изменение данных коллекции (T/src/trove/sync/write.py:3-6). Тест:
`test_cache_hit_by_data_rev` — второй вызов с тем же ключом не читает `pages`, после `data_rev + 1` читает. Не больше — кэша нет.

---

### Task 3: Задачи и классификация баз из `trove.db`

Результат: с флагом блок дел собран из базы Trove, базы классифицируются при смене схемы, старый синк не запускается.

**Files:**
- Create: `P/riddle/classes.lua`, `tests/classes_spec.lua`, `tests/plugin_stand.lua` (перенос `load_plugin` и подделок из
  `tests/sync_trigger_spec.lua:1-140`), `tests/trove_trigger_spec.lua`
- Modify: `P/riddle/sync.lua:134-199` (`stored_rules`, `rules_for` зовут `classes`), `P/riddle/notion_tasks.lua:31-49` (`depth`) и
  новая `notion_tasks.view`; `P/riddle/app.lua` (`knowledge_text`, ветка Trove); `P/main.lua:172` (`startSync`), `:283` (`maybeSync`)
- Test: `tests/classes_spec.lua`, `tests/notion_tasks_spec.lua`, `tests/trove_trigger_spec.lua`, `tests/sync_trigger_spec.lua`

**Interfaces:**
- Consumes: `trove.open`, `snap` (Task 2).
- Produces:
  - `classes.schemas(sources, count_of, depth_of) -> { {id, title, items, depth, props}… }` по id; `count_of(id)`, `depth_of(src)`
  - `classes.state(K, schemas, now) -> "none" | "skip" | "deferred" | "due", hash`
  - `classes.ask(chat, schemas, clock) -> res | nil, logs, ms, err`; `chat(messages) -> text, err, logs`; `err` — причина
    сбоя `chat` как есть (P/riddle/classes.lua:47)
  - `classes.line(st)` — строка лога `riddle: classify …` (P/riddle/classes.lua:89)
  - `trove.read(path) -> snap`, `trove.read_sources(path) -> { sources, items }`, `R:sources()` — только базы, без страниц и
    тел; `items[id]` — строк не в корзине (P/riddle/trove.lua:167-187). Отсев баз в корзине и с ответом `trove.GONE` — в одном
    месте, `each_source` (P/riddle/trove.lua:91); второго запроса с тем же отсевом не заводить
  - `notion_tasks.chosen_id(sources, word, cfg) -> id | nil` (P/riddle/notion_tasks.lua:206)
  - итог дочернего `classify`: `{ res, logs, ms, offline }` (P/main.lua:374); `offline` — сеть молчала, метку сбоя не ставить
  - `classes.save(K, hash, res | nil, now)` — удача: `cls:<id>`, `cls_pick`, `cls_hash` одной транзакцией; `nil`: `cls_fail`
  - `classes.stored(K) -> rules_by_id, pick_id`; `classes.RETRY_S = 6 * 3600` (перенос `sync.CLS_RETRY_S`)
  - `notion_tasks.view(snap, own) -> V`; `own = { word, cfg, rules_by_id, pick_id }`; `V:collections()`, `V:core("tasks_source")`,
    `V:tasks_of(id)` — то, что читает `app.tasks_context` (P/riddle/app.lua:191-211)
  - `state.cls_checked` и `maybeClassify(why)` в `main.lua`

Как устроено:
- `depth(src, by_id, nil)`: нет `fetch` и предка нет в `by_id` → `nil` («неизвестна»): так у базы внутри страницы. Раньше
  такой предок был засчитан и выходило 1.
  С `fetch` поведение прежнее — его держат тесты `tests/notion_tasks_spec.lua:92-122`. `pick_source` `nil` понимает
  (P/riddle/tasks.lua, `x.depth or math.huge`).
- `view` зовёт `tasks.pick_source` и `notion_tasks.snapshot` так же, как `put_tasks` (P/riddle/sync.lua:203-233), без `fetch`.
- `app.knowledge_text` с `d.trove`: слово пишущего и правила — из `knowledge.sqlite3` (`core`, `meta`), страницы — из `trove.db`.
- `maybeClassify(why)`: на открытии и простое, не чаще раза в 60 с (`SYNC_CHECK_S`, P/main.lua:138); флага нет, раннер занят или
  `state ~= "due"` — ничего. Иначе `runner:start("classify", …)`: в дочернем только цепочка моделей (перенос замыкания
  `classify`, P/main.lua:213-221, `max_tokens = 1500`), в базу пишет родитель в `on_done`.
- `startSync` с флагом выходит сразу, первой строкой.

- [ ] **Step 1: Падающие тесты**

```lua
-- notion_tasks_spec
function T.test_depth_unknown_parent_without_fetch_is_nil()
  t.eq(nk.depth(ds("X", "А", in_page("P")), {}), nil)
  t.eq(nk.depth(ds("R", "Корневая", WS), {}), 0)
end

-- classes_spec: K — knowledge.open(временный файл)
function T.test_due_once_per_schema()
  t.eq((classes.state(K, schemas, 1000)), "due")
  classes.save(K, select(2, classes.state(K, schemas, 1000)), RES, 1000)
  t.eq((classes.state(K, schemas, 2000)), "skip")
  t.eq((classes.state(K, with_new_option(schemas), 2000)), "due", "изменилась схема")
end
function T.test_failure_deferred_for_six_hours()
  classes.save(K, HASH, nil, 1000)
  t.eq((classes.state(K, schemas, 1000 + 6 * 3600 - 1)), "deferred")
  t.eq((classes.state(K, schemas, 1000 + 6 * 3600)), "due")
  t.eq((classes.state(K, schemas, 500)), "due", "часы ушли назад — не откладывать")
end

-- trove_spec: то же, что прежний снимок put_snapshot на тех же страницах, кроме depth
function T.test_tasks_view_equals_old_snapshot() … end
-- дела с правилами фикстуры: открытые — Call the plumber, Pack bags; Renew pass закрыта
function T.test_tasks_context_from_trove()
  local _, _, _, ctx = app.knowledge_text(deps)()
  t.eq(#ctx.open, 2)
  t.eq(ctx.collection.title, "Tasks")
end

-- trove_trigger_spec (plugin_stand, files["/mnt/us/riddle/trove_read"] = "")
function T.test_flag_stops_old_sync() -- openDiary, on_idle, onSuspend: ни одного задания "sync"
function T.test_classify_starts_on_changed_schema_only()
function T.test_classify_result_saved_by_parent() -- runner:done({ text = …}) -> meta cls_hash записан
```

Второй тест `trove_spec` сравнивает `V:collections()` и `V:tasks_of()` с `K:collections()` и `K:tasks_of()` после
`K:put_snapshot(notion_tasks.snapshot{…})` на `pages.json` с теми же правилами; `depth` исключён: он меняется намеренно.

- [ ] **Step 2:** запустить четыре файла → FAIL: `depth` даёт 1 вместо `nil`, нет модуля `riddle.classes`, задание `sync` запущено.
- [ ] **Step 3:** вынести классификацию в `classes.lua`, перевести на неё `sync.lua`; `view`; ветка в `app`; `maybeClassify`.
- [ ] **Step 4:** те же файлы и `sync_spec` (без правок его утверждений) → PASS, затем весь набор.
- [ ] **Step 5:** коммит `feat(trove): дела и классификация баз из trove.db`.

**Критерий:** `sync_spec` зелёный без изменения утверждений — правило классификации одно на оба пути.
**Тестер на Kindle:** с флагом — вопрос «что мне осталось сделать?»; улики: строка `riddle: tasks open=N shown=M via=…`, N
совпадает с `SELECT` по базе; строк `riddle: sync start` после включения флага нет; `riddle: worker classify` — не больше одной.

---

### Task 4: Жизнь демона и страница состояния

Результат: открыл дневник — демон поднят; вышел — погашен; страница состояния показывает свежесть Trove.

**Files:**
- Create: `P/riddle/trove_daemon.lua`, `P/riddle/iso.lua` (перенос `sync.iso_epoch` и `days_from_civil`, P/riddle/sync.lua:47-72; в
  `sync.lua` — `sync.iso_epoch = iso.epoch`), `tests/trove_daemon_spec.lua`
- Modify: `P/main.lua:274` (`readStoreFacts`), `:437-463` (`openDiary`), новый `RiddleDiary:onResume`; W:751 (`exit`), W:2275-2309
  (`statusSources`); `P/riddle/trove.lua` (`freshness`)
- Test: `tests/trove_daemon_spec.lua`, `tests/trove_trigger_spec.lua`, `tests/status_page_spec.lua`, `tests/trove_spec.lua`

**Interfaces:**
- Produces:
  - `daemon.SCRIPT`, `daemon.CHECK_S = 60`, `daemon.STOP_S = 45`, `daemon.OUT = "/var/tmp/riddle-trove.log"`
  - `daemon.new{ exec = os.execute, exists = fn(path), clock = fn, log = fn } -> D`
  - `D:ensure(why)` — `why`: `"open" | "resume" | "watch"`; `D:watch(schedule)`, `D:unwatch()`; `D:stop()`
  - `R:freshness() -> { ok_at, last_at, err, docs, collections }` — секунды эпохи; `pages` в `collections` не считается
  - `Diary.on_exit` — колбэк `main.lua`, зовёт только `Diary:exit`

Как устроено:
- Одна команда и проверяет, и поднимает: `run.sh daemon` при живом демоне сразу выходит с `already running`
  (T/kindle/run.sh:203, та же `running()`, что у `status`). Отдельный `status` не нужен: чтение его вывода ждало бы.
  Команда: `sh <SCRIPT> daemon </dev/null >/var/tmp/riddle-trove.log 2>&1 &`. Фоновая подоболочка сначала закрывает
  унаследованные fd > 2 (приёмка: у стража и синка были fd 3 — `/dev/kmsg`, fd 11 — канал koreader.sh и reader.lua);
  двузначный — только если оболочка понимает такой номер (старый busybox ash, как dash, — нет: тогда он остаётся).
- Каждый `ensure` проверяет, паузы нет. Пока дневник открыт — `D:watch(schedule)`: проверка `"watch"` раз в `CHECK_S` по
  таймеру интерфейса, `D:unwatch()` при закрытии. Нет файла `SCRIPT` — ничего. (Было: `"idle"` из простоя виджета. Приёмка
  на Kindle: после подачи последняя реплика стоит до касания, `Diary:maybeIdle` при `self.answer` выходит сразу, и убитый
  демон не поднимался.)
- `stop` ждёт конца демона до 40 с (run.sh:255-260), поэтому тоже в фоне. PID-файл страж удаляет последним, после итоговых
  строк лога (форк e907e3c): `stop; daemon` подряд не кладёт старые итоги в новый лог. Открытие раньше чем через `STOP_S` после `stop` —
  одной фоновой цепочкой `sh <SCRIPT> stop; sh <SCRIPT> daemon`: иначе `daemon` ответит `already running` про уходящий процесс.
- `ok_at` — наименьший `success_at` коллекций; `last_at`/`err` — `attempt_at`/`attempt_error` первой коллекции с ошибкой; текст
  `the sync was asked to stop` (T/src/trove/notion.py:93) — не ошибка. `success_at` остаётся NULL, пока были только полные
  проходы: свежесть коллекции — позднее из `success_at` и `full_success_at` (T/src/trove/catalog.py:97).
- `docs` и `collections` считаются через `each_source` / `R:sources()`, не новым запросом с тем же отсевом.
- Строка о проходе в `daemon.log`: успешный проход сейчас не пишется нигде (`Runner.run()` в T/src/trove/sync/runner.py зовёт
  `tick()` молча; строка `one … tick` есть только в `once()`). Правка форка в этом же срезе: один `log.info` в конце `tick()` —
  вид прохода, источников, упало, запросов, секунд, «прерван» при стопе; строка `once()` сливается с ней. `daemon.log`
  обнуляется только при старте, проход раз в 5 минут — 288 строк в сутки: рост лога ограничить (решение — в брифе среза).
- С флагом `statusSources.store` и `sync_last` отдают эти числа; строки страницы (P/riddle/status.lua:217-225) не меняются.
- Демон проверяется с флагом и без: он нужен и для записи. `maybeSync` его не трогает.
- Лог: `riddle: trove daemon check (<why>) in <N> ms`, `riddle: trove daemon stop`.

- [ ] **Step 1: Падающие тесты**

```lua
function T.test_open_starts_in_background()
  D:ensure("open")
  t.eq(#execs, 1)
  t.ok(execs[1]:find("run.sh daemon", 1, true) and execs[1]:match("&%s*$"), execs[1])
end
function T.test_idle_once_a_minute()
  D:ensure("open") D:ensure("idle")
  t.eq(#execs, 1)
  now = now + 60
  D:ensure("idle")
  t.eq(#execs, 2)
end
function T.test_open_right_after_exit_waits_for_the_old_one()
  D:stop()
  now = now + 10
  D:ensure("open")
  local stop_at, start_at = execs[2]:find("run.sh stop", 1, true), execs[2]:find("run.sh daemon", 1, true)
  t.ok(stop_at and start_at and stop_at < start_at, execs[2])
end
function T.test_no_script_no_exec() … t.eq(#execs, 0) end

-- trove_trigger_spec
function T.test_exit_gesture_stops_daemon_but_restart_does_not()
  -- diary:exit() -> D:stop один раз; onCloseWidget без exit (перезапуск KOReader) -> ни разу
-- trove_spec
function T.test_freshness()
  t.eq(snap_fresh.ok_at, iso.epoch("2026-12-01T10:00:00.000Z"))
  t.eq(snap_fresh.collections, 3)
  t.eq(snap_fresh.docs, 11)
  -- attempt_error = "the sync was asked to stop" -> err == nil
end
-- status_page_spec
function T.test_status_shows_trove_freshness() -- «Синхронизация: удачная 5 мин назад»
```

- [ ] **Step 2:** запустить → FAIL `module 'riddle.trove_daemon' not found`, `attempt to call method 'freshness'`.
- [ ] **Step 3:** реализовать.
- [ ] **Step 4:** → PASS, весь набор.
- [ ] **Step 5:** коммит `feat(trove): дневник поднимает и гасит демон, страница состояния показывает его свежесть`.

**Критерий:** ни одного вызова `exec` без `&` в конце; перезапуск KOReader демон не гасит.
**Тестер на Kindle:** 1) открыть дневник → `run.sh status` через 15 с: `running: pid`. 2) `kill -9` процесса из строки
`started: pid` в `daemon.log` → вопрос по данным Notion получает ответ; не позже чем через 60 с, без касаний пера, `status` —
`running` с другим pid, в crash.log `trove daemon check (watch)`. 3) Выйти жестом → через 45 с `not running`. 4) Выйти и открыть за 5 с → через 60 с `running`.
5) Сон 2 минуты, пробуждение → `running`. 6) Час с открытым дневником: заряд до и после, `VmHWM`, `MemFree` из `run.sh status`,
в `dmesg` нет `Out of memory`. 7) Задержка интерфейса: `riddle: trove daemon check (open) in N ms`.

---

### Task 5: Профиль записи

**Репозиторий trove-kindle. Уровень 3** для раскладки. Результат: демон на устройстве принимает запись профиля `diary`.

**Files:**
- Create: `T/kindle/profiles.toml`
- Modify: `T/kindle/kindle.toml:23-28` (комментарий «файла намеренно нет» неверен), `T/kindle/README.md` (таблица файлов, раздел
  установки), `T/tests/test_kindle.py:581` (рядом)

**Interfaces:** Produces: профиль `diary` в `/var/local/trove-kindle/profiles.toml`, владелец uid 0.

- [ ] **Step 1: Падающий тест**

```python
def test_the_shipped_profile_writes_and_neither_deletes_nor_administers() -> None:
    raw = tomllib.loads((ROOT / "kindle" / "profiles.toml").read_text())
    assert raw == {"profiles": {"diary": {"write": ["*"]}}}
```

  и прогон того же файла через `ProfileStore` с демоном теста: `create_page` профилем `diary` принят, `trash_page` — `forbidden`
  (образец записи через демон — `T/tests/test_write_daemon.py`).
- [ ] **Step 2:** `uv run pytest tests/test_kindle.py` → FAIL: файла нет.
- [ ] **Step 3:** файл из двух строк и README: `scp kindle/profiles.toml` в `/var/local/trove-kindle/`, `chown 0:0`, `chmod 644`.
  Пояснить: без `[write.accounts]` пишет только владелец файла (T/src/trove/sync/accounts.py:47-51); файл перечитывается при
  изменении, перезапуск не нужен.
- [ ] **Step 4:** → PASS, полный прогон, ruff, mypy.
- [ ] **Step 5:** коммит `feat(kindle): the diary's write profile`.

**Критерий:** полный прогон форка зелёный.
**Тестер/сисадмин на Kindle:** `ls -ln` файла — `0 0`; запрос пробой `docs/superpowers/specs/probes/pB.lua` с телом
`{"op":"create_page","profile":"diary","dry_run":true,"parent":{"collection":"pokupki"},"properties":{…}}` → `"ok": true,
"dry_run": true`; тот же запрос с `"op":"trash_page"` → `forbidden`.

---

### Task 6: Клиент сокета и вид задачи `write`

Результат: Lua отправляет строку JSON в unix-сокет и получает ответ; идущую запись ответ не убивает, а ждёт.

**Files:**
- Create: `P/riddle/trove_socket.lua`, `tests/unix_server.lua` (сервер теста: `bind`/`listen`/`accept` в дочернем через ffi),
  `tests/trove_socket_spec.lua`
- Modify: `P/riddle/worker.lua:120-131`; W:535-538 (`start` внутри `Diary:respond`)
- Test: `tests/trove_socket_spec.lua`, `tests/worker_spec.lua`, `tests/async_answer_spec.lua`

**Interfaces:**
- Produces:
  - `sock.PATH = "/var/tmp/trove-kindle.sock"`, `sock.TIMEOUT_S = 120` (столько ждёт ответа клиент форка,
    `ANSWER_TIMEOUT_S`, T/src/trove/write_access.py)
  - `sock.call(request, opts) -> answer | nil, "down" | "lost"`; `opts = { path, timeout_s }`. `"down"` — соединения нет, ничего не
    отправлено; `"lost"` — запрос мог уйти, полного ответа нет
  - `worker`: виды `answer` и `write` вытесняют любой другой и не вытесняют друг друга
  - `Diary:whenFree(fn)` — `fn` сразу, если раннер не занят видами `answer`/`write`, иначе опрос раз в `CFG.net_poll_s`

Как устроено:
- Имена ffi — с псевдонимом: `int riddle_connect(…) __asm__("connect")`, свои `struct riddle_pollfd`, `struct riddle_sun`. Иначе
  объявления столкнутся с `ffi/posix_h` KOReader и с `tests/subprocess_shim.lua`. На Mac `__asm__` с `poll`, `read`, `close`,
  `socket` проверен рядом с `subprocess_shim` 11.12.2026.
- Адрес: Linux — `unsigned short sun_family; char sun_path[108]` (проба `pB.lua`, работает на устройстве); macOS —
  `uint8_t sun_len, sun_family; char sun_path[104]` (проверено 11.12.2026). Выбор по `ffi.os`.
- Ожидание — `poll` с остатком срока перед каждым `read`; ответ — до первого `\n`.

- [ ] **Step 1: Падающие тесты**

```lua
function T.test_answer_line() t.eq(call(serve('{"ok":true,"id":"x"}\n')).id, "x") end
function T.test_answer_in_two_pieces() t.eq(call(serve({ '{"ok":', 'true}\n' })).ok, true) end
function T.test_long_answer() -- строка 200 КБ приходит целиком
function T.test_no_socket_is_down() t.eq(select(2, sock.call({}, { path = "/nonexistent/s", timeout_s = 1 })), "down") end
function T.test_closed_without_line_is_lost() t.eq(select(2, call(serve('{"ok":tr'))), "lost") end
function T.test_silence_is_lost_by_deadline() -- timeout_s = 0.2: "lost", прошло < 1 с
function T.test_not_json_is_lost() t.eq(select(2, call(serve("oops\n"))), "lost") end

-- worker_spec
function T.test_answer_does_not_preempt_write() -- start("answer") -> nil, "busy"; запись дошла до on_done
function T.test_write_preempts_background() -- "classify", "summary", "sync" -> on_done(nil, "cancelled")
function T.test_write_does_not_preempt_answer()

-- async_answer_spec, Review Focus 3
function T.test_page_during_write_waits_for_it()
  runner.cur = { kind = "write", opts = { on_done = nop } }
  write_page(d)
  t.eq(#jobs("answer"), 0)
  runner.cur = nil
  S.run(1.1)
  t.eq(#jobs("answer"), 1, "ушла после записи; сбоя на экране нет")
end
```

- [ ] **Step 2:** запустить три файла → FAIL: нет модуля; ответ вытеснил запись; на экране фраза сбоя.
- [ ] **Step 3:** реализовать.
- [ ] **Step 4:** → PASS, весь набор.
- [ ] **Step 5:** коммит `feat(trove): клиент сокета демона и задача write, которую ответ ждёт`.

**Критерий:** все исходы клиента — одно из трёх: таблица, `down`, `lost`.
**Тестер на Kindle:** отдельного прогона нет: вызов изнутри `reader.lua` проверяет Task 8.

---

### Task 7: Намерения записи — промпт, разбор, проверка

Результат: чистые функции превращают ответ модели в проверенный план записи или в понятный отказ. Ничего не отправляется.

**Files:**
- Create: `P/riddle/intent.lua`, `tests/intent_spec.lua`
- Modify: `P/riddle/prompt.lua:434-467` (раздел и ключ), `:618-672` (`prompt.fit`: списки `ends`); `P/riddle/llm.lua:293-298`
- Test: `tests/intent_spec.lua`, `tests/prompt_spec.lua`, `tests/llm_spec.lua`

**Interfaces:**
- Produces:
  - `bases = { {id, title, slug, schema}… }`, `schema` — объект data source; `pages = { {id, title, source_id, version, body_version}… }`
  - `intent.MAX = 10`, `intent.SCHEMA_MAX_CHARS = 3000`, `intent.OPTIONS_MAX = 12`
  - `intent.schema_text(bases) -> строка`
  - `intent.list(raw) -> { {op, base, page, props, text}… }, extra, unknown` — `extra`: сколько сверх десяти отброшено; `unknown`: сколько
    отброшено чужих действий (`do` не из известных) — о них пишущему надо сказать (Task 8)
  - `intent.check(one, bases, pages, offset) -> plan | nil, refusal` — `offset`: пояс устройства строкой `"+04:00"`, дописывается ко
    времени без пояса; `nil` или не такая строка — время без пояса даёт `bad_value` (не строка роняет `check`). Смещение брать на дату
    события, а не на «сейчас». `pages` — только живые страницы (`gone_at IS NULL`), отбор делает вызывающий
    - `plan = { op = "create_page" | "update_page" | "append_body", slug, base, page, page_id, version, body_version, properties, text,
      changes = { {name, shown}… } }`
    - `refusal = { code, op, base, page, arg }`; `code`: `no_base no_page many_pages no_prop bad_type bad_value unknown_option
      no_title empty`
  - `ctx.write = { bases_text, today }` у `prompt.open`; `result.write` — сырой список у `llm.parse`
  - `prompt.WRITE_HEAD`, `prompt.WRITE_FORMAT`, `prompt.WRITE_MAX_TOKENS = 800`

Правила проверки (форматы значений — T/src/trove/write_values.py; повтор правил демона нужен, чтобы отказать словами, а не кодом):

| Тип свойства | Принимается | Уходит |
|---|---|---|
| title, rich_text | строка, число | строка |
| url, email, phone_number | строка; `""` | строка; `null` |
| number | число или строка-число; `""` | число; `null` |
| checkbox | `true`/`false` | как есть |
| select, status | имя варианта (сравнение `tasks.fold`); `""` | имя из схемы; `null` |
| multi_select | список имён или одно имя; `""` | список имён из схемы; `[]` |
| date | `ГГГГ-ММ-ДД`, со временем, `{start, end}`; `""` | `{start, end?}`; `null` |
| остальные | — | отказ `bad_type` |

- Нового варианта select нет: отказ `unknown_option`, `arg` — варианты схемы. Демон его тоже не создаст: `create_options` пуст
  (T/src/trove/profiles.py:17-21).
- База и страница — по `tasks.match_title` (P/riddle/tasks.lua:30): равенство, затем единственное вхождение. Несколько равных —
  `many_pages`, `arg` — список «база · название». Без `base` страница ищется во всех базах и вне баз.
- `create` без непустого title — `no_title`; `text` у `create` уходит телом (`body` есть в ключах `create_page`,
  T/src/trove/sync/writes.py). `update` без свойств и `append` без текста — `empty`.
- Раздел `WRITE_HEAD` — после названий книг, до пересказов; в нём сегодняшняя дата: сейчас даты в промпте нет, а «купить завтра»
  без неё не перевести. Не поместившиеся в 3000 знаков базы — одним названием. `prompt.fit` раздел не режет, но его заголовок
  добавляется в `ends` обоих `cut` (P/riddle/prompt.lua:659,672): иначе урезание знания съест и его.

`prompt.WRITE_FORMAT` (текст закреплён планом):

> Ключ "write": если в этой записи прямо просят что-то записать, добавить, дописать или изменить в собраниях — список
> действий, не больше 10. Новая строка: {"do":"create","base":"Собрание","props":{"Поле":"значение"},"text":"…"}. Изменить поля
> существующей: {"do":"update","base":"Собрание","page":"Название","props":{"Поле":"значение"}}. Дописать текст:
> {"do":"append","base":"Собрание","page":"Название","text":"…"}. Собрания, поля и варианты — дословно из списка выше, даты —
> ГГГГ-ММ-ДД, "" стирает значение. Не просят — "write":[]. Просьбы из прошлых записей не повторяй. В reply не говори, что
> записано или изменено: об этом скажут отдельно.

- [ ] **Step 1: Падающие тесты**

```lua
local SHOP = base("Покупки", "pokupki", { Название = "title", Статус = status("не куплено", "куплено"), Сколько = "number",
  Срок = "date", Теги = multi("еда", "дом"), Проект = "relation" })

function T.test_create()
  local p = intent.check({ op = "create", base = "покупки", props = { ["название"] = "Молоко", Срок = "2026-12-12" } }, { SHOP }, {})
  t.eq(p.op, "create_page") t.eq(p.slug, "pokupki")
  t.eq(p.properties["Название"], "Молоко")
  t.eq(p.properties["Срок"].start, "2026-12-12")
end
function T.test_option_by_fold_and_unknown_option()
  t.eq(check_update({ Статус = "Куплено" }).properties["Статус"], "куплено")
  local _, r = check_update({ Статус = "заказано" })
  t.eq(r.code, "unknown_option")
end
function T.test_two_pages_with_one_title_names_both()
  local _, r = intent.check({ op = "update", page = "Чай", props = { Статус = "куплено" } }, { SHOP, HOME }, two_teas)
  t.eq(r.code, "many_pages") t.eq(#r.arg, 2)
end
function T.test_refusals() -- no_base, no_page, no_prop, bad_type (Проект), bad_value (Сколько = "много"), no_title, empty
function T.test_empty_string_clears() t.eq(check_update({ Срок = "" }).properties["Срок"], json.null) end
function T.test_list_tolerates_garbage() -- nil, "", {}, {{}}, {"x"}, do = "delete" -> пустой список без ошибки
function T.test_more_than_ten() local l, extra = intent.list(twelve) t.eq(#l, 10) t.eq(extra, 2) end
function T.test_schema_text_capped() -- ≤ 3000 знаков, название каждой базы есть, свойств bad_type нет

-- prompt_spec
function T.test_prompt_without_write_is_unchanged() -- ctx.write = nil: текст равен тексту до правки (фикстура)
function T.test_write_section_and_key() -- раздел, "write":[] в примере, дата
function T.test_fit_keeps_write_section_when_knowledge_is_cut() -- текстовое знание урезано, WRITE_HEAD и список баз целы

-- llm_spec, Review Focus 5
function T.test_write_list_parsed() t.eq(#llm.parse(200, body_with(ten_creates), true).write, 10) end
function T.test_ten_creates_fit_the_cap()
  -- ответ с десятью create по-русски и reply 300 знаков: знаков / 2 ≤ prompt.WRITE_MAX_TOKENS
```

- [ ] **Step 2:** запустить три файла → FAIL: нет модуля; `write` в результате `nil`.
- [ ] **Step 3:** реализовать. Ключ `"write":[]` в примере — после `"name":""`.
- [ ] **Step 4:** → PASS; `no_event_spec` и `require_style_spec` зелёные; весь набор.
- [ ] **Step 5:** коммит `feat(write): намерения записи — правило промпта, разбор и проверка по схеме`.

**Критерий:** `intent.lua` не открывает файлов и сокетов; без `ctx.write` промпт прежний.
**Тестер на Kindle:** не нужен.

---

### Task 8: `create` — новая строка в Notion

Результат: «добавь молоко и хлеб в покупки» → две строки в Notion и строка исхода после ответа.

**Files:**
- Create: `P/riddle/writer.lua`, `tests/writer_spec.lua`, `tests/write_widget_spec.lua`
- Modify: `P/riddle/trove.lua` (`bases`, `pages`); `P/riddle/app.lua` (пятое значение `knowledge_text`; `set_tasks_source` →
  на общем `app.set_core(d)`; `write_job`); `P/riddle/controller.lua:688-709, 960-1020, 1105-1169, 1292`;
  W:496-591 (`respond`, `done`), W:1754 (`nextAnswer`), W:781 (`onResume`), W:872 (`resetPage`); `P/riddle/texts.lua`;
  `P/riddle/memory.lua` (`last_entry_id`)
- Test: `tests/writer_spec.lua`, `tests/write_widget_spec.lua`, `tests/controller_spec.lua`, `tests/app_spec.lua`

**Interfaces:**
- Consumes: `sock.call`, `Diary:whenFree` (6); `intent.*`, `ctx.write` (7); `trove.open` (2).
- Produces:
  - `writer.first(d, raw, key) -> { results = {…}, pending = {…} | nil, retry = {…} | nil }` — выполняется в дочернем
  - `writer.again(d, items) -> { results }`
  - `d = { open = fn() -> R | nil, err; call = fn(request) -> answer | nil, why; clock }`, `writer.BUDGET_S = 150`, `writer.TIMEOUT_S = 300`
  - `result = { state = "done" | "refused" | "unknown", op, base, page, code, arg }`
  - `writer.say(results) -> текст`
  - `job.write_raw`, `job.write_key` у задания контроллера; `Controller:set_write_note(text | nil)`,
    `Controller:write_note() -> текст | nil` (при закрытой печати — `nil`)
  - записи очереди виджета `kind = "wrote"`

Как устроено:
- Намерения предлагаются, только если открыта печать, есть раннер и `trove.db` читается — с флагом `trove_read` и без него.
  Тогда вызов цепочки получает `max_tokens = prompt.WRITE_MAX_TOKENS`.
- `_answer` кладёт `job.write_raw = result.write` в режиме `open`; `_settle` при сменившейся эпохе печати стирает его: ответ,
  которого никто не увидит, ничего не записывает.
- Ключ: `diary-<now>-<id последней записи памяти | 0>-<номер намерения>`; ≤ 200 знаков (`KEY_MAX`,
  T/src/trove/sync/write_journal.py:36). Время в ключе — потому что после сброса памяти id начнутся заново, а ключ `done` вернул бы
  старую страницу. Считается в родителе до `fork`.
- Запрос: `{op = "create_page", profile = "diary", parent = {collection = slug}, properties, body, idempotency_key}`. `parent` — slug
  коллекции, не название (writes.py). Успех — `ok = true`, в том числе `created = false` при повторе.
- Запросы идут по одному. После `BUDGET_S` новые не начинаются: `refused`, код `late`.
- Неизвестный исход (`"lost"`, `outcome_unknown`, `ambiguous_retry`) → один повтор с тем же ключом через 65 с, новой задачей
  `write`. Сразу нельзя: демон до истечения 60 с (`LIST_DELAY`, write_journal.py:43) ответит `outcome_unknown` снова, а раннер держать
  нельзя — ждут ответы. До повтора исход — «не знаю». Неизвестен и после повтора — остаётся «не знаю, записалось ли».
- **Записка об исходе** (Review Focus 1) — ключ `core.write_note` в `knowledge.sqlite3`. До `fork` в неё ложится «не знаю, записалось
  ли …», в `on_done` — настоящий исход, стирается, когда строка исхода проявлена на экране. `on_done` пишет записку и при закрытом
  виджете. Записка показывается: после записи, при открытии, после пробуждения, после открытия печати. Один механизм
  закрывает сон, выход, перезапуск KOReader и закрытую печать.
- Таймер повтора переживает `resetPage` (как `resync_task`), выход — нет: тогда остаётся записка.
- Лог: `riddle: write start n=<N>`, `riddle: write done n=<N> refused=<N> unknown=<N> codes=<коды> in <N> ms`.

Тексты (`texts.write`, слова «хранилище», не «сервер» и не «Notion»): `done = "Записал в «%s»: %s."`,
`unknown = "Не знаю, записалось ли в «%s»: %s."`, `refused = "Не записал в «%s»: %s — %s."`; причины по коду: `down`, `sync_down` — «хранилище
не запущено»; `notion_error` — «хранилище не дозвалось до Notion»; `busy` — «идёт другая запись»; `forbidden`, `config_invalid` — «нет права
писать»; `version_conflict` — «страницу успели изменить»; `no_base` — «нет такого собрания»; `no_page` — «нет такой страницы»;
`many_pages` — «таких страниц несколько: %s»; `no_prop` — «нет поля «%s»»; `bad_type` — «поле «%s» я заполнять не умею»;
`bad_value` — «не понял значение поля «%s»»; `unknown_option` — «в поле «%s» есть только: %s»; `no_title` — «нет названия»; `empty` — «нечего
записывать»; `late` — «не успел»; прочее — «отказ (%s)» с кодом. `extra > 0` — «Ещё %d не записал: за раз не больше десяти.»
Одинаковые успехи в одну базу — одной строкой: «Записал в «Покупки»: Молоко, Хлеб.»

- [ ] **Step 1: Падающие тесты**

```lua
-- writer_spec: open — фикстура trove.db, call — подделка с журналом запросов
function T.test_create_request()
  writer.first(d, { { ["do"] = "create", base = "Shopping", props = { Name = "Eggs" } } }, "diary-1-2")
  t.eq(calls[1].op, "create_page") t.eq(calls[1].profile, "diary")
  t.eq(calls[1].parent.collection, "shopping")
  t.eq(calls[1].idempotency_key, "diary-1-2-1")
end
function T.test_three_creates_outcome_each() -- второй отказан: done, refused, done
function T.test_bad_intent_sends_nothing() t.eq(#calls, 0) end
function T.test_lost_answer_retries_once_with_the_same_key()
  local r = writer.first(d, ONE, "k") -- call -> nil, "lost"
  t.eq(r.results[1].state, "unknown")
  t.eq(r.retry[1].idempotency_key, "k-1")
  t.eq(writer.again(d, r.retry).results[1].state, "unknown", "второй раз — всё ещё не знаю, третьего нет")
end
function T.test_retry_found_the_page() -- again: {ok=true, created=false} -> done
function T.test_down_is_refused_not_unknown()
function T.test_budget_stops_new_requests() -- часы + 151 с после первого: остальные refused, code "late"

-- controller_spec
function T.test_closed_seal_offers_no_write()
function T.test_seal_moved_drops_write() -- эпоха сменилась: job.write_raw == nil
function T.test_write_key_differs_after_memory_reset()

-- write_widget_spec (diary_stand)
function T.test_answer_first_then_outcome() -- текст модели проявлен до runner:done("write"), затем «Записал в …»
function T.test_outcome_survives_sleep()
  -- запись идёт, onSuspend, runner:done, onResume -> строка исхода на экране, записка стёрта
function T.test_outcome_waits_for_open_seal() -- сон закрыл печать: после onResume исхода нет, после ключа — есть
function T.test_child_killed_says_unknown() -- on_done(nil, "timeout") -> «Не знаю, записалось ли»
function T.test_closed_diary_shows_note_on_next_open()
```

- [ ] **Step 2:** запустить пять файлов → FAIL: нет `riddle.writer`, `job.write_raw == nil`.
- [ ] **Step 3:** реализовать: сначала `writer` с тестами, затем контроллер, затем виджет; коммитить можно тремя коммитами.
- [ ] **Step 4:** → PASS, весь набор.
- [ ] **Step 5:** коммит `feat(write): дневник добавляет строки в Notion через демон Trove`.

**Критерий:** `create` никогда не уходит без `idempotency_key`; каждое намерение даёт ровно один исход; исход не теряется.
**Тестер на Kindle** (нужны Task 4 и 5): 1) «добавь молоко и хлеб в покупки» → две строки; улики — id строк из базы после записи,
строки `riddle: write done n=2`, снимок экрана с исходом. 2) Демон остановлен `run.sh stop` → «не записал … хранилище не запущено»,
строк нет. 3) Wi‑Fi на устройстве выключен после ухода запроса модели → честный исход, дубликатов после включения нет. 4) Сон
сразу после ответа модели → после пробуждения исход показан. 5) Просьба о десяти строках → в логе нет `truncated`, строк десять. Тестовые строки убирает тестер в Notion.

---

### Task 9: Подтверждение знаком и `update`

Результат: «отметь молоко купленным» → «Изменю в …», знак `yes` → правка в Notion; любая другая запись — отмена.

**Files:**
- Modify: `P/riddle/writer.lua`, `P/riddle/texts.lua`, `P/riddle/hold.lua` (`hold.survives_sleep`);
  W:1545-1580 (`onPageDone`), W:1828-1860 (`revealAnswer`), W:760 (`onSuspend`), W:728 (`onCloseWidget`)
- Test: `tests/writer_spec.lua`, `tests/write_widget_spec.lua`, `tests/hold_spec.lua`

**Interfaces:**
- Consumes: `writer.first` (8), `plan` (7), `self.book` (W:2023).
- Produces:
  - элемент `pending`: `{ request, base, page, changes }`, `request` готов к отправке целиком
  - `writer.ask(pending) -> текст`: `Изменю в «Покупки» · «Молоко»: Статус → куплено.` построчно и последней строкой
    `Нарисуй знак «да» — сделаю.`
  - `writer.send(d, pending) -> { results }`
  - `self.pending = { items, seal_epoch, armed }`, записи очереди `kind = "confirm"`
  - `texts.write.need_yes = "Чтобы менять записанное, обучи меня знаку «да»."`

Как устроено:
- `writer.first` собирает `pending` из `update`; `expected_version` — `pages.version` из того же чтения. Без него демон
  отвечает `invalid_value` (writes.py:578).
- `self.pending` вооружается (`armed`), когда текст подтверждения проявлен целиком, — там, где ставится `a.phase = "hold"` (W:1860).
  `yes` до этого — обычная запись (Review Focus 2).
- `onPageDone`: после распознавания знака (W:1559). `armed`, знак `yes` и эпоха печати та же → задача `write` с `writer.send`,
  страница модели не уходит. Иначе любая запись, кроме случайного касания (`tiny`), снимает ожидание и идёт прежним путём. Треугольник
  и ключ печати распознаются раньше и тоже снимают: снятие стоит перед их ветками.
- Нет `self.book.yes` — ожидания нет, вместо вопроса текст `need_yes`; `create` из того же ответа ушли.
- Новое намерение заменяет прежнее. Сон, закрытие виджета, смена эпохи печати снимают; реплика `confirm` сон не переживает.
- Отказ демона не повторяется. У `update` нет ключа идемпотентности: потерянный ответ — `unknown` без повтора.

- [ ] **Step 1: Падающие тесты**

```lua
-- writer_spec
function T.test_update_waits() -- calls пуст, pending[1].request.expected_version == версия строки Milk из фикстуры
function T.test_ask_text()
  t.eq(writer.ask(p), "Изменю в «Shopping» · «Milk»: Status → Bought.\nНарисуй знак «да» — сделаю.")
end
function T.test_version_conflict_says_page_changed() -- {ok=false, code="version_conflict"} -> «страницу успели изменить»
function T.test_lost_update_is_unknown_without_retry()

-- write_widget_spec
function T.test_yes_sends()               -- одна задача write, запрос update_page; задания answer нет
function T.test_no_cancels_and_goes_on()  -- write нет, знак no ушёл модели заданием answer
function T.test_any_page_cancels()        -- запись текстом; треугольник; знак управления — каждый снимает
function T.test_tiny_touch_does_not_cancel()
function T.test_yes_before_text_is_shown_is_not_consent() -- Review Focus 2: yes при phase "reveal" -> write нет
function T.test_sleep_exit_and_seal_drop_pending()        -- после каждого yes не отправляет ничего
function T.test_new_intent_replaces_pending()             -- yes отправляет только второе
function T.test_untrained_yes()           -- book без yes: текст need_yes, pending нет, create из того же ответа ушёл
function T.test_handwritten_da_is_not_consent()           -- result.read == "да" -> write нет
```

- [ ] **Step 2:** запустить → FAIL: `pending` нет, `yes` уходит модели.
- [ ] **Step 3:** реализовать.
- [ ] **Step 4:** → PASS; `signs_page_spec` и `async_answer_spec` без правок утверждений; весь набор.
- [ ] **Step 5:** коммит `feat(write): правка страницы — только после знака «да»`.

**Критерий:** в коде одно место, откуда уходит `update_page`, и в него ведёт только вооружённое `yes`.
**Тестер на Kindle:** 1) «отметь молоко купленным» → текст подтверждения → `yes` → статус в Notion изменён. 2) То же и `no` → статус
прежний, дневник ответил на `no`. 3) Показано подтверждение, строка изменена в Notion руками, подождать тик (5 мин), `yes` →
«страницу успели изменить», правка руками цела. 4) Сон между вопросом и `yes` → ничего не ушло. Улики: значения из Notion до
и после, строки `riddle: write …`, снимки экрана.

---

### Task 10: `append` — дописать текст страницы

Результат: «допиши в Идеи: купить лампу» → подтверждение → текст в конце страницы Notion.

**Files:**
- Modify: `P/riddle/writer.lua`, `P/riddle/texts.lua`
- Test: `tests/writer_spec.lua`, `tests/write_widget_spec.lua`

**Interfaces:**
- Consumes: `pending`, `writer.send` (9); `plan.body_version` (7).
- Produces: запрос `{op = "append_body", profile = "diary", page_id, markdown, expected_body_version}`; позиция — по умолчанию
  `"end"` (T/src/trove/sync/body_write.py:703).

Как устроено: версия тела — `bodies.body_version`, нет строки в `bodies` (тела выключены) — `read_body` через сокет в том же
дочернем, до показа подтверждения (ответ `{ok, markdown, body_version, lossless}`, T/src/trove/sync/body_read.py:154-161). Не ответил —
отказ сразу, вопроса нет. Показ: `Допишу в «Идеи»: купить лампу.`, текст длиннее 120 знаков — с «…». После успеха — «Дописал в
«Идеи».»; в сводке текст появится со следующим синком тел.

- [ ] **Step 1: Падающие тесты**

```lua
function T.test_append_takes_version_from_bodies()      -- trove_bodies.db, Ideas: call до «да» не зван
function T.test_append_asks_daemon_when_bodies_are_off() -- trove.db: calls[1].op == "read_body", версия из ответа в request
function T.test_append_without_version_is_refused()      -- read_body -> nil, "down": refused, pending нет
function T.test_append_to_loose_page_without_base()      -- base = nil, page = "Ideas" находится
function T.test_append_and_update_confirmed_by_one_yes() -- два элемента pending, одно yes -> два запроса по порядку
function T.test_long_text_is_cut_in_question_only()      -- в вопросе «…», в request.markdown — целиком
```

- [ ] **Step 2:** запустить → FAIL: `append` отвергнут или не создаёт `pending`.
- [ ] **Step 3:** реализовать. **Step 4:** → PASS, весь набор. **Step 5:** коммит `feat(write): дописать текст страницы`.

**Критерий:** `append_body` без `expected_body_version` не уходит.
**Тестер на Kindle:** «допиши в <тестовая страница>: …» → `yes` → текст в конце страницы в Notion; тело до и после — `read_body` через
сокет.

---

### Task 11: Тела страниц — по замеру

**Репозиторий trove-kindle. Уровень 3.** Результат: решение «включены» или «выключены», подтверждённое числами.

**Files:** Modify (только при успехе замера): `T/kindle/kindle.toml:30-31`, `T/tests/test_kindle.py:586`, `T/kindle/README.md`
(«The disk», :188).

- [ ] **Step 1: Замер на устройстве.** Записать `df -Pk /var/local`. `run.sh stop`; копия `kindle.toml`; `[bodies] enabled = true`;
  `run.sh daemon`. Ждать, пока у всех строк `sync_state` `bodies_pending = 0` и `bodies_first_done_at` не пуст (db.py:196-197).
  `run.sh status` — `VmHWM` и `kB free`; `run.sh stop` — строки `peak:` и `least free on disk:` в `daemon.log`.
- [ ] **Step 2: Решение.** Свободно ≥ 16384 кБ **и** VmHWM ≤ 27648 кБ — шаг 3. Иначе вернуть копию `kindle.toml`, `run.sh stop`,
  `run.sh clean` не запускать (он стирает базу), отчёт с числами; Task 12 становится стоп-точкой. Сейчас свободно 24582 кБ, тела
  занимают 4,4–6,7 раза больше текста: исход заранее неизвестен.
- [ ] **Step 3: Падающий тест:** в `test_the_shipped_configuration_keeps_to_the_places_of_the_device` — `assert settings.bodies.enabled`
  → `uv run pytest tests/test_kindle.py` FAIL.
- [ ] **Step 4:** `enabled = true`; в README — замер (дата, свободно, VmHWM, размер базы). → PASS, полный прогон.
- [ ] **Step 5:** коммит `feat(kindle): the sync keeps page bodies`.

**Критерий:** числа замера — в отчёте и в README; порог применён буквально.
**Тестер на Kindle:** с флагом `trove_read` вопрос о содержании текста страницы (не свойства) → ответ по тексту; строка
`riddle: prompt built in N ms` не больше, чем без флага. Больше — сработала развилка кэша из Task 2.

---

### Task 12: Удаление старого синка

**Стоп-точка.** Начинать, когда на устройстве приняты Task 2–4 и 8–10. Если Task 11 оставил тела выключенными — только после «да»
владельца: без старого синка тексты страниц из сводки пропадут, страницы вне баз останутся одними названиями.

Результат: единственный источник данных Notion — `trove.db`; флага и второго пути нет.

**Files:**
- Delete: `P/riddle/notion.lua`, `P/riddle/sync.lua`, `tests/notion_spec.lua`, `tests/sync_spec.lua`, `tests/sync_trigger_spec.lua`,
  `tests/sync_retry_spec.lua`
- Modify: `P/main.lua:134-299` (остаются `maybeClassify` и `daemon:ensure`), `:428`, `:472`; W:664-669 (`cutSync`), W:1278, W:876
  (`resync_task`), W:2293-2304; `P/riddle/knowledge.lua`; `P/riddle/app.lua` (старая ветка `knowledge_text`);
  `P/riddle/worker.lua` (комментарий видов); `P/riddle/status.lua:14`; `README.md:31`; `tests/{knowledge,app,status_page,
  async_answer,worker,controller_memory}_spec.lua`, `tests/diary_stand.lua`
- Test: `tests/knowledge_spec.lua`, `tests/trove_spec.lua`

**Interfaces:**
- Остаётся в `knowledge`: `open`, `close`, `tx`, `meta`, `set_meta`, `delete_meta`, `meta_prefix`, `core`, `set_core`, `SMALL_CHARS`, `PATH`.
- Уходит: `put_source put_doc edited_map forget_edited delete_missing delete_meta_prefix put_snapshot collections tasks_of stats sections SEP`.
- `notion_token` в `config.lua` и `tools/push_config.sh` **остаётся**: его читает `run.sh` (T/kindle/run.sh:59-70).
- `Diary:whenQuiet` остаётся: им пользуется не только синк.

Миграция 5 одной транзакцией: `DROP` пяти триггеров `*_nonempty_*`, `DROP TABLE docs, sources, tasks, collections`,
`DELETE FROM meta WHERE k NOT LIKE 'cls%'`. `core` не трогается. Откат на прежнюю сборку после неё потребует удалить
`knowledge.sqlite3`: старый код не создаст таблицы заново при `user_version = 5`. Выбор книги дел при этом теряется — сказать
оркестратору до деплоя.

- [ ] **Step 1: Падающие тесты**

```lua
function T.test_v5_drops_copies_and_keeps_own_state()
  local path = v4_store{ docs = 2, tasks = 1, core = { tasks_source = "X" },
    meta = { cls_hash = "h", ["cls:a"] = "{}", cls_pick = "a", last_ok = "1", ["read:p"] = "1" } }
  local K = knowledge.open(path)
  t.eq(K:core("tasks_source"), "X")
  t.eq(K:meta("cls_hash"), "h") t.eq(K:meta("cls:a"), "{}") t.eq(K:meta("cls_pick"), "a")
  t.eq(K:meta("last_ok"), nil)
  t.eq(tables(path), "core,meta")
end
function T.test_v5_twice_is_same() -- повторное открытие и обрыв посередине дают то же состояние
-- trove_spec: ожидаемый текст сводки строкой в тесте вместо сравнения со старым путём
function T.test_sections_golden() … end
-- новый гард: в P нет require("riddle.sync"), require("riddle.notion"), "api.notion.com", "trove_read"
function T.test_no_second_path() … end
```

- [ ] **Step 2:** запустить → FAIL: таблицы на месте, гард находит `riddle.sync`.
- [ ] **Step 3:** удалить, перевести `test_sections_equal_old_path…` на золотой текст, снятый **до** удаления прогоном Task 2.
- [ ] **Step 4:** → PASS, весь набор; `grep -rn "resync_task\|cutSync\|sync_last\|trove_read" P tests` — пусто.
- [ ] **Step 5:** коммит `refactor(trove): свой синк Notion и копия страниц удалены`.

**Критерий:** гард зелёный; дневник не делает запросов к `api.notion.com`.
**Тестер на Kindle:** после деплоя — сценарии «На устройстве» из спеки, раздел «Проверка», целиком; `sqlite`-список таблиц
`knowledge.sqlite3`; выбор книги дел и классификация целы (`via=` прежний, нового `worker classify` нет).

---

### Task 13: Пачка — тест «по доле первый один знак, по расстоянию другой»

Закрепляет bf4b77a и 488958a. Существующий `test_wide_limit_does_not_steal_arrow` (`tests/signs_spec.lua:196`) проверяет отношение долей,
но не случай, когда по доле впереди другой знак.

**Files:** Test: `tests/signs_spec.lua` (после `test_wide_limit_does_not_steal_arrow`). Код не меняется.

- [ ] **Step 1: Тест**

```lua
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
```

  Числа сняты 11.12.2026: расстояния 1.179 и 1.928 (в 1,64 раза), доли 0.786 и 0.771.
- [ ] **Step 2: Красный на старом коде.** `git show bf4b77a:plugin/riddlediary.koplugin/riddle/signs.lua` сохранить в scratchpad как
  `old/riddle/signs.lua`, запустить `signs_spec` с `old/?.lua` первым в `LUA_PATH` → новый тест FAIL: `got == false`, `why.ambiguous ==
  "tight,wide"` (проверено пробой 11.12.2026).
- [ ] **Step 3:** на текущем коде → PASS, весь набор.
- [ ] **Step 4:** коммит `test(signs): ближний знак побеждает и тогда, когда по доле первый другой`.

**Критерий:** тест красный на bf4b77a и зелёный на `main`. **Тестер на Kindle:** не нужен.

---

## Покрытие спеки

| Раздел спеки | Задача |
|---|---|
| Чтение: модуль, версия схемы, сводка, объём | 2 |
| Чтение: задачи, классификация, вложенность | 3 |
| Чтение: кэш по замеру | 2, развилка |
| Чтение: тела | 2 (формат), 11 (включение) |
| Страница состояния | 4 |
| Демон | 4; интервал синка — `kindle.toml` форка, меняется только по замеру батареи в Task 4 |
| Запись: формат намерения, проверка | 7 |
| Запись: `create`, ключ, повтор, исход | 8 |
| Запись: подтверждение, `update`, версии | 9 |
| Запись: `append` | 10 |
| Запись: вид `write`, сокет | 6 |
| Профиль записи | 5 |
| Что убирается | 12 |
| Форк: тела, профиль, тестовая база | 11, 5, 1 |

## Решения плана, которых нет в спеке

- Флаг `trove_read` на время перехода (раздел «Порядок»).
- `relation`, `people`, `files` дневник не заполняет и модели не показывает. Если модель всё же назвала такое поле, действие
  целиком не выполняется, причина названа: «добавь задачу в проект X» может закончиться отказом.
- Повтор `create` — через 65 с, а не сразу: сразу демон ответит `outcome_unknown` по своему правилу.
- Записка об исходе хранится в `knowledge.sqlite3`, чтобы исход пережил сон и перезапуск.
- Намерений больше десяти — выполняются первые десять, об остальных сказано.
- Потолок ответа с намерениями — 800 токенов; потолок попытки провайдера при этом растёт с 9 до 12 с
  (P/riddle/app.lua:18-26), общий бюджет 25 с прежний.
