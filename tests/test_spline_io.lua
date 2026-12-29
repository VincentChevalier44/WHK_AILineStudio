local t = require('tests/lib')
local spline = require('src/core/spline_io')
local synth = require('tests/synth')

-- Fixtures anormales : erreur typée attendue (pas d'aller-retour possible).
local EXPECTED_ERRORS = {
  ['drift/ai/fast_lane.ai'] = 'E_TOO_SHORT',
  ['drift/ai/pit_lane.ai'] = 'E_TOO_SHORT',
  ['fn_nurburgring/nordschleife_gp_arena/ai/fast_lane.ai'] = 'E_TRUNCATED',
  ['ks_silverstone/gp/data/ideal_line.ai'] = 'E_VERSION',
  ['ks_vallelunga/extended_circuit/data/ideal_line.ai'] = 'E_VERSION',
}

local function isAi(p)
  return p:sub(-3) == '.ai'
end

return function(test)
  test('lignes idéales v2, v3 et v6 en lecture seule et brouillon v7 distinct', function()
    for _, v in ipairs({ 2, 3, 6 }) do
      local w = require('src/core/binio').writer()
      w:i32(v)
      w:i32(240)
      w:i32(0)
      for j = 0, 239 do
        local a = 2 * math.pi * j / 240
        w:f32(100 * math.cos(a))
        w:f32(10)
        w:f32(100 * math.sin(a))
        w:raw(string.rep('X', (v == 2 and 28 or 64) - 12))
      end
      local raw = w:result()
      local ideal = assert(spline.readIdeal(raw))
      t.ok(ideal.legacy and not ideal.extra)
      t.eq(ideal.n, 240)
      t.near(ideal.points[60].z, 100, 1e-5)
      t.eq(spline.read(raw), nil)
      local data, err = spline.write(ideal)
      t.eq(data, nil)
      t.eq(err.code, 'E_VERSION')
      local draft = assert(require('src/core/line_generate').prepare(ideal))
      local checked = assert(spline.read(assert(spline.write(draft))))
      t.eq(checked.version, 7)
      t.eq(checked.extra[4].v[spline.F.sideLeft], 0)
      t.near(checked.points[60].z, 100, 1e-5)
      t.ok(checked.extra[60].v[spline.F.speed] < 65)
      t.eq(spline.readIdeal(raw .. 'x'), nil)
      t.eq(spline.readIdeal(raw:sub(1, -2)), nil)
      t.eq(spline.readIdeal(raw:sub(1, 12) .. string.char(0, 0, 192, 127) .. raw:sub(17)), nil)
    end
  end)

  test('aller-retour octet pour octet sur toutes les fixtures lisibles', function()
    local count, variants = 0, {}
    for _, rel in ipairs(t.fixtures()) do
      if isAi(rel) and not EXPECTED_ERRORS[rel] then
        local data = t.readFile('tests/fixtures/' .. rel)
        local doc, e = spline.read(data)
        t.ok(doc, rel .. ' : ' .. (e and (e.code .. ' ' .. e.message) or ''))
        local out = spline.write(doc)
        local d = t.firstDiff(out, data)
        t.ok(d == nil, ('%s : premier octet différent à %s'):format(rel, tostring(d)))
        count = count + 1
        variants[doc.grid and doc.grid.variant or 'sans grille'] = true
      end
    end
    t.ok(count >= 15, 'au moins 15 fichiers lisibles, obtenu ' .. count)
    t.ok(variants.nested and variants.flat and variants['sans grille'], 'les trois formes de fin sont couvertes')
  end)

  test('fixtures anormales : erreur typée, aucun plantage', function()
    for rel, code in pairs(EXPECTED_ERRORS) do
      local doc, e = spline.read(t.readFile('tests/fixtures/' .. rel))
      t.eq(doc, nil, rel)
      t.eq(e.code, code, rel)
      t.ok(type(e.message) == 'string' and #e.message > 0)
    end
  end)

  test('Donington : variante de grille plate reconnue', function()
    local doc = spline.read(t.readFile('tests/fixtures/fn_donington/layout_national/ai/fast_lane.ai'))
    t.eq(doc.grid.variant, 'flat')
    t.eq(doc.grid.nx, 140)
    t.eq(doc.grid.nz, 52)
  end)

  test('Laguna Seca : en-tête et première cellule', function()
    local doc = spline.read(t.readFile('tests/fixtures/ks_laguna_seca/ai/fast_lane.ai'))
    t.eq(doc.n, 2331)
    t.eq(doc.lapTime, 0)
    t.eq(doc.grid.variant, 'nested')
    t.eq(doc.grid.k, 10)
    t.eq(doc.grid.step, 10)
    t.eq(doc.grid.nx, 148)
    t.eq(doc.grid.nz, 166)
    t.eq(doc.points[0].id, 0)
    t.eq(doc.points[doc.n - 1].id, doc.n - 1)
  end)

  test('synthétiques : sans grille, imbriquée, plate', function()
    for _, g in ipairs({ 'none', 'nested', 'flat' }) do
      local data = synth.ai({ grid = g })
      local doc, e = spline.read(data)
      t.ok(doc, g .. ' : ' .. tostring(e and e.message))
      t.eq(spline.write(doc), data, g)
      t.eq(doc.grid and doc.grid.variant or 'none', g == 'none' and 'none' or g)
    end
  end)

  test('grille physique invalide, bornes ou dimensions corrompues',function()
    for _,variant in ipairs({'nested','flat'}) do
      local data=synth.ai({grid=variant})
      local offset=spline.read(data).gridOffset
      local invalid={'\0\0\0\0','\0\0\128\127','\0\0\192\127','\0\0\128\255'}
      for i=0,8 do
        for j=i<6 and 2 or 1,#invalid do
          local start=offset+i*4
          local changed=data:sub(1,start)..invalid[j]..data:sub(start+5)
          local result,err=spline.read(changed)
          t.eq(result,nil)
          t.eq(err.code,'E_GRID')
        end
      end
    end
  end)

  test('refus typés sur fichiers synthétiques', function()
    local cases = {
      { synth.ai({ version = 6 }), 'E_VERSION' },
      { synth.ai({ n = 49 }), 'E_COUNT' },
      { synth.ai({ n = 50 }), nil },
      { synth.ai({ extraCount = 3 }), 'E_EXTRA_COUNT' },
      { synth.ai({ nanAt = 10 }), 'E_NONFINITE' },
      { synth.ai({ hasGrid = 2 }), 'E_GRID_FLAG' },
      { synth.ai({ trailing = 'x' }), 'E_GRID' },
      { synth.ai({ grid = 'nested', trailing = '\0\0\0\0' }), 'E_GRID' },
      { '\7\0\0\0', 'E_TOO_SHORT' },
      { '', 'E_TOO_SHORT' },
    }
    for i, c in ipairs(cases) do
      local doc, e = spline.read(c[1])
      if c[2] then
        t.eq(doc, nil, 'cas ' .. i)
        t.eq(e.code, c[2], 'cas ' .. i)
      else
        t.ok(doc, 'cas ' .. i .. ' : ' .. tostring(e and e.message))
      end
    end
    local _, e = spline.read(nil)
    t.eq(e.code, 'E_TOO_SHORT')
  end)

  test('nombre de points géant annoncé : refus sans allocation', function()
    local data = synth.ai()
    local big = data:sub(1, 4) .. '\255\255\255\127' .. data:sub(9)
    local _, e = spline.read(big)
    t.eq(e.code, 'E_COUNT')
    local neg = data:sub(1, 4) .. '\255\255\255\255' .. data:sub(9)
    _, e = spline.read(neg)
    t.eq(e.code, 'E_COUNT')
  end)

  test('troncature à chaque longueur : jamais de plantage, jamais de lecture partielle', function()
    local data = synth.ai({ n = 60, grid = 'nested' })
    for len = 0, #data - 1 do
      local ok, doc, e = pcall(spline.read, data:sub(1, len))
      t.ok(ok, 'exception à la longueur ' .. len)
      t.eq(doc, nil, 'longueur ' .. len)
      t.ok(e and e.code, 'erreur typée à la longueur ' .. len)
    end
  end)

  test('octets aléatoires altérés : jamais de plantage', function()
    local data = synth.ai({ n = 80, grid = 'flat' })
    local seed = 12345
    local function rnd(m)
      seed = (seed * 1103515245 + 12345) % 2147483648
      return seed % m
    end
    for _ = 1, 2000 do
      local pos = rnd(#data) + 1
      local mutated = data:sub(1, pos - 1) .. string.char(rnd(256)) .. data:sub(pos + 1)
      local ok, doc = pcall(spline.read, mutated)
      t.ok(ok, 'exception sur octet ' .. pos)
      if doc then
        t.eq(spline.write(doc), mutated, "un document lu se réécrit à l'identique")
      end
    end
  end)

  test("clone indépendant de l'original", function()
    local doc = spline.read(synth.ai())
    local c = spline.clone(doc)
    c.points[0].x = 999
    c.extra[0].v[0] = 1
    t.ok(doc.points[0].x ~= 999)
    t.ok(doc.extra[0].v[0] ~= 1)
    t.eq(spline.write(spline.clone(doc)), spline.write(doc))
  end)

  test("grille périmée : écriture refusée après déplacement d'un point", function()
    local data = t.readFile('tests/fixtures/ks_laguna_seca/ai/fast_lane.ai')
    local doc = assert(spline.read(data))
    local c = spline.clone(doc)
    t.eq(spline.write(c), data, "copie intacte : grille d'origine valide")
    c.points[100].x = c.points[100].x + 0.5
    local out, e = spline.write(c)
    t.eq(out, nil)
    t.eq(e.code, 'E_GRID_STALE')
    -- L'original n'est pas touché par la copie.
    t.eq(spline.write(doc), data)
    -- Sans grille, ou avec une grille recalculée, l'écriture est permise.
    c.hasGrid = 0
    t.ok(spline.write(c))
    spline.setGrid(c, 'GRILLE')
    t.eq(spline.write(c):sub(-6), 'GRILLE')
    -- Grille recalculée puis points déplacés : refusée.
    c.points[3].z = c.points[3].z + 0.1
    local out2, e2 = spline.write(c)
    t.eq(out2, nil)
    t.eq(e2.code, 'E_GRID_STALE')
    local d2 = spline.clone(c)
    d2.gridRawPoints = nil
    t.eq(select(2, spline.write(d2)).code, 'E_GRID_STALE', 'grille posée sans setGrid : refusée')
  end)
end
