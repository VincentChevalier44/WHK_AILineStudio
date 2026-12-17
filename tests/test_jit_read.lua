-- Endurance de spline_io.read sous ramasse-miettes agressif : reproduit le défaut du compilateur LuaJIT contourné dans
-- spline_io (sans le contournement, le processus plantait 3 fois sur 4). Le test lance un processus séparé pour qu'un
-- plantage soit vu comme un échec et n'arrête pas la suite.
local t = require('tests/lib')

local SCRIPT = [[
package.path = './?.lua;' .. package.path
collectgarbage('setpause', 10); collectgarbage('setstepmul', 1000)
local spline = require('src/core/spline_io')
local synth = require('tests/synth')
local FAST, PIT = synth.ai({ n = 120, grid = 'nested' }), synth.ai({ n = 80, radius = 50 })
local function load2()
  local f = assert(spline.read(FAST)); local p = assert(spline.read(PIT))
  assert(f.points[0].x == f.points[0].x and p.n == 80)
  return { f, p }
end
local keep = load2()
for _ = 1, 400 do local w = load2() end
assert(keep[1].n == 120)
io.write('ok')
]]

return function(test)
  test('read en boucle, GC agressif, processus séparé (5 lancements)', function()
    -- Interpréteur : l'indice le plus bas de arg (« luajit -e … run.lua » met le code de -e en arg[-1]).
    local exe, i = 'luajit', -1
    while arg and arg[i] do
      exe, i = arg[i], i - 1
    end
    local path = os.tmpname()
    local f = assert(io.open(path, 'wb'))
    f:write(SCRIPT)
    f:close()
    for i = 1, 5 do
      -- cmd.exe retire la première paire de guillemets : la commande entière est entourée d'une paire de plus.
      local cmd = ('"%s" "%s" 2>&1'):format(exe, path)
      if package.config:sub(1, 1) == '\\' then
        cmd = '"' .. cmd .. '"'
      end
      local p = assert(io.popen(cmd))
      local out = p:read('*a')
      p:close()
      t.eq(out, 'ok', 'lancement ' .. i)
    end
    os.remove(path)
  end)
end
