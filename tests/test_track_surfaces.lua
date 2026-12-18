-- Fond de carte (PDR §10.2b) : classement des clés de surface, triangles dans l'ordre de dessin, bandes des
-- vibreurs (aire exacte, alternance, ligne de départ), grille de la zone visible, entrées vides ou malformées,
-- puis Donington GP installé en lecture seule.
local t = require('tests/lib')
local synth = require('tests/synth')
local geometry = require('src/core/geometry')
local te = require('src/core/track_edges')
local ts = require('src/core/track_surfaces')
local platform = require('src/core/platform')

-- Maillage plat (y = 0) fait de rectangles { x0, z0, x1, z1 }, chacun en deux triangles.
local function mesh(rects)
  local v, idx = {}, {}
  local nv = 0
  for _, r in ipairs(rects) do
    local x0, z0, x1, z1 = r[1], r[2], r[3], r[4]
    for _, p in ipairs({ { x0, z0 }, { x1, z0 }, { x0, z1 }, { x1, z1 } }) do
      v[nv] = { x = p[1], y = 0, z = p[2] }
      nv = nv + 1
    end
    local b = nv - 4
    for _, q in ipairs({ 0, 1, 2, 1, 3, 2 }) do
      idx[#idx + 1] = b + q
    end
  end
  local i0 = {}
  for k, q in ipairs(idx) do
    i0[k - 1] = q
  end
  return { v = v, idx = i0, nIdx = #idx }
end

local function area(map, col)
  local a = 0
  for q = 0, map.n - 1 do
    if not col or map.C[q] == col then
      local o = q * 6
      local X = map.X
      a = a + math.abs((X[o + 2] - X[o]) * (X[o + 5] - X[o + 1]) - (X[o + 4] - X[o]) * (X[o + 3] - X[o + 1])) / 2
    end
  end
  return a
end

return function(test)
  test('classement : nom de la clé d’abord, valeurs physiques ensuite, inconnu en « autre »', function()
    local cases = {
      { 'KERB', 'kerb' },
      { 'CURB', 'kerb' },
      { 'CUTKRB', 'kerb' },
      { 'RUMBLE', 'kerb' },
      { 'SAND', 'sand' },
      { 'GRAVEL', 'sand' },
      { 'CUTGRV', 'sand' },
      { 'GREEN', 'green' },
      { 'CARPET', 'green' },
      { 'GRASS', 'grass' },
      { 'GRS-CUT-B', 'grass' },
      { 'GRASPHALT', 'road', { friction = 0.93 } },
      { 'ASPH', 'road', { friction = 0.98 } },
      { 'PITS', 'road', { friction = 0.98 } },
      { 'HEDGE', 'sand', { friction = 0.8, damping = 0.2 } },
      { 'DIRT', 'grass', { friction = 0.65 } },
      { 'XYZ', 'other', { friction = 0.8 } },
      { 'XYZ', 'other' },
    }
    for _, c in ipairs(cases) do
      t.eq(ts.classify(c[1], c[3]), c[2], c[1])
    end
  end)

  test('triangles : ordre de dessin, bandes de vibreur exactes et alternées, grille', function()
    -- Ligne droite de 0 à 100 m en x (boucle fermée par le retour), vibreur de 10 m × 1 m le long, route dessous.
    local pts = {}
    for i = 0, 50 do
      pts[#pts + 1] = { x = i * 2, z = 0 }
    end
    for i = 49, 1, -1 do
      pts[#pts + 1] = { x = i * 2, z = 20 }
    end
    local line = geometry.line(synth.doc(pts), true)
    local keys = { ASPH = { friction = 0.98 }, KERB = { friction = 0.95 }, GRASS = { friction = 0.6 } }
    local index = te.buildIndex({
      { name = '1KERB', key = 'KERB', mesh = mesh({ { 20.25, -6, 30.25, -5 } }) },
      { name = '1ASPH', key = 'ASPH', mesh = mesh({ { 0, -5, 100, 5 } }) },
      { name = '1GRASS', key = 'GRASS', mesh = mesh({ { 0, -20, 100, -6 } }) },
    })
    local map = ts.build(index, keys, line)
    -- Ordre : herbe, route, puis vibreurs.
    local last = 0
    for q = 0, map.n - 1 do
      t.ok(map.C[q] >= last, 'ordre de dessin')
      last = map.C[q]
    end
    t.eq(map.counts.grass, 2)
    t.eq(map.counts.road, 2)
    t.near(area(map, ts.ORDER.road), 1000, 1e-3)
    -- Vibreur 20,25 → 30,25 : bandes de 1 m, 11 morceaux, aire totale conservée.
    t.near(area(map, ts.ORDER.kerbRed) + area(map, ts.ORDER.kerbWhite), 10, 1e-3)
    t.near(area(map, ts.ORDER.kerbRed), 5, 0.3)
    t.near(area(map, ts.ORDER.kerbWhite), 5, 0.3)
    t.ok(map.counts.kerbRed > 0 and map.counts.kerbWhite > 0, 'deux couleurs')
    t.near(map.x0, 0, 1e-6)
    t.near(map.x1, 100, 1e-6)
    -- Grille : la zone du vibreur rend tous les triangles du vibreur, triés.
    local q = ts.query(map, 21, -6, 22, -5)
    local nk = 0
    for k, v in ipairs(q) do
      if k > 1 then
        t.ok(v > q[k - 1], 'trié sans doublon')
      end
      if map.C[v] >= ts.ORDER.kerbRed then
        nk = nk + 1
      end
    end
    t.eq(nk, map.counts.kerbRed + map.counts.kerbWhite)
    -- Sans ligne : vibreur rouge uni.
    local plain = ts.build(index, keys, nil)
    t.eq(plain.counts.kerbWhite, 0)
    t.near(area(plain, ts.ORDER.kerbRed), 10, 1e-6)
  end)

  test('vibreur à cheval sur la ligne de départ : bandes continues, aire conservée', function()
    local pts = synth.stadium(200, 40, 2)
    local line = geometry.line(synth.doc(pts), true)
    -- Le départ est au milieu de la ligne droite basse (z = −40), vers x croissant.
    local p0 = line.doc.points[0]
    local index = te.buildIndex({
      { name = '1KERB', key = 'KERB', mesh = mesh({ { p0.x - 5, p0.z - 6, p0.x + 5, p0.z - 5 } }) },
    })
    local map = ts.build(index, { KERB = {} }, line)
    t.near(area(map), 10, 1e-3)
    t.ok(map.counts.kerbRed + map.counts.kerbWhite >= 10, 'bandes : ' .. (map.counts.kerbRed + map.counts.kerbWhite))
  end)

  test('entrées vides ou malformées : carte vide, coordonnée non finie ignorée', function()
    local empty = ts.build({ n = 0, names = {} }, {}, nil)
    t.eq(empty.n, 0)
    t.eq(#ts.query(empty, -10, -10, 10, 10), 0)
    local m = mesh({ { 0, 0, 1, 1 } })
    m.v[0].x = 0 / 0
    local index = te.buildIndex({ { name = '1ASPH', key = 'ASPH', mesh = m } })
    local map = ts.build(index, { ASPH = { friction = 0.98 } }, nil)
    t.eq(map.n, 1, 'triangle non fini écarté')
  end)

  test('Donington GP installé : catégories, bandes, durée', function()
    local kn5 = require('src/core/kn5_io')
    local root = 'D:\\SteamLibrary\\steamapps\\common\\assettocorsa'
    local cdir = root .. '\\content\\tracks\\fn_donington'
    local fast = platform.readFile(cdir .. '\\layout_gp\\ai\\WHK_AILineStudio\\fast_lane.original.ai')
      or platform.readFile(cdir .. '\\layout_gp\\ai\\fast_lane.ai')
    if not fast then
      io.write('    (Donington GP absent : test sauté)\n')
      return
    end
    local keys = te.surfaceKeys({
      platform.readFile(root .. '\\system\\data\\surfaces.ini'),
      platform.readFile(cdir .. '\\layout_gp\\data\\surfaces.ini'),
    })
    local match = te.keyMatcher(keys)
    local meshes = {}
    for _, f in ipairs(te.modelFiles(cdir, 'fn_donington', 'layout_gp')) do
      local r = kn5.load(f, function(n)
        local k = match(n)
        return k ~= nil and k ~= 'WALL'
      end)
      for _, mm in ipairs(r and r.meshes or {}) do
        meshes[#meshes + 1] = { name = mm.name, key = match(mm.name), mesh = mm }
      end
    end
    local index = te.buildIndex(meshes)
    local line = geometry.line(assert(require('src/core/spline_io').read(fast)), true)
    local c0 = os.clock()
    local map = ts.build(index, keys, line)
    local dt = os.clock() - c0
    t.ok(map.counts.road > 50000, 'route')
    t.ok(map.counts.kerbRed > 1000 and map.counts.kerbWhite > 1000, 'bandes rouges et blanches')
    t.ok(map.counts.green > 0 and map.counts.grass > 0 and map.counts.sand > 0, 'dégagement, herbe, sable')
    t.eq(map.counts.other, 0, 'aucune clé de Donington en « autre »')
    -- Halo d'herbe : un disque tous les 4 m, rayon borné par l'écart latéral pris en compte.
    t.eq(map.halo.n, math.ceil(line.total / ts.HALO_BIN_M))
    local rmin, rmax = math.huge, 0
    for b = 0, map.halo.n - 1 do
      local r = map.halo.X[b * 3 + 2]
      rmin, rmax = math.min(rmin, r), math.max(rmax, r)
    end
    t.ok(rmin >= 4 and rmax <= ts.HALO_EXTENT_M + ts.HALO_OVERHANG_M, ('rayons %.1f à %.1f m'):format(rmin, rmax))
    t.ok(map.counts.sand > 0 and map.counts.sand <= 1138, 'sable à moins de 60 m de la ligne')
    io.write(
      ('    Donington GP : %d triangles physiques → %d dessinés (route %d, vibreurs %d+%d), %.2f s\n'):format(
        index.n,
        map.n,
        map.counts.road,
        map.counts.kerbRed,
        map.counts.kerbWhite,
        dt
      )
    )
    t.ok(dt < 5, 'durée')
  end)
end
