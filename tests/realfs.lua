-- Plateforme en LECTURE SEULE sur le vrai disque (Windows), pour tester l'inventaire sur tests/fixtures.
-- Aucune fonction d'écriture n'est fournie : celles de la plateforme par défaut renvoient « non disponible ».
local platform = require('src/core/platform')

local M = {}

local function q(p)
  assert(not p:find('["%%!^&|<>]'), 'realfs : caractère refusé dans un chemin')
  return '"' .. p .. '"'
end

---Dossier courant absolu.
---@return string
function M.cwd()
  local h = assert(io.popen('cd'))
  local d = h:read('*l')
  h:close()
  return d
end

local function list(p, attr)
  local h = io.popen('dir /b /a' .. attr .. ' ' .. q(p) .. ' 2>nul')
  if not h then
    return {}
  end
  local out = {}
  for line in h:lines() do
    if line ~= '' then
      out[#out + 1] = line
    end
  end
  h:close()
  return out
end

function M.install()
  platform.set({
    dirExists = function(p)
      local h = io.popen('if exist ' .. q(p .. '\\*') .. ' (echo 1) else (echo 0)')
      local r = h and h:read('*l')
      if h then
        h:close()
      end
      return r == '1'
    end,
    exists = function(p)
      local f = io.open(p, 'rb')
      if f then
        f:close()
        return true
      end
      return false
    end,
    listDir = function(p)
      local out = list(p, '')
      return out
    end,
  })
end

return M
