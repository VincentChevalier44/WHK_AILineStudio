-- F06 Vitesses réalistes (PDR §9, problème D06) : consigne de zone dans ai_hints.ini. Estimation : le test en
-- piste fait foi (§9.6).
--
-- Profil visé : passe avant puis passe arrière du modèle de vitesse (§9.6) sur la fenêtre du problème prolongée
-- de EXTEND_M, à partir de la vitesse enregistrée nettoyée de D06 (d06.cleanSpeeds : les trous d'enregistrement
-- que D06 ignore ne sont pas « corrigés »).
--   passe avant   : v'[k] = min(v[k], sqrt(v'[k−1]² + 2 · a_long · ds)), v'[premier] = v[premier] ;
--   passe arrière : v'[k] = min(v'[k], sqrt(v'[k+1]² + 2 · d_max · ds)).
-- a_long et d_max sont ceux de la catégorie la plus contraignante parmi les catégories du problème (le plus petit),
-- sans la tolérance ×1,10 de D06 : la marge absorbe les arrondis.
--
-- Choix de VALUE : la zone couvre les points où le profil visé est sous la vitesse enregistrée (du premier au
-- dernier, dans la fenêtre). VALUE est le plus petit rapport v' / v de la zone, arrondi vers le bas à 3 décimales :
-- si le jeu multiplie la vitesse par VALUE (portée non confirmée, T-04), aucun point de la zone ne reste au-dessus
-- du profil visé. Ce rapport est atteint en fin d'accélération ; en début de zone la consigne ralentit donc un peu
-- plus que nécessaire, ce qui est le côté prudent. Intensité k : VALUE = 1 − k · (1 − rapport). VALUE est ensuite
-- bornée à 0,80–1,10 (PDR §5.2) ; si la borne 0,80 empêche d'atteindre le profil, diff.clamped le signale.
-- La consigne ne chevauche jamais une autre zone (hints_edit.paint : la valeur la plus basse l'emporte).
--
-- Écart connu (contrat) : D06 ne lit que le champ speed de fast_lane, pas ai_hints. Relancé après F06, il signale
-- donc toujours le passage. Le PDR (§9) limite F06 à ai_hints ; abaisser aussi speed compterait la réduction deux
-- fois si VALUE multiplie la vitesse. À trancher : D06 tenant compte des consignes, ou F06 modifiant speed.
local speed = require('src/core/speed_model')
local d06 = require('src/core/diagnostics/d06')
local d12 = require('src/core/diagnostics/d12')
local platform = require('src/core/platform')
local hedit = require('src/core/fixes/hints_edit')

local M = {}

M.EXTEND_M = 140 -- m, prolongation de la fenêtre au-delà de la fin du passage (PDR §9)
M.REDUCE_RATIO_EPS = 1e-4 -- sans unité : un point dont le rapport v' / v dépasse 1 − ε n'est pas ralenti
M.YIELD_EVERY = 2000 -- itérations entre deux points de reprise

---Catégories du problème connues du modèle (repli : la catégorie de metrics), ou nil.
---@param p table
---@return string[]?
function M.categories(p)
  local out = {}
  for _, c in ipairs(p.cats or { p.metrics and p.metrics.cat }) do
    if speed.CATS[c] then
      out[#out + 1] = c
    end
  end
  return #out > 0 and out or nil
end

---Indices de la fenêtre [sFrom, sTo + extra] dans le sens de marche (tour entier au plus).
---@param line geometry.Line
---@param sFrom number
---@param sTo number
---@param extra number
---@return integer[]
function M.span(line, sFrom, sTo, extra)
  local len = line:forward(sFrom, sTo) + extra
  if len >= line.total then
    local i0 = line:locate(sFrom)
    local all = {}
    for j = 0, line.n - 1 do
      all[#all + 1] = (i0 + j) % line.n
    end
    return all
  end
  return line:indicesBetween(sFrom, line:wrapS(sFrom + len))
end

---Profil visé sur une suite d'indices (passe avant puis arrière, voir l'en-tête).
---@param line geometry.Line
---@param idx integer[]
---@param v ffi.cdata*   -- vitesses nettoyées (m/s)
---@param aLong number   -- m/s²
---@param dMax number    -- m/s²
---@return number[]      -- vitesse visée par position dans idx (m/s)
function M.target(line, idx, v, aLong, dMax)
  local vt = { v[idx[1]] }
  for k = 2, #idx do
    local ds = line:dist(idx[k - 1], idx[k])
    vt[k] = math.min(v[idx[k]], math.sqrt(vt[k - 1] * vt[k - 1] + 2 * aLong * ds))
    if k % M.YIELD_EVERY == 0 then
      platform.yield()
    end
  end
  for k = #idx - 1, 1, -1 do
    local ds = line:dist(idx[k], idx[k + 1])
    vt[k] = math.min(vt[k], math.sqrt(vt[k + 1] * vt[k + 1] + 2 * dMax * ds))
  end
  return vt
end

---Applique F06 (contrat docs/interfaces.md).
---@param bundle table
---@param p table        -- problème D06
---@param ctx table
---@param intensity number?
---@return table? newBundle, table diffOrError
function M.apply(bundle, p, ctx, intensity)
  local line = ctx.fast
  if not bundle.fast or not line or line.total <= 0 then
    return nil, { key = 'fix.F06.noFast' }
  end
  local cats = M.categories(p)
  if not cats or not p.where then
    return nil, { key = 'fix.F06.nothing' }
  end
  -- Les consignes existantes doivent être cohérentes (D12) pour poser une zone sans chevauchement.
  if #d12.check({ hints = bundle.hints }, { fast = line }) > 0 then
    return nil, { key = 'fix.F06.hintsInvalid' }
  end
  local v = d06.cleanSpeeds(line)
  if not v then
    return nil, { key = 'fix.F06.noSpeed' }
  end
  local aLong, dMax = math.huge, math.huge
  for _, c in ipairs(cats) do
    aLong = math.min(aLong, speed.params(c, ctx and ctx.calib).aLong)
    dMax = math.min(dMax, speed.params(c, ctx and ctx.calib).dMax)
  end
  local idx = M.span(line, p.where.sFrom, p.where.sTo, M.EXTEND_M)
  if #idx < 2 then
    return nil, { key = 'fix.F06.nothing' }
  end
  local vt = M.target(line, idx, v, aLong, dMax)
  local first, last, minRatio = nil, nil, 1
  for k = 1, #idx do
    local r = vt[k] / v[idx[k]]
    if r < 1 - M.REDUCE_RATIO_EPS then
      first = first or k
      last = k
      minRatio = math.min(minRatio, r)
    end
  end
  if not first then
    return nil, { key = 'fix.F06.nothing' }
  end
  local value, clamped = hedit.speedValue(minRatio, intensity)
  if value >= 1 then
    return nil, { key = 'fix.F06.nothing' }
  end
  local sA, sB = line.s[idx[first]], line.s[idx[last]]
  local ed = hedit.load(bundle.hints)
  hedit.paintMeters(ed, line, sA, sB, value)
  local hd, changed = hedit.commit(ed)
  if not changed then
    -- Une consigne existante plus basse couvre déjà toute la zone.
    return nil, { key = 'fix.F06.covered' }
  end
  local out = hedit.shallow(bundle)
  out.hints = hd
  return out,
    {
      files = { 'ai_hints' },
      sFrom = sA,
      sTo = sB,
      geometryChanged = false,
      pointCountChanged = false,
      value = value,
      clamped = clamped,
      -- Le profil visé n'a pas rejoint la vitesse enregistrée avant la fin de la fenêtre (+ EXTEND_M).
      rejoined = last < #idx,
    }
end

return M
