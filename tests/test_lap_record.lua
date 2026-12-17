-- Enregistrement d'une ligne en roulant (§12) : validité du tour, document construit, fusion d'un passage.
local t = require('tests/lib')
local synth = require('tests/synth')
local spline = require('src/core/spline_io')
local geometry = require('src/core/geometry')
local rec = require('src/core/lap_record')

local F = spline.F

-- Roule un tour sur la ligne (points décalés de dz), compteur de tours incrémenté au départ et à l'arrivée.
local function drive(line, opts)
  opts = opts or {}
  local r = rec.new()
  local frame = function(i, lap)
    local x, y, z = line:pos(i)
    return {
      x = x,
      y = y + 0.4,
      z = z + (opts.dz or 0),
      speed = opts.speed or 40,
      gas = 0.7,
      brake = 0,
      steer = opts.steer and opts.steer(i) or 0,
      lap = lap,
      outside = opts.outside and opts.outside(i) or 0,
      cuts = 0,
      valid = true,
      dt = 0.016,
    }
  end
  rec.feed(r, frame(line.n - 5, 0))
  for i = line.n - 4, line.n - 1 do
    rec.feed(r, frame(i, 0))
  end
  for i = 0, line.n - 1 do
    rec.feed(r, frame(i, 1))
  end
  rec.feed(r, frame(0, 2))
  return r
end

return function(test)
  test('tour valide : échantillons au pas, document reconstruit', function()
    local doc = synth.doc(synth.stadium(300, 60, 1.0))
    local line = geometry.line(doc, true)
    local r = drive(line, { dz = 0.5 })
    t.eq(r.phase, 'done')
    t.ok(r.result.valid, 'valide')
    local n = #r.result.samples
    t.ok(math.abs(n - line.total / 2.5) < 5, 'pas de 2,5 m : ' .. n)
    local nd = rec.toDoc(r.result.samples, line)
    t.eq(nd.n, n)
    t.eq(nd.extra[3].v[F.speed], 40)
    t.near(nd.points[3].y, doc.points[0].y, 1e-6, 'hauteur de la ligne de référence')
    t.ok(spline.write(nd), 'écrivable')
    t.eq(spline.write(doc) ~= nil, true, 'référence intacte')
  end)

  test('tour invalide : sortie, arrêt, à-coup de volant', function()
    local line = geometry.line(synth.doc(synth.stadium(300, 60, 1.0)), true)
    local off = drive(line, {
      outside = function(i)
        return i == 100 and 4 or 0
      end,
    })
    t.eq(off.result.valid, false)
    t.ok(off.result.reasons.off)
    local stop = drive(line, { speed = 1 })
    t.ok(stop.result.reasons.stopped)
    local jolt = drive(line, {
      steer = function(i)
        return i == 200 and 0.9 or 0
      end,
    })
    t.ok(jolt.result.reasons.jolt)
  end)

  test('garder un passage seulement : le reste du tour intact', function()
    local doc = synth.doc(synth.stadium(300, 60, 2.5), { speed = 50 })
    local line = geometry.line(doc, true)
    local r = drive(line, { dz = 1.0, speed = 30 })
    local lapDoc = rec.toDoc(r.result.samples, line)
    local nd = assert(rec.mergeSpan(line, lapDoc, 100, 200, 10))
    local nl = geometry.line(nd, true)
    t.near(nl:extraAt(150 + (nl.total - line.total) / 2, F.speed), 30, 1e-3, 'vitesse mesurée sur le passage')
    for i = 0, 30 do
      t.eq(nd.points[i].x, doc.points[i].x)
    end
    local _, why = rec.mergeSpan(line, lapDoc, 200, 100, 10)
    t.eq(why, 'ontrack.mergeOrder')
  end)
end
