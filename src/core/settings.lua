-- Réglages de l'app (PDR §15.4, §16) : Documents/Assetto Corsa/cfg/apps/whk_ailinestudio/settings.ini.
-- Chaque réglage a un type, une valeur par défaut et des bornes (§18) : une valeur lue hors bornes ou illisible
-- reprend sa valeur par défaut. Le fichier est écrit de façon atomique, uniquement dans ce dossier.
local atomic = require('src/core/atomic')
local ini = require('src/core/ini_io')
local paths = require('src/core/paths')
local platform = require('src/core/platform')

local M = {}

M.FILE = 'settings.ini'
M.SECTION = 'SETTINGS'
M.MAX_BYTES = 256 * 1024 -- octets : un settings.ini plus gros est ignoré (valeurs par défaut)

-- type : 'enum' (valeurs), 'int' / 'num' (min, max), 'bool', 'text' (longueur max en octets, motif Lua complet).
M.SCHEMA = {
  language = { 'enum', 'en', { 'en', 'fr', 'it', 'es', 'de' } },
  units = { 'enum', 'metric', { 'metric', 'imperial' } },
  helpLevel = { 'enum', 'guided', { 'guided', 'expert' } },
  retention = { 'int', 10, 1, 100 }, -- versions gardées
  refCats = { 'enum', 'gt3', { 'f1', 'gt3', 'touring', 'f1+gt3', 'gt3+touring', 'f1+touring', 'all' } },
  lineColor = { 'enum', 'speed', { 'speed', 'gold', 'white' } },
  lineWidth = { 'num', 0.6, 0.2, 2.0 }, -- m, ligne 3D en piste
  lineOpacity = { 'num', 0.85, 0.1, 1.0 },
  lineDistance = { 'int', 400, 50, 2000 }, -- m affichés devant la voiture
  showBrakeMarkers = { 'bool', true },
  showGhost = { 'bool', true },
  pointStep = { 'num', 2.5, 1.0, 5.0 }, -- m entre points (édition, enregistrement en roulant)
  smoothDefault = { 'num', 0.35, 0.05, 0.9 },
  edgeMargin = { 'num', 0.3, 0.0, 2.0 }, -- m de garde au bord
  selectRadius = { 'int', 40, 5, 200 }, -- m, rayon d'influence de l'outil Sélectionner
  brushSize = { 'int', 30, 5, 200 }, -- m, pinceau Lisser
  windowScale = { 'num', 1.0, 0.70, 1.60 },
  -- Options des outils de l'éditeur (PDR §15.3b), mémorisées.
  selectFalloff = { 'enum', 'soft', { 'soft', 'linear' } }, -- atténuation aux bords du rayon
  selectSnap = { 'num', 0.0, 0.0, 2.0 }, -- m : aimanter au bord de piste (0 = non)
  drawSmooth = { 'num', 0.5, 0.0, 1.0 }, -- lissage du tracé redessiné
  drawJoin = { 'int', 15, 5, 60 }, -- m : raccord aux extrémités
  drawStayOnTrack = { 'bool', true },
  brushStrength = { 'num', 0.4, 0.05, 1.0 },
  brushKeepApex = { 'bool', true }, -- le pinceau ne déplace pas les cordes
  brakeStep = { 'int', 5, 1, 20 }, -- m
  brakeLinkedHint = { 'bool', true }, -- le repère B écrit aussi la consigne de la zone
  brakeCat = { 'enum', 'gt3', { 'f1', 'gt3', 'touring' } },
  paintValue = { 'num', 0.96, 0.80, 1.10 }, -- consigne peinte (coefficient)
  paintMinLen = { 'int', 40, 10, 400 }, -- m
  paintTransition = { 'int', 20, 0, 100 }, -- m
  marginA = { 'num', 4.8, 0.0, 15.0 }, -- m, côté sideLeft
  marginB = { 'num', 4.8, 0.0, 15.0 }, -- m, côté sideRight
  marginGuard = { 'num', 0.4, 0.0, 2.0 }, -- m
  -- Raccourcis choisis par l'utilisateur (§15.6) : « id:Ctrl+Alt+F8,id2:none », vérifiés un par un par
  -- shortcuts.decodeUser. Ni ';' ni '//' (début de commentaire INI) dans le motif.
  shortcuts = { 'text', '', 1024, '^[%w_:+,]*$' },
}

---@class settings.Store
---@field dir string?
---@field values table<string, any>
---@field doc table?            -- ini_io (commentaires et clés inconnues gardés)

local function coerce(spec, raw)
  local kind, default = spec[1], spec[2]
  if raw == nil then
    return default
  end
  if kind == 'enum' then
    for _, v in ipairs(spec[3]) do
      if v == raw then
        return v
      end
    end
    return default
  elseif kind == 'bool' then
    if raw == '1' or raw == 'true' or raw == true then
      return true
    elseif raw == '0' or raw == 'false' or raw == false then
      return false
    end
    return default
  elseif kind == 'text' then
    if type(raw) == 'string' and #raw <= spec[3] and raw:match(spec[4]) then
      return raw
    end
    return default
  end
  local n = tonumber(raw)
  if not n or n ~= n or n == math.huge or n == -math.huge then
    return default
  end
  if kind == 'int' then
    n = math.floor(n + 0.5)
  end
  return math.max(spec[3], math.min(spec[4], n))
end
M.coerce = coerce

---Charge les réglages. dir : dossier des réglages (nil : valeurs par défaut, rien n'est écrit).
---@param dir string?
---@return settings.Store
function M.load(dir)
  local store = { dir = dir and paths.normalize(dir), values = {} }
  local path = store.dir and paths.join(store.dir, M.FILE)
  local size = path and platform.fileSize(path)
  local text = path and (not size or size <= M.MAX_BYTES) and platform.readFile(path) or nil
  if text and #text > M.MAX_BYTES then
    text = nil
  end
  store.doc = ini.parse(text or '')
  for key, spec in pairs(M.SCHEMA) do
    store.values[key] = coerce(spec, ini.get(store.doc, M.SECTION, key))
  end
  return store
end

---Valeur d'un réglage.
function M.get(store, key)
  assert(M.SCHEMA[key], 'settings : réglage inconnu ' .. tostring(key))
  return store.values[key]
end

---Modifie un réglage (borné). Renvoie la valeur retenue.
function M.set(store, key, value)
  local spec = assert(M.SCHEMA[key], 'settings : réglage inconnu ' .. tostring(key))
  local v = coerce(spec, value)
  store.values[key] = v
  store.dirty = true
  return v
end

local function fmt(v)
  if type(v) == 'boolean' then
    return v and '1' or '0'
  elseif type(v) == 'number' then
    if v % 1 == 0 then
      return ('%d'):format(v)
    end
    return (('%.3f'):format(v):gsub('0+$', ''))
  end
  return tostring(v)
end

---Écrit les réglages (atomique, dans le dossier des réglages seulement).
---@return boolean ok, string? err
function M.save(store)
  if not store.dir then
    return false, 'dossier des réglages indisponible'
  end
  if not platform.dirExists(store.dir) then
    local ok, e = platform.createDir(store.dir)
    if not ok then
      return false, e
    end
  end
  if not ini.findSection(store.doc, M.SECTION) then
    ini.addSection(store.doc, M.SECTION)
  end
  local keys = {}
  for key in pairs(M.SCHEMA) do
    keys[#keys + 1] = key
  end
  table.sort(keys)
  for _, key in ipairs(keys) do
    ini.set(store.doc, M.SECTION, key, fmt(store.values[key]))
  end
  local ok, e = atomic.write(store.dir, paths.join(store.dir, M.FILE), ini.serialize(store.doc))
  if ok then
    store.dirty = false
  end
  return ok, e
end

---Catégories de référence cochées.
---@return {f1:boolean, gt3:boolean, touring:boolean}
function M.cats(store)
  local v = store.values.refCats
  if v == 'all' then
    return { f1 = true, gt3 = true, touring = true }
  end
  local out = { f1 = false, gt3 = false, touring = false }
  for part in v:gmatch('[^+]+') do
    out[part] = true
  end
  return out
end

return M
