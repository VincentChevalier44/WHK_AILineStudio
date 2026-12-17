-- Édition des consignes HINT_n pour les corrections F06, F07 et F12 (PDR §5.2, §9 ; V-04).
--
-- Pourquoi pas hints_io.setHints : il réécrit toutes les valeurs HINT à travers son format (« 0.80 » devient
-- « 0.8 », « 0.550 » devient « 0.55 »), réattribue les sections dans l'ordre du fichier (un commentaire « ; 01 »
-- passerait au-dessus d'une autre zone) et refuse les zones neutralisées (START = END = 0, observées dans de vrais
-- fichiers). Ici, seules les clés réellement changées sont réécrites (ini_io.set), les nouvelles zones sont ajoutées
-- en fin de fichier, et les sections non HINT ne sont jamais touchées : une zone non modifiée reste identique octet
-- pour octet.
--
-- Numérotation : comme setHints, la numérotation des HINT est rendue contiguë (HINT_0…HINT_k-1) car on ne sait pas
-- si le jeu lit au-delà d'un numéro manquant. Elle ne change que si une zone est supprimée (ou si le fichier avait
-- déjà des trous ou des doublons) : seules les lignes d'en-tête des sections suivantes changent alors.
--
-- Positions : START et END sont des fractions de la longueur de fast_lane (abscisse curviligne geometry.Line, la
-- même que D12 et les zones DRS). Les fractions sont arrondies à 6 décimales et VALUE à 3 décimales AVANT tout
-- calcul de chevauchement : les valeurs comparées sont exactement celles qui seront écrites puis relues.
local ini = require('src/core/ini_io')
local hints = require('src/core/hints_io')

local M = {}

M.FRACTION_DECIMALS = 6 -- décimales de START et END (≈ 5 mm sur 5 km)
M.VALUE_DECIMALS = 3 -- décimales de VALUE
-- Un morceau de zone plus court n'est pas gardé : simple reste numérique d'une découpe, sans effet en piste.
M.MIN_PIECE_M = 1 -- m

local TMP_PREFIX = '__WHK_HINT_EDIT_'

---Arrondi d'une fraction à FRACTION_DECIMALS (valeur identique à celle relue après écriture).
---@param f number
---@return number
function M.roundFraction(f)
  return tonumber(('%.' .. M.FRACTION_DECIMALS .. 'f'):format(f))
end

---VALUE arrondie vers le bas à VALUE_DECIMALS : une consigne arrondie n'est jamais moins prudente que le calcul.
---@param v number
---@return number
function M.floorValue(v)
  local k = 10 ^ M.VALUE_DECIMALS
  return tonumber(('%.' .. M.VALUE_DECIMALS .. 'f'):format(math.floor(v * k + 1e-9) / k))
end

---VALUE arrondie au plus proche à VALUE_DECIMALS.
---@param v number
---@return number
function M.roundValue(v)
  return tonumber(('%.' .. M.VALUE_DECIMALS .. 'f'):format(v))
end

---@class hints_edit.Entry
---@field zone hints.Zone?     -- section d'origine (nil : zone nouvelle)
---@field start number?
---@field finish number?
---@field value number?
---@field removed boolean?
---@field neutral boolean      -- START = END = 0 : neutralisée, ignorée par D12, jamais modifiée

---@class hints_edit.Editor
---@field base hints.Doc
---@field entries hints_edit.Entry[]   -- zones d'origine dans l'ordre du fichier, puis zones nouvelles

---Prépare l'édition des HINT d'un document (le document n'est jamais modifié).
---@param hd hints.Doc
---@return hints_edit.Editor
function M.load(hd)
  local entries = {}
  for _, z in ipairs(hints.zonesOf(hd, 'HINT')) do
    entries[#entries + 1] = {
      zone = z,
      start = z.start,
      finish = z.finish,
      value = z.value,
      neutral = z.start == 0 and z.finish == 0,
    }
  end
  return { base = hd, entries = entries }
end

---La zone est-elle bien formée (bornes 0–1, START < END, VALUE dans les bornes du fichier) ?
---@param e hints_edit.Entry
---@return boolean
function M.wellFormed(e)
  return e.start ~= nil
    and e.finish ~= nil
    and e.value ~= nil
    and e.start >= 0
    and e.finish <= 1
    and e.start < e.finish
    and e.value >= hints.FILE_VALUE_MIN
    and e.value <= hints.FILE_VALUE_MAX
end

---Zones actives bien formées (ni supprimées, ni neutralisées).
---@param ed hints_edit.Editor
---@return hints_edit.Entry[]
function M.active(ed)
  local out = {}
  for _, e in ipairs(ed.entries) do
    if not e.removed and not e.neutral and M.wellFormed(e) then
      out[#out + 1] = e
    end
  end
  return out
end

---Ajoute une zone nouvelle.
---@param ed hints_edit.Editor
---@param start number
---@param finish number
---@param value number
---@return hints_edit.Entry
function M.add(ed, start, finish, value)
  local e = { start = start, finish = finish, value = value, neutral = false }
  ed.entries[#ed.entries + 1] = e
  return e
end

---[a, b] privé de [c, d] : 0, 1 ou 2 morceaux (les bornes se touchent exactement aux points de coupe).
---@param a number
---@param b number
---@param c number
---@param d number
---@return {[1]:number, [2]:number}[]
function M.subtract(a, b, c, d)
  if d <= a or c >= b then
    return { { a, b } }
  end
  local out = {}
  if c > a then
    out[#out + 1] = { a, c }
  end
  if d < b then
    out[#out + 1] = { d, b }
  end
  return out
end

-- Les deux intervalles se recouvrent-ils (bornes qui se touchent : permis, comme D12) ?
local function overlaps(a, b, c, d)
  return a < d and c < b
end

---Retire de [a, b] les zones actives (sauf `except`) : morceaux libres, de longueur ≥ minLen.
---@param ed hints_edit.Editor
---@param a number
---@param b number
---@param minLen number   -- fraction
---@param except hints_edit.Entry?
---@return {[1]:number, [2]:number}[]
function M.freePieces(ed, a, b, minLen, except)
  local pieces = { { a, b } }
  for _, e in ipairs(M.active(ed)) do
    if e ~= except then
      local nextPieces = {}
      for _, pc in ipairs(pieces) do
        for _, q in ipairs(M.subtract(pc[1], pc[2], e.start, e.finish)) do
          nextPieces[#nextPieces + 1] = q
        end
      end
      pieces = nextPieces
    end
  end
  local out = {}
  for _, pc in ipairs(pieces) do
    if pc[2] - pc[1] >= minLen then
      out[#out + 1] = pc
    end
  end
  return out
end

---Pose un morceau [a, b] de valeur v, fusionné avec une zone voisine de même valeur qui le touche.
---@param ed hints_edit.Editor
---@param a number
---@param b number
---@param v number
local function place(ed, a, b, v)
  local left, right
  for _, e in ipairs(M.active(ed)) do
    if e.value == v then
      if e.finish == a then
        left = e
      elseif e.start == b then
        right = e
      end
    end
  end
  if left and right then
    left.finish = right.finish
    right.removed = true
  elseif left then
    left.finish = b
  elseif right then
    right.start = a
  else
    M.add(ed, a, b, v)
  end
end

---Peint une consigne [a, b] (fractions arrondies, 0 ≤ a < b ≤ 1) de valeur v, sans chevauchement :
---là où une zone existante recouvre [a, b], la valeur la plus basse (la plus prudente) l'emporte. Une zone plus
---basse garde sa place et la nouvelle consigne s'arrête à ses bords ; une zone plus haute est raccourcie (ou
---découpée en deux, ou retirée si rien n'en reste) là où la nouvelle consigne passe. Une zone voisine de même
---valeur qui touche la nouvelle est prolongée (fusion) au lieu d'ajouter une section.
---@param ed hints_edit.Editor
---@param a number
---@param b number
---@param v number
---@param minLen number   -- fraction : morceaux plus courts ignorés
function M.paint(ed, a, b, v, minLen)
  if b - a < minLen then
    return
  end
  -- Zones plus hautes recouvertes : raccourcies, découpées ou retirées.
  for _, e in ipairs(M.active(ed)) do
    if e.value > v and overlaps(a, b, e.start, e.finish) then
      local parts = {}
      for _, q in ipairs(M.subtract(e.start, e.finish, a, b)) do
        if q[2] - q[1] >= minLen then
          parts[#parts + 1] = q
        end
      end
      if #parts == 0 then
        e.removed = true
      else
        e.start, e.finish = parts[1][1], parts[1][2]
        if parts[2] then
          M.add(ed, parts[2][1], parts[2][2], e.value)
        end
      end
    end
  end
  -- Ce qui reste libre (hors zones plus basses ou égales) reçoit la nouvelle valeur.
  for _, pc in ipairs(M.freePieces(ed, a, b, minLen)) do
    place(ed, pc[1], pc[2], v)
  end
end

---Remplace ce qui se trouve sur [a, b] par la valeur v (éditeur : la valeur choisie l'emporte, plus haute ou
---plus basse). Les zones recouvertes sont raccourcies, découpées ou retirées ; v = nil efface seulement.
---@param ed hints_edit.Editor
---@param a number
---@param b number
---@param v number?
---@param minLen number   -- fraction : morceaux plus courts ignorés
function M.replace(ed, a, b, v, minLen)
  for _, e in ipairs(M.active(ed)) do
    if overlaps(a, b, e.start, e.finish) then
      local parts = {}
      for _, q in ipairs(M.subtract(e.start, e.finish, a, b)) do
        if q[2] - q[1] >= minLen then
          parts[#parts + 1] = q
        end
      end
      if #parts == 0 then
        e.removed = true
      else
        e.start, e.finish = parts[1][1], parts[1][2]
        if parts[2] then
          M.add(ed, parts[2][1], parts[2][2], e.value)
        end
      end
    end
  end
  if v and b - a >= minLen then
    place(ed, a, b, v)
  end
end

---Fraction (arrondie) d'une abscisse de fast_lane.
---@param line geometry.Line
---@param s number
---@return number
function M.fraction(line, s)
  return M.roundFraction(line:wrapS(s) / line.total)
end

---Intervalle d'abscisses [sFrom, sTo] (sens de marche, ligne de départ comprise) en fractions : un ou deux
---morceaux (une zone qui traverse la ligne de départ est découpée en deux, PDR §5.2).
---@param line geometry.Line
---@param sFrom number
---@param sTo number
---@return {[1]:number, [2]:number}[]
function M.fractions(line, sFrom, sTo)
  local span = math.min(line:forward(sFrom, sTo), line.total)
  local a = M.fraction(line, sFrom)
  local b = M.roundFraction(a + span / line.total)
  if b <= 1 then
    return { { a, b } }
  end
  return { { a, 1 }, { 0, M.roundFraction(b - 1) } }
end

---Peint une consigne sur un intervalle d'abscisses de fast_lane (voir paint et fractions).
---@param ed hints_edit.Editor
---@param line geometry.Line
---@param sFrom number
---@param sTo number
---@param v number
function M.paintMeters(ed, line, sFrom, sTo, v)
  local minLen = M.MIN_PIECE_M / line.total
  for _, pc in ipairs(M.fractions(line, sFrom, sTo)) do
    M.paint(ed, pc[1], pc[2], v, minLen)
  end
end

---VALUE d'une consigne qui ramène une vitesse enregistrée au profil visé : le plus petit rapport visé / enregistré
---sur la zone (aucun point au-dessus du profil si VALUE multiplie la vitesse, ce que T-04 doit confirmer), arrondi
---vers le bas, mélangé avec 1 selon l'intensité, puis borné aux valeurs de l'interface (0,80–1,10).
---@param minRatio number
---@param intensity number
---@return number value, boolean clamped   -- clamped : la borne 0,80 empêche d'atteindre le profil visé
function M.speedValue(minRatio, intensity)
  local k = math.max(0, math.min(1, intensity or 1))
  local raw = 1 - k * (1 - M.floorValue(minRatio))
  local v = M.floorValue(math.max(hints.UI_VALUE_MIN, math.min(hints.UI_VALUE_MAX, raw)))
  return v, raw < hints.UI_VALUE_MIN
end

-- Noms de section en majuscules : y a-t-il un doublon ?
local function hasDuplicates(list)
  local seen = {}
  for _, e in ipairs(list) do
    local up = e.zone.section:upper()
    if seen[up] then
      return true
    end
    seen[up] = true
  end
  return false
end

---Écrit les changements dans un nouveau document (le document de départ n'est jamais modifié). Renvoie le
---document de départ lui-même si rien n'a changé (commands.diff compare par référence).
---@param ed hints_edit.Editor
---@return hints.Doc hd, boolean changed
function M.commit(ed)
  local base = ed.base
  local doc = ini.parse(hints.write(base))
  local existing, kept, added = {}, {}, {}
  for _, e in ipairs(ed.entries) do
    if e.zone then
      existing[#existing + 1] = e
      if not e.removed then
        kept[#kept + 1] = e
      end
    elseif not e.removed then
      added[#added + 1] = e
    end
  end
  local changed = false
  -- Renumérotation nécessaire ? (suppression, trou ou doublon dans la numérotation d'origine)
  local need = hasDuplicates(existing) or #kept ~= #existing
  for k, e in ipairs(kept) do
    if e.zone.section:upper() ~= 'HINT_' .. (k - 1) then
      need = true
    end
  end
  local name = {}
  if need then
    -- Noms temporaires dans l'ordre du fichier (renameSection prend la première section du nom : les doublons
    -- sont donc renommés un à un).
    for i, e in ipairs(existing) do
      name[e] = TMP_PREFIX .. i
      ini.renameSection(doc, e.zone.section, name[e])
    end
    changed = true
  else
    for _, e in ipairs(existing) do
      name[e] = e.zone.section
    end
  end
  for _, e in ipairs(existing) do
    if e.removed then
      ini.removeSection(doc, name[e])
      changed = true
    end
  end
  local function setKey(sec, key, newV, oldV, decimals)
    if newV ~= nil and newV ~= oldV then
      ini.set(doc, sec, key, hints.fmt(newV, decimals))
      changed = true
    end
  end
  for k, e in ipairs(kept) do
    setKey(name[e], 'START', e.start, e.zone.start, M.FRACTION_DECIMALS)
    setKey(name[e], 'END', e.finish, e.zone.finish, M.FRACTION_DECIMALS)
    setKey(name[e], 'VALUE', e.value, e.zone.value, M.VALUE_DECIMALS)
    if need then
      ini.renameSection(doc, name[e], 'HINT_' .. (k - 1))
    end
  end
  for j, e in ipairs(added) do
    assert(M.wellFormed(e), 'hints_edit : zone nouvelle mal formée')
    local sec = 'HINT_' .. (#kept + j - 1)
    ini.addSection(doc, sec)
    ini.set(doc, sec, 'START', hints.fmt(e.start, M.FRACTION_DECIMALS))
    ini.set(doc, sec, 'END', hints.fmt(e.finish, M.FRACTION_DECIMALS))
    ini.set(doc, sec, 'VALUE', hints.fmt(e.value, M.VALUE_DECIMALS))
    changed = true
  end
  if not changed then
    return base, false
  end
  local out = hints.read(ini.serialize(doc))
  out.existed = base.existed
  return out, true
end

---Copie superficielle d'un bundle (les parties non modifiées restent partagées).
---@param bundle table
---@return table
function M.shallow(bundle)
  local out = {}
  for k, v in pairs(bundle) do
    out[k] = v
  end
  return out
end

return M
