-- Opérations par virage de l'éditeur (PDR §10.3) et profils du tour (§10.4). Pur : chaque fonction qui modifie
-- travaille sur un document déjà copié par l'appelant (spline.clone) et ne touche que la fenêtre du virage.
-- Champs utilisés (V-03 confirmés) : speed (m/s), gas et brake (0–1), positions ; les autres sont gardés.
local binio = require('src/core/binio')
local edit = require('src/core/edit')
local ffi = require('ffi')
local spline = require('src/core/spline_io')

local M = {}
local F = spline.F

M.BRAKE_ON = 0.05 -- seuil de frein (0–1) qui marque le début du freinage
M.BRAKE_SEARCH_M = 600 -- m : recherche du début du freinage en amont de la corde
M.BRAKE_STEP_M = 5 -- m : pas du stepper « point de freinage »
M.BRAKE_SHIFT_SHARE = 0.6 -- part maximale de la zone de freinage dont on peut déplacer le point
M.PLACEMENT_MAX_M = 1.2 -- m : placement à la corde, ± (PDR §10.3)
M.SMOOTH_MARGIN_M = 15 -- m : marge de « Lisser ce virage » de part et d'autre (fenêtre de F04)
M.MIN_SPEED_MS = 1 -- m/s : plancher pour le calcul des temps (vitesses nulles = défauts d'enregistrement)
M.PROFILE_SAMPLES = 600 -- échantillons des courbes du profil

-- Indice du point le plus proche d'une abscisse.
local function nearest(line, s)
  local i, t = line:locate(s)
  if t > 0.5 then
    i = line:wrap(i + 1)
  end
  return i
end

---Vitesses et freinage d'un virage, lus dans la ligne.
---@param line geometry.Line
---@param turn geometry.Turn
---@param reference geometry.Line?   -- ligne sur laquelle le virage a été détecté
---@return {vEntry:number, vApex:number, vExit:number, brakeS:number?, brakeDist:number?}
function M.info(line, turn, reference)
  -- Après rééchantillonnage, le numéro du point de corde n'a de sens que sur la
  -- ligne courante. Sur l'origine, utiliser sa fraction de parcours et son indice local.
  if reference and reference ~= line and reference.total > 0 then
    local q = line.total / reference.total
    local apex = turn.sApex * q
    turn = {sStart=turn.sStart*q, sEnd=turn.sEnd*q, sApex=apex, apex=line:locate(apex)}
  end
  local out = {
    vEntry = line:extraAt(turn.sStart, F.speed),
    vApex = line:extraAt(turn.sApex, F.speed),
    vExit = line:extraAt(turn.sEnd, F.speed),
  }
  out.brakeS = M.brakeStart(line, turn)
  if out.brakeS then
    out.brakeDist = line:forward(out.brakeS, turn.sApex)
  end
  return out
end

---Début du freinage avant la corde : premier point de la suite continue de points freinés (brake > seuil) qui
---précède la corde, cherchée sur BRAKE_SEARCH_M en amont. nil si le virage se prend sans freiner.
---@param line geometry.Line
---@param turn geometry.Turn
---@return number?
function M.brakeStart(line, turn)
  local e = line.doc.extra
  local i = line:wrap(turn.apex)
  local walked, found, first = 0, false, nil
  local steps = 0
  while walked < M.BRAKE_SEARCH_M and steps < line.n do
    local b = e[i].v[F.brake]
    if b > M.BRAKE_ON then
      found, first = true, i
    elseif found then
      break
    end
    local j = line:wrap(i - 1)
    if not line.closed and j >= i then
      break
    end
    walked = walked + line:dist(j, i)
    i = j
    steps = steps + 1
  end
  return first and line.s[first] or nil
end

---Déplace le point de freinage d'un virage de d mètres (d > 0 : plus tard, d < 0 : plus tôt).
---La zone [début du freinage, corde] est étirée ou comprimée (speed, gas, brake) ; avant le nouveau début,
---la vitesse et les pédales restent celles d'avant le freinage. La corde et la suite du tour ne bougent pas.
---@param doc table        -- copie à modifier
---@param line geometry.Line  -- vue du document AVANT modification (valeurs lues ici)
---@param turn geometry.Turn
---@param d number
---@return boolean ok, string? reasonKey
function M.shiftBrake(doc, line, turn, d)
  local b = M.brakeStart(line, turn)
  if not b then
    return false, 'editor.corner.noBrake'
  end
  local len = line:forward(b, turn.sApex)
  if len <= 0 or math.abs(d) > len * M.BRAKE_SHIFT_SHARE then
    return false, 'editor.corner.brakeLimit'
  end
  -- Valeurs « avant freinage » : celles du point qui précède le premier point freiné (lues telles quelles).
  local ib = nearest(line, b)
  local ev0 = line.doc.extra[line:wrap(ib - 1)].v
  local pre = { ev0[F.speed], ev0[F.gas], ev0[F.brake] }
  local fields = { F.speed, F.gas, F.brake }
  local nb = b + d -- nouveau début
  local from = math.min(b, nb)
  local fromW = line:wrapS(from)
  local idx = line:indicesBetween(fromW, line:wrapS(turn.sApex))
  local vals = {}
  for k, i in ipairs(idx) do
    local s = line.s[i]
    local u = line:forward(fromW, s) -- distance depuis le début de la fenêtre
    local fromNb = u - (nb - from)
    local row = {}
    if fromNb < 0 then
      row = pre
    else
      -- s' = b + (s − nb) × (corde − b) / (corde − nb)
      local src = line:wrapS(b + fromNb * len / (len - d))
      for j, f in ipairs(fields) do
        row[j] = line:extraAt(src, f)
      end
    end
    vals[k] = row
  end
  for k, i in ipairs(idx) do
    local ev = doc.extra[i].v
    for j, f in ipairs(fields) do
      ev[f] = vals[k][j]
    end
  end
  return true
end

---Placement latéral de la corde par rapport à la ligne d'origine (m, > 0 vers l'intérieur du virage).
---@param line geometry.Line     -- ligne courante
---@param origin geometry.Line   -- ligne d'origine
---@param turn geometry.Turn
---@return number
function M.placement(line, origin, turn)
  local x, y, z = line:pos(turn.apex)
  local pr = origin:project(x, z, nil, y)
  if not pr then
    return 0
  end
  return pr.lateral * turn.dir
end

---Décale le virage latéralement (atténuation en cosinus de l'entrée et de la sortie vers la corde), pour amener
---la corde de delta mètres vers l'intérieur (delta > 0) ou l'extérieur. Recalcule les champs dérivés.
---@param doc table
---@param line geometry.Line   -- vue AVANT modification
---@param turn geometry.Turn
---@param delta number
---@param edges table?
---@return integer i0, integer i1
function M.shiftCorner(doc, line, turn, delta, edges)
  local idx = line:indicesBetween(turn.sStart, turn.sEnd)
  local before = line:forward(turn.sStart, turn.sApex)
  local after = line:forward(turn.sApex, turn.sEnd)
  for _, i in ipairs(idx) do
    local s = line.s[i]
    local w
    if line:forward(turn.sStart, s) <= before then
      w = edit.falloff(line:forward(s, turn.sApex), before)
    else
      w = edit.falloff(line:forward(turn.sApex, s), after)
    end
    if w > 0 then
      edit.shiftLateral(doc, line, i, delta * w * turn.dir)
    end
  end
  edit.refresh(doc, line.closed, idx[1], idx[#idx], edges)
  return idx[1], idx[#idx]
end

---Lisse un virage (fenêtre ± SMOOTH_MARGIN_M, extrémités figées).
---@param doc table
---@param line geometry.Line
---@param turn geometry.Turn
---@param edges table?
function M.smoothCorner(doc, line, turn, edges)
  local idx = edit.window(line, turn.sStart, turn.sEnd, M.SMOOTH_MARGIN_M)
  edit.smooth(doc, line.closed, idx, 1, nil, nil, edges)
end

---Revient à l'origine sur la fenêtre d'un virage : octets des points et de l'extra recopiés de l'origine.
---Refusé si le nombre de points a changé (la correspondance point à point n'existe plus).
---@param doc table
---@param origin table   -- document d'origine
---@param line geometry.Line
---@param turn geometry.Turn
---@return boolean ok, string? reasonKey
function M.revertCorner(doc, origin, line, turn)
  if not origin or origin.n ~= doc.n then
    return false, 'editor.corner.revertCount'
  end
  local idx = edit.window(line, turn.sStart, turn.sEnd, M.SMOOTH_MARGIN_M)
  for _, i in ipairs(idx) do
    ffi.copy(doc.points + i, origin.points + i, spline.POINT_SIZE)
    ffi.copy(doc.extra + i, origin.extra + i, spline.EXTRA_SIZE)
  end
  -- Les longueurs en aval dépendent des points recopiés. Si toutes les positions sont redevenues celles de
  -- l'origine, on reprend ses longueurs telles quelles (un recalcul en flottant 32 bits ne les redonnerait pas
  -- exactement) : le fichier redevient identique octet pour octet.
  local same = true
  for i = 0, doc.n - 1 do
    local a, o = doc.points[i], origin.points[i]
    if a.x ~= o.x or a.y ~= o.y or a.z ~= o.z then
      same = false
      break
    end
  end
  if same then
    ffi.copy(doc.points, origin.points, doc.n * spline.POINT_SIZE)
  else
    edit.refreshLength(doc, (idx[#idx] < idx[1]) and 0 or idx[1])
  end
  return true
end

---Le virage diffère-t-il de l'origine (positions ou vitesses) ?
---@param doc table
---@param origin table
---@param line geometry.Line
---@param turn geometry.Turn
---@return boolean
function M.modified(doc, origin, line, turn)
  if not origin or doc == origin then
    return false
  end
  if origin.n ~= doc.n then
    return true
  end
  local idx = edit.window(line, turn.sStart, turn.sEnd, M.SMOOTH_MARGIN_M)
  for _, i in ipairs(idx) do
    if not binio.memeq(doc.points + i, origin.points + i, 12) then
      return true
    end
    if not binio.memeq(doc.extra + i, origin.extra + i, spline.EXTRA_SIZE) then
      return true
    end
  end
  return false
end

---Temps au tour estimé d'après le champ speed (s) et temps cumulé par point (tableau double[n]).
---@param line geometry.Line
---@return number total, ffi.cdata* cumul
function M.lapTime(line,cleaned)
  local e = line.doc.extra
  local n = line.n
  local function value(i) return cleaned and cleaned[i] or e[i].v[F.speed] end
  local cum = ffi.new('double[?]', n)
  local t = 0
  for i = 1, n - 1 do
    local v = math.max(M.MIN_SPEED_MS, (value(i-1) + value(i)) / 2)
    t = t + line:segLen(i - 1) / v
    cum[i] = t
  end
  if line.closed then
    local v = math.max(M.MIN_SPEED_MS, (value(n-1) + value(0)) / 2)
    t = t + line:segLen(n - 1) / v
  end
  return t, cum
end

-- Même hypothèse d'accélération constante que pour la durée du segment entier.
-- Le dernier segment d'un circuit se termine au temps du tour, pas au dernier point.
function M.segmentTime(line, lap, cum, i, f, cleaned)
  local finish = i+1 < line.n and cum[i+1] or lap
  if f<=0 then return cum[i] end
  if f>=1 then return finish end
  local j = line:wrap(i+1)
  local a = cleaned and cleaned[i] or line.doc.extra[i].v[F.speed]
  local b = cleaned and cleaned[j] or line.doc.extra[j].v[F.speed]
  if a~=b and a>=0 and b>=0 and a+b>=2*M.MIN_SPEED_MS then
    local v = math.sqrt((1-f)*a*a + f*b*b)
    f = f*(a+b)/(a+v)
  end
  return cum[i] + (finish-cum[i])*f
end

-- Mesure la même portion des deux lignes, du freinage le plus en amont
-- à la sortie du virage. Des abscisses absolues ne sont pas comparables
-- quand la longueur change ou si le freinage précède la ligne de départ.
local function portionTime(line, lap, cum, start, span)
  if line.total<=0 or span<=0 then return 0 end
  local a,b = start*line.total, (start+span)*line.total
  local ta = M.segmentTime(line,lap,cum,line:locate(a))
  local tb = M.segmentTime(line,lap,cum,line:locate(b))
  if line.closed then
    return tb-ta+(math.floor(start+span)-math.floor(start))*lap
  end
  return tb-ta
end

function M.compareTurn(cur, orig, turn, lapC, cumC, lapO, cumO)
  local ic,io = M.info(cur,turn), M.info(orig,turn,cur)
  local delta = 0
  if cur.total>0 and orig.total>0 then
    local entry = cur:forward(turn.sStart,turn.sApex) / cur.total
    local before = math.max(ic.brakeDist and ic.brakeDist/cur.total or entry,
      io.brakeDist and io.brakeDist/orig.total or entry)
    local after = cur:forward(turn.sApex,turn.sEnd) / cur.total
    local start = turn.sApex/cur.total-before
    delta = portionTime(cur,lapC,cumC,start,before+after) - portionTime(orig,lapO,cumO,start,before+after)
  end
  return {name=turn.name, brakeO=io.brakeDist, brakeC=ic.brakeDist,
    apexO=io.vApex, apexC=ic.vApex, gain=delta}
end

---Courbes du profil (PROFILE_SAMPLES points répartis sur le tour, en fraction) : vitesse, gaz, frein, temps
---cumulé. L'origine est échantillonnée à la même fraction du tour (les deux lignes n'ont pas forcément la même
---longueur).
---@param line geometry.Line
---@return {frac:number[], speed:number[], gas:number[], brake:number[], time:number[], total:number, lap:number}
function M.profile(line)
  local k = M.PROFILE_SAMPLES
  local cleaned, seam
  if line.closed then
    local _
    cleaned,_,seam=require('src/core/diagnostics/d06').cleanSpeeds(line)
  end
  line.seamArtifact=seam
  local lap, cum = M.lapTime(line,cleaned)
  local out = { left={},right={},closed=line.closed,frac = {}, speed = {}, gas = {}, brake = {},
    time = {}, total = line.total, lap = lap, cleanSpeed=cleaned,seam=seam }
  for j = 0, k - 1 do
    local f = j / (k - 1)
    local s = math.min(line.total, f * line.total)
    local i, t = line:locate(s)
    out.frac[j + 1] = f
    out.left[j+1]=line:extraAt(s,F.sideLeft)
    out.right[j+1]=line:extraAt(s,F.sideRight)
    out.speed[j + 1] = cleaned and (cleaned[i] + (cleaned[line:wrap(i+1)]-cleaned[i])*t) or line:extraAt(s, F.speed)
    out.gas[j + 1] = line:extraAt(s, F.gas)
    out.brake[j + 1] = line:extraAt(s, F.brake)

    if j == k - 1 then
      out.time[j + 1] = lap
    else
      out.time[j + 1] = M.segmentTime(line,lap,cum,i,t,cleaned)
    end
  end
  return out
end

M.nearest = nearest

return M
