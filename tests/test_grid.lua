-- Grille de fin (variante imbriquée) : reconstruction exacte, octet pour octet (src/core/grid.lua).
local ffi = require('ffi')
local t = require('tests/lib')
local synth = require('tests/synth')
local spline = require('src/core/spline_io')
local grid = require('src/core/grid')

-- Décode une grille imbriquée produite par build (pour les contrôles de structure du cas synthétique).
local function decode(bytes)
  local r = require('src/core/binio').reader(bytes)
  local fp = ffi.cast('const float*', r.ptr)
  local g = {
    maxX = tonumber(fp[0]),
    maxY = r:i32At(4),
    maxZ = tonumber(fp[2]),
    minX = tonumber(fp[3]),
    minY = r:i32At(16),
    minZ = tonumber(fp[5]),
    k = r:i32At(24),
    step = tonumber(fp[7]),
    nx = r:i32At(32),
    cols = {},
  }
  local o = 36
  for i = 1, g.nx do
    local nz = r:i32At(o)
    o = o + 4
    local col = {}
    for j = 1, nz do
      local cnt = r:i32At(o)
      local cell = {}
      for k = 1, cnt do
        cell[k] = r:i32At(o + 4 * k)
      end
      col[j] = cell
      o = o + 4 + 4 * cnt
    end
    g.cols[i] = col
  end
  g.size = o
  return g
end

return function(test)
  test('fixtures à grille imbriquée : grid.build reproduit la grille d’origine octet pour octet', function()
    local nested, outOfScope = 0, {}
    for _, rel in ipairs(t.fixtures()) do
      if rel:match('%.ai$') then
        local doc = spline.read(t.readFile('tests/fixtures/' .. rel))
        if doc and doc.hasGrid == 1 and doc.grid.variant == 'nested' then
          local got, e = grid.build(doc)
          t.ok(got, rel .. ' : ' .. tostring(e and e.message))
          local want = spline.gridBytes(doc)
          t.eq(#got, #want, rel .. ' : taille')
          t.eq(t.firstDiff(got, want), nil, rel .. ' : premier octet différent')
          nested = nested + 1
        else
          -- Hors champ : grille plate (fn_donington), sans grille, ou fichier illisible / autre format.
          local why = not doc and 'illisible ou autre format' or doc.hasGrid ~= 1 and 'sans grille' or 'grille plate'
          outOfScope[#outOfScope + 1] = rel .. ' (' .. why .. ')'
        end
      end
    end
    t.eq(nested, 16, 'fixtures à grille imbriquée vérifiées')
    -- La seule fixture à grille plate est bien classée hors champ.
    local flat = 0
    for _, s in ipairs(outOfScope) do
      if s:find('(grille plate)', 1, true) then
        flat = flat + 1
        t.ok(s:find('fn_donington', 1, true), s)
      end
    end
    t.eq(flat, 1, 'fixtures à grille plate (hors champ)')
  end)

  test('cas synthétique : structure, 10 plus proches, maximum parti de 0, aller-retour par spline_io', function()
    -- Stade décalé vers les x et z négatifs : le maximum de l'en-tête part de 0 (règle 1).
    local pts = synth.stadium(300, 60, 2.5)
    for _, p in ipairs(pts) do
      p.x, p.z = p.x - 1000.25, p.z - 800.5
    end
    local doc = synth.doc(pts)
    local bytes = assert(grid.build(doc))
    local g = decode(bytes)
    t.eq(g.size, #bytes, 'taille parcourue')
    t.eq(g.maxY, 0, 'maxY = +0,0 (motif binaire nul)')
    t.eq(g.minY, 0, 'minY = +0,0 (motif binaire nul)')
    t.eq(g.k, 10)
    t.eq(g.step, 10)
    t.eq(g.maxX, 350, 'maxX = 0 + 350 quand tous les x sont négatifs')
    t.eq(g.maxZ, 350, 'maxZ = 0 + 350 quand tous les z sont négatifs')
    local minX, minZ = math.huge, math.huge
    for i = 0, doc.n - 1 do
      minX, minZ = math.min(minX, doc.points[i].x), math.min(minZ, doc.points[i].z)
    end
    local f = ffi.new('float[1]', minX - 350)
    t.eq(g.minX, tonumber(f[0]), 'minX = min des x − 350 (float32)')
    f[0] = minZ - 350
    t.eq(g.minZ, tonumber(f[0]), 'minZ = min des z − 350 (float32)')
    t.eq(g.nx, math.floor((g.maxX - g.minX) / 10))
    -- Chaque cellule : 10 index, distances float32 croissantes, et ce sont les 10 plus petites (force brute).
    local dist = grid._dist
    local cellsChecked = 0
    for i = 1, g.nx, 7 do
      local col = g.cols[i]
      t.eq(#col, math.floor((g.maxZ - g.minZ) / 10), 'nz')
      for j = 1, #col, 5 do
        local cell = col[j]
        t.eq(#cell, 10, 'index par cellule')
        f[0] = g.minX + (i - 1) * 10
        f[0] = f[0] + 5
        local cx = tonumber(f[0])
        f[0] = g.minZ + (j - 1) * 10
        f[0] = f[0] + 5
        local cz = tonumber(f[0])
        local all = {}
        for p = 0, doc.n - 1 do
          all[#all + 1] = dist(doc.points[p].x, doc.points[p].z, cx, cz)
        end
        table.sort(all)
        for k = 1, 10 do
          local p = doc.points[cell[k]]
          local d = dist(p.x, p.z, cx, cz)
          t.eq(d, all[k], ('cellule %d,%d rang %d'):format(i, j, k))
        end
        cellsChecked = cellsChecked + 1
      end
    end
    t.ok(cellsChecked > 50, 'cellules contrôlées')
    -- Aller-retour : écrite avec la grille recalculée, la spline se relit et la grille est la même.
    spline.setGrid(doc, bytes)
    local back = assert(spline.read(spline.write(doc)))
    t.eq(back.grid and back.grid.variant, 'nested')
    t.eq(spline.gridBytes(back), bytes)
    t.eq(grid.build(back), bytes, 'build est déterministe')
  end)

  test('std::sort MSVC élagué : même préfixe que le tri complet, ordre croissant', function()
    local rnd = 12345
    local function rand(m)
      rnd = (rnd * 1103515245 + 12345) % 2147483648
      return rnd % m
    end
    for _, n in ipairs({ 1, 2, 11, 33, 41, 200, 3000 }) do
      for _ = 1, 5 do
        local d = ffi.new('float[?]', n)
        for i = 0, n - 1 do
          d[i] = rand(math.max(2, math.floor(n / 4))) -- nombreuses égalités
        end
        local a = ffi.new('int32_t[?]', n)
        local b = ffi.new('int32_t[?]', n)
        for i = 0, n - 1 do
          a[i], b[i] = i, i
        end
        grid.msvcSortPrefix(a, d, n, n)
        local k = math.min(10, n)
        grid.msvcSortPrefix(b, d, n, k)
        local seen = {}
        for i = 0, n - 1 do
          t.ok(not seen[a[i]], 'permutation')
          seen[a[i]] = true
          if i > 0 then
            t.ok(d[a[i - 1]] <= d[a[i]], 'ordre croissant')
          end
        end
        for i = 0, k - 1 do
          t.eq(b[i], a[i], ('n = %d, rang %d : élagué = complet'):format(n, i))
        end
      end
    end
  end)

  test('entrées refusées : trop peu de points, coordonnée non finie, grille démesurée', function()
    local few = { n = 5, points = ffi.new('whk_ai_point[5]') }
    local g, e = grid.build(few)
    t.eq(g, nil)
    t.eq(e.code, 'E_GRID_POINTS')
    local pts = ffi.new('whk_ai_point[12]')
    for i = 0, 11 do
      pts[i].x, pts[i].z = i, 0
    end
    pts[3].z = 0 / 0
    g, e = grid.build({ n = 12, points = pts })
    t.eq(g, nil)
    t.eq(e.code, 'E_NONFINITE')
    pts[3].z = 0
    pts[7].x = 5e6 -- 500 km : la grille dépasserait le garde-fou mémoire
    g, e = grid.build({ n = 12, points = pts })
    t.eq(g, nil)
    t.eq(e.code, 'E_GRID_SIZE')
  end)
end
