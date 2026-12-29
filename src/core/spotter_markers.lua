-- Marqueurs de vigilance pour SpotterEngineer (contrat « AILineStudio » de la suite VC, décision de l'utilisateur du
-- 30/11/2026, côté lecture : SpotterEngineer/src/markers.lua). Points posés par le pilote le long de la piste, dits
-- par le spotter à l'approche :
--   fichier Documents/Assetto Corsa/AILineStudio/markers/<clé>.ini (UTF-8 sans BOM, CRLF), sections [MARKER_n] avec
--     POS (fraction du tour d'AC, comme car.splinePosition, 5 décimales), KIND, NOTE ; X, Y, Z (position du point,
--     ignorées par SpotterEngineer) servent à le replacer si la ligne du circuit change ;
--   clé ac.store « AILineStudio.markers » = v=1;key=<clé>;serial=<n>;count=<n>;m=<pos>:<genre>,… (240 octets au plus,
--     16 marqueurs au plus, triés par position, 4 décimales) ;
--   message « v=1;type=markers;from=AILineStudio;key=<clé>;serial=<n> » sur le canal de la suite.
-- Le fichier est écrit d'abord : SpotterEngineer le lit une fois par numéro de série, au changement de la clé.
local platform = require('src/core/platform')
local atomic = require('src/core/atomic')
local paths = require('src/core/paths')
local utf8 = require('src/core/utf8_text')

local M = {}

M.KEY = 'AILineStudio.markers'
M.KINDS = { 'pitexit', 'blind', 'merge', 'narrow', 'other' }
M.KEY_BYTES = 240 -- octets de la clé (contrat)
M.KEY_MAX = 16 -- marqueurs dans la clé (contrat)
M.FILE_MAX = 64 -- marqueurs gardés par SpotterEngineer (M.MAX de son src/markers.lua)
M.NOTE_MAX = 40 -- octets de note lus par SpotterEngineer (M.NOTE)
M.FILE_BYTES = 65536 -- taille au-delà de laquelle SpotterEngineer ignore le fichier
M.POS_STEP = 0.0001 -- résolution des positions de la clé (4 décimales)
-- Une vraie voie des stands s'écarte de la ligne du circuit : 9,3 m au plus loin sur la Nordschleife Kunos, 15 à 104 m
-- sur les 14 autres tracés Kunos mesurés (29/12/2026). Jamais au-delà de PIT_APART_M : pit_lane.ai copiée de
-- fast_lane.ai (Nordschleife Tourist BTG, BTGB et FULL : fichiers identiques), aucune sortie à proposer.
M.PIT_APART_M = 3 -- m
M.PIT_SAMPLES_MAX = 500 -- points de la voie des stands examinés au plus

local KNOWN = {}
for _, k in ipairs(M.KINDS) do KNOWN[k] = true end

---Dossier des marqueurs sous Documents/Assetto Corsa.
---@param docs string
---@return string?
function M.dir(docs)
  return paths.join(docs, 'AILineStudio', 'markers')
end

-- La clé utilise quatre décimales. Seule une boucle revient au départ après l'arrivée.
local function pos01(v, open)
  local p = tonumber(v)
  if not p or p ~= p or p < 0 or p > 1 then return nil end
  -- Spotter interprète 1 comme la ligne de départ. Sur un parcours ouvert,
  -- publier la dernière position qu'il sait distinguer avec quatre décimales.
  if p >= 1 - M.POS_STEP / 2 then return open and (1 - M.POS_STEP) or 0 end
  return p
end
M.pos01 = pos01

local function sorted(list)
  local out = {}
  for _, m in ipairs(list) do out[#out + 1] = m end
  table.sort(out, function(a, b) return a.pos < b.pos end)
  return out
end

-- Note sur une ligne (sans caractère de contrôle), M.NOTE_MAX octets au plus sans couper un caractère UTF-8.
function M.cleanNote(s)
  if type(s) ~= 'string' then return nil end
  s = s:gsub('[%c]', ' '):match('^%s*(.-)%s*$')
  if s == '' then return nil end
  return utf8.cut(s, M.NOTE_MAX)
end

-- Nombre écrit avec un point décimal, quelle que soit la langue du système.
local function fixed(v, decimals)
  return (string.format('%.' .. decimals .. 'f', v):gsub(',', '.'))
end

---Texte du fichier : liste triée, au plus M.FILE_MAX marqueurs.
---@param list {pos:number, kind:string, note:string?, x:number?, y:number?, z:number?}[]
---@return string
function M.encodeFile(list)
  local out = { '; WHK AI LineStudio : marqueurs de vigilance pour SpotterEngineer' }
  for n, m in ipairs(sorted(list)) do
    if n > M.FILE_MAX then break end
    out[#out + 1] = ''
    out[#out + 1] = '[MARKER_' .. (n - 1) .. ']'
    out[#out + 1] = 'POS=' .. fixed(m.pos, 5)
    out[#out + 1] = 'KIND=' .. (KNOWN[m.kind] and m.kind or 'other')
    local note = M.cleanNote(m.note)
    if note then out[#out + 1] = 'NOTE=' .. note end
    if m.x and m.y and m.z then
      out[#out + 1] = 'X=' .. fixed(m.x, 2)
      out[#out + 1] = 'Y=' .. fixed(m.y, 2)
      out[#out + 1] = 'Z=' .. fixed(m.z, 2)
    end
  end
  return table.concat(out, '\r\n') .. '\r\n'
end

---Lecture du fichier (même règle que SpotterEngineer, X/Y/Z en plus) : liste triée.
---@param text string?
---@return table[]?
function M.parseFile(text)
  if type(text) ~= 'string' or #text > M.FILE_BYTES or text:find('\0', 1, true) then return nil end
  if text:sub(1, 3) == '\239\187\191' then text = text:sub(4) end
  local list, ids, cur, fields, header = {}, {}
  local function close()
    if not cur then return true end
    if not cur.pos or #list >= M.FILE_MAX then return false end
    if (cur.x or cur.y or cur.z) and not (cur.x and cur.y and cur.z) then return false end
    cur.kind = KNOWN[cur.kind] and cur.kind or 'other'
    list[#list + 1] = cur
    return true
  end
  for raw in text:gmatch('[^\r\n]+') do
    local line = raw:match('^%s*(.-)%s*$')
    if line:sub(1, 1) == '[' then
      local id = line:match('^%[MARKER_(%d+)%]$')
      if not id or ids[id] or not close() then return nil end
      ids[id], cur, fields = true, {}, {}
    elseif line:match('^; WHK AI LineStudio') then
      header = true
    elseif line ~= '' and not line:match('^[;#]') then
      local k, v = line:match('^([%w_]+)%s*=%s*(.-)$')
      if not cur or not k or fields[k] then return nil end
      fields[k] = true
      if k == 'POS' then cur.pos = pos01(v)
      elseif k == 'KIND' then cur.kind = v
      elseif k == 'NOTE' then cur.note = M.cleanNote(v)
      elseif k == 'X' or k == 'Y' or k == 'Z' then
        local n = tonumber(v)
        if not n or n ~= n or math.abs(n) >= 1e7 then return nil end
        cur[k:lower()] = n
      else return nil end
    end
  end
  if not close() or (#list == 0 and not header) then return nil end
  return sorted(list)
end

---Texte de la clé : les premiers marqueurs (triés) qui tiennent dans M.KEY_BYTES, M.KEY_MAX au plus ; count : total.
---@return string text, integer inKey
function M.keyText(key, serial, list)
  local s = sorted(list)
  local head = 'v=1;key=' .. key .. ';serial=' .. serial .. ';count=' .. math.min(#s, M.FILE_MAX) .. ';m='
  local items = {}
  for n, m in ipairs(s) do
    if n > M.KEY_MAX then break end
    local item = fixed(m.pos, 4) .. ':' .. (KNOWN[m.kind] and m.kind or 'other')
    local text = head .. table.concat(items, ',') .. (#items > 0 and ',' or '') .. item
    if #text > M.KEY_BYTES then break end
    items[#items + 1] = item
  end
  return head .. table.concat(items, ','), #items
end

---Message du canal de la suite après une publication.
function M.message(key, serial)
  return 'v=1;type=markers;from=AILineStudio;key=' .. key .. ';serial=' .. serial
end

---Lit la liste d'un circuit (vide si le fichier n'existe pas).
---@param docs string
---@param key string
---@return table[]? list, string? err
-- Empreinte de lecture limitée à 64 Kio par liste ouverte. La liste ne
-- maintient pas les anciens circuits en mémoire une fois le panneau fermé.
local sources = setmetatable({}, { __mode = 'k' })

local function filePath(docs, key)
  local dir = M.dir(docs)
  if not dir or type(key) ~= 'string' or not key:match('^[%w_%-]+$') then return nil end
  local p = paths.join(dir, key .. '.ini')
  if not p or not paths.checkInside(docs, p) then return nil end
  return p, dir
end

local function contents(path)
  if not platform.exists(path) then return false end
  local size = platform.fileSize(path)
  if not size or size > M.FILE_BYTES then return nil end
  local data = platform.readFile(path)
  if type(data) == 'string' and #data == size then return data end
end

-- Entre les deux renommages d'une écriture interrompue, la dernière version
-- validée est dans .whk.old. La lecture seule ne touche à aucun fichier.
local function source(path)
  local data = contents(path)
  if data ~= false then return data end
  local old = path .. atomic.OLD
  if platform.isLink(old) then return nil end
  return contents(old)
end

function M.load(docs, key)
  local path = filePath(docs, key)
  if not path then return nil, 'clé' end
  local data = source(path)
  local list = data == false and {} or M.parseFile(data)
  if not list then return nil, 'lecture' end
  sources[list] = data
  return list
end

---Écrit la liste (écriture atomique, relue) ; le dossier est créé si besoin.
---@return boolean ok, string? err
function M.save(docs, key, list)
  local path, dir = filePath(docs, key)
  if not path or type(list) ~= 'table' or #list > M.FILE_MAX then return false, 'clé' end
  local before = source(path)
  if before == nil then return false, 'lecture' end
  if sources[list] ~= nil and before ~= sources[list] then return false, 'changed' end
  if before and sources[list] == nil and not M.parseFile(before) then return false, 'lecture' end
  local parent = paths.join(docs, 'AILineStudio')
  for _, d in ipairs({ parent, dir }) do
    if not platform.dirExists(d) then
      local ok, e = platform.createDir(d)
      if not ok then return false, tostring(e) end
    end
  end
  local data = M.encodeFile(list)
  local changed = false
  local ok, err = atomic.write(dir, path, data, function(back)
    -- Après restauration éventuelle et écriture du temporaire, avant le remplacement.
    if contents(path) ~= before then changed = true; return false, 'changed' end
    local again = M.parseFile(back)
    return again ~= nil and #again == #list, 'relecture'
  end)
  if changed then return false, 'changed' end
  if ok then sources[list] = data end
  return ok, err
end

---Position sur le tour (0…1) d'un point de la ligne du circuit, et l'inverse.
---@param line geometry.Line -- ligne chargée par AC
function M.posOf(line, x, z, y)
  local p = line:project(x, z, nil, y)
  if not p or line.total <= 0 then return nil end
  return pos01(math.min(1, p.s / line.total), not line.closed), p.dist, p.s
end

---La voie des stands s'écarte-t-elle de la ligne du circuit de plus de PIT_APART_M (points échantillonnés) ?
---@param line geometry.Line
---@param pitDoc table
---@return boolean
function M.pitApart(line, pitDoc)
  local step = math.max(1, math.ceil(pitDoc.n / M.PIT_SAMPLES_MAX))
  for i = 0, pitDoc.n - 1, step do
    local q = pitDoc.points[i]
    local p = line:project(q.x, q.z, M.PIT_APART_M, q.y)
    if not p or p.dist > M.PIT_APART_M then return true end
  end
  return false
end

---Sortie des stands proposée : dernier point de la ligne des stands, ramené sur la ligne du circuit. C'est là que les
---voitures qui sortent rejoignent la trajectoire (à 0–1,8 m de la ligne sur 13 circuits Kunos) ; les bords de la ligne
---du circuit englobent la voie des stands sur des centaines de mètres et ne situent pas mieux la jonction.
---@param line geometry.Line   -- fast_lane chargée par AC
---@param pitDoc table?        -- pit_lane.ai lue
---@return {pos:number, x:number, y:number, z:number, dist:number}?
function M.pitExit(line, pitDoc)
  if not pitDoc or not pitDoc.n or pitDoc.n < 2 or not M.pitApart(line, pitDoc) then return nil end
  local q = pitDoc.points[pitDoc.n - 1]
  local pos, dist, s = M.posOf(line, q.x, q.z, q.y)
  if not pos then return nil end
  local x, y, z = line:pointAt(s)
  return { pos = pos, x = x, y = y, z = z, dist = dist }
end

---Replace les marqueurs sur la ligne chargée par AC (ligne du circuit changée depuis la pose) ; sans X/Y/Z : gardé.
---@return integer moved
function M.reproject(line, list)
  local moved = 0
  for _, m in ipairs(list) do
    if m.x and m.z then
      local pos = M.posOf(line, m.x, m.z, m.y)
      -- Au-delà de la résolution de la clé (4 décimales) seulement.
      if pos and math.abs(pos - m.pos) > M.POS_STEP then m.pos, moved = pos, moved + 1 end
    end
  end
  return moved
end

return M
