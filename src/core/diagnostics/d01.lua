-- D01 Ligne bouclée (PDR §8) : fast_lane doit se refermer sur elle-même.
-- Règle : distance 3D du dernier point au premier > GAP_MAX_M → grave, correction F01 (sûre).
-- Mesuré sur les fixtures (tests/test_diag_geom.lua) : lignes Kunos 1,50–1,73 m (un pas normal),
-- mod fn_donington 4,91 m (sous le seuil, aucun problème).
-- D03 et D04 ignorent le segment de fermeture quand D01 se déclenche (une seule cause, un seul problème).
local M = {}

M.REPAIR_MAX_M = 100 -- m, au-delà le raccord ne peut pas être proposé
M.GAP_MAX_M = 5.0 -- m, écart maximal entre le dernier et le premier point (PDR §8)

---Écart 3D entre le dernier et le premier point.
---@param line geometry.Line
---@return number  -- m
function M.gap(line)
  return line:dist(line.n - 1, 0)
end

---La ligne est-elle ouverte au sens de D01 ?
---@param line geometry.Line
---@return boolean
function M.isOpen(line)
  return line.closed == false or M.gap(line) > M.GAP_MAX_M
end

---@param bundle table
---@param ctx table
---@return table[]?, table?
function M.check(bundle, ctx)
  local line = ctx.fast
  if not bundle.fast or not line then
    return nil, { key = 'diag.common.noFast' }
  end
  if not line.closed then return {} end
  local gap = M.gap(line)
  if gap <= M.GAP_MAX_M then
    return {}
  end
  return {
    {
      severity = 'grave',
      file = 'fast_lane',
      where = { sFrom = line.s[line.n - 1], sTo = line.total },
      metrics = { gap = gap },
      fixId = gap <= M.REPAIR_MAX_M and 'F01' or nil,
      safe = gap <= M.REPAIR_MAX_M,
      title = { key = 'diag.D01.title', params = { gap = gap } },
      detail = { key = 'diag.D01.detail', params = { gap = gap } },
    },
  }
end

return M
