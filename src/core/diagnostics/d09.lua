-- D09 Raccord stands (PDR §8) : les extrémités de pit_lane doivent rejoindre fast_lane.
-- Le premier point de pit_lane (entrée) et le dernier (sortie) sont projetés sur fast_lane ; l'écart est la
-- distance horizontale (plan XZ) au point projeté. La fenêtre signalée est celle que F09 ajuste.
local M = {}

M.GAP_MAX_M = 1.0 -- m, écart toléré entre une extrémité de pit_lane et fast_lane
M.JOIN_M = 30 -- m, longueur de pit_lane ajustée par F09 à chaque extrémité (PDR §9)

---Contrôle D09.
---@param bundle table
---@param ctx table
---@return table[]?, table?
function M.check(bundle, ctx)
  local pit, fast = ctx.pit, ctx.fast
  if not pit or not bundle.pit then
    return nil, { key = 'diag.common.noPit' }
  end
  if not fast or not bundle.fast then
    return nil, { key = 'diag.common.noFast' }
  end
  local length = pit.s[pit.n - 1]
  local ends = {
    { endpoint = 'entry', i = 0, sFrom = 0, sTo = math.min(M.JOIN_M, length) },
    { endpoint = 'exit', i = pit.n - 1, sFrom = math.max(0, length - M.JOIN_M), sTo = length },
  }
  local out = {}
  for _, e in ipairs(ends) do
    local x, _, z = pit:pos(e.i)
    local pr = fast:project(x, z)
    if pr.dist > M.GAP_MAX_M then
      out[#out + 1] = {
        uid = 'D09:pit_lane:' .. e.endpoint,
        severity = 'review',
        file = 'pit_lane',
        where = { sFrom = e.sFrom, sTo = e.sTo, line = 'pit' },
        metrics = { gap = pr.dist, endpoint = e.endpoint, fastS = pr.s },
        fixId = 'F09',
        safe = true,
        title = { key = 'diag.D09.title', params = {} },
        detail = { key = 'diag.D09.detail.' .. e.endpoint, params = { gap = pr.dist, max = M.GAP_MAX_M } },
      }
    end
  end
  return out
end

return M
