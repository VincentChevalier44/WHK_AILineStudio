-- Accès à la simulation (src/game/sim.lua) avec un « ac » simulé comme dans CSP : ac.getCar est une table
-- appelable (__call), pas une fonction. Essai en jeu du 18/12/2026 : l'app affichait « 0 IA » à cause de ce cas.
local t = require('tests/lib')
local fakecsp = require('tests/fakecsp')

return function(test)
  test('sim : ac.getCar table appelable, IA comptées, voiture lue', function()
    local hadAc = rawget(_G, 'ac')
    local cars = {
      [0] = { isAIControlled = false, lapCount = 2, speedKmh = 36, position = { x = 1, y = 2, z = 3 } },
      { isAIControlled = true, lapCount = 1 },
      { isAIControlled = true, lapCount = 0 },
    }
    local getCar = setmetatable({
      ordered = function(i)
        return cars[i]
      end,
    }, {
      __call = function(_, i)
        return cars[i]
      end,
    })
    rawset(_G, 'ac', {
      getSim = function()
        return { carsCount = 3 }
      end,
      getCar = getCar,
    })
    fakecsp.install()
    package.loaded['src/game/sim'] = nil
    local ok, err = pcall(function()
      local sim = require('src/game/sim')
      t.eq(sim.carsCount(), 3)
      t.eq(sim.aiCount(), 2)
      local st = sim.carStats(0)
      t.ok(st, 'voiture 0 lue')
      t.eq(st.ai, false)
      t.eq(st.lap, 2)
      t.near(st.speed, 10, 1e-9)
      local f = sim.frame(0, 0.016)
      t.ok(f, 'image de la voiture 0')
      t.eq(f.z, 3)
      t.eq(sim.carStats(7), nil, 'voiture absente')
    end)
    package.loaded['src/game/sim'] = nil
    fakecsp.uninstall()
    rawset(_G, 'ac', hadAc)
    assert(ok, err)
  end)
end
