-- Versions nommées, restauration et rétention (PDR §6 R5, R7 ; §14 étapes 2–3).
--
-- <tracé>/ai/WHK_AILineStudio/
--   versions.json                  index : une entrée par état archivé (les 4 fichiers gérés)
--   versions/<AAAAMMJJ-HHMMSS>_<nom>/<fichier>
--
-- Stockage par contenu : un fichier identique (même SHA-256) à une origine ou à une version déjà archivée n'est
-- pas recopié, l'entrée y fait référence. La rétention supprime les entrées les plus anciennes (hors entrées
-- épinglées) et ne supprime un fichier que s'il est sous versions/, référencé par une entrée retirée et par aucune
-- entrée restante. Les origines ne sont jamais concernées (R2) : elles ne sont pas sous versions/.
local atomic = require('src/core/atomic')
local backup = require('src/core/backup')
local json = require('src/core/json')
local paths = require('src/core/paths')
local platform = require('src/core/platform')

local layouts=require('src/core/layout_versions')
local M = {}

M.INDEX = 'versions.json'
M.DIR = 'versions'
M.SCHEMA = 1
M.RETENTION_DEFAULT = 10
M.RETENTION_MIN = 1
M.RETENTION_MAX = 100
M.NAME_MAX = 40 -- octets du nom dans le dossier de version

---@class versions.FileRef
---@field absent boolean?
---@field path string?     -- relatif au dossier de l'app, séparateur '/'
---@field sha256 string?
---@field size integer?

---@class versions.Entry
---@field id string
---@field name string
---@field date integer
---@field kind string       -- 'save', 'beforeSave', 'beforeRestore'
---@field pinned boolean?
---@field files table<string, versions.FileRef>

local function isHex64(s)
  return type(s) == 'string' and #s == 64 and s:match('^[0-9a-f]+$') ~= nil
end

local function indexPath(st)
  return paths.join(st.ctx.whk, M.INDEX)
end

local function validLayout(ref)
  if ref==nil then return true end -- anciennes versions
  if type(ref)~='table' then return false end
  if ref.models~=nil then
    if type(ref.models)~='table' then return false end
    for name,q in pairs(ref.models) do
      if type(name)~='string' or not paths.checkSegment(name) or type(q)~='table'
        or type(q.size)~='number' or not isHex64(q.sha) then return false end
    end
  end
  return (ref.m=='absent' or isHex64(ref.m)) and (ref.u=='absent' or isHex64(ref.u))
end

local function checkIndex(st, idx)
  if type(idx) ~= 'table' or idx.schema ~= M.SCHEMA or type(idx.entries) ~= 'table' then
    return false
  end
  if not validLayout(idx.whkOrigin) or type(idx.retention) ~= 'number' then
    return false
  end
  -- Rétention altérée (0, négative, fractionnaire) : valeur par défaut, jamais appliquée telle quelle (R5 : une
  -- rétention de 0 effacerait les versions au prochain enregistrement, J9 M2). Trop grande : ramenée au maximum.
  local keep = idx.retention
  if keep ~= math.floor(keep) or keep < M.RETENTION_MIN then
    idx.retention = M.RETENTION_DEFAULT
  elseif keep > M.RETENTION_MAX then
    idx.retention = M.RETENTION_MAX
  end
  for _, e in ipairs(idx.entries) do
    if type(e) ~= 'table' or type(e.id) ~= 'string' or type(e.name) ~= 'string' or type(e.date) ~= 'number' then
      return false
    end
    if type(e.files) ~= 'table' or not validLayout(e.files.whk) then
      return false
    end
    for _, f in ipairs(backup.FILES) do
      local r = e.files[f.key]
      -- Older archives have no DRS metadata.
      if r ~= nil or f.key ~= 'drs_zones' then
        if type(r) ~= 'table' then
          return false
        elseif r.absent ~= true then
          if not isHex64(r.sha256) or type(r.size) ~= 'number' or not backup.resolve(st.ctx, r.path) then
            return false
          end
        end
      end
    end
  end
  return true
end

---Charge l'index (une seule fois par état). Index endommagé : nil + message, jamais réécrit.
---@param st backup.State
---@return table?, string?
function M.load(st)
  if st.versions then
    return st.versions
  end
  local p = indexPath(st)
  atomic.recover(st.ctx.base, p)
  local text = platform.readFile(p)
  if not text then
    if platform.exists(p) then
      return nil, 'index des versions illisible'
    end
    st.versions = { schema = M.SCHEMA, retention = M.RETENTION_DEFAULT, entries = {} }
    return st.versions
  end
  local idx = json.decode(text)
  if not idx or not checkIndex(st, idx) then
    return nil, 'index des versions endommagé : enregistrement bloqué, aucun fichier modifié'
  end
  st.versions = idx
  st.versionsSha = platform.sha256(text)
  return idx
end

local function saveIndex(st)
  local text = json.encode(st.versions)
  local ok, e = atomic.write(st.ctx.base, indexPath(st), text, function(back)
    local idx = json.decode(back)
    return idx ~= nil and checkIndex(st, idx), 'index relu invalide'
  end)
  if ok then
    st.versionsSha = platform.sha256(text)
  end
  return ok, e
end

M.BUSY = 'une autre opération d’écriture est en cours sur ce tracé'

-- Toute opération qui écrit : une seule à la fois par tracé (une tâche de fond peut s'étaler sur plusieurs
-- images), et seulement si le manifeste et l'index sur le disque sont ceux que cette instance connaît (§17).
local function guard(st)
  if st.writing then
    return M.BUSY
  end
  local ok, e = backup.checkFresh(st)
  if not ok then
    return e
  end
  if st.versions then
    local text = platform.readFile(indexPath(st))
    local sha = text and platform.sha256(text) or nil
    if sha ~= st.versionsSha then
      return 'l’index des versions a été modifié ailleurs (autre instance de l’app ?) : réimportez le tracé'
    end
  end
  return nil
end

-- Exécute fn sous le verrou d'écriture du tracé. fail(msg) construit la valeur de refus.
local function locked(st, fail, fn, ...)
  local e = guard(st)
  if e then
    return fail(e)
  end
  st.writing = true
  local res = { pcall(fn, ...) }
  st.writing = nil
  if not res[1] then
    error(res[2], 0)
  end
  return unpack(res, 2, table.maxn(res))
end
local function failPair(e)
  return false, e
end
local function failSet(e)
  return { ok = false, written = {}, error = e, busy = e == M.BUSY }
end

---Liste des entrées, la plus récente en premier.
---@param st backup.State
---@return versions.Entry[]?, string?
function M.list(st)
  local idx, e = M.load(st)
  if not idx then
    return nil, e
  end
  local out = {}
  for i = #idx.entries, 1, -1 do
    out[#out + 1] = idx.entries[i]
  end
  return out
end

-- Fichier déjà stocké avec cette empreinte (origine ou version), et toujours présent avec la bonne taille.
local function findStored(st, key, sha, size)
  for _, o in ipairs(st.manifest.files[key].origins) do
    if o.sha256 == sha and o.size == size then
      local p = backup.resolve(st.ctx, o.file)
      if p and platform.fileSize(p) == size then
        return o.file
      end
    end
  end
  for _, e in ipairs(st.versions.entries) do
    local r = e.files[key]
    if r and r.sha256 == sha and r.size == size then
      local p = backup.resolve(st.ctx, r.path)
      if p and platform.fileSize(p) == size then
        return r.path
      end
    end
  end
  return nil
end

local function newId(st, name)
  local stamp = os.date('%Y%m%d-%H%M%S', platform.now())
  local safe = paths.safeName(name, M.NAME_MAX) or 'version'
  local id = stamp .. '_' .. safe
  local i = 2
  while platform.exists(paths.join(st.ctx.whk, M.DIR, id)) do
    id = stamp .. '_' .. safe .. '-' .. i
    i = i + 1
  end
  return id
end

local function sameFiles(a, b)
  for _, f in ipairs(backup.FILES) do
    local x, y = a[f.key], b[f.key]
    if not x or not y then return false end
    if (x.absent == true) ~= (y.absent == true) or x.sha256 ~= y.sha256 then
      return false
    end
  end
  return true
end

---Archive l'état actuel des fichiers en jeu (R5). Les contenus sont relus et hachés (pas de cache).
---reuse : si l'état est identique à la dernière entrée, aucune nouvelle entrée n'est créée.
---@param st backup.State
---@param name string
---@param kind string
---@param reuse boolean?
---@return versions.Entry?, string?
function M.archive(st, name, kind, reuse, protect)
  local idx, ie = M.load(st)
  if not idx then
    return nil, ie
  end
  name = (type(name) == 'string' and name ~= '') and name:sub(1, 120) or 'version'
  local id = newId(st, name)
  local dirRel = M.DIR .. '/' .. id
  local dir = paths.join(st.ctx.whk, M.DIR, id)
  local created = {}
  local entry = { id = id, name = name, date = platform.now(), kind = kind, files = {} }
  local function undo(msg)
    for _, p in ipairs(created) do
      platform.deleteFile(p)
    end
    if platform.dirExists(dir) then
      platform.deleteDir(dir)
    end
    return nil, msg
  end
  for _, f in ipairs(backup.FILES) do
    local state, e = backup.fileState(st.ctx.path[f.key], nil, true)
    if not state then
      return undo(e)
    end
    if state.absent then
      entry.files[f.key] = { absent = true }
    else
      local rel = findStored(st, f.key, state.sha256, state.size)
      if not rel then
        if not platform.dirExists(dir) then
          local ok, de = platform.createDir(dir)
          if not ok then
            return undo('dossier de version impossible à créer (' .. tostring(de) .. ')')
          end
        end
        rel = dirRel .. '/' .. f.name
        local target = paths.join(dir, f.name)
        local ok, ce = atomic.create(st.ctx.base, target, state.data)
        if not ok then
          return undo('archivage impossible (' .. tostring(ce) .. ')')
        end
        created[#created + 1] = target
      end
      entry.files[f.key] = { path = rel, sha256 = state.sha256, size = state.size }
    end
    state.data = nil
  end
  if st.whk then
    local ref,err=layouts.capture(st)
    if not ref then return undo(err) end
    entry.files.whk=ref
    idx.whkOrigin=idx.whkOrigin or ref
  end
  local last = idx.entries[#idx.entries]
  if reuse and last and #created == 0 and layouts.same(entry.files.whk,last.files.whk)
    and sameFiles(last.files, entry.files) then
    return last
  end
  idx.entries[#idx.entries + 1] = entry
  local ok, se = saveIndex(st)
  if not ok then
    table.remove(idx.entries)
    return undo('index des versions impossible à écrire (' .. tostring(se) .. ')')
  end
  M.prune(st, protect)
  return entry
end

---Applique la rétention (non bloquant : un fichier impossible à supprimer reste sur le disque). protect : entrée
---jamais retirée (l'archive « avant » de l'opération en cours, R5, même avec une rétention de 1).
---@param st backup.State
---@param protect string?
function M.prune(st, protect)
  local idx = st.versions
  local unpinned = 0
  for _, e in ipairs(idx.entries) do
    if not e.pinned then
      unpinned = unpinned + 1
    end
  end
  local excess = unpinned - idx.retention
  if excess <= 0 then
    return
  end
  local removed, kept = {}, {}
  local newest = idx.entries[#idx.entries]
  for _, e in ipairs(idx.entries) do
    -- Jamais l'entrée protégée ni la plus récente : la rétention peut être dépassée d'une entrée le temps qu'une
    -- opération suivante la ramène.
    if excess > 0 and not e.pinned and e.id ~= protect and e ~= newest then
      removed[#removed + 1] = e
      excess = excess - 1
    else
      kept[#kept + 1] = e
    end
  end
  idx.entries = kept
  if not saveIndex(st) then
    -- Index non réécrit : on garde tout, rien n'est supprimé.
    for i = #removed, 1, -1 do
      table.insert(idx.entries, 1, removed[i])
    end
    return
  end
  M.dropFiles(st, removed, kept)
end

---Supprime du disque les fichiers des entrées retirées que plus aucune entrée gardée n'utilise. Seuls les
---fichiers de version et les archives privées non référencées sont visés.
---@param st backup.State
---@param removed versions.Entry[]
---@param kept versions.Entry[]
function M.dropFiles(st, removed, kept)
  local ok,bytes=pcall(require('src/core/layout_retention').drop,st,removed,kept)
  st.reclaimedBytes=ok and bytes or 0
  local used = {}
  for _, e in ipairs(kept) do
    for _, f in ipairs(backup.FILES) do
      local r=e.files[f.key] or {}
      if r.path then
        used[r.path] = true
      end
    end
  end
  local prefix = M.DIR .. '/'
  for _, e in ipairs(removed) do
    for _, f in ipairs(backup.FILES) do
      local r=e.files[f.key] or {}
      if r.path and not used[r.path] and r.path:sub(1, #prefix) == prefix then
        local p = backup.resolve(st.ctx, r.path)
        if p and paths.checkInside(paths.join(st.ctx.whk, M.DIR), p) then
          platform.deleteFile(p)
        end
      end
    end
    local dir = backup.resolve(st.ctx, prefix .. e.id)
    if dir and platform.dirExists(dir) then
      platform.deleteDir(dir) -- échoue sans dommage si le dossier n'est pas vide
    end
  end
end

---Supprime une version (jamais une origine : les origines ne sont pas des entrées de l'index). L'index est
---réécrit d'abord ; si l'écriture échoue, rien n'est supprimé.
---@param st backup.State
---@param id string
---@return boolean ok, string? err
local function do_remove(st, id)
  local idx, e = M.load(st)
  if not idx then
    return false, e
  end
  local removed, kept = {}, {}
  for _, en in ipairs(idx.entries) do
    if en.id == id then
      removed[#removed + 1] = en
    else
      kept[#kept + 1] = en
    end
  end
  if #removed == 0 then
    return false, 'version introuvable'
  end
  local before = idx.entries
  idx.entries = kept
  local ok, se = saveIndex(st)
  if not ok then
    idx.entries = before
    return false, se
  end
  M.dropFiles(st, removed, kept)
  return true
end

---Renomme une version (nom affiché seulement ; le dossier garde son identifiant).
---@param st backup.State
---@param id string
---@param name string
---@return boolean ok, string? err
local function do_rename(st, id, name)
  local idx, e = M.load(st)
  if not idx then
    return false, e
  end
  name = tostring(name or ''):gsub('[%c]', ''):sub(1, M.NAME_MAX)
  if name:match('^%s*$') then
    return false, 'nom vide'
  end
  for _, en in ipairs(idx.entries) do
    if en.id == id then
      local old = en.name
      en.name = name
      local ok, se = saveIndex(st)
      if not ok then
        en.name = old
      end
      return ok, se
    end
  end
  return false, 'version introuvable'
end

---Règle la rétention (bornée).
---@param st backup.State
---@param n integer
---@return boolean ok, string? err
local function do_setRetention(st, n)
  local idx, e = M.load(st)
  if not idx then
    return false, e
  end
  n = math.floor(tonumber(n) or M.RETENTION_DEFAULT)
  idx.retention = math.max(M.RETENTION_MIN, math.min(M.RETENTION_MAX, n))
  local ok, se = saveIndex(st)
  if ok then
    M.prune(st)
  end
  return ok, se
end

---Épingle ou libère une entrée (une entrée épinglée échappe à la rétention).
---@param st backup.State
---@param id string
---@param pinned boolean
---@return boolean ok, string? err
local function do_setPinned(st, id, pinned)
  local idx, e = M.load(st)
  if not idx then
    return false, e
  end
  for _, en in ipairs(idx.entries) do
    if en.id == id then
      en.pinned = pinned and true or nil
      return saveIndex(st)
    end
  end
  return false, 'version introuvable'
end

---@class versions.WriteResult
---@field ok boolean
---@field written string[]   -- clés écrites
---@field failed string?     -- clé en échec
---@field notRestored string[]? -- après échec : clés déjà écrites qui n'ont pas pu être remises (0 attendu)
---@field error string?
---@field archived versions.Entry?

-- Remet les fichiers déjà écrits dans l'état archivé `from` (entrée de version), après un échec en cours d'ensemble.
-- Renvoie la liste des clés qui n'ont pas pu être remises.
local function rollback(st, keys, from, attempted)
  local failed = {}
  local shas = {}
  for _, key in ipairs(keys) do
    local r = from[key]
    shas[key] = (r and not r.absent) and r.sha256 or false
  end
  -- Empreintes déclarées avant de réécrire (R3) ; un échec ici n'empêche pas le retour arrière.
  backup.registerWrites(st, shas)
  for _, key in ipairs(keys) do
    local r = from[key]
    local ok
    local path, dataWritten = st.ctx.path[key], attempted[key]
    if platform.isLink(path) or (dataWritten == false and platform.exists(path))
        or (dataWritten ~= false and platform.readFile(path) ~= dataWritten) then
      -- A third party wrote after this transaction. Keep their file and the recovery marker.
      ok = false
    elseif not r or r.absent then
      ok = atomic.remove(st.ctx.base, path)
    else
      local p = backup.resolve(st.ctx, r.path)
      local data = p and platform.readFile(p)
      if data and platform.sha256(data) == r.sha256 then
        ok = atomic.write(st.ctx.base, st.ctx.path[key], data, function(back)
          return platform.sha256(back) == r.sha256, 'empreinte différente'
        end)
      end
    end
    if not ok then
      failed[#failed + 1] = key
    end
  end
  return failed
end

-- Écrit un ensemble de fichiers : enregistrement des empreintes (R3), puis écriture atomique de chacun (R6).
-- contents : clé -> octets, ou false pour supprimer. validate : clé -> fonction de validation (facultatif).
-- Tout ou rien : si un fichier échoue, ceux déjà écrits sont remis dans l'état archivé `from` (R6).
local function writeSet(st, contents, validate, from, active)
  for key,data in pairs(contents) do
    local f=backup.SPEC[key]
    if f and data~=false then
      local dir=paths.join(st.ctx.base,f.dir)
      local inside,err=paths.checkInside(st.ctx.base,dir)
      if not inside then return {ok=false,written={},error=err} end
      if not platform.dirExists(dir) then
        local ok,e=platform.createDir(dir)
        if not ok then return {ok=false,written={},error=tostring(e)} end
      end
    end
  end
  local shas = {}
  for key, data in pairs(contents) do
    assert(backup.SPEC[key], 'versions : fichier inconnu ' .. tostring(key))
    shas[key] = data and platform.sha256(data) or false
  end
  local ok, e = backup.registerWrites(st, shas)
  if not ok then
    return { ok = false, written = {}, error = 'manifeste impossible à mettre à jour (' .. tostring(e) .. ')' }
  end
  local written = {}
  for _, f in ipairs(backup.FILES) do
    local data = contents[f.key]
    if data ~= nil then
      local path, ref = st.ctx.path[f.key], from[f.key]
      -- A validation callback can yield. Check the original again just before replacement.
      local function confirm(bytes)
        local check = validate and validate[f.key]
        if check and bytes ~= nil then
          local valid, why = check(bytes)
          if not valid then return false, why end
        end
        if ref and not platform.isLink(path) and (not active or active()) then
          if ref.absent then
            if not platform.exists(path) then return true end
          else
            local old = platform.readFile(path)
            if old and #old == ref.size and platform.sha256(old) == ref.sha256 then return true end
          end
        end
        return false, require('src/i18n/init').t('course.changed')
      end
      local wok, we
      if data == false then
        local ran, valid, why = pcall(confirm)
        if ran and valid then wok, we = atomic.remove(st.ctx.base, path)
        else wok, we = false, ran and why or valid end
      else
        wok, we = atomic.write(st.ctx.base, path, data, confirm)
      end
      if not wok then
        local notRestored = rollback(st, written, from, contents)
        -- Tout est remis : plus d'enregistrement « en cours » à signaler (sinon le repère reste, pour l'import).
        if #notRestored == 0 then
          backup.setPending(st, nil)
        end
        -- Les empreintes en cache ne sont plus sûres pour ces fichiers : recalcul à la prochaine lecture.
        local keys = {}
        for key in pairs(contents) do
          keys[#keys + 1] = key
        end
        backup.invalidate(st, keys)
        return {
          ok = false,
          written = {},
          failed = f.key,
          error = we,
          notRestored = notRestored,
        }
      end
      written[#written + 1] = f.key
    end
  end
  backup.afterWrites(st, shas)
  return { ok = true, written = written }
end

---Enregistrement (§14 étapes 2–3) : archivage de l'état actuel (R5), puis écriture atomique (R6).
---mode 'version' : l'état écrit est aussi archivé sous le nom donné ; mode 'overwrite' : non.
---@param st backup.State
---@param contents table<string, string|false>
---@param opts {mode:string, name:string?, validate:table<string,function>?}
---@return versions.WriteResult
local function newOriginStop(st)
  local added, re = backup.recheck(st)
  if not added then
    return { ok = false, written = {}, error = 'relecture des fichiers en jeu impossible : ' .. tostring(re) }
  end
  if #added > 0 then
    -- R4 : le mod a changé pendant l'édition ; sa nouvelle ligne est gardée comme origine datée. Rien n'est écrit :
    -- l'utilisateur est prévenu (§17) et peut relancer l'enregistrement en connaissance de cause.
    local files = {}
    for _, ev in ipairs(added) do
      files[#files + 1] = ev.key
    end
    return { ok = false, written = {}, newOrigin = files, error = 'nouvelle origine : ' .. table.concat(files, ', ') }
  end
  return nil
end

local function do_save(st, contents, opts)
  local stop = newOriginStop(st)
  if stop then
    return stop
  end
  local before, e = M.archive(st, 'Avant enregistrement', 'beforeSave', true)
  if not before then
    return { ok = false, written = {}, error = 'archivage avant enregistrement impossible : ' .. tostring(e) }
  end
  local function persist()
    if opts.active and not opts.active() then
      return {ok=false,written={},error=require('src/i18n/init').t('course.changed')}
    end
    backup.setPending(st,before.id)
    return writeSet(st,contents,opts.validate,before.files,opts.active)
  end
  if opts.layoutUpdate and opts.active and not opts.active() then
    return {ok=false,written={},error=require('src/i18n/init').t('course.changed')}
  end
  local res=layouts.write(st,opts.layoutUpdate,persist)
  res.archived = before
  if res.ok and opts.mode == 'version' then
    local saved, se = M.archive(st, opts.name or 'Version', 'save', false, before.id)
    if not saved then
      -- Les fichiers sont écrits et l'état précédent est archivé : seul le nom de cette version manque.
      res.error = "enregistré, mais la version nommée n'a pas pu être archivée : " .. tostring(se)
    end
  end
  return res
end

---Cible de restauration : une version de l'index, ou les origines ('first' : premier import ; 'latest' : la
---plus récente de chaque fichier).
---@param st backup.State
---@param spec {id:string?, origin:string?}
---@return table<string, versions.FileRef>?, string?
function M.target(st, spec)
  if spec.id then
    local idx, e = M.load(st)
    if not idx then
      return nil, e
    end
    for _, en in ipairs(idx.entries) do
      if en.id == spec.id then
        return en.files
      end
    end
    return nil, 'version introuvable'
  end
  local idx
  if st.whk then
    local err
    idx,err=M.load(st)
    if not idx then return nil,err end
  end
  local out = {whk=idx and idx.whkOrigin or nil}
  for _, f in ipairs(backup.FILES) do
    local origins = st.manifest.files[f.key].origins
    local o = spec.origin == 'latest' and origins[#origins] or origins[1]
    out[f.key] = o.absent and { absent = true } or { path = o.file, sha256 = o.sha256, size = o.size }
  end
  return out
end

---Restauration (R7) : tous les fichiers de la cible sont relus et vérifiés AVANT toute écriture ; l'état actuel
---est archivé ; puis chaque fichier est écrit de façon atomique. La confirmation est demandée par l'interface.
---@param st backup.State
---@param spec {id:string?, origin:string?}
---@return versions.WriteResult
local function do_restore(st, spec)
  local stop = newOriginStop(st)
  if stop then
    return stop
  end
  local files, e = M.target(st, spec)
  if not files then
    return { ok = false, written = {}, error = e }
  end
  local contents = {}
  for _, f in ipairs(backup.FILES) do
    local r = files[f.key]
    -- Older archives have no DRS metadata. Keep the current file.
    if r ~= nil or f.key ~= 'drs_zones' then
      if not r then return {ok=false,written={},error='missing version entry'} end
      if r.absent then
        contents[f.key] = false
      else
        local p = backup.resolve(st.ctx, r.path)
        local data = p and platform.readFile(p)
        if not data or #data ~= r.size or platform.sha256(data) ~= r.sha256 then
          return { ok = false, written = {}, error = 'copie endommagée ou absente : ' .. tostring(r.path) }
        end
        contents[f.key] = data
      end
    end
  end
  -- Fichiers déjà identiques : rien à écrire.
  for _, f in ipairs(backup.FILES) do
    local cur = backup.fileState(st.ctx.path[f.key], nil, false)
    local want = files[f.key]
    if cur and want and ((cur.absent and want.absent) or (not cur.absent and cur.sha256 == want.sha256)) then
      contents[f.key] = nil
    end
  end
  local update
  if files.whk then
    local err
    update,err=layouts.restore(st,files.whk)
    if not update then return {ok=false,error=err} end
  end
  if layouts.same(files.whk,layouts.current(st)) then update=nil end
  if next(contents) == nil and not update then
    return { ok = true, written = {} }
  end
  local before, ae = M.archive(st, 'Avant restauration', 'beforeRestore', false, spec.id)
  if not before then
    return { ok = false, written = {}, error = 'archivage avant restauration impossible : ' .. tostring(ae) }
  end
  backup.setPending(st, before.id)
  local validate = {}
  for key, data in pairs(contents) do
    if data then
      local sha = files[key].sha256
      validate[key] = function(back)
        return platform.sha256(back) == sha, 'empreinte différente après écriture'
      end
    end
  end
  local res = layouts.write(st,update,function() return writeSet(st, contents, validate, before.files) end)
  res.archived = before
  return res
end

-- Opérations publiques : sous le verrou d'écriture du tracé (voir guard).

---Supprime une version (jamais une origine). L'index est réécrit d'abord ; si l'écriture échoue, rien n'est supprimé.
---@param st backup.State
---@param id string
---@return boolean ok, string? err
function M.remove(st, id)
  return locked(st, failPair, do_remove, st, id)
end

---Renomme une version (nom affiché seulement).
---@param st backup.State
---@param id string
---@param name string
---@return boolean ok, string? err
function M.rename(st, id, name)
  return locked(st, failPair, do_rename, st, id, name)
end

---Règle la rétention (bornée) et l'applique.
---@param st backup.State
---@param n integer
---@return boolean ok, string? err
function M.setRetention(st, n)
  return locked(st, failPair, do_setRetention, st, n)
end

---Épingle ou libère une entrée.
---@param st backup.State
---@param id string
---@param pinned boolean
---@return boolean ok, string? err
function M.setPinned(st, id, pinned)
  return locked(st, failPair, do_setPinned, st, id, pinned)
end

---Enregistrement (§14) : contrôle R4 sans cache, archivage (R5), puis écriture atomique (R6).
---@param st backup.State
---@param contents table<string, string|false>
---@param opts {mode:string, name:string?, validate:table<string,function>?}
---@return versions.WriteResult
function M.save(st, contents, opts)
  return locked(st, failSet, do_save, st, contents, opts)
end

---Restauration (R7) : contrôle R4, vérification de la cible, archivage, écriture atomique.
---@param st backup.State
---@param spec {id:string?, origin:string?}
---@return versions.WriteResult
function M.restore(st, spec)
  return locked(st, failSet, do_restore, st, spec)
end

---Ce qui est en jeu dans le tracé (étape 04) : l'origine, une version enregistrée par l'app (la plus récente
---qui correspond), ou autre chose (fichiers changés hors de l'app). Comparaison par empreintes de st.current.
---@param st backup.State
---@return {kind:string, entry:versions.Entry?}
function M.describe(st)
  local function same(refs)
    if refs and not layouts.same(refs.whk,layouts.current(st)) then return false end
    for _, f in ipairs(backup.FILES) do
      local a, b = refs and refs[f.key], st.current and st.current[f.key]
      if not a or not b or (a.absent == true) ~= (b.absent == true) then
        return false
      end
      if not a.absent and a.sha256 ~= b.sha256 then
        return false
      end
    end
    return true
  end
  if same(M.target(st, { origin = 'latest' })) or same(M.target(st, { origin = 'first' })) then
    return { kind = 'origin' }
  end
  local idx = M.load(st)
  if idx then
    for i = #idx.entries, 1, -1 do
      local e = idx.entries[i]
      if e.kind == 'save' and same(e.files) then
        return { kind = 'version', entry = e }
      end
    end
  end
  return { kind = 'other' }
end

---Nombre d'entrées que la rétention n retirerait (confirmation avant de baisser la rétention).
---@param st backup.State
---@param n integer
---@return integer
function M.wouldDrop(st, n)
  local idx = M.load(st)
  if not idx then
    return 0
  end
  local unpinned = 0
  for _, e in ipairs(idx.entries) do
    if not e.pinned then
      unpinned = unpinned + 1
    end
  end
  return math.max(0, unpinned - math.max(M.RETENTION_MIN, math.min(M.RETENTION_MAX, math.floor(n))))
end

return M
