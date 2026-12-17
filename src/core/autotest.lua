-- Auto-test en jeu (PDR §22-8) : préparation des copies de ligne pour les vérifications observées par
-- l'utilisateur (T-02, T-10) et liste des vérifications dont dépend l'app. Les copies vont dans
-- <tracé>/ai/WHK_AILineStudio/autotest/ (jamais un fichier en jeu) ; l'utilisateur dit ensuite si l'IA a bien
-- roulé, et le résultat est gardé par selftest.record.
local atomic = require('src/core/atomic')
local backup = require('src/core/backup')
local edit = require('src/core/edit')
local geometry = require('src/core/geometry')
local grid = require('src/core/grid')
local paths = require('src/core/paths')
local platform = require('src/core/platform')
local spline = require('src/core/spline_io')

local M = {}

M.DIR = 'autotest'
M.SHIFT_M = 2 -- m : décalage latéral de la copie de T-10 (visible à l'œil depuis la voiture)

-- Vérifications proposées dans l'écran Auto-test, dans l'ordre. kind : 'auto' (l'app exécute et juge),
-- 'load' (l'app charge une copie sur l'IA n° 1, l'utilisateur observe), 'restart' (relance de session),
-- 'observe' (l'utilisateur fait l'action décrite et dit ce qu'il a vu). needs : vérifications préalables.
M.CHECKS = {
  { id = 'T-01', kind = 'auto' },
  { id = 'T-10', kind = 'load', needs = { 'T-01' } },
  { id = 'T-02', kind = 'load', needs = { 'T-01', 'T-10' } },
  { id = 'T-11', kind = 'restart' },
  { id = 'T-15', kind = 'observe' },
  { id = 'T-16', kind = 'observe' },
}

---Dossier des copies d'auto-test d'un tracé.
---@param layoutDir string
---@return string
function M.dir(layoutDir)
  return paths.join(paths.join(paths.join(layoutDir, 'ai'), backup.DIR), M.DIR)
end

-- Copie décalée latéralement de shift m (forward, radius et longueurs recalculés).
local function shifted(doc, shift)
  local c = spline.clone(doc)
  local line = geometry.line(doc, true)
  for i = 0, c.n - 1 do
    local nx, nz = line:leftNormal(i)
    c.points[i].x = c.points[i].x + nx * shift
    c.points[i].z = c.points[i].z + nz * shift
  end
  edit.refresh(c, true, 0, c.n - 1, nil)
  return c
end

---Écrit la copie de test : 't10' = ligne décalée (grille reconstruite exactement, variante imbriquée seulement) ;
---'t02' = ligne telle quelle sans grille (hasGrid = 0). Écriture atomique relue.
---@param layoutDir string
---@param doc table        -- fast_lane d'origine
---@param kind 't10'|'t02'
---@return string? path, table? err   -- err = { key, params }
function M.writeCopy(layoutDir, doc, kind)
  local c
  if kind == 't10' then
    c = shifted(doc, M.SHIFT_M)
    if not (doc.grid and doc.grid.variant == 'nested') then
      return nil, { key = 'autotest.err.noGrid' }
    end
    local raw = grid.build(c)
    if not raw then
      return nil, { key = 'autotest.err.noGrid' }
    end
    spline.setGrid(c, raw)
  else
    c = spline.clone(doc)
    c.hasGrid, c.grid, c.gridSrc, c.gridOffset, c.gridRaw, c.gridRawPoints = 0, nil, nil, nil, nil, nil
  end
  local data, e = spline.write(c)
  if not data then
    return nil, { key = 'autotest.err.write', params = { message = tostring(e and (e.message or e.code)) } }
  end
  local dir = M.dir(layoutDir)
  local path = paths.join(dir, kind .. '_fast_lane.ai')
  paths.assertInside(layoutDir, path)
  for _, d in ipairs({ paths.join(paths.join(layoutDir, 'ai'), backup.DIR), dir }) do
    if not platform.dirExists(d) then
      local ok, ce = platform.createDir(d)
      if not ok then
        return nil, { key = 'autotest.err.write', params = { message = tostring(ce) } }
      end
    end
  end
  local ok, we = atomic.write(layoutDir, path, data, function(back)
    return back == data and spline.read(back) ~= nil, 'contenu relu différent'
  end)
  if not ok then
    return nil, { key = 'autotest.err.write', params = { message = tostring(we) } }
  end
  return path
end

---Préalables manquants d'une vérification.
---@param check table
---@param passed fun(id:string):boolean
---@return string[]
function M.missing(check, passed)
  local out = {}
  for _, id in ipairs(check.needs or {}) do
    if not passed(id) then
      out[#out + 1] = id
    end
  end
  return out
end

return M
