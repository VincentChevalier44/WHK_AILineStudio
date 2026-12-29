-- Identité de l'app (manifestes, journal, page À propos).
local M = {}

M.NAME = 'WHK AI LineStudio'
M.ID = 'WHK_AILineStudio'
M.VERSION = 'Beta 1.0.0'
M.PUBLISHER = 'WHK Racing'

local number = M.VERSION:match('(%d+%.%d+%.%d+)$')

function M.label(t)
  return t('app.version', { version = number })
end

return M
