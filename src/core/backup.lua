-- Origine inviolable d'un tracé et manifeste SHA-256 (PDR §6, R1–R4, R8).
--
-- Dossier de l'app : <tracé>/ai/WHK_AILineStudio/
--   manifest.json                     origines et empreintes connues de chaque fichier géré
--   <nom>.original.<ext>              origine au premier import (R1), jamais écrasée ni supprimée (R2)
--   <nom>.original.<AAAAMMJJ-HHMM>.<ext>  nouvelle origine après mise à jour du mod (R4)
--
-- Empreintes connues (R3) : toutes les origines + toutes les empreintes écrites par l'app. Une écriture est
-- enregistrée dans le manifeste AVANT d'être faite (registerWrites) : si le jeu se ferme entre les deux, le
-- fichier réouvert porte une empreinte connue et ne devient pas, à tort, une nouvelle origine.
--
-- Ce module ne supprime jamais rien. Les fichiers tiers (*.bak, *.candidate, autres dossiers) ne sont pas lus.
local app = require('src/core/app_info')
local atomic = require('src/core/atomic')
local json = require('src/core/json')
local paths = require('src/core/paths')
local platform = require('src/core/platform')

local M = {}

M.DIR = 'WHK_AILineStudio'
M.MANIFEST = 'manifest.json'
M.SCHEMA = 1
M.MAX_WRITTEN = 200 -- empreintes écrites gardées par fichier (les plus anciennes sont oubliées)

---@class backup.FileSpec
---@field key string
---@field dir string   -- 'ai' ou 'data'
---@field name string  -- nom dans le tracé
---@field stem string
---@field ext string

---@type backup.FileSpec[]
M.FILES = {
  { key = 'fast_lane', dir = 'ai', name = 'fast_lane.ai', stem = 'fast_lane', ext = '.ai' },
  { key = 'pit_lane', dir = 'ai', name = 'pit_lane.ai', stem = 'pit_lane', ext = '.ai' },
  { key = 'ideal_line', dir = 'data', name = 'ideal_line.ai', stem = 'ideal_line', ext = '.ai' },
  { key = 'ai_hints', dir = 'data', name = 'ai_hints.ini', stem = 'ai_hints', ext = '.ini' },
  { key = 'drs_zones', dir = 'data', name = 'drs_zones.ini', stem = 'drs_zones', ext = '.ini' },
}
local SPEC = {}
for _, f in ipairs(M.FILES) do
  SPEC[f.key] = f
end
M.SPEC = SPEC

---@class backup.Ctx
---@field base string                 -- dossier du tracé (garde d'écriture)
---@field whk string                  -- <tracé>\ai\WHK_AILineStudio
---@field manifest string
---@field path table<string,string>   -- clé -> fichier en jeu

---Chemins d'un tracé. Renvoie nil, message si le dossier est invalide.
---@param layoutDir string
---@return backup.Ctx?, string?
function M.layout(layoutDir)
  local base = paths.normalize(layoutDir)
  if not base then
    return nil, 'dossier de tracé invalide'
  end
  local whk = paths.join(base, 'ai', M.DIR)
  local ctx = { base = base, whk = whk, manifest = paths.join(whk, M.MANIFEST), path = {} }
  for _, f in ipairs(M.FILES) do
    ctx.path[f.key] = paths.join(base, f.dir, f.name)
  end
  return ctx
end

---Chemin d'un fichier du dossier de l'app à partir d'un nom relatif enregistré (« a/b »). nil si suspect.
---@param ctx backup.Ctx
---@param rel string
---@return string?
function M.resolve(ctx, rel)
  if type(rel) ~= 'string' or rel == '' or #rel > 400 then
    return nil
  end
  local segs = {}
  for seg in rel:gmatch('[^/]+') do
    segs[#segs + 1] = seg
  end
  if #segs == 0 or #segs > 3 or table.concat(segs, '/') ~= rel then
    return nil
  end
  local p = paths.join(ctx.whk, unpack(segs))
  return p and paths.checkInside(ctx.whk, p) and p or nil
end

local function isHex64(s)
  return type(s) == 'string' and #s == 64 and s:match('^[0-9a-f]+$') ~= nil
end

-- Contrôle de structure du manifeste relu : tout champ inattendu rend le manifeste illisible (jamais réécrit).
local function checkManifest(m)
  if type(m) ~= 'table' or m.schema ~= M.SCHEMA or type(m.files) ~= 'table' then
    return false
  end
  for _, f in ipairs(M.FILES) do
    local e = m.files[f.key]
    -- Legacy manifests predate DRS editing.
    if f.key ~= 'drs_zones' or e ~= nil then
      if type(e) ~= 'table' or type(e.origins) ~= 'table' or #e.origins == 0 or type(e.written) ~= 'table' then
        return false
      end
      for _, o in ipairs(e.origins) do
        if type(o) ~= 'table' or type(o.date) ~= 'number' then
          return false
        end
        if o.absent ~= true and (type(o.file) ~= 'string' or not isHex64(o.sha256) or type(o.size) ~= 'number') then
          return false
        end
      end
      for _, w in ipairs(e.written) do
        if type(w) ~= 'table' or (w.absent ~= true and not isHex64(w.sha256)) then
          return false
        end
      end
      if e.cache ~= nil and (type(e.cache) ~= 'table' or not isHex64(e.cache.sha256)) then
        return false
      end
    end
  end
  return true
end

---@class backup.FileState
---@field absent boolean
---@field sha256 string?
---@field size integer?
---@field mtime integer?
---@field data string?    -- présent seulement si le fichier a dû être lu

-- État d'un fichier en jeu. L'empreinte en cache est réutilisée si taille et date n'ont pas bougé (date connue).
---@return backup.FileState?, string?
local function fileState(path, cache, needData)
  platform.yield()
  local attr = platform.attributes(path)
  if not attr then
    return { absent = true }
  end
  if attr.isDirectory then
    return nil, 'un dossier porte le nom du fichier ' .. paths.basename(path)
  end
  if not needData and cache and attr.mtime ~= 0 and cache.size == attr.size and cache.mtime == attr.mtime then
    return { absent = false, sha256 = cache.sha256, size = attr.size, mtime = attr.mtime }
  end
  local data, e = platform.readFile(path)
  if not data or attr.size and #data~=attr.size then
    return nil, 'lecture impossible de ' .. paths.basename(path) .. ' (' .. tostring(e) .. ')'
  end
  platform.yield()
  local sha = platform.sha256(data)
  if not sha then
    return nil, 'empreinte SHA-256 indisponible'
  end
  return { absent = false, sha256 = sha, size = #data, mtime = attr.mtime, data = data }
end
M.fileState = fileState

local function saveManifest(st)
  local text = json.encode(st.manifest)
  local ok, e = atomic.write(st.ctx.base, st.ctx.manifest, text, function(back)
    local m = json.decode(back)
    return m ~= nil and checkManifest(m), 'manifeste relu invalide'
  end)
  if ok then
    st.manifestSha = platform.sha256(text)
  end
  return ok, e
end

-- Crée la copie d'origine (jamais d'écrasement). Si une copie du même nom existe déjà (manifeste perdu),
-- elle est adoptée telle quelle après lecture de son empreinte.
local function makeOrigin(st, state, fileName, reason)
  local target = paths.join(st.ctx.whk, fileName)
  if not target then
    return nil, 'nom de copie invalide'
  end
  if platform.exists(target) then
    local data = platform.readFile(target)
    if not data then
      return nil, "copie d'origine existante illisible : " .. fileName
    end
    return {
      file = fileName,
      sha256 = platform.sha256(data),
      size = #data,
      date = platform.now(),
      reason = 'adopted',
      appVersion = app.VERSION,
    }
  end
  local ok, e = atomic.create(st.ctx.base, target, state.data)
  if not ok then
    return nil, e
  end
  -- Contrôle final de l'empreinte de la copie (R1).
  local back = platform.readFile(target)
  if not back or platform.sha256(back) ~= state.sha256 then
    return nil, "copie d'origine relue différente : " .. fileName
  end
  return {
    file = fileName,
    sha256 = state.sha256,
    size = state.size,
    date = platform.now(),
    reason = reason,
    appVersion = app.VERSION,
  }
end

local function datedName(st, f)
  local stamp = os.date('%Y%m%d-%H%M', platform.now())
  local name = f.stem .. '.original.' .. stamp .. f.ext
  local i = 2
  while platform.exists(paths.join(st.ctx.whk, name)) do
    name = f.stem .. '.original.' .. stamp .. '-' .. i .. f.ext
    i = i + 1
  end
  return name
end

---Empreinte connue pour ce fichier (origine ou écriture de l'app) ?
---@param st backup.State
---@param key string
---@param sha string
---@return boolean
function M.isKnown(st, key, sha)
  local e = st.manifest.files[key]
  for _, o in ipairs(e.origins) do
    if o.sha256 == sha then
      return true
    end
  end
  for _, w in ipairs(e.written) do
    if w.sha256 == sha then
      return true
    end
  end
  return false
end

---Absence connue pour ce fichier (origine absente ou suppression faite par l'app) ?
---@param st backup.State
---@param key string
---@return boolean
function M.isKnownAbsent(st, key)
  local e = st.manifest.files[key]
  for _, o in ipairs(e.origins) do
    if o.absent then
      return true
    end
  end
  for _, w in ipairs(e.written) do
    if w.absent then
      return true
    end
  end
  return false
end

---Ligne de course d'origine sauvegardée (origine courante de fast_lane), lue seulement si elle diffère du fichier
---en jeu : référence de D21 (bords élargis), alors que le document de travail part du fichier en jeu.
---@param st backup.State
---@return table? doc   -- document spline_io, nil si identique, absente ou illisible
function M.pristineFast(st)
  local files = st and st.manifest and st.manifest.files
  local entry = files and files.fast_lane
  local o = entry and entry.origins and entry.origins[#entry.origins]
  if not o or o.absent or type(o.file) ~= 'string' then
    return nil
  end
  local cur = st.current and st.current.fast_lane
  if cur and cur.sha256 and cur.sha256 == o.sha256 then
    return nil
  end
  local path = M.resolve(st.ctx, o.file)
  if not path or not isHex64(o.sha256) or not o.size or platform.fileSize(path) ~= o.size then return nil end
  local data = platform.readFile(path)
  if not data or #data ~= o.size or platform.sha256(data) ~= o.sha256 then
    return nil
  end
  local ok, doc = pcall(require('src/core/spline_io').read, data)
  return ok and doc or nil
end

---Une sauvegarde d'origine existe déjà pour ce tracé (manifeste présent, laissé par une session précédente
---comprise). Lecture seule et sans contrôle de son contenu : l'import la vérifie.
---@param layoutDir string
---@return boolean
function M.exists(layoutDir)
  local ctx = M.layout(layoutDir)
  return ctx ~= nil and platform.exists(ctx.manifest)
end

---Origine courante (la plus récente) d'un fichier.
---@param st backup.State
---@param key string
---@return table
function M.currentOrigin(st, key)
  local o = st.manifest.files[key].origins
  return o[#o]
end

---@class backup.Event
---@field kind string   -- 'firstImport', 'adopted', 'newOrigin', 'recovered'
---@field key string?
---@field file string?
---@field detail string?

---Retire les fichiers temporaires de l'app (suffixe .whk.tmp) laissés par une fermeture du jeu, dans le dossier
---de l'app et ses sous-dossiers de versions. Aucun autre fichier n'est supprimé.
---@param ctx backup.Ctx
function M.cleanTemps(ctx)
  local function clean(dir)
    for _, n in ipairs(platform.listDir(dir) or {}) do
      if n:sub(-#atomic.TMP):lower() == atomic.TMP then
        local p = paths.join(dir, n)
        if p and paths.checkInside(ctx.whk, p) then
          platform.deleteFile(p)
        end
      end
    end
  end
  if not platform.dirExists(ctx.whk) then
    return
  end
  clean(ctx.whk)
  local vdir = paths.join(ctx.whk, 'versions')
  for _, n in ipairs(platform.listDir(vdir) or {}) do
    local d = paths.join(vdir, n)
    if d and platform.dirExists(d) then
      clean(d)
    end
  end
end

---@class backup.State
---@field ctx backup.Ctx
---@field manifest table
---@field events backup.Event[]
---@field current table<string, backup.FileState>

---@class backup.Error
---@field code string       -- E_LAYOUT, E_MANIFEST, E_ORIGIN, E_READ
---@field message string
---@field blocked boolean   -- édition bloquée pour ce tracé (R8)

local function blocked(code, message)
  return nil, { code = code, message = message, blocked = true }
end

---Ouvre un tracé : reprise d'écriture interrompue, R1 (première fois) ou R3/R4 (réouverture).
---Renvoie l'état, ou nil + erreur ; une erreur bloque l'édition du tracé (R8), sans rien avoir écrasé.
---@param layoutDir string
---@return backup.State?, backup.Error?
function M.open(layoutDir)
  local ctx, le = M.layout(layoutDir)
  if not ctx then
    return blocked('E_LAYOUT', le)
  end
  local st = { ctx = ctx, events = {}, current = {} }
  -- Écritures interrompues par une fermeture du jeu : remises en état avant tout calcul d'empreinte.
  for _, f in ipairs(M.FILES) do
    local r = atomic.recover(ctx.base, ctx.path[f.key])
    if r then
      st.events[#st.events + 1] = { kind = 'recovered', key = f.key, detail = r }
    end
  end
  atomic.recover(ctx.base, ctx.manifest)
  atomic.recover(ctx.base, paths.join(ctx.whk, 'versions.json'))
  M.cleanTemps(ctx)

  local text = platform.readFile(ctx.manifest)
  if text == nil and platform.exists(ctx.manifest) then
    return blocked('E_MANIFEST', 'manifeste de sauvegarde illisible : édition bloquée, aucun fichier modifié')
  end
  if text then
    local m = json.decode(text)
    if not m or not checkManifest(m) then
      return blocked('E_MANIFEST', 'manifeste de sauvegarde endommagé : édition bloquée, aucun fichier modifié')
    end
    st.manifest = m
    st.manifestSha = platform.sha256(text)
    -- Enregistrement interrompu (jeu fermé entre deux fichiers) : signalé, l'état d'avant est dans les versions.
    if type(m.pending) == 'table' then
      st.events[#st.events + 1] = { kind = 'interrupted', file = tostring(m.pending.archive or '') }
      m.pending = nil
      -- Signalé une seule fois : le repère retiré est réécrit (échec sans gravité : signalé de nouveau).
      local r, re = M.reopen(st)
      if r then
        saveManifest(r)
      end
      return r, re
    end
    return M.reopen(st)
  end
  return M.firstImport(st)
end

-- R1 : première ouverture.
---@param st backup.State
---@return backup.State?, backup.Error?
function M.firstImport(st)
  local ctx = st.ctx
  if not platform.dirExists(ctx.whk) then
    local ai = paths.assertInside(ctx.base, paths.join(ctx.base,'ai'))
    if not platform.dirExists(ai) then
      local made, err = platform.createDir(ai)
      if not made then return blocked('E_ORIGIN', tostring(err)) end
    end
    local ok, e = platform.createDir(ctx.whk)
    if not ok then
      return blocked('E_ORIGIN', 'dossier de sauvegarde impossible à créer (' .. tostring(e) .. ')')
    end
  end
  local now = platform.now()
  st.manifest = { schema = M.SCHEMA, app = app.NAME, appVersion = app.VERSION, created = now, files = {} }
  for _, f in ipairs(M.FILES) do
    local state, e = fileState(ctx.path[f.key], nil, true)
    if not state then
      return blocked('E_READ', e)
    end
    st.current[f.key] = state
    local origins = {}
    local baseName = f.stem .. '.original' .. f.ext
    if state.absent and not platform.exists(paths.join(ctx.whk, baseName)) then
      origins[1] = { absent = true, date = now, reason = 'import' }
    else
      local o, oe = makeOrigin(st, state, baseName, 'import')
      if not o then
        return blocked('E_ORIGIN', "sauvegarde de l'origine impossible (" .. tostring(oe) .. ')')
      end
      origins[1] = o
      if o.reason == 'adopted' then
        st.events[#st.events + 1] = { kind = 'adopted', key = f.key, file = baseName }
      end
    end
    -- Origines datées laissées par un manifeste perdu : adoptées, dans l'ordre des noms (donc des dates).
    local names = platform.listDir(ctx.whk) or {}
    table.sort(names)
    local pat = '^'
      .. f.stem:gsub('%p', '%%%0')
      .. '%.original%.%d%d%d%d%d%d%d%d%-%d%d%d%d[%-%d]*'
      .. f.ext:gsub('%p', '%%%0')
      .. '$'
    for _, n in ipairs(names) do
      if n:match(pat) then
        local o = makeOrigin(st, state, n, 'adopted')
        if o then
          origins[#origins + 1] = o
          st.events[#st.events + 1] = { kind = 'adopted', key = f.key, file = n }
        end
      end
    end
    local entry = { origins = origins, written = {} }
    if not state.absent then
      entry.cache = { size = state.size, mtime = state.mtime, sha256 = state.sha256 }
    end
    st.manifest.files[f.key] = entry
    state.data = nil
  end
  local ok, e = saveManifest(st)
  if not ok then
    return blocked('E_ORIGIN', 'manifeste de sauvegarde impossible à écrire (' .. tostring(e) .. ')')
  end
  st.events[#st.events + 1] = { kind = 'firstImport' }
  -- Fichier en jeu différent d'une origine adoptée : traité comme une réouverture (R4).
  return M.reopen(st)
end

-- R3/R4 : réouverture. force : empreintes recalculées sans cache (contrôle avant une écriture).
---@param st backup.State
---@param force boolean?
---@return backup.State?, backup.Error?
function M.reopen(st, force)
  local ctx = st.ctx
  local changed = false
  for _, f in ipairs(M.FILES) do
    local entry = st.manifest.files[f.key]
    if not entry and f.key == 'drs_zones' then
      local state, err = fileState(ctx.path[f.key], nil, true)
      if not state then return blocked('E_READ', err) end
      local origin = state.absent and { absent = true, date = platform.now(), reason = 'import' }
        or makeOrigin(st, state, f.stem .. '.original' .. f.ext, 'import')
      if not origin then return blocked('E_ORIGIN', 'DRS backup failed') end
      entry = { origins = { origin }, written = {} }; st.manifest.files[f.key] = entry; changed = true
    end
    local state, e = fileState(ctx.path[f.key], (not force) and entry.cache or nil, false)
    if not state then
      return blocked('E_READ', e)
    end
    local origin = M.currentOrigin(st, f.key)
    local same
    if state.absent then
      same = origin.absent == true or M.isKnownAbsent(st, f.key)
    else
      same = origin.sha256 == state.sha256 or M.isKnown(st, f.key, state.sha256)
    end
    if not same then
      -- R4 : changement d'origine extérieure à l'app (mod mis à jour). L'ancienne origine est gardée.
      local o
      if state.absent then
        o = { absent = true, date = platform.now(), reason = 'modUpdate' }
      else
        if not state.data then
          state, e = fileState(ctx.path[f.key], nil, true)
          if not state then
            return blocked('E_READ', e)
          end
        end
        local name = datedName(st, f)
        local oe
        o, oe = makeOrigin(st, state, name, 'modUpdate')
        if not o then
          return blocked('E_ORIGIN', 'sauvegarde de la nouvelle origine impossible (' .. tostring(oe) .. ')')
        end
      end
      entry.origins[#entry.origins + 1] = o
      st.events[#st.events + 1] = { kind = 'newOrigin', key = f.key, file = o.file }
      changed = true
    end
    if not state.absent then
      local c = entry.cache
      if not c or c.sha256 ~= state.sha256 or c.size ~= state.size or c.mtime ~= state.mtime then
        entry.cache = { size = state.size, mtime = state.mtime, sha256 = state.sha256 }
        changed = true
      end
    elseif entry.cache then
      entry.cache = nil
      changed = true
    end
    state.data = nil
    st.current[f.key] = state
  end
  if changed then
    local ok, e = saveManifest(st)
    if not ok then
      return blocked('E_ORIGIN', 'manifeste de sauvegarde impossible à écrire (' .. tostring(e) .. ')')
    end
  end
  return st
end

---Avant toute écriture : le manifeste sur le disque est-il encore celui que cette instance a lu ou écrit ?
---(Deux instances de l'app sur le même tracé, §17 : la seconde refuse au lieu d'effacer ce que l'autre a noté.)
---@param st backup.State
---@return boolean ok, string? err
function M.checkFresh(st)
  local text = platform.readFile(st.ctx.manifest)
  if not text or platform.sha256(text) ~= st.manifestSha then
    return false,
      'les sauvegardes de ce tracé ont été modifiées ailleurs (autre instance de l’app ?) : réimportez le tracé'
  end
  return true
end

---Avant une écriture (R4, §17) : les fichiers en jeu sont relus et hachés sans cache. Un fichier changé hors de
---l'app (mod mis à jour pendant l'édition) devient une nouvelle origine datée, gardée. Renvoie les événements
---« newOrigin » ajoutés (liste vide : rien n'a changé), ou nil et l'erreur.
---@param st backup.State
---@return backup.Event[]?, string?
function M.recheck(st)
  local n0 = #st.events
  local ok, e = M.reopen(st, true)
  if not ok then
    return nil, e and e.message or 'relecture impossible'
  end
  local added = {}
  for i = n0 + 1, #st.events do
    if st.events[i].kind == 'newOrigin' then
      added[#added + 1] = st.events[i]
    end
  end
  return added
end

---Repère « enregistrement en cours » (archive d'avant), posé avant d'écrire et retiré après : si le jeu se ferme
---entre deux fichiers, l'import suivant le signale.
---@param st backup.State
---@param archiveId string?
function M.setPending(st, archiveId)
  st.manifest.pending = archiveId and { archive = archiveId, date = platform.now() } or nil
end

---Enregistre, AVANT l'écriture, les empreintes que l'app va écrire (R3). Échec = ne pas écrire.
---@param st backup.State
---@param shas table<string,string|false>   -- clé -> empreinte du contenu à écrire ; false : suppression
---@return boolean ok, string? err
function M.registerWrites(st, shas)
  local now = platform.now()
  for key, sha in pairs(shas) do
    local e = st.manifest.files[key]
    assert(e and (sha == false or isHex64(sha)), 'backup.registerWrites : entrée invalide')
    if sha == false then
      if not M.isKnownAbsent(st, key) then
        e.written[#e.written + 1] = { absent = true, date = now }
      end
    elseif not M.isKnown(st, key, sha) then
      e.written[#e.written + 1] = { sha256 = sha, date = now }
      while #e.written > M.MAX_WRITTEN do
        table.remove(e.written, 1)
      end
    end
  end
  return saveManifest(st)
end

---Oublie l'empreinte en cache de ces fichiers et relit leur état réel (après un échec d'écriture).
---@param st backup.State
---@param keys string[]
function M.invalidate(st, keys)
  for _, key in ipairs(keys) do
    st.manifest.files[key].cache = nil
    local state = fileState(st.ctx.path[key], nil, false)
    if state then
      state.data = nil
    end
    st.current[key] = state
  end
  saveManifest(st)
end

---Met à jour le cache d'empreintes après écriture (non bloquant : au pire, recalcul à la prochaine ouverture).
---@param st backup.State
---@param shas table<string,string|false>   -- false : fichier supprimé
function M.afterWrites(st, shas)
  for key, sha in pairs(shas) do
    local e = st.manifest.files[key]
    local attr = platform.attributes(st.ctx.path[key])
    if sha and attr then
      e.cache = { size = attr.size, mtime = attr.mtime, sha256 = sha }
      st.current[key] = { absent = false, sha256 = sha, size = attr.size, mtime = attr.mtime }
    else
      e.cache = nil
      st.current[key] = { absent = true }
    end
  end
  st.manifest.pending = nil
  saveManifest(st)
end

return M
