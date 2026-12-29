-- F21 Ramener les bords élargis (problème D21, 22/12/2026) : sur TOUS les passages signalés par D21 (un clic au
-- lieu d'un par passage : 18 passages sur la copie Spa WHK), le côté concerné est ramené au plus large du bord
-- d'origine et du vrai bord mesuré (hors dégagement asphalté). Jamais d'élargissement : un point déjà dans cette
-- limite garde sa valeur. Seuls ces côtés de ces points changent ; tout le reste du fichier est identique. Jamais
-- sûre : à vérifier par le test en piste.
local spline = require('src/core/spline_io')
local platform = require('src/core/platform')
local d21 = require('src/core/diagnostics/d21')
local hedit = require('src/core/fixes/hints_edit')

local M = {}
local F = spline.F

M.CHANGE_EPS_M = 1e-4 -- m, en dessous un bord n'est pas modifié

---@param bundle table
---@param p table   -- problème D21 (metrics.side, metrics.i1, metrics.i2)
---@param ctx table
---@param intensity number?
---@return table? newBundle
---@return table diffOrError
function M.apply(bundle, p, ctx, intensity)
  local line = ctx.fast
  if not bundle.fast or not line then
    return nil, { key = 'fix.F15.noFast' }
  end
  local rs = ctx.realEdges
  if not rs or rs.state == 'loading' then
    return nil, { key = 'fix.F15.loading' }
  end
  local re = rs.state == 'ready' and rs.result
  local origin = d21.reference(ctx)
  if not re or not re.usable or not origin or origin == line then
    return nil, rs.err or { key = 'fix.F15.unavailable' }
  end
  if not p then
    return nil, { key = 'fix.F15.nothing' }
  end
  local allowed = d21.allowed(line, origin, re)
  if not allowed then
    return nil, { key = 'fix.F15.unavailable' }
  end
  local k = math.max(0, math.min(1, intensity or 1))
  if k == 0 then return nil, { key = 'fix.F15.nothing' } end
  local n = line.n
  local doc, first, last
  local count = 0
  for _, r in ipairs(d21.passages(line, allowed)) do
    local side = r.side
    local field = side == 1 and F.sideLeft or F.sideRight
    local i, steps = r.i1, 0
    while true do
      local a = allowed[i][side]
      local v0 = bundle.fast.extra[i].v[field]
      if a and v0 == v0 and v0 - a > M.CHANGE_EPS_M then
        doc = doc or spline.clone(bundle.fast)
        doc.extra[i].v[field] = v0 + k * (a - v0)
        -- Premier et dernier point changés dans l'ordre du tour.
        first = first and math.min(first, i) or i
        last = last and math.max(last, i) or i
      end
      if i == r.i2 then
        break
      end
      i = (i + 1) % n
      steps = steps + 1
      if steps > n then
        break
      end
      if steps % 4096 == 0 then
        platform.yield()
      end
    end
    count = count + 1
  end
  if not doc then
    return nil, { key = 'fix.F15.nothing' }
  end
  local out = hedit.shallow(bundle)
  out.fast = doc
  return out,
    {
      files = { 'fast_lane' },
      sFrom = line.s[first],
      sTo = line.s[last],
      geometryChanged = false,
      pointCountChanged = false,
      passages = count,
    }
end

return M
