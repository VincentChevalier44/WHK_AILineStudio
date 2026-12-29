-- Enregistrement d'une ligne en roulant (PDR §12). Pur : reçoit une image de l'état de la voiture à chaque frame
-- (fournie par src/game/sim.lua) et construit un document .ai. Un tour n'est proposé que s'il est valide : aucune
-- sortie (4 roues dehors), aucune coupe, aucun avertissement de limites, tour complet sans arrêt, pas d'à-coup
-- de volant. Aucune donnée de coaching : seules la position, la vitesse et les pédales sont gardées.
local edit = require('src/core/edit')
local ffi = require('ffi')
local geometry = require('src/core/geometry')
local spline = require('src/core/spline_io')

local platform = require('src/core/platform')
local M = {}
local F = spline.F

M.STEP_M = 2.5 -- m entre deux échantillons (réglage pointStep, PDR §12)
M.STOP_MS = 2.0 -- m/s : en dessous, la voiture est considérée à l'arrêt (tour invalide)
M.STEER_JOLT_PER_S = 6.0 -- unités de volant normalisé par seconde : au-delà, à-coup (tour invalide)
M.MIN_LAP_M = 500 -- m : un tour plus court n'est pas un tour (passage de ligne parasite)
M.MAX_SAMPLES = 40000 -- 100 km à 2,5 m : garde-fou mémoire
M.LAP_CLOSE_M = 30 -- m : écart maximal entre le dernier échantillon et le premier

---@class lap_record.Frame
---@field x number
---@field y number
---@field z number
---@field speed number        -- m/s
---@field gas number          -- 0–1
---@field brake number        -- 0–1
---@field steer number        -- volant normalisé −1…1
---@field lap integer         -- tours bouclés (compteur du jeu)
---@field outside integer     -- roues hors piste
---@field cuts integer        -- coupes comptées par le jeu sur ce tour
---@field valid boolean       -- tour valide selon le jeu
---@field dt number           -- s depuis la frame précédente

---@class lap_record.State
---@field phase string        -- 'wait' (attente de la ligne) | 'run' | 'done'
---@field samples table[]
---@field reasons table<string, boolean>
---@field lastLap integer?
---@field lastSteer number?
---@field dist number
---@field result table?

---Nouvel enregistrement : il commence au prochain passage de la ligne de départ.
---@param step number?
---@return lap_record.State
function M.new(step)
  if type(step)~='number' or not (step>=0.1 and step<math.huge) then step=M.STEP_M end
  return { phase = 'wait', samples = {}, reasons = {}, dist = 0, step = step }
end

local function push(rec, f)
  local s = rec.samples
  if #s >= M.MAX_SAMPLES then
    rec.reasons.tooLong = true
    return
  end
  s[#s + 1] = { x = f.x, y = f.y, z = f.z, speed = f.speed, gas = f.gas, brake = f.brake }
end

local function finite(n)
  return type(n)=='number' and n==n and math.abs(n)<math.huge
end

local function finish(rec)
  rec.phase='done'
  rec.result={valid=next(rec.reasons)==nil,reasons=rec.reasons,samples=rec.samples}
  return rec.phase
end

local function inspect(rec, f)
  -- En cours : contrôles de validité.
  if f.outside >= 4 then
    rec.reasons.off = true
  end
  if f.cuts > 0 then
    rec.reasons.cut = true
  end
  if f.valid == false then
    rec.reasons.invalid = true
  end
  if f.speed < M.STOP_MS then
    rec.reasons.stopped = true
  end
  if rec.lastSteer and f.dt and f.dt > 0 and math.abs(f.steer - rec.lastSteer) / f.dt > M.STEER_JOLT_PER_S then
    rec.reasons.jolt = true
  end
  rec.lastSteer = f.steer
end

---Traite une image. Renvoie l'état ('wait', 'run' ou 'done').
---@param rec lap_record.State
---@param f lap_record.Frame
---@return string
function M.feed(rec, f)
  if rec.phase == 'done' then
    return 'done'
  end
  if not (finite(f.x) and finite(f.y) and finite(f.z) and finite(f.lap) and finite(f.speed)
      and finite(f.gas) and finite(f.brake) and finite(f.steer) and finite(f.cuts) and finite(f.outside)
      and (f.dt == nil or (finite(f.dt) and f.dt >= 0)) and f.lap%1 == 0
      and f.speed >= 0 and f.speed <= 200 and f.gas >= 0 and f.gas <= 1 and f.brake >= 0 and f.brake <= 1) then
    rec.reasons.invalid=true
    return finish(rec)
  end
  if rec.lastLap == nil then
    rec.lastLap = f.lap
    return rec.phase
  end
  local crossed = f.lap ~= rec.lastLap
  if crossed and f.lap~=rec.lastLap+1 then
    if rec.phase=='wait' then rec.lastLap=f.lap;return rec.phase end
    rec.reasons.invalid=true
    return finish(rec)
  end
  rec.lastLap = f.lap
  if rec.phase == 'wait' then
    if crossed then
      rec.phase, rec.samples, rec.reasons, rec.dist, rec.acc, rec.prev = 'run', {}, {}, 0, 0, f
      inspect(rec, f)
      push(rec, f)
    end
    return rec.phase
  end
  inspect(rec, f)
  -- Rééchantillonnage au pas exact : interpolation entre l'image précédente et celle-ci.
  local prev = rec.prev
  local seg = math.sqrt((f.x - prev.x) ^ 2 + (f.y - prev.y) ^ 2 + (f.z - prev.z) ^ 2)
  -- Un saut dans les stands ou un retour au départ ne doit pas créer un segment artificiel.
  if not finite(seg) or seg>math.max(50,math.abs(f.speed)*math.min(f.dt or 0,1)*2+10) then
    rec.reasons.invalid=true
    return finish(rec)
  end
  if seg > 0 then
    local pos = rec.step - rec.acc
    while pos <= seg do
      if #rec.samples>=M.MAX_SAMPLES then rec.reasons.tooLong=true;return finish(rec) end
      local u = pos / seg
      push(rec, {
        x = prev.x + (f.x - prev.x) * u,
        y = prev.y + (f.y - prev.y) * u,
        z = prev.z + (f.z - prev.z) * u,
        speed = prev.speed + (f.speed - prev.speed) * u,
        gas = prev.gas + (f.gas - prev.gas) * u,
        brake = prev.brake + (f.brake - prev.brake) * u,
      })
      pos = pos + rec.step
    end
    rec.acc = seg - (pos - rec.step)
    rec.dist = rec.dist + seg
  end
  rec.prev = f
  if crossed then
    if f.lastLapValid==false then rec.reasons.invalid=true end
    if rec.dist < M.MIN_LAP_M then
      rec.reasons.short = true
    end
    local first = rec.samples[1]
    local tail = rec.samples[#rec.samples]
    local gap = math.sqrt((tail.x-first.x)^2 + (tail.y-first.y)^2 + (tail.z-first.z)^2)
    if gap < rec.step * 0.4 and #rec.samples > spline.MIN_POINTS then
      rec.samples[#rec.samples] = nil
    end
    if gap > M.LAP_CLOSE_M then
      rec.reasons.open = true
    end
    return finish(rec)
  end
  return rec.phase
end

---Construit un document .ai à partir d'un tour enregistré. Les champs dont le rôle n'est pas confirmé, et les
---marges, sont copiés du point le plus proche de la ligne de référence (jamais inventés) ; forward, radius,
---length et id sont recalculés.
---@param samples table[]
---@param ref geometry.Line   -- ligne de course courante (référence pour les champs copiés)
---@param edges table?
---@return table doc
function M.toDoc(samples, ref, edges)
  local n = #samples
  local src = ref.doc
  local doc = {}
  for k, v in pairs(src) do
    doc[k] = v
  end
  doc.n = n
  doc.points = ffi.new('whk_ai_point[?]', math.max(n, 1))
  doc.extra = ffi.new('whk_ai_extra[?]', math.max(n, 1))
  -- Un tour neuf n'a pas de grille du fichier source : elle sera reconstruite à l'enregistrement.
  doc.gridSrc, doc.gridOffset, doc.gridRaw, doc.gridRawPoints = nil, nil, nil, nil
  for i, sm in ipairs(samples) do
    local k = i - 1
    if i % 256 == 0 then platform.yield() end
    local pr = ref:project(sm.x, sm.z, nil, sm.y)
    local near = pr and (pr.t < 0.5 and pr.i or ref:wrap(pr.i + 1)) or 0
    ffi.copy(doc.extra + k, src.extra + near, spline.EXTRA_SIZE)
    local ev = doc.extra[k].v
    ev[F.speed], ev[F.gas], ev[F.brake] = sm.speed, sm.gas, sm.brake
    -- Hauteur : celle de la ligne de référence au même endroit (la position de la voiture est au-dessus du sol).
    local y = pr and select(2, ref:pointAt(pr.s)) or sm.y
    doc.points[k].x, doc.points[k].y, doc.points[k].z = sm.x, y, sm.z
  end
  if n >= 2 then
    edit.refresh(doc, ref.closed, 0, n - 1, edges)
  end
  return doc
end

---Garde seulement le passage [sFrom, sTo] du tour (virages V… à V…) : ce passage remplace celui de la ligne de
---course, raccordé aux deux bouts par le lissage de F04 (PDR §12 « Garder V… à V… seulement »).
---@param line geometry.Line   -- ligne de course courante
---@param lapDoc table
---@param sFrom number
---@param sTo number
---@param join number          -- m de raccord lissé à chaque bout
---@param edges table?
---@return table? doc, string? reasonKey
function M.mergeSpan(line, lapDoc, sFrom, sTo, join, edges)
  local redraw = require('src/core/redraw')
  local lap = geometry.line(lapDoc, line.closed)
  local iA = line:locate(line:wrapS(sFrom))
  local iB = line:locate(line:wrapS(sTo))
  if iB <= iA then
    return nil, 'ontrack.mergeOrder'
  end
  -- Tracé du tour entre les projections des deux ancres.
  local ax, ay, az = line:pos(iA)
  local bx, by, bz = line:pos(iB)
  local pa, pb = lap:project(ax, az, M.LAP_CLOSE_M, ay), lap:project(bx, bz, M.LAP_CLOSE_M, by)
  -- Deux projections inversées sur des branches voisines remplaceraient un virage par presque un tour.
  if not pa or not pb or lap.total <= 0 or line.total <= 0
      or math.abs(lap:forward(pa.s, pb.s) / lap.total - (line.s[iB] - line.s[iA]) / line.total) > 0.5 then
    return nil, 'ontrack.mergeFar'
  end
  local path = {}
  for _, i in ipairs(lap:indicesBetween(pa.s, pb.s)) do
    local x, _, z = lap:pos(i)
    path[#path + 1] = { x = x, z = z }
  end
  local nd, why = redraw.replaceSpan(line, iA, iB, path, { join = join, edges = edges })
  if not nd then
    return nil, why
  end
  -- Vitesse et pédales mesurées sur le passage (au point du tour le plus proche).
  local nl = geometry.line(nd, line.closed)
  local i0, i1 = iA + 1, iA + (nd.n - line.n) + (iB - iA - 1)
  for k = i0, i1 do
    if k % 256 == 0 then platform.yield() end
    local x, y, z = nl:pos(k)
    local pr = lap:project(x, z, nil, y)
    if pr then
      local ev = lap.doc.extra[pr.t < 0.5 and pr.i or lap:wrap(pr.i + 1)].v
      nd.extra[k].v[F.speed], nd.extra[k].v[F.gas], nd.extra[k].v[F.brake] = ev[F.speed], ev[F.gas], ev[F.brake]
    end
  end
  return nd
end

return M
