-- Registre des corrections F01…F13 (PDR §9, contrat docs/interfaces.md) : un module par correction,
-- src/core/fixes/fNN.lua, chargé à la demande. Une correction absente est simplement indisponible : l'interface
-- désactive le bouton avec un message, sans rien inventer.
local M = {}

---Module d'une correction (nil si absent).
---@param fixId string?
---@return table?
function M.get(fixId)
  if type(fixId) ~= 'string' or not fixId:match('^F%d%d$') then
    return nil
  end
  local ok, mod = pcall(require, 'src/core/fixes/' .. fixId:lower())
  if ok and type(mod) == 'table' and type(mod.apply) == 'function' then
    return mod
  end
  return nil
end

---La correction d'un problème est-elle disponible ?
---@param p table
---@return boolean
function M.available(p)
  return M.get(p.fixId) ~= nil
end

---Applique la correction d'un problème à une copie du bundle.
---@param p table
---@param bundle table
---@param ctx table
---@param intensity number?
---@return table? newBundle, table diffOrError
function M.apply(p, bundle, ctx, intensity)
  local mod = M.get(p.fixId)
  if not mod then
    return nil, { key = 'diag.ui.fixUnavailable' }
  end
  local ok, nb, diff = pcall(mod.apply, bundle, p, ctx, intensity or 1)
  if not ok then
    return nil, { key = 'diag.common.error', params = { message = tostring(nb) } }
  end
  if not nb then
    return nil, diff or { key = 'diag.ui.fixUnavailable' }
  end
  return nb, diff or {}
end

return M
