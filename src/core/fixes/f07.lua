-- F07 Avancer le freinage (PDR §9, problème D07) : fast_lane (speed, gas, brake), et ai_hints en repli.
-- Estimation (modèle §9.6) : le test en piste fait foi.
--
-- Vitesse : passe arrière depuis la fin du passage (where.sTo, vitesse enregistrée gardée) vers l'amont, sur la
-- vitesse nettoyée de D06 (les trous d'enregistrement ne sont pas « corrigés ») :
--   v'[k] = min(v[k], sqrt(v'[k+1]² + 2 · d_max(c) · ds))   pour chaque catégorie c du problème ;
--   F1 avec DRS (même règle que D07 : freinage dans une zone DRS ou moins de DRS_UPSTREAM_M après) : la voiture
--   arrive avec le bonus DRS, contrainte sur la fenêtre de D07 : v'[i] ≤ sqrt(v'[j]² + 2 · d_max · dist) − bonus.
-- d_max sans la tolérance ×1,05 de D07 (marge pour les arrondis float32). La courbe de freinage remonte vers
-- l'amont jusqu'à rejoindre la vitesse enregistrée : c'est le point de freinage avancé, de la distance que
-- demandent vFrom, vTo et d_max (metrics) sur toute la longueur du passage. Une vitesse n'est jamais augmentée.
--
-- Pédales (champs gas et brake, 0…1, V-03), d'après les fixtures (Brands Hatch GP, s ≈ 1 783 m) : un freinage
-- commence par une rampe de 2 à 3 points (gas 1 → 0,73 → 0,18 → 0, brake 0 → 0,15 → 0,94 → 1), puis un palier
-- (gas 0, brake 1), puis le relâchement progressif. La rampe d'origine est recopiée au nouveau début du freinage ;
-- les points entre la fin de la nouvelle rampe et le palier d'origine prennent les valeurs du palier ; à partir du
-- palier rien ne change. Si la ligne n'a pas de pédales enregistrées (brake nul partout dans le passage) ou si le
-- passage freinait déjà au premier point ralenti, gas et brake ne sont pas touchés.
--
-- Consigne de zone (« si nécessaire ») : uniquement si la courbe ne rejoint pas la vitesse enregistrée à moins de
-- REJOIN_MAX_M en amont du passage. Modifier speed laisserait alors une marche (un nouveau freinage trop tardif) :
-- fast_lane n'est pas touché et une consigne HINT est posée sur [début ralenti, fin du passage], VALUE = plus petit
-- rapport v' / v (voir hints_edit.speedValue). Dans ce cas D07, qui ne lit que speed, signale toujours le passage.
-- Hors de ce cas, aucune consigne n'est ajoutée : la réduction compterait deux fois (si VALUE multiplie la vitesse).
local spline = require('src/core/spline_io')
local speed = require('src/core/speed_model')
local drs = require('src/core/drs_io')
local d06 = require('src/core/diagnostics/d06')
local d07 = require('src/core/diagnostics/d07')
local d12 = require('src/core/diagnostics/d12')
local f06 = require('src/core/fixes/f06')
local platform = require('src/core/platform')
local hedit = require('src/core/fixes/hints_edit')

local M = {}
local F = spline.F

-- Même borne que la prolongation de fenêtre de F06 (PDR §9) : distance en amont du passage où la nouvelle courbe
-- de freinage doit avoir rejoint la vitesse enregistrée.
M.REJOIN_MAX_M = 140 -- m
M.REDUCE_EPS_MS = 1e-3 -- m/s, en dessous un point n'est pas ralenti
M.YIELD_EVERY = 2000 -- itérations entre deux points de reprise

-- Le point i suit-il une zone DRS (dans la zone ou à moins de d07.DRS_UPSTREAM_M après) ? Règle de D07.
local function afterDrs(line, zones, i)
  local s = line.s[i]
  for _, z in ipairs(zones) do
    if drs.contains(z, s / line.total) or line:forward(z.finish * line.total, s) <= d07.DRS_UPSTREAM_M then
      return true
    end
  end
  return false
end

---Profil de freinage visé sur idx (passe arrière, voir l'en-tête). Renvoie les vitesses par position.
---@param line geometry.Line
---@param idx integer[]
---@param v ffi.cdata*        -- vitesses nettoyées
---@param cats string[]
---@param zones table[]       -- zones DRS du contexte
---@return number[]
function M.target(line, idx, v, cats, zones, calib)
  local pos = {}
  for k, i in ipairs(idx) do
    pos[i] = k
  end
  local vt = {}
  for k, i in ipairs(idx) do
    vt[k] = v[i]
  end
  local f1, bonus = false, 0
  for _, c in ipairs(cats) do
    if c == 'f1' and #zones > 0 then
      f1, bonus = true, speed.params('f1').drsBonusKmh / 3.6
    end
  end
  for k = #idx - 1, 1, -1 do
    local i = idx[k]
    local ds = line:dist(i, idx[k + 1])
    local lim = vt[k]
    for _, c in ipairs(cats) do
      lim = math.min(lim, math.sqrt(vt[k + 1] * vt[k + 1] + 2 * speed.params(c, calib).dMax * ds))
    end
    if f1 and bonus > 0 and afterDrs(line, zones, i) then
      local j, dist = d06.window(line, i, d07.WINDOW_M)
      if dist > 1e-6 then
        local vj = pos[j] and pos[j] > k and vt[pos[j]] or v[j]
        lim = math.min(lim, math.sqrt(vj * vj + 2 * speed.params('f1', calib).dMax * dist) - bonus)
      end
    end
    vt[k] = math.max(0, lim)
    if k % M.YIELD_EVERY == 0 then
      platform.yield()
    end
  end
  return vt
end

-- Pédales : rampe d'origine recopiée au nouveau début du freinage, palier jusqu'au palier d'origine (en-tête).
local function movePedals(doc, idx, kFirst, k)
  local e = doc.extra
  local o
  for q = kFirst, #idx do
    if e[idx[q]].v[F.brake] > 0 then
      o = q
      break
    end
  end
  if not o or o == kFirst then
    return nil
  end
  local peak = 0
  for q = o, #idx do
    peak = math.max(peak, e[idx[q]].v[F.brake])
  end
  if peak <= 0 then
    return nil
  end
  local plateau = o
  while e[idx[plateau]].v[F.brake] < peak do
    plateau = plateau + 1
  end
  local ramp = {}
  for q = o, plateau - 1 do
    ramp[#ramp + 1] = { e[idx[q]].v[F.gas], e[idx[q]].v[F.brake] }
  end
  local gasP, brakeP = e[idx[plateau]].v[F.gas], e[idx[plateau]].v[F.brake]
  local new = {}
  for q = kFirst, plateau - 1 do
    local r = ramp[q - kFirst + 1]
    new[q] = r and { r[1], r[2] } or { gasP, brakeP }
  end
  for q = kFirst, plateau - 1 do
    local ev = e[idx[q]].v
    ev[F.gas] = ev[F.gas] + k * (new[q][1] - ev[F.gas])
    ev[F.brake] = ev[F.brake] + k * (new[q][2] - ev[F.brake])
  end
  return o, plateau
end

---Applique F07 (contrat docs/interfaces.md).
---@param bundle table
---@param p table        -- problème D07
---@param ctx table
---@param intensity number?
---@return table? newBundle, table diffOrError
function M.apply(bundle, p, ctx, intensity)
  local line = ctx.fast
  if not bundle.fast or not line or line.total <= 0 then
    return nil, { key = 'fix.F07.noFast' }
  end
  local cats = f06.categories(p)
  if not cats or not p.where then
    return nil, { key = 'fix.F07.nothing' }
  end
  local v = d06.cleanSpeeds(line)
  if not v then
    return nil, { key = 'fix.F07.noSpeed' }
  end
  local k = math.max(0, math.min(1, intensity or 1))
  local sStart = line:wrapS(p.where.sFrom - M.REJOIN_MAX_M)
  local idx = f06.span(line, sStart, p.where.sTo, 0)
  if #idx < 3 then
    return nil, { key = 'fix.F07.nothing' }
  end
  local vt = M.target(line, idx, v, cats, ctx.drs or {}, ctx.calib)
  local kFirst, kLast, minRatio = nil, nil, 1
  for q = 1, #idx do
    local i = idx[q]
    -- Plage ralentie mesurée sur la vitesse nettoyée (un pic ou un trou d'enregistrement ne l'étend pas) ;
    -- l'écriture plus bas ne baisse que les points dont la vitesse brute dépasse la cible.
    if vt[q] < v[i] - M.REDUCE_EPS_MS then
      kFirst = kFirst or q
      kLast = q
      minRatio = math.min(minRatio, vt[q] / v[i])
    end
  end
  if not kFirst then
    return nil, { key = 'fix.F07.nothing' }
  end
  -- Rejoint ? Aucune fenêtre de D07 partant en amont de la plage ne doit atteindre un point ralenti.
  local maxSeg = 0
  for q = 1, kFirst - 1 do
    maxSeg = math.max(maxSeg, line:dist(idx[q], idx[q + 1]))
  end
  local rejoined = kFirst > 1 and line:forward(line.s[idx[1]], line.s[idx[kFirst]]) >= d07.WINDOW_M + maxSeg
  local sA = line.s[idx[kFirst]]
  if not rejoined then
    -- Repli : consigne de zone seule (voir l'en-tête).
    if #d12.check({ hints = bundle.hints }, { fast = line }) > 0 then
      return nil, { key = 'fix.F07.hintsInvalid' }
    end
    local value, clamped = hedit.speedValue(minRatio, k)
    if value >= 1 then
      return nil, { key = 'fix.F07.nothing' }
    end
    local ed = hedit.load(bundle.hints)
    hedit.paintMeters(ed, line, sA, p.where.sTo, value)
    local hd, changed = hedit.commit(ed)
    if not changed then
      -- Une consigne existante plus basse couvre déjà toute la zone.
      return nil, { key = 'fix.F07.covered' }
    end
    local out = hedit.shallow(bundle)
    out.hints = hd
    return out,
      {
        files = { 'ai_hints' },
        sFrom = sA,
        sTo = p.where.sTo,
        geometryChanged = false,
        pointCountChanged = false,
        value = value,
        clamped = clamped,
        hintOnly = true,
      }
  end
  local doc = spline.clone(bundle.fast)
  local e = doc.extra
  for q = kFirst, kLast do
    local ev = e[idx[q]].v
    if vt[q] < ev[F.speed] - M.REDUCE_EPS_MS then
      ev[F.speed] = ev[F.speed] + k * (vt[q] - ev[F.speed])
    end
  end
  local onset, plateau = movePedals(doc, idx, kFirst, k)
  local lastTouched = plateau and math.max(kLast, plateau - 1) or kLast
  local out = hedit.shallow(bundle)
  out.fast = doc
  return out,
    {
      files = { 'fast_lane' },
      sFrom = sA,
      sTo = line.s[idx[lastTouched]],
      geometryChanged = false,
      pointCountChanged = false,
      -- Avance du début du freinage (m) : du premier point ralenti au début du freinage d'origine.
      shift = onset and line:forward(sA, line.s[idx[onset]]) or nil,
    }
end

return M
