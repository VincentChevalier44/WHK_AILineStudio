-- F09 Raccorder les stands (PDR §9) : corrige D09, extrémité de pit_lane trop loin de fast_lane.
--
-- Algorithme (extrémité visée par problem.metrics.endpoint : 'entry' = premier point, 'exit' = dernier) :
--   1. cible = projection horizontale de l'extrémité sur fast_lane (geometry.project), puis point 3D de fast_lane à
--      cette abscisse (pointAt) : x, y et z de l'extrémité sont amenés sur la ligne de course. La hauteur suit aussi,
--      pour que l'extrémité ne flotte pas au-dessus ou au-dessous de la ligne qu'elle rejoint (écart observé ≤ 7 cm).
--   2. décalage D = intensité × (cible − extrémité) ;
--   3. chaque point de pit_lane à une distance d < d09.JOIN_M de l'extrémité (abscisse de la ligne d'origine) est
--      déplacé de D × atténuation(d) (cosinus : 1 à l'extrémité, 0 à JOIN_M, pente nulle aux deux bouts : aucune
--      cassure à la limite de la fenêtre, et le cap de l'extrémité est gardé).
-- Contrôle final : si le raccord crée une cassure (variation de cap au-delà du seuil de D04, absente de la ligne
-- d'origine), la correction est refusée plutôt que livrée.
-- Le nombre de points ne change pas : speed, gas, brake et tous les champs extra (rôle non confirmé ou non) restent
-- ceux du point d'origine. point.length et id sont recalculés (edit.refresh) ; forward et radius valent 0 dans
-- pit_lane (V-03) et y restent. Les bords de piste (ctx.edges, propres à fast_lane) ne sont jamais appliqués ici.
local spline = require('src/core/spline_io')
local geometry = require('src/core/geometry')
local edit = require('src/core/edit')
local d09 = require('src/core/diagnostics/d09')
local d04 = require('src/core/diagnostics/d04')

local M = {}

-- Longueur ajustée à l'extrémité : celle de D09 (PDR §9 : 30 m), partagée pour rester cohérente avec le contrôle.
M.JOIN_M = d09.JOIN_M -- m

-- Vue géométrique d'un document : celle du contexte si elle décrit bien ce document, sinon une vue neuve.
local function lineOf(view, doc, closed)
  if view and view.doc == doc then
    return view
  end
  return geometry.line(doc, closed)
end

---Applique F09 à une copie du bundle.
---@param bundle table      -- { fast, pit, hints } ; jamais modifié
---@param problem table     -- problème D09 (metrics.endpoint = 'entry' | 'exit')
---@param ctx table?        -- contexte du diagnostic (vues fast/pit réutilisées si elles correspondent)
---@param intensity number? -- 0–1 (défaut 1) : part du décalage appliquée
---@return table? newBundle, table diffOrReason
function M.apply(bundle, problem, ctx, intensity)
  if not bundle or not bundle.pit then
    return nil, { key = 'fix.F09.noPit' }
  end
  if not bundle.fast then
    return nil, { key = 'fix.F09.noFast' }
  end
  local endpoint = problem and problem.metrics and problem.metrics.endpoint
  if endpoint ~= 'entry' and endpoint ~= 'exit' then
    return nil, { key = 'fix.F09.badProblem' }
  end
  intensity = math.max(0, math.min(1, tonumber(intensity) or 1))
  ctx = ctx or {}
  local pit = lineOf(ctx.pit, bundle.pit, false)
  local fast = lineOf(ctx.fast, bundle.fast, true)
  local n = pit.n
  local length = pit.s[n - 1]
  -- Les deux fenêtres ne doivent pas se toucher : sinon l'autre extrémité bougerait aussi.
  if length < 2 * M.JOIN_M then
    return nil, { key = 'fix.F09.tooShort', params = { len = length, min = 2 * M.JOIN_M } }
  end

  local iEnd = endpoint == 'entry' and 0 or n - 1
  local ex, ey, ez = pit:pos(iEnd)
  local pr = fast:project(ex, ez)
  local tx, ty, tz = fast:pointAt(pr.s)
  local dx, dy, dz = (tx - ex) * intensity, (ty - ey) * intensity, (tz - ez) * intensity

  local doc = spline.clone(bundle.pit)
  local p = doc.points
  local i0, i1 = nil, nil
  for i = 0, n - 1 do
    local d = endpoint == 'entry' and pit.s[i] or (length - pit.s[i])
    if d < M.JOIN_M then
      local w = edit.falloff(d, M.JOIN_M)
      local pt = p[i]
      pt.x, pt.y, pt.z = pt.x + dx * w, pt.y + dy * w, pt.z + dz * w
      i0 = i0 or i
      i1 = i
    end
  end
  -- Pas de bords (pit_lane n'en a pas) : seuls length et id sont recalculés.
  edit.refresh(doc, false, i0, i1, nil)

  -- Contrôle final « sans cassure » : un écart trop grand pour JOIN_M donnerait un coup de volant. Refus si un point
  -- de la fenêtre (± 1) dépasse le seuil de cassure de D04 alors que la ligne d'origine ne le dépassait pas.
  local after = geometry.line(doc, false)
  for i = math.max(1, i0 - 1), math.min(n - 2, i1 + 1) do
    local hb, ha = math.abs(after:headingChange(i)), math.abs(pit:headingChange(i))
    if hb > math.max(ha, d04.HEADING_MAX_RAD) then
      return nil, { key = 'fix.F09.kink', params = { gap = pr.dist, len = M.JOIN_M } }
    end
  end

  local out = {}
  for k, v in pairs(bundle) do
    out[k] = v
  end
  out.pit = doc
  return out,
    {
      files = { 'pit_lane' },
      sFrom = pit.s[i0],
      sTo = pit.s[i1],
      geometryChanged = true,
      pointCountChanged = false,
    }
end

return M
