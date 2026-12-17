-- Opérations de l'éditeur des stands (PDR §11) sur pit_lane.ai. Pur : les fonctions qui modifient travaillent
-- sur une copie fournie par l'appelant. Seul le champ speed (m/s, V-03) est écrit ; gaz et frein sont gardés.
local corner = require('src/core/corner_ops')
local d13 = require('src/core/diagnostics/d13')
local spline = require('src/core/spline_io')

local M = {}
local F = spline.F
local KMH = 3.6 -- (km/h) / (m/s)

M.TARGET_BELOW_KMH = 2 -- km/h : vitesse visée par défaut = limite − 2 (PDR §11)
M.TARGET_RANGE_KMH = 15 -- km/h : la vitesse visée va de limite − 15 à la limite
M.GATE_RADIUS_M = 30 -- m : atténuation du déplacement d'une entrée / sortie
M.BOX_MAX_DIST_M = 40 -- m : un box plus loin que cela de la voie n'est pas rattaché

---Limite de vitesse des stands (km/h) et si elle a été lue en jeu (V-08) ; sinon la valeur par défaut de D13.
---@param game table?
---@return number kmh, boolean known
function M.limit(game)
  game = game or {}
  local v = tonumber(game.pitSpeedKmh)
  if v and v > 0 and game.pitSpeedKnown == true then
    return v, true
  end
  return d13.DEFAULT_LIMIT_KMH, false
end

---Vitesse visée par défaut (km/h) et bornes du réglage.
---@param limitKmh number
---@return number default, number min, number max
function M.targetRange(limitKmh)
  return limitKmh - M.TARGET_BELOW_KMH, limitKmh - M.TARGET_RANGE_KMH, limitKmh
end

---Zone limitée : celle réglée par l'utilisateur, sinon l'estimation de D13 (marquée estimated).
---@param pit geometry.Line
---@param fast geometry.Line?
---@param given {sFrom:number, sTo:number}?
---@return {sFrom:number, sTo:number, estimated:boolean}?
function M.zone(pit, fast, given)
  if not pit or pit.n < 2 then
    return nil
  end
  local last = pit.s[pit.n - 1]
  if type(given) == 'table' and type(given.sFrom) == 'number' and type(given.sTo) == 'number' then
    local a, b = math.max(0, given.sFrom), math.min(last, given.sTo)
    if b > a then
      return { sFrom = a, sTo = b, estimated = false }
    end
  end
  if not fast then
    return nil
  end
  local z = d13.estimateZone(pit, fast)
  if not z then
    return nil
  end
  return { sFrom = z.sFrom, sTo = z.sTo, estimated = true }
end

---Applique la vitesse visée dans la zone limitée et une décélération avant l'entrée : sur brakeM mètres, la
---vitesse est plafonnée par une rampe linéaire (de la vitesse lue en début de rampe à la vitesse visée). Une
---vitesse déjà plus basse n'est jamais relevée hors de la zone. Dans la zone, la vitesse vaut la cible.
---@param doc table             -- copie de pit_lane à modifier
---@param pit geometry.Line     -- vue AVANT modification
---@param zone {sFrom:number, sTo:number}
---@param targetKmh number
---@param brakeM number
---@return integer changed      -- nombre de points modifiés
function M.applySpeed(doc, pit, zone, targetKmh, brakeM)
  local target = targetKmh / KMH
  local src = pit.doc.extra
  local rampFrom = math.max(0, zone.sFrom - brakeM)
  local v0 = pit:extraAt(rampFrom, F.speed)
  local changed = 0
  for i = 0, pit.n - 1 do
    local s = pit.s[i]
    local v = src[i].v[F.speed]
    local nv = v
    if s >= zone.sFrom and s <= zone.sTo then
      nv = target
    elseif s >= rampFrom and s < zone.sFrom and zone.sFrom > rampFrom then
      local u = (s - rampFrom) / (zone.sFrom - rampFrom)
      local cap = v0 + (target - v0) * u
      nv = math.min(v, math.max(target, cap))
    end
    if nv ~= v then
      doc.extra[i].v[F.speed] = nv
      changed = changed + 1
    end
  end
  return changed
end

---Temps perdu estimé dans la voie (s) : temps sur pit_lane d'après son champ speed, moins le temps sur
---fast_lane entre les projections de l'entrée et de la sortie. nil si l'une des deux projections manque.
---@param pit geometry.Line
---@param fast geometry.Line
---@return number?
function M.timeLost(pit, fast)
  if not pit or not fast or pit.n < 2 then
    return nil
  end
  local pitTime = corner.lapTime(pit)
  local x0, _, z0 = pit:pos(0)
  local x1, _, z1 = pit:pos(pit.n - 1)
  local a, b = fast:project(x0, z0), fast:project(x1, z1)
  if not a or not b then
    return nil
  end
  local lap, cum = corner.lapTime(fast)
  local function at(pr)
    local i2 = math.min(fast.n - 1, pr.i + 1)
    return cum[pr.i] + (cum[i2] - cum[pr.i]) * pr.t
  end
  local ta, tb = at(a), at(b)
  local fastTime = tb - ta
  if fastTime < 0 then
    fastTime = fastTime + lap -- la voie franchit la ligne de départ
  end
  return pitTime - fastTime
end

---Boxes rattachés à la voie : position, abscisse sur pit_lane, écart médian entre boxes voisins.
---@param pit geometry.Line
---@param pits table[]?          -- game.pits
---@return {x:number, z:number, s:number, index:integer}[] boxes, number? spacing
function M.boxes(pit, pits)
  local out = {}
  if not pit or type(pits) ~= 'table' then
    return out, nil
  end
  for i, p in ipairs(pits) do
    local x, z = p.x or p[1], p.z or p[3]
    if type(x) == 'number' and type(z) == 'number' then
      local pr = pit:project(x, z)
      if pr and pr.dist <= M.BOX_MAX_DIST_M then
        out[#out + 1] = { x = x, z = z, s = pr.s, index = i }
      end
    end
  end
  table.sort(out, function(a, b)
    return a.s < b.s
  end)
  local gaps = {}
  for k = 2, #out do
    gaps[#gaps + 1] = out[k].s - out[k - 1].s
  end
  table.sort(gaps)
  return out, gaps[1] and gaps[math.floor(#gaps / 2) + 1] or nil
end

return M
