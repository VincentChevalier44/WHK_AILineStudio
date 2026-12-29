-- D11 Boxes < places de grille (PDR §8, gravité « info », sans correction).
-- Boxes : nœuds AC_PIT_n (V-05) si connus, sinon « pitboxes » déclaré dans ui_track.json ; places : nœuds
-- AC_START_n. Une donnée inconnue n'est jamais remplacée par une valeur fabriquée : le contrôle est « non évalué ».
local M = {}

---Contrôle D11.
---@param _ table  -- bundle (non utilisé : le contrôle porte sur le modèle du circuit)
---@param ctx table
---@return table[]?, table?
function M.check(_, ctx)
  local game = ctx.game or {}
  if type(game.starts) ~= 'table' then
    return nil, { key = 'diag.D11.skip.unknown' }
  end
  local boxes, source
  if type(game.pits) == 'table' then
    boxes, source = #game.pits, 'nodes'
  else
    local declared = tonumber(game.pitboxesDeclared)
    if declared and declared == declared and declared >= 0 and declared ~= math.huge then
      boxes, source = math.floor(declared), 'declared'
    end
  end
  if not boxes then
    return nil, { key = 'diag.D11.skip.noBoxes' }
  end
  if require('src/core/garage_capacity').safetyIndex(game.pits) then boxes=boxes-1 end
  local starts = #game.starts
  if boxes >= starts then
    return {}
  end
  return {
    {
      severity = 'info',
      file = 'pit_lane',
      where = { sFrom = 0, sTo = 0, line = 'pit' },
      metrics = { boxes = boxes, starts = starts, source = source },
      fixId = nil,
      safe = false,
      title = { key = 'diag.D11.title', params = {} },
      detail = {
        key = source == 'declared' and 'diag.D11.detail.declared' or 'diag.D11.detail',
        params = { boxes = boxes, starts = starts },
      },
    },
  }
end

return M
