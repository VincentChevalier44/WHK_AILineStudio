-- Auto-test en jeu (PDR §22-8) : préparation des copies de ligne pour les vérifications observées par
-- l'utilisateur (T-02, T-10) et liste des vérifications dont dépend l'app. Les copies vont dans
-- <tracé>/ai/WHK_AILineStudio/autotest/ (jamais un fichier en jeu) ; l'utilisateur dit ensuite si l'IA a bien
-- roulé, et le résultat est gardé par selftest.record.
local edit = require('src/core/edit')
local geometry = require('src/core/geometry')
local grid = require('src/core/grid')
local platform = require('src/core/platform')
local testFiles = require('src/core/test_files')
local spline = require('src/core/spline_io')

local M = {}

M.DIR = 'autotest'
M.SHIFT_M = 2 -- m : décalage latéral de la copie de T-10 (visible à l'œil depuis la voiture)

-- Vérifications proposées dans l'écran Auto-test, dans l'ordre. kind : 'auto' (l'app exécute et juge),
-- 'load' (l'app charge une copie sur l’IA choisie, l'utilisateur observe), 'restart' (relance de session),
-- 'observe' (l'utilisateur fait l'action décrite et dit ce qu'il a vu). needs : vérifications préalables.
M.CHECKS = {
  { id = 'T-01', kind = 'auto' },
  { id = 'T-10', kind = 'load', needs = { 'T-01' } },
  { id = 'T-02', kind = 'load', needs = { 'T-01', 'T-10' } },
  { id = 'T-11', kind = 'restart' },
  { id = 'T-15', kind = 'observe' },
  { id = 'T-16', kind = 'observe' },
}

-- Copie décalée latéralement de shift m (forward, radius et longueurs recalculés).
local function shifted(doc, shift)
  local c = spline.clone(doc)
  local line = geometry.line(doc, true)
  local F=spline.F
  local delta={}
  local maxShift=0
  for i=0,c.n-1 do
    local v=c.extra[i].v
    local l,r=v[F.sideLeft],v[F.sideRight]
    delta[i]=(l>0 and r>0 and l<=20 and r<=20) and math.min(shift,math.max(0,l-1.2)) or 0
  end
  -- Préserver les deux extrémités d'une course en ligne. Ne jamais emprunter
  -- un voisin à l'autre bout du parcours pour borner le décalage.
  if not line.closed then delta[0], delta[c.n - 1] = 0, 0 end
  for _,dir in ipairs({1,-1,1,-1}) do
    for j=0,c.n-1 do
      local i = dir == 1 and j or c.n - 1 - j
      if line.closed or j > 0 then
        local prev = line:wrap(i - dir)
        delta[i] = math.min(delta[i], delta[prev] + 0.12 * line:dist(i, prev))
      end
    end
  end
  for i = 0, c.n - 1 do
    if i % 2048 == 2047 then platform.yield() end
    local offset=delta[i]
    maxShift=math.max(maxShift,offset)
    local v=c.extra[i].v
    v[F.sideLeft],v[F.sideRight]=v[F.sideLeft]-offset,v[F.sideRight]+offset
    local nx, nz = line:leftNormal(i)
    c.points[i].x = c.points[i].x + nx * offset
    c.points[i].z = c.points[i].z + nz * offset
  end
  if maxShift<0.5 then return nil end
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
    if not c then return nil,{key='autotest.shift'} end
    local raw = grid.build(c)
    if not raw then
      return nil, { key = 'autotest.err.noGrid' }
    end
    spline.setGrid(c, raw)
  else
    c = spline.clone(doc)
    spline.clearGrid(c)
  end
  local data, e = spline.write(c)
  if not data then
    return nil, { key = 'autotest.err.write', params = { message = tostring(e and (e.message or e.code)) } }
  end
  local files, err = testFiles.write(layoutDir, M.DIR, data)
  if not files then return nil, err end
  return files.fast, nil, c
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
