-- Test en piste (§13) avec une simulation imitée : copie écrite sous ai/WHK_AILineStudio/test/, ligne chargée
-- pour chaque IA, mesures sur 3 tours, ligne du circuit remise à la fin.
local t = require('tests/lib')
local synth = require('tests/synth')
local mockfs = require('tests/mockfs')
local hints = require('src/core/hints_io')
local spline = require('src/core/spline_io')
local tt = require('src/core/track_test')

local function fakeSim()
  local s = { loaded = {}, cars = {} }
  for i = 0, 2 do
    s.cars[i] = {
      ai = i > 0,
      lap = 0,
      outside = 0,
      collidedWith = -1,
      cuts = 0,
      position = i + 1,
      lapMs = 0,
      speed = 30,
      inPit = false,
    }
  end
  s.carsCount = function()
    return 3
  end
  s.carStats = function(i)
    local c = s.cars[i]
    local out = {}
    for k, v in pairs(c) do
      out[k] = v
    end
    return out
  end
  s.setAISpline = function(i, path, h)
    s.loaded[i] = path and { path, h } or nil
    return true
  end
  return s
end

return function(test)
  test('copie de test écrite et relue, IA chargées, 3 tours mesurés, ligne remise', function()
    local fs = mockfs.new():install()
    local layout = 'C:\\AC\\content\\tracks\\x'
    fs:put(layout .. '\\ai\\fast_lane.ai', 'x')
    local doc = synth.doc(synth.stadium(300, 60, 2.5))
    local bundle = { fast = doc, hints = hints.read('[HINT_0]\nSTART=0.1\nEND=0.2\nVALUE=0.9\n') }
    local files = assert(tt.writeCopy(layout, bundle, function()
      return false
    end))
    t.eq(files.fast, layout .. '\\ai\\WHK_AILineStudio\\test\\fast_lane.ai')
    t.eq(fs:get(files.fast), spline.write(doc))
    t.eq(fs:get(files.hints), hints.write(bundle.hints))
    local sim = fakeSim()
    local run = assert(tt.start(sim, files))
    t.eq(sim.loaded[0], nil, 'voiture du joueur non touchée')
    t.eq(sim.loaded[1][1], files.fast)
    -- Tour 1 : le premier passage ne compte pas ; une sortie, un contact, un dépassement.
    local function frame(f)
      for i = 1, 2 do
        f(sim.cars[i], i)
      end
      tt.tick(sim, run, 0.1)
    end
    frame(function(c)
      c.lapMs = 50000
    end)
    frame(function(c)
      c.lap = 1
      c.lapMs = 0
    end)
    frame(function(c, i)
      c.outside = i == 1 and 4 or 0
      c.collidedWith = i == 2 and 2 or -1
      c.speed = 31
    end)
    frame(function(c, i)
      c.outside = 0
      if i == 2 then
        c.position = 2
      end
    end)
    for lap = 2, 4 do
      frame(function(c)
        c.lapMs = 90000 - lap * 100
      end)
      frame(function(c)
        c.lap = lap
        c.lapMs = 0
      end)
    end
    t.ok(run.done, 'trois tours complets')
    t.eq(sim.loaded[1], nil, 'ligne du circuit remise')
    local s = tt.summary(run)
    t.eq(s.cars, 2)
    t.eq(s.offs, 1)
    t.eq(s.contacts, 1)
    t.eq(s.overtakes, 1)
    t.eq(s.minLaps, 3)
    t.eq(s.bestMs, 89600)
    t.eq(s.maxAccel, 0, 'fenêtre avec sortie ou contact écartée')
    mockfs.uninstall()
  end)

  test('accélérations : fenêtre de 0,2 s, fenêtre avec contact écartée, centile pour le modèle', function()
    local run = { cars = {}, elapsed = 0 }
    local c = { maxAccel = 0, maxDecel = 0, offs = 0, contacts = 0, cuts = 0, overtakes = 0, pitStops = 0, laps = 3 }
    c.bestMs = 0
    run.cars[1] = c
    local function st(v, col)
      return { speed = v, collidedWith = col or -1, outside = 0, inPitlane = false }
    end
    tt.measure(run, c, st(10), 0.016)
    for i = 1, 13 do
      tt.measure(run, c, st(10 + i * 0.016 * 5), 0.016)
    end
    t.near(c.maxAccel, 5, 1e-6)
    for i = 1, 13 do
      tt.measure(run, c, st(20 - i * 3, i == 5 and 2 or nil), 0.016)
    end
    t.eq(c.maxDecel, 0, 'choc écarté')
    local s = tt.summary(run)
    t.near(s.calibAccel, 5, 0.3)
    t.eq(s.calibDecel, nil)
  end)

  test('mesures gardées par tracé, validées, et réinjectées dans le modèle de vitesse', function()
    local prefs = require('src/core/track_prefs')
    local speed = require('src/core/speed_model')
    local raw = {
      schema = prefs.SCHEMA,
      calib = { gt3 = { aLong = 7, dMax = 14 }, f1 = { aLong = 99, dMax = 10 }, rally = { aLong = 5, dMax = 9 } },
    }
    local p = prefs.validate(raw)
    t.eq(p.calib.gt3.aLong, 7)
    t.eq(p.calib.f1, nil, 'hors bornes')
    t.eq(p.calib.rally, nil, 'catégorie inconnue')
    local g = speed.params('gt3', p.calib)
    t.eq(g.aLong, 7)
    t.eq(g.dMax, 14)
    t.eq(g.aLatG, speed.CATS.gt3.aLatG)
    t.eq(speed.params('touring', p.calib), speed.CATS.touring)
    t.eq(speed.CATS.gt3.aLong, 6.5, 'valeurs initiales intactes')
  end)

  test('aucune IA : refus', function()
    local sim = fakeSim()
    sim.cars[1].ai, sim.cars[2].ai = false, false
    local _, e = tt.start(sim, { fast = 'a', hints = 'b' })
    t.eq(e.key, 'ontrack.test.noAI')
  end)
end
