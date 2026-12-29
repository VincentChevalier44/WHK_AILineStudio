-- Réglages propres à un tracé, gardés dans le dossier de réglages de l'app (jamais dans le dossier du circuit) :
-- lignes blanches des stands tracées par l'utilisateur (V-07), zone du limiteur, problèmes ignorés, accélérations
-- mesurées au test en piste.
-- Fichier : <réglages>/tracks/<circuit>__<tracé>.json, écrit de façon atomique ; relu comme une donnée
-- (json.decode, jamais exécuté) et validé champ par champ.
local sha256 = require('src/core/sha256')
local atomic = require('src/core/atomic')
local json = require('src/core/json')
local paths = require('src/core/paths')
local platform = require('src/core/platform')

local M = {}

M.SCHEMA = 1
M.DIR = 'tracks'
M.MAX_FILE = 256 * 1024 -- octets
M.MAX_POLY = 200 -- sommets par ligne blanche
M.MAX_IGNORED = 2000 -- problèmes ignorés gardés
M.MAX_COORD = 1e6 -- m : coordonnée plausible d'un circuit
M.MAX_BOXES = 200 -- index de box de référence maximal
M.PIT_TARGET_MIN_KMH = 20 -- km/h : bornes de la vitesse IA visée dans la voie
M.PIT_TARGET_MAX_KMH = 200
M.PIT_BRAKE_MIN_M = 40 -- m : freinage avant l'entrée (PDR §11)
M.PIT_BRAKE_MAX_M = 200
M.PIT_BRAKE_DEFAULT_M = 110
M.CALIB_A_MIN, M.CALIB_A_MAX = 1, 20 -- m/s² : accélération mesurée plausible (§9.6, §13)
M.CALIB_D_MIN, M.CALIB_D_MAX = 3, 60 -- m/s² : décélération mesurée plausible
M.CALIB_CATS = { f1 = true, gt3 = true, touring = true }

---@class track_prefs.Prefs
---@field whiteLines {entry:{x:number,z:number}[]?, exit:{x:number,z:number}[]?}?
---@field pitLimiter {sFrom:number, sTo:number}?
---@field ignored table<string, boolean>
---@field respectWhite boolean           -- le contrôle D08 tient compte des lignes blanches (défaut : oui)
---@field refBox integer?                -- box de référence (index dans game.pits, 1…)
---@field pitTarget number?              -- km/h, vitesse IA visée dans la zone limitée
---@field pitEntryBrake number           -- m, freinage avant l'entrée de la zone
---@field calib table<string, {aLong:number, dMax:number}>?  -- mesures du test en piste par catégorie (§13)

-- Nom de fichier sûr pour un tracé : lettres, chiffres, « - », « _ », « . » seulement, suivis des 8 premiers
-- caractères de l'empreinte du couple exact (circuit, tracé). La partie lisible seule n'est pas injective
-- (« a b » / « a_b », accents, noms non latins, casse) : sans l'empreinte, deux tracés partageraient réglages et
-- session automatique, et l'un effacerait l'autre.
M.HASH_LEN = 8 -- caractères hexadécimaux
local function fileName(circuit, layout)
  local function clean(s)
    return (tostring(s or ''):lower():gsub('[^%w%-_%.]', '_'):gsub('^%.+', '_'):sub(1, 60))
  end
  local id = sha256.hex(tostring(circuit or '') .. '\0' .. tostring(layout or '')):sub(1, M.HASH_LEN)
  return clean(circuit) .. '__' .. clean(layout ~= '' and layout or 'default') .. '-' .. id .. '.json'
end
M.fileName = fileName

local function finite(v)
  return type(v) == 'number' and v == v and math.abs(v) <= M.MAX_COORD
end

local function cleanPoly(list)
  if type(list) ~= 'table' then
    return nil
  end
  local out = {}
  for i = 1, math.min(#list, M.MAX_POLY) do
    local p = list[i]
    if type(p) == 'table' and finite(p.x) and finite(p.z) then
      out[#out + 1] = { x = p.x, z = p.z }
    end
  end
  return #out >= 2 and out or nil
end

---Valide une table lue (tout champ inattendu ou hors bornes est ignoré).
---@param raw any
---@return track_prefs.Prefs
function M.validate(raw)
  local prefs = { ignored = {}, respectWhite = true, pitEntryBrake = M.PIT_BRAKE_DEFAULT_M }
  if type(raw) ~= 'table' or raw.schema ~= M.SCHEMA then
    return prefs
  end
  if type(raw.idealStamp)=='string' and #raw.idealStamp==64 and raw.idealStamp:match('^%x+$') then
    prefs.idealStamp=raw.idealStamp
  end
  if type(raw.whiteLines) == 'table' then
    local wl = { entry = cleanPoly(raw.whiteLines.entry), exit = cleanPoly(raw.whiteLines.exit) }
    if wl.entry or wl.exit then
      prefs.whiteLines = wl
    end
  end
  if finite(raw.localPitLimit) and raw.localPitLimit>=40 and raw.localPitLimit<=150 then
    prefs.localPitLimit=math.floor(raw.localPitLimit+0.5)
  end
  local lim = raw.pitLimiter
  if type(lim) == 'table' and finite(lim.sFrom) and finite(lim.sTo) and lim.sFrom >= 0 and lim.sTo > lim.sFrom then
    prefs.pitLimiter = { sFrom = lim.sFrom, sTo = lim.sTo }
  end
  if type(raw.respectWhite) == 'boolean' then
    prefs.respectWhite = raw.respectWhite
  end
  local rb = raw.refBox
  if type(rb) == 'number' and rb == math.floor(rb) and rb >= 1 and rb <= M.MAX_BOXES then
    prefs.refBox = rb
  end
  local pt = raw.pitTarget
  if finite(pt) and pt >= M.PIT_TARGET_MIN_KMH and pt <= M.PIT_TARGET_MAX_KMH then
    prefs.pitTarget = pt
  end
  local pb = raw.pitEntryBrake
  if finite(pb) and pb >= M.PIT_BRAKE_MIN_M and pb <= M.PIT_BRAKE_MAX_M then
    prefs.pitEntryBrake = pb
  end
  if type(raw.calib) == 'table' then
    for cat, m in pairs(raw.calib) do
      local ok = M.CALIB_CATS[cat] and type(m) == 'table' and finite(m.aLong) and finite(m.dMax)
      if
        ok
        and m.aLong >= M.CALIB_A_MIN
        and m.aLong <= M.CALIB_A_MAX
        and m.dMax >= M.CALIB_D_MIN
        and m.dMax <= M.CALIB_D_MAX
      then
        prefs.calib = prefs.calib or {}
        prefs.calib[cat] = { aLong = m.aLong, dMax = m.dMax }
      end
    end
  end
  if type(raw.ignored) == 'table' then
    local n = 0
    for _, uid in ipairs(raw.ignored) do
      if type(uid) == 'string' and #uid <= 200 and n < M.MAX_IGNORED then
        prefs.ignored[uid] = true
        n = n + 1
      end
    end
  end
  return prefs
end

---Lit les réglages d'un tracé (vides si absents ou illisibles).
---@param settingsDir string?
---@param circuit string
---@param layout string
---@return track_prefs.Prefs
function M.load(settingsDir, circuit, layout)
  if not settingsDir then
    return M.validate(nil)
  end
  local path = paths.join(paths.join(settingsDir, M.DIR), fileName(circuit, layout))
  local text = platform.readFile(path)
  if not text or #text > M.MAX_FILE then
    return M.validate(nil)
  end
  return M.validate(json.decode(text))
end

---Enregistre les réglages d'un tracé (écriture atomique, uniquement sous le dossier de réglages).
---@param settingsDir string?
---@param circuit string
---@param layout string
---@param prefs track_prefs.Prefs
---@return boolean ok, string? err
function M.save(settingsDir, circuit, layout, prefs)
  if not settingsDir then
    return false, 'dossier des réglages indisponible'
  end
  local dir = paths.join(settingsDir, M.DIR)
  paths.assertInside(settingsDir, dir)
  for _, d in ipairs({ settingsDir, dir }) do
    if not platform.dirExists(d) then
      local ok, e = platform.createDir(d)
      if not ok then
        return false, e
      end
    end
  end
  local ignored = {}
  for uid in pairs(prefs.ignored or {}) do
    ignored[#ignored + 1] = uid
  end
  table.sort(ignored)
  while #ignored > M.MAX_IGNORED do
    table.remove(ignored)
  end
  local data = {
    schema = M.SCHEMA,
    idealStamp=prefs.idealStamp,
    whiteLines = prefs.whiteLines,
    pitLimiter = prefs.pitLimiter,localPitLimit=prefs.localPitLimit,
    respectWhite = prefs.respectWhite ~= false,
    refBox = prefs.refBox,
    pitTarget = prefs.pitTarget,
    pitEntryBrake = prefs.pitEntryBrake,
    calib = prefs.calib,
    ignored = ignored,
  }
  return atomic.write(settingsDir, paths.join(dir, fileName(circuit, layout)), json.encode(data))
end

return M
