-- Книга знаков на устройстве (спека 2026-12-03-signs-v2, «Решено» 5): файл на знак <dir>/<имя>.lua в формате образца
-- ключа печати (seal.encode/decode — данные, не код), запись — seal.write, та же, что у ключа. Образцы личные: не в
-- модель, не в память, не в лог. Файл годен, только если в нём ровно signs.N рисунков; битый — знак не обучен,
-- остальные работают.
local seal = require("riddle.seal")
local signs = require("riddle.signs")

local book = {}

function book.path(dir, name)
  return dir .. "/" .. name .. ".lua"
end

-- каталог, имена знаков -> книга { [имя] = signs.entry }, список имён с битыми файлами. Нет файла — знак не обучен
function book.load(dir, names)
  local out, broken = {}, {}
  for _, name in ipairs(names) do
    local drawings, err = seal.load_key(book.path(dir, name))
    if drawings and #drawings == signs.N then
      out[name] = signs.entry(drawings)
    elseif drawings or err ~= "absent" then
      broken[#broken + 1] = name
    end
  end
  return out, broken
end

-- каталог, имя, образцы, write(path, текст) -> true | nil, err ("encode" — формат не прочтёт образец обратно)
function book.save(dir, name, drawings, write)
  return seal.write(book.path(dir, name), drawings, write)
end

return book
