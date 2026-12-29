-- Oracles indépendants pour les calculs utilisés par les diagnostics et les outils d’édition.
local t = require('tests/lib')
local synth = require('tests/synth')
local geometry = require('src/core/geometry')
local speed = require('src/core/speed_model')

local function straight(xs)
  local points = {}
  for i = 1, 60 do points[i] = { x = xs and xs[i] or i * 3, z = 0 } end
  return geometry.line(synth.doc(points), false)
end

return function(test)
  test('tracé ouvert au clic, sélections et freinages sans lien entre arrivée et départ', function()
    local core = require('src/core/rebuild')
    local brakes = require('src/core/brake_zones')
    local spline = require('src/core/spline_io')
    local F = spline.F
    local points = { { x=0, y=8, z=0 }, { x=300, y=8, z=0 } }
    local doc = assert(core.path(points, true, 10, nil, true, true))
    local line = geometry.line(doc, true)
    t.ok(not line.closed)
    t.near(line.total, 300, 1e-6)
    local a,b,length = line:selection(293, 3)
    t.eq(a,3)
    t.eq(b,293)
    t.eq(length,290)
    local last = doc.n - 1
    t.eq(doc.extra[last].v[F.brake], 0)
    doc.extra[0].v[F.brake], doc.extra[last].v[F.brake] = 0.6, 0.8
    local index = brakes.index(line)
    t.eq(#index.list, 2)
    t.eq(index.list[1].a, 0)
    t.eq(index.list[2].b, last)
    t.eq(brakes.plan(line, index, nil, last - 5, 5), nil)
    t.ok(brakes.plan(line, index, index.list[2], last - 2, last))
    local zones = require('src/core/drs_io')
    t.eq(zones.addZone({}, 0.9, 0.1, 300, false), nil)
    t.eq(zones.addZone({}, 0.7, 1, 300, false)[1].finish, 1)
    local doc2 = assert(require('src/core/plan_edges').stroke(line, {
      { i=last, w=6, x=300, z=6 }, { i=0, w=6, x=0, z=6 },
    }, 1))
    t.near(doc2.extra[70].v[F.sideLeft], 6, 1e-5)
    t.ok(spline.read(spline.write(doc2)))
  end)

  test('courbure sur 6 m de chaque côté, pondérée en mètres, y compris au départ', function()
    local line = straight({ 0, 3, 5, 9, 12 })
    line:curvatures()[2] = 0.1
    -- L’intégrale du triangle de base [3,9] vaut 0,3. Au point 5, la fenêtre va de 0 à 11.
    local profile = speed.profile(line, 'gt3')
    t.near(profile.vLat[2], math.sqrt(speed.G * 1.7 * 11 / 0.3), 1e-8)
    -- En 0, l’aire de [3,6] vaut 0,1 + (0,1 + 0,075) / 2.
    t.near(profile.vLat[0], math.sqrt(speed.G * 1.7 * 6 / 0.1875), 1e-8)
  end)

  test('départ arrêté et accélération constante sur une ligne ouverte', function()
    local line = straight()
    local profile = speed.profile(line, 'gt3', { startSpeed = 0 })
    local a = speed.CATS.gt3.aLong
    for i = 0, line.n - 1 do t.near(profile.v[i], math.sqrt(2 * a * line.s[i]), 1e-7) end
    t.near(speed.lapTime(line, profile), math.sqrt(2 * line.total / a), 1e-8)
  end)

  test('boucle aplatie, position finie et intervalle vide', function()
    local doc = synth.doc(synth.stadium(150, 40, 2))
    for j = 0, doc.n - 1 do doc.points[j].x, doc.points[j].z = 0, 0 end
    local line = geometry.line(doc, true)
    t.eq(line:wrapS(456), 0)
    t.eq(line:forward(0, 50), 0)
    t.eq(#line:indicesBetween(0, 0), 0)
    local p = speed.profile(line, 'gt3')
    t.eq(speed.lapTime(line, p), 0)
  end)

  test('sélection sur un tour entier et sélection ponctuelle distinctes', function()
    local line = geometry.line(synth.doc(synth.stadium(150, 40, 2)), true)
    t.eq(#line:indicesBetween(0, line.total), line.n)
    t.eq(#line:indicesBetween(17, 17 + line.total), line.n)
    t.eq(#line:indicesBetween(0, 0), 1)
  end)
end
