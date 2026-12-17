-- Mini-cadre de tests (aucune dépendance) : suites, cas, assertions, rapport.
local M = {}

local passed, failed, failures = 0, 0, {}
local current = ''

---Exécute une suite : fn(test) où test(nom, f) déclare un cas.
---@param name string
---@param fn fun(test:fun(caseName:string, f:fun()))
function M.suite(name, fn)
  current = name
  fn(function(caseName, f)
    local ok, e = xpcall(f, debug.traceback)
    -- Un cas qui échoue au milieu ne laisse jamais une plateforme simulée aux cas suivants.
    require('src/core/platform').reset()
    if ok then
      passed = passed + 1
    else
      failed = failed + 1
      failures[#failures + 1] = ('[%s] %s\n    %s'):format(current, caseName, tostring(e):gsub('\n', '\n    '))
    end
  end)
end

local function fmt(v)
  if type(v) == 'string' then
    if #v > 80 then
      return ('<chaîne de %d octets>'):format(#v)
    end
    return ('%q'):format(v)
  end
  return tostring(v)
end

function M.eq(a, b, msg)
  if a ~= b then
    error(('%sattendu %s, obtenu %s'):format(msg and (msg .. ' : ') or '', fmt(b), fmt(a)), 2)
  end
end

function M.ok(v, msg)
  if not v then
    error(msg or 'condition fausse', 2)
  end
end

function M.near(a, b, tol, msg)
  if math.abs(a - b) > (tol or 1e-9) then
    error(('%sattendu %s ± %s, obtenu %s'):format(msg and (msg .. ' : ') or '', b, tol, a), 2)
  end
end

---Vérifie que f lève une erreur contenant pattern (texte simple).
function M.raises(f, pattern, msg)
  local ok, e = pcall(f)
  if ok then
    error((msg or 'erreur attendue') .. ' : aucune erreur levée', 2)
  end
  if pattern and not tostring(e):find(pattern, 1, true) then
    error(('%serreur attendue contenant %q, obtenu %s'):format(msg and (msg .. ' : ') or '', pattern, tostring(e)), 2)
  end
end

---Premier octet différent entre deux chaînes (1-based), ou nil si identiques.
function M.firstDiff(a, b)
  if a == b then
    return nil
  end
  for i = 1, math.min(#a, #b) do
    if a:byte(i) ~= b:byte(i) then
      return i
    end
  end
  return math.min(#a, #b) + 1
end

function M.readFile(path)
  local f = assert(io.open(path, 'rb'))
  local d = f:read('*a')
  f:close()
  return d
end

---Liste des fixtures, lue dans tests/fixtures/PROVENANCE.md (colonne Fichier).
---@return string[] chemins relatifs à tests/fixtures (séparateur '/')
function M.fixtures()
  local list = {}
  for line in M.readFile('tests/fixtures/PROVENANCE.md'):gmatch('[^\n]+') do
    local p = line:match('^| `([^`]+)` |')
    if p and not p:match('/$') then
      list[#list + 1] = p
    end
  end
  return list
end

function M.report()
  for _, f in ipairs(failures) do
    io.write('ÉCHEC ', f, '\n')
  end
  io.write(('\n%d réussis, %d échoués\n'):format(passed, failed))
  return failed == 0
end

return M
