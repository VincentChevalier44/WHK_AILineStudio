-- F12 Réparer les consignes (PDR §5.2, §9, problème D12) : sections HINT_n seulement (V-04, PDR §22-3). Les autres
-- sections (BRAKEHINT, DANGER, MAXSPEED) et les HINT non concernées restent identiques octet pour octet
-- (hints_edit : seules les clés changées sont réécrites).
--
-- Zone fautive (une zone) :
--   START, END ou VALUE absent ou illisible : zone supprimée (aucune valeur n'est inventée) ;
--   VALUE hors 0,5–1,2 : ramenée à la borne la plus proche ;
--   START ou END hors 0–1 : bornés à 0–1 (bornage du PDR §9 ; une valeur au-delà de 1 n'est pas lue comme un tour
--   suivant, faute de preuve) ;
--   START > END après bornage (zone qui traverse la ligne de départ) : découpée en [START, 1] et [0, END]
--   (START = 1,2 et END = 0,1 gardent donc [0, 0,1] au lieu d'être supprimées) ;
--   zone vide après réparation (START = END) : supprimée.
-- Les morceaux réparés cèdent la place aux zones bien formées qu'ils recouvriraient (celles-ci, déjà lues telles
-- quelles par le jeu, ne sont pas modifiées) : la réparation ne crée aucun chevauchement.
-- Chevauchement de deux zones : même VALUE → fusion en une zone (union) ; sinon la plus basse (la plus prudente)
-- garde son étendue et l'autre est raccourcie, découpée en deux ou supprimée si rien n'en reste.
-- Les sections neutralisées (START = END = 0, ignorées par D12) ne sont jamais touchées. L'intensité ne s'applique
-- pas (réparation de structure).
local hints = require('src/core/hints_io')
local hedit = require('src/core/fixes/hints_edit')

local M = {}

-- Sans fast_lane (longueur inconnue), plus petit morceau gardé : une unité de la 6e décimale.
M.MIN_PIECE_FRACTION = 1e-6 -- fraction du tour

local function clamp(v, lo, hi)
  return math.max(lo, math.min(hi, v))
end

-- Entrée d'origine correspondant à une section du problème (nom et valeurs identiques ; doublons compris).
local function find(ed, section, match)
  for _, e in ipairs(ed.entries) do
    if e.zone and not e.neutral and not e.removed and e.zone.section == section and match(e) then
      return e
    end
  end
  return nil
end

-- Répare une zone fautive (voir l'en-tête). Renvoie les fractions touchées.
local function repairZone(ed, e, minLen)
  local s, f, v = e.start, e.finish, e.value
  if s == nil or f == nil or v == nil then
    e.removed = true
    return
  end
  local value = clamp(v, hints.FILE_VALUE_MIN, hints.FILE_VALUE_MAX)
  local raw = {}
  local a, b = clamp(s, 0, 1), clamp(f, 0, 1)
  if a > b then
    raw = { { a, 1 }, { 0, b } }
  elseif a < b then
    raw = { { a, b } }
  end
  -- e n'est pas bien formée : il n'est pas compté parmi les zones actives qui délimitent les morceaux.
  e.removed = true
  local pieces = {}
  for _, pc in ipairs(raw) do
    for _, q in ipairs(hedit.freePieces(ed, pc[1], pc[2], minLen)) do
      pieces[#pieces + 1] = q
    end
  end
  if #pieces == 0 then
    return
  end
  e.removed = nil
  e.start, e.finish, e.value = pieces[1][1], pieces[1][2], value
  for j = 2, #pieces do
    hedit.add(ed, pieces[j][1], pieces[j][2], value)
  end
end

-- Résout le chevauchement de deux zones bien formées (voir l'en-tête).
local function repairOverlap(ed, a, z, minLen)
  if a.value == z.value then
    a.start, a.finish = math.min(a.start, z.start), math.max(a.finish, z.finish)
    z.removed = true
    return
  end
  local hi, lo = a, z
  if a.value < z.value then
    hi, lo = z, a
  end
  local parts = {}
  for _, q in ipairs(hedit.subtract(hi.start, hi.finish, lo.start, lo.finish)) do
    if q[2] - q[1] >= minLen then
      parts[#parts + 1] = q
    end
  end
  if #parts == 0 then
    hi.removed = true
    return
  end
  hi.start, hi.finish = parts[1][1], parts[1][2]
  if parts[2] then
    hedit.add(ed, parts[2][1], parts[2][2], hi.value)
  end
end

---Applique F12 (contrat docs/interfaces.md).
---@param bundle table
---@param p table        -- problème D12
---@param ctx table
---@return table? newBundle, table diffOrError
function M.apply(bundle, p, ctx)
  if type(bundle.hints) ~= 'table' then
    return nil, { key = 'fix.F12.notFound' }
  end
  local m = p.metrics or {}
  local total = ctx.fast and ctx.fast.total or nil
  local minLen = total and total > 0 and hedit.MIN_PIECE_M / total or M.MIN_PIECE_FRACTION
  local ed = hedit.load(bundle.hints)
  local faults = m.faults or {}
  local touched
  if faults[1] == 'overlap' then
    local z = find(ed, m.other, function(e)
      return hedit.wellFormed(e) and e.start == m.start
    end)
    local a = z
      and find(ed, m.section, function(e)
        return e ~= z and hedit.wellFormed(e) and e.start < z.finish and z.start < e.finish
      end)
    if not a or not z then
      return nil, { key = 'fix.F12.notFound' }
    end
    touched = { math.min(a.start, z.start), math.max(a.finish, z.finish) }
    repairOverlap(ed, a, z, minLen)
  else
    local e = find(ed, m.section, function(c)
      return c.start == m.start and c.finish == m.finish and c.value == m.value and not hedit.wellFormed(c)
    end)
    if not e then
      return nil, { key = 'fix.F12.notFound' }
    end
    touched = { clamp(e.start or 0, 0, 1), clamp(e.finish or e.start or 0, 0, 1) }
    repairZone(ed, e, minLen)
  end
  local hd, changed = hedit.commit(ed)
  if not changed then
    return nil, { key = 'fix.F12.nothing' }
  end
  local out = hedit.shallow(bundle)
  out.hints = hd
  -- Abscisses touchées sur fast_lane (sFrom > sTo : zone qui traverse la ligne de départ) ; 0 sans fast_lane.
  local k = total or 0
  return out,
    {
      files = { 'ai_hints' },
      sFrom = touched[1] * k,
      sTo = touched[2] * k,
      geometryChanged = false,
      pointCountChanged = false,
    }
end

return M
