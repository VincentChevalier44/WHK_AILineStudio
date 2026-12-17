-- Mesure hors jeu (PDR §3, §22-4) : temps et mémoire pour lire, analyser et réécrire une grande ligne.
-- Usage : luajit tests/bench/memory.lua <fast_lane.ai> (lecture seule : rien n'est écrit sur disque).
package.path = './?.lua;' .. package.path
local spline = require('src/core/spline_io')
local geometry = require('src/core/geometry')
local diagnostics = require('src/core/diagnostics')
local grid = require('src/core/grid')

local path = assert(arg[1], 'chemin du fichier .ai')
local f = assert(io.open(path, 'rb'))
local data = f:read('*a')
f:close()
collectgarbage('collect')
local m0 = collectgarbage('count')
local t0 = os.clock()
local doc = assert(spline.read(data))
local tRead = os.clock() - t0
collectgarbage('collect')
local m1 = collectgarbage('count')
t0 = os.clock()
local line = geometry.line(doc, true)
local tLine = os.clock() - t0
t0 = os.clock()
local ctx = diagnostics.context({ fast = doc }, {}, {})
local res = diagnostics.run({ fast = doc }, ctx, {})
local tDiag = os.clock() - t0
t0 = os.clock()
local out = assert(spline.write(doc))
local tWrite = os.clock() - t0
local tGrid = 0
if doc.grid and doc.grid.variant == 'nested' then
  t0 = os.clock()
  grid.build(doc)
  tGrid = os.clock() - t0
end
collectgarbage('collect')
local m2 = collectgarbage('count')
print(('fichier %.1f Mo, %d points, longueur %.0f m'):format(#data / 1e6, doc.n, line.total))
print(
  ('lecture %.2f s · géométrie %.2f s · diagnostic %.2f s (%d problèmes) · écriture %.2f s · grille %.2f s'):format(
    tRead,
    tLine,
    tDiag,
    #res.problems,
    tWrite,
    tGrid
  )
)
print(
  ('tas Lua : document %.1f Mo, après analyse %.1f Mo (hors octets du fichier) ; identique : %s'):format(
    (m1 - m0) / 1024,
    (m2 - m0) / 1024,
    tostring(out == data)
  )
)
