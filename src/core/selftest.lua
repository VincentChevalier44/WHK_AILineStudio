-- Auto-test (PDR §22-8) : vérifications faites en jeu, résultats gardés dans le dossier des réglages.
-- Une fonction qui dépend d'un T-xx non validé reste désactivée. Les résultats sont liés à la version de CSP :
-- après une mise à jour de CSP, les tests sont à refaire.
--
-- T-01 (docs/verifications.md) : primitives d'écriture sous content/tracks, uniquement dans
-- <tracé>/ai/WHK_AILineStudio/selftest/, dossier retiré à la fin.
local atomic = require('src/core/atomic')
local json = require('src/core/json')
local paths = require('src/core/paths')
local platform = require('src/core/platform')

local M = {}

M.FILE = 'selftest.json'
M.SCHEMA = 1
M.WAIT_MTIME_S = 5 -- s au plus pour voir lastWriteTime changer (résolution d'une seconde)
M.SAMPLE = 'WHK selftest\r\n\0\1\2\255 fin' -- octets nuls et non ASCII compris

---@class selftest.Store
---@field dir string?
---@field results table<string, {ok:boolean, date:integer, env:string, detail:string?}>

---Charge les résultats (fichier absent ou illisible : aucun test validé).
---@param dir string?
---@return selftest.Store
function M.load(dir)
  local store = { dir = dir and paths.normalize(dir), results = {} }
  local text = store.dir and platform.readFile(paths.join(store.dir, M.FILE))
  local data = text and json.decode(text)
  if type(data) == 'table' and data.schema == M.SCHEMA and type(data.results) == 'table' then
    for id, r in pairs(data.results) do
      if type(id) == 'string' and id:match('^T%-%d%d%a?$') and type(r) == 'table' and type(r.env) == 'string' then
        store.results[id] = {
          ok = r.ok == true,
          date = tonumber(r.date) or 0,
          env = r.env,
          detail = type(r.detail) == 'string' and r.detail:sub(1, 500) or nil,
        }
      end
    end
  end
  return store
end

---Le test est-il validé pour cet environnement (version de CSP) ?
---@param store selftest.Store
---@param id string
---@param env string
---@return boolean
function M.passed(store, id, env)
  local r = store.results[id]
  return r ~= nil and r.ok and r.env == env
end

---Enregistre un résultat (écriture atomique dans le dossier des réglages).
---@return boolean ok, string? err
function M.record(store, id, ok, env, detail)
  store.results[id] = { ok = ok == true, date = platform.now(), env = env, detail = detail }
  if not store.dir then
    return false, 'dossier des réglages indisponible'
  end
  if not platform.dirExists(store.dir) then
    local okDir, e = platform.createDir(store.dir)
    if not okDir then
      return false, e
    end
  end
  return atomic.write(
    store.dir,
    paths.join(store.dir, M.FILE),
    json.encode({ schema = M.SCHEMA, results = store.results })
  )
end

-- Noms présents dans un dossier, en minuscules.
local function names(dir)
  local set = {}
  for _, n in ipairs(platform.listDir(dir) or {}) do
    set[n:lower()] = true
  end
  return set
end

---T-01 : écritures, renommage, suppression, dossiers et attributs dans le dossier d'un tracé.
---Renvoie ok et la liste des étapes { name, ok, detail } : name est un identifiant (texte selftest.step.<name>),
---detail une donnée technique (chemin, taille, date, erreur système) ou nil.
---@param layoutDir string
---@return boolean ok, table[] steps
function M.t01(layoutDir, allowNewAI)
  local steps = {}
  local function step(name, ok, detail)
    steps[#steps + 1] = { name = name, ok = ok and true or false, detail = type(detail) == 'string' and detail or nil }
    return ok
  end
  local base = paths.normalize(layoutDir)
  local ai = paths.join(base, 'ai')
  local whk = paths.join(ai, 'WHK_AILineStudio')
  local dir = paths.join(whk, 'selftest')
  local seq=0
  while platform.dirExists(dir) or platform.exists(dir) do
    seq=seq+1
    if seq>100 then return step('mkdir',false),steps end
    dir=paths.join(whk,'selftest_'..seq)
  end
  local a, b = paths.join(dir, 'a.bin'), paths.join(dir, 'b.bin')
  local sub = paths.join(dir, 'vide')
  local createAI=not platform.dirExists(ai)
  if createAI and not allowNewAI then return step('ai',false),steps end
  if platform.isLink(ai) or (platform.dirExists(whk) and platform.isLink(whk)) then
    return step('links', false), steps
  end
  -- Chaque chemin écrit est vérifié avant toute écriture (refus des liens, de « .. », d'un autre lecteur).
  for _, p in ipairs({ ai, whk, dir, a, b, sub }) do
    local inside, e = paths.checkInside(base, p)
    if not inside then
      return step('paths', false, e), steps
    end
  end
  if createAI and not step('ai',platform.createDir(ai)) then return false,steps end
  local beforeAi = names(ai)
  local beforeWhk = platform.dirExists(whk) and names(whk) or {}
  local createdWhk = not platform.dirExists(whk)
  local function cleanup()
    for _, p in ipairs({ a, b }) do
      if platform.exists(p) then
        platform.deleteFile(p)
      end
    end
    if platform.dirExists(sub) then
      platform.deleteDir(sub)
    end
    if platform.dirExists(dir) then
      platform.deleteDir(dir)
    end
    if createdWhk and platform.dirExists(whk) and next(names(whk)) == nil then
      platform.deleteDir(whk)
    end
  end
  local ok = (function()
    if createdWhk and not step('mkdirWhk', platform.createDir(whk)) then
      return false
    end

    if not step('mkdir', platform.createDir(dir)) then
      return false
    end
    -- 1. Écriture et relecture à l'identique.
    if not step('write', platform.writeFile(a, M.SAMPLE)) then
      return false
    end
    if not step('read', platform.readFile(a) == M.SAMPLE) then
      return false
    end
    -- 4. Attributs : taille exacte, date non nulle, pas de lien.
    local at = platform.attributes(a)
    if
      not step(
        'attrs',
        at and at.size == #M.SAMPLE and (at.mtime or 0) > 0 and not at.isLink,
        at and ('%s / %s'):format(tostring(at.size), tostring(at.mtime)) or nil
      )
    then
      return false
    end
    -- La date doit changer après une nouvelle écriture (résolution d'une seconde).
    local clock=rawget(os,'preciseClock') or os.clock
    local t0,wall=clock(),platform.now()
    while platform.now() <= at.mtime and clock()-t0<M.WAIT_MTIME_S and platform.now()-wall<M.WAIT_MTIME_S do
      platform.yield()
    end
    if not step('rewrite', platform.writeFile(a, M.SAMPLE .. 'x')) then
      return false
    end
    local at2 = platform.attributes(a)
    if
      not step(
        'mtime',
        at2 and at2.mtime > at.mtime and at2.size == #M.SAMPLE + 1,
        at2 and ('%s → %s'):format(tostring(at.mtime), tostring(at2.mtime)) or nil
      )
    then
      return false
    end
    -- 2. Renommage sans remplacement ; refusé si la cible existe.
    if not step('move', platform.moveFile(a, b, false) and platform.exists(b) and not platform.exists(a)) then
      return false
    end
    if not step('write',platform.writeFile(a,'autre') and platform.readFile(a)=='autre') then return false end
    local refused = not platform.moveFile(a, b, false)
    if not step('moveRefused', refused and platform.readFile(a)=='autre'
      and platform.readFile(b) == M.SAMPLE .. 'x') then
      return false
    end
    -- 3. Suppression, dossier vide créé puis retiré.
    if not step('delete', platform.deleteFile(b) and not platform.exists(b)) then
      return false
    end
    platform.deleteFile(a)
    if
      not step(
        'dir',
        platform.createDir(sub) and platform.dirExists(sub) and platform.deleteDir(sub) and not platform.dirExists(sub)
      )
    then
      return false
    end
    return true
  end)()
  cleanup()
  -- 5. Rien d'autre n'est apparu dans ai/ ni dans ai/WHK_AILineStudio/.
  local extra = {}
  for n in pairs(names(ai)) do
    if not beforeAi[n] and n ~= 'whk_ailinestudio' then
      extra[#extra + 1] = 'ai/' .. n
    end
  end
  if platform.dirExists(whk) then
    for n in pairs(names(whk)) do
      if not beforeWhk[n] then
        extra[#extra + 1] = 'ai/WHK_AILineStudio/' .. n
      end
    end
  end
  table.sort(extra)
  local clean = step('extra', not platform.dirExists(dir) and #extra == 0, table.concat(extra, ', '))
  if createAI and next(names(ai))==nil then platform.deleteDir(ai) end
  return ok and clean, steps
end

return M
