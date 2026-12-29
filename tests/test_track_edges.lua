-- Bords aberrants et vrais bords (PDR v1.2 : D15, §7.1, F15) : lecteur .kn5 (cas nominal et fichiers malformés),
-- détection D15, mesure des bords réels sur un circuit en anneau synthétique, correction F15 (reste du fichier
-- identique, refus sans valeur inventée), puis, s'il est installé, Donington GP réel en lecture seule.
local ffi = require('ffi')
local t = require('tests/lib')
local synth = require('tests/synth')
local mockfs = require('tests/mockfs')
local binio = require('src/core/binio')
local spline = require('src/core/spline_io')
local geometry = require('src/core/geometry')
local diagnostics = require('src/core/diagnostics')
local hints = require('src/core/hints_io')
local kn5 = require('src/core/kn5_io')
local te = require('src/core/track_edges')
local d17 = require('src/core/diagnostics/d17')
local f17 = require('src/core/fixes/f17')
local d15 = require('src/core/diagnostics/d15')
local f15 = require('src/core/fixes/f15')
local platform = require('src/core/platform')

local F = spline.F

-- Fabrique de .kn5 ----------------------------------------------------------------------------------------------

local function u8(w, v)
  w:raw(string.char(v))
end

local function u16(w, v)
  w:raw(string.char(v % 256, math.floor(v / 256) % 256))
end

local function str(w, s)
  w:i32(#s)
  w:raw(s)
end

-- meshes : { name, verts = { {x,y,z}… }, idx = { … } } ; translation du nœud racine (tx, ty, tz).
local function kn5file(meshes, tx, ty, tz, opts)
  opts = opts or {}
  local w = binio.writer()
  w:raw('sc6969')
  w:i32(5)
  w:i32(0) -- textures
  w:i32(0) -- matériaux
  w:i32(1) -- classe : vide
  str(w, 'root')
  w:i32(#meshes)
  u8(w, 1)
  local m = { 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, tx or 0, ty or 0, tz or 0, 1 }
  for k = 1, 16 do
    w:f32(m[k])
  end
  for _, mesh in ipairs(meshes) do
    w:i32(opts.cls or 2)
    str(w, mesh.name)
    w:i32(0)
    u8(w, 1)
    u8(w, 0)
    u8(w, 0)
    u8(w, 0)
    w:i32(#mesh.verts)
    for _, v in ipairs(mesh.verts) do
      w:f32(v[1])
      w:f32(v[2])
      w:f32(v[3])
      for _ = 1, 8 do
        w:f32(0)
      end
    end
    w:i32(#mesh.idx)
    for _, i in ipairs(mesh.idx) do
      u16(w, i)
    end
    w:i32(0)
    w:i32(0)
    for _ = 1, 6 do
      w:f32(0)
    end
    u8(w, 1)
  end
  return w:result()
end

-- Anneau entre les rayons r0 et r1, `sectors` secteurs ; hole = secteurs sautés (aucune surface).
local function ring(name, r0, r1, sectors, hole)
  local verts, idx = {}, {}
  for k = 0, sectors do
    local a = 2 * math.pi * k / sectors
    verts[#verts + 1] = { r0 * math.cos(a), 0, r0 * math.sin(a) }
    verts[#verts + 1] = { r1 * math.cos(a), 0, r1 * math.sin(a) }
  end
  for k = 0, sectors - 1 do
    if not (hole and hole[k]) then
      local a, b, c, d = 2 * k, 2 * k + 1, 2 * k + 2, 2 * k + 3
      for _, v in ipairs({ a, b, c, b, d, c }) do
        idx[#idx + 1] = v
      end
    end
  end
  return { name = name, verts = verts, idx = idx }
end

local SECTORS = 240
local R, HALF = 200, 6 -- rayon de la ligne, demi-largeur de la piste (m)
local N = 400 -- points de la ligne
local BAD1, BAD2 = 100, 170 -- points aux bords aberrants

local function ringModel(hole)
  return kn5file({
    ring('1ROAD', R - HALF, R + HALF, SECTORS, hole),
    ring('1GRASS', R - HALF - 14, R - HALF, SECTORS),
    ring('2GRASS', R + HALF, R + HALF + 14, SECTORS),
  })
end

-- Ligne au milieu de la piste ; bords 6/6, sauf BAD1..BAD2 : 60/60 (120 m de large). sides(i) remplace.
local function ringLine(sides)
  local pts = {}
  for i = 0, N - 1 do
    local a = 2 * math.pi * i / N
    local s = (i >= BAD1 and i <= BAD2) and 60 or HALF
    pts[#pts + 1] = { x = R * math.cos(a), z = R * math.sin(a), side = sides and sides(i) or s }
  end
  return synth.doc(pts, { speed = 40 })
end

local ROOT = 'D:\\ac'
local TRACKS = ROOT .. '\\content\\tracks'
local CIRCUIT = TRACKS .. '\\ring'
local SURF = '[SURFACE_0]\nKEY=ROAD\nFRICTION=0.99\nIS_VALID_TRACK=1\n\n[SURFACE_1]\nKEY=GRASS\nFRICTION=0.6\n'

local function ringFs(model)
  local fs = mockfs.new()
  fs:put(CIRCUIT .. '\\ring.kn5', model or ringModel())
  fs:put(CIRCUIT .. '\\data\\surfaces.ini', SURF)
  fs:put(ROOT .. '\\system\\data\\surfaces.ini', '[SURFACE_0]\nKEY=KERB\nFRICTION=0.92\nIS_VALID_TRACK=1\n')
  fs:put(CIRCUIT .. '\\ui\\ui_track.json', '{"name":"Ring"}')
  return fs:install()
end

local LAYOUT = { circuit = 'ring', layout = '', dir = CIRCUIT }

local function measure(doc, model)
  ringFs(model)
  local ok, rs = pcall(te.forLayout, LAYOUT, TRACKS, doc)
  mockfs.uninstall()
  assert(ok, rs)
  return rs
end

local function ctxFor(doc, rs)
  local bundle = { fast = doc, hints = hints.read('') }
  local ctx = diagnostics.context(bundle, {}, { realEdges = rs })
  return bundle, ctx
end

return function(test)
  -- Lecteur .kn5 ------------------------------------------------------------------------------------------------
  test('kn5 : maillages retenus lus, positions placées par la matrice du nœud parent', function()
    local data = kn5file({ ring('1ROAD', 1, 2, 4), ring('NOTPHYS', 1, 2, 4) }, 10, 1, -5)
    local h = { size = #data, pos = 0 }
    function h.read(n)
      local s = data:sub(h.pos + 1, h.pos + n)
      h.pos = h.pos + #s
      return s ~= '' and s or nil
    end
    function h.seek(p)
      h.pos = p
    end
    local res = assert(kn5.read(h, function(n)
      return n == '1ROAD'
    end))
    t.eq(#res.meshes, 1)
    local m = res.meshes[1]
    t.eq(m.name, '1ROAD')
    t.eq(m.n, 10)
    t.eq(m.nIdx, 24)
    t.near(m.v[0].x, 11, 1e-5)
    t.near(m.v[0].y, 1, 1e-5)
    t.near(m.v[0].z, -5, 1e-5)
  end)

  local function readStr(data)
    local h = { size = #data, pos = 0 }
    function h.read(n)
      local s = data:sub(h.pos + 1, h.pos + n)
      h.pos = h.pos + #s
      return s ~= '' and s or nil
    end
    function h.seek(p)
      h.pos = p
    end
    return kn5.read(h, function()
      return true
    end)
  end

  test(
    'kn5 pentest : signature, coupures à chaque octet, compteurs et longueurs aberrants, indices hors maillage',
    function()
      local good = kn5file({ ring('1ROAD', 1, 2, 3) })
      local r, e = readStr('XX6969' .. good:sub(7))
      t.ok(r == nil and e:find('signature'), 'signature')
      -- Fichier coupé à chaque longueur : jamais d'exception, toujours (nil, message) ou un résultat partiel cohérent.
      for len = 0, #good - 1 do
        local ok, res, err = pcall(readStr, good:sub(1, len))
        t.ok(ok, 'aucune exception à ' .. len)
        t.ok(res == nil and type(err) == 'string', 'refus à ' .. len)
      end
      -- Nombre de textures négatif, puis énorme.
      for _, v in ipairs({ -1, 0x7fffffff }) do
        local w = binio.writer()
        w:raw('sc6969')
        w:i32(5)
        w:i32(v)
        local res, err = readStr(w:result())
        t.ok(res == nil and err:find('nombre invalide'), 'compteur ' .. v)
      end
      -- Longueur de chaîne négative (nom du nœud racine).
      local w = binio.writer()
      w:raw('sc6969')
      w:i32(5)
      w:i32(0)
      w:i32(0)
      w:i32(1)
      w:i32(-7)
      local res, err = readStr(w:result())
      t.ok(res == nil and err:find('chaîne'), 'chaîne négative')
      -- Indice hors maillage.
      local bad = ring('1ROAD', 1, 2, 3)
      bad.idx[2] = 999
      res, err = readStr(kn5file({ bad }))
      t.ok(res == nil and err:find('hors maillage'), 'indice hors maillage')
      -- Maillage animé (classe 3) : lecture arrêtée proprement, signalée.
      res = assert(readStr(kn5file({ ring('1ROAD', 1, 2, 3) }, 0, 0, 0, { cls = 3 })))
      t.eq(#res.meshes, 0)
      t.ok(res.partial and res.partial:find('classe 3'), 'lecture partielle signalée')
    end
  )

  test('modèles : models_<tracé>.ini, modèle décalé écarté, nom de fichier hors du circuit refusé', function()
    local fs = mockfs.new()
    fs:put(
      CIRCUIT .. '\\models_gp.ini',
      '[MODEL_0]\nFILE=track.kn5\nPOSITION=0,0,0\nROTATION=0,0,0\n\n[MODEL_1]\nFILE=moved.kn5\nPOSITION=5,0,0\n'
        .. '\n[MODEL_2]\nFILE=..\\..\\evil.kn5\n'
    )
    fs:install()
    local files, skipped = te.modelFiles(CIRCUIT, 'ring', 'gp')
    mockfs.uninstall()
    t.eq(#files, 1)
    t.ok(files[1]:lower():find('track.kn5', 1, true) ~= nil, 'track.kn5 retenu')
    t.eq(#skipped, 2)
    t.eq(skipped[2],'..\\..\\evil.kn5')
    t.eq(skipped[1], 'moved.kn5')
    -- Sans models.ini : <circuit>.kn5.
    mockfs.new():install()
    files = te.modelFiles(CIRCUIT, 'ring', '')
    mockfs.uninstall()
    t.eq(#files, 1)
    t.ok(files[1]:lower():find('ring.kn5', 1, true) ~= nil, 'modèle principal')
  end)

  test('modèles : un objet mobile et le décor décalé ne créent ni sol ni obstacle statique',function()
  local fs=ringFs()
  fs:put(CIRCUIT..'\\models.ini','[MODEL_0]\nFILE=ring.kn5\n[DYNAMIC_OBJECT_0]\nFILE=ghost.kn5\n'
    ..'[MODEL_1]\nFILE=flag.kn5\nPOSITION=2,0,0\n[MODEL_2]\nFILE=flag.kn5\nROTATION=0,5,0\n')
  fs:put(CIRCUIT..'\\flag.kn5',kn5file({ring('Flag',1,2,4)}))
  local a=te.forLayout(LAYOUT,TRACKS,ringLine())
  fs:put(CIRCUIT..'\\flag.kn5',kn5file({ring('1ROAD',1,2,4)}))
  local b=te.forLayout(LAYOUT,TRACKS,ringLine())
  local c=te.compute({layout='',circuit='ring',layoutDir=CIRCUIT,circuitDir=CIRCUIT},nil)
  mockfs.uninstall()
  t.ok(a.result.usable and not a.result.partial)
  t.eq(#a.result.failedModels,0)
  t.ok(b.result.index and b.result.partial and not b.result.usable)
  t.eq(#b.result.skippedModels,2)
  t.ok(c.index and c.partial and not c.usable)
end)

test('modèles : sections dupliquées et fichier illisible interdisent la correction de largeur',function()
  local fs=ringFs()
  fs:put(CIRCUIT..'\\models.ini','[MODEL_0]\nFILE=ring.kn5\n[MODEL_5]\nFILE=a.kn5\n[MODEL_5]\nFILE=b.kn5\n')
  local a=te.forLayout(LAYOUT,TRACKS,ringLine())
  fs:put(CIRCUIT..'\\models.ini','[MODEL_0]\nFILE=ring.kn5\n[MODEL_5]\nFILE=absent.kn5\n')
  local b=te.forLayout(LAYOUT,TRACKS,ringLine())
  mockfs.uninstall()
  t.eq(table.concat(a.result.skippedModels,','),'a.kn5,b.kn5')
  t.ok(a.result.partial and not a.result.usable)
  t.ok(b.result.partial and not b.result.usable)
  t.eq(#b.result.failedModels,1)
end)

-- D15 ---------------------------------------------------------------------------------------------------------
  test('D15 : passage aberrant signalé une fois, grave, avec F15 ; ligne saine et NaN ignorés', function()
    local doc = ringLine()
    local line = geometry.line(doc, true)
    local runs, median = d15.runs(line)
    t.eq(median, 12)
    t.eq(#runs, 1)
    t.eq(runs[1].i1, BAD1)
    t.eq(runs[1].i2, BAD2)
    local _, ctx = ctxFor(doc)
    local probs = d15.check({ fast = doc }, ctx)
    t.eq(#probs, 1)
    t.eq(probs[1].severity, 'grave')
    t.eq(probs[1].fixId, 'F15')
    -- Passage trop court (moins de RUN_MIN_M) : rien.
    local short = ringLine(function(i)
      return (i >= 100 and i <= 105) and 60 or HALF
    end)
    t.eq(#d15.runs(geometry.line(short, true)), 0)
    -- Bords NaN : jamais pris pour aberrants.
    -- (le lecteur refuse un fichier aux valeurs non finies : elles sont posées dans le document en mémoire)
    local nan = ringLine(function()
      return HALF
    end)
    for i = 100, 170 do
      nan.extra[i].v[F.sideLeft] = 0 / 0
      nan.extra[i].v[F.sideRight] = 0 / 0
    end
    t.eq(#d15.runs(geometry.line(nan, true)), 0)
    -- Passage à cheval sur le point 0.
    local wrap = ringLine(function(i)
      return (i >= 370 or i <= 30) and 60 or HALF
    end)
    local wr = d15.runs(geometry.line(wrap, true))
    t.eq(#wr, 1)
    t.eq(wr[1].i1, 370)
    t.eq(wr[1].i2, 30)
  end)

  test(
    'D16 : données de pilotage constantes signalées (conseil, sans correction) ; ligne calculée ignorée',
    function()
      local d16 = require('src/core/diagnostics/d16')
      local doc = ringLine()
      local _, ctx = ctxFor(doc)
      local probs = d16.check({ fast = doc }, ctx)
      t.eq(#probs, 1)
      t.eq(probs[1].severity, 'advice')
      t.eq(probs[1].fixId, nil)
      t.near(probs[1].metrics.speed, 40, 1e-6)
      -- Une seule vitesse différente de plus que DISTINCT_MAX : la ligne est calculée, rien à signaler.
      for i = 0, 2 do
        doc.extra[i].v[F.speed] = 10 + i
      end
      t.eq(#d16.check({ fast = doc }, ctx), 0)
    end
  )

  -- Bords réels -------------------------------------------------------------------------------------------------
  test('bords réels : anneau synthétique mesuré à 0,1 m près, surfaces choisies, passage D15 écarté', function()
    local rs = measure(ringLine())
    t.eq(rs.state, 'ready')
    local re = rs.result
    t.ok(re.usable, 'utilisable')
    t.ok(re.median <= 0.15, 'écart médian ' .. re.median)
    t.eq(table.concat(re.surfaces, ','), 'KERB,ROAD')
    for _, i in ipairs({ 0, 50, 130, 399 }) do
      t.near(re.left[i], HALF, 0.15, 'gauche ' .. i)
      t.near(re.right[i], HALF, 0.15, 'droite ' .. i)
    end
    t.ok(#te.polylines(re) >= 2, 'tracés du calque')
  end)

  test('bords réels : sans modèle physique ou sans surfaces, état d’erreur typé', function()
    local fs = mockfs.new()
    fs:put(CIRCUIT .. '\\ui\\ui_track.json', '{}')
    fs:install()
    local rs = te.forLayout(LAYOUT, TRACKS, ringLine())
    mockfs.uninstall()
    t.eq(rs.state, 'error')
    t.eq(rs.err.key, 'edges.err.noSurfaces')
    fs = mockfs.new()
    fs:put(CIRCUIT .. '\\data\\surfaces.ini', SURF)
    fs:put(CIRCUIT .. '\\ring.kn5', 'pas un kn5')
    fs:install()
    rs = te.forLayout(LAYOUT, TRACKS, ringLine())
    mockfs.uninstall()
    t.eq(rs.state, 'error')
    t.eq(rs.err.key, 'edges.err.noPhysics')
  end)

  test('mesure en tâche : état complété sur place, vu par un contexte construit pendant la mesure', function()
    local fakecsp = require('tests/fakecsp')
    local jobs = require('src/core/jobs')
    fakecsp.install()
    local diagScreen = require('src/ui/screens/diagnostic')
    ringFs()
    local doc = ringLine()
    local loaded = { fast = doc }
    local st = { session = { tracksDir = TRACKS }, jobs = {} }
    local fakeApp = {
      state = function()
        return st
      end,
      run = function(j)
        st.jobs[#st.jobs + 1] = j
      end,
    }
    local ok, err = pcall(function()
      diagScreen.startRealEdges(fakeApp, { loaded = loaded, layout = LAYOUT })
      local bundle = { fast = doc, hints = hints.read('') }
      local ctx = diagnostics.context(bundle, loaded, {})
      t.eq(ctx.realEdges.state, 'loading')
      for _ = 1, 100000 do
        if #st.jobs == 0 then
          break
        end
        st.jobs = jobs.stepAll(st.jobs, os.clock, 1)
      end
      t.eq(ctx.realEdges.state, 'ready')
      local nb, diff = f15.apply(bundle, d15.check(bundle, ctx)[1], ctx, 1)
      t.ok(nb, diff and diff.key)
    end)
    mockfs.uninstall()
    fakecsp.uninstall()
    assert(ok, err)
  end)

  -- F15 ---------------------------------------------------------------------------------------------------------
  test(
    'F15 : bords du passage remplacés par les vrais, tout le reste identique octet pour octet, D15 résolu',
    function()
      local doc = ringLine()
      local before = spline.write(doc)
      local rs = measure(doc)
      local bundle, ctx = ctxFor(doc, rs)
      local p = d15.check(bundle, ctx)[1]
      local nb, diff = f15.apply(bundle, p, ctx, 1)
      t.ok(nb, diff and diff.key)
      t.eq(spline.write(doc), before, 'document d’origine intact')
      t.eq(diff.files[1], 'fast_lane')
      t.ok(diff.geometryChanged == false and diff.pointCountChanged == false, 'drapeaux')
      local nd = nb.fast
      t.eq(nd.n, doc.n)
      for i = 0, doc.n - 1 do
        local a, b = doc.extra[i].v, nd.extra[i].v
        local inStretch = i >= BAD1 and i <= BAD2
        for k = 0, 17 do
          if inStretch and (k == F.sideLeft or k == F.sideRight) then
            t.near(b[k], HALF, 0.15, ('bord %d au point %d'):format(k, i))
          else
            t.ok(binio.memeq(ffi.cast('const char*', a + k), ffi.cast('const char*', b + k), 4), 'champ intact')
          end
        end
        t.ok(
          doc.points[i].x == nd.points[i].x and doc.points[i].y == nd.points[i].y and doc.points[i].z == nd.points[i].z,
          'position intacte'
        )
      end
      -- Le fichier relu est cohérent et D15 ne signale plus rien.
      local again = assert(spline.read(spline.write(nd)))
      t.eq(#d15.runs(geometry.line(again, true)), 0)
    end
  )

  test(
    'F15 refuse sans rien inventer : mesure en cours, peu fiable, extrémités discordantes, point non mesuré',
    function()
      local doc = ringLine()
      local bundle, ctx = ctxFor(doc, { state = 'loading' })
      local p = d15.check(bundle, ctx)[1]
      local nb, err = f15.apply(bundle, p, ctx, 1)
      t.ok(nb == nil and err.key == 'fix.F15.loading', 'en cours')
      local rs = measure(doc)
      local _, ctx2 =
        ctxFor(doc, { state = 'ready', result = setmetatable({ usable = false }, { __index = rs.result }) })
      nb, err = f15.apply(bundle, p, ctx2, 1)
      t.ok(nb == nil and err.key == 'fix.F15.poorMatch', 'peu fiable')
      -- Bords du fichier décalés de 2 m autour du passage : extrémités discordantes.
      local shifted = ringLine(function(i)
        if i >= BAD1 and i <= BAD2 then
          return 60
        end
        return (i > BAD1 - 25 and i < BAD2 + 25) and HALF + 2 or HALF
      end)
      local b2, c2 = ctxFor(shifted, rs)
      nb, err = f15.apply(b2, d15.check(b2, c2)[1], c2, 1)
      t.ok(nb == nil and err.key == 'fix.F15.endsDisagree', 'extrémités')
      -- Trou dans la piste au milieu du passage : points sans mesure, rien n'est modifié.
      local hole = {}
      for k = 80, 82 do
        hole[k] = true
      end
      local rh = measure(doc, ringModel(hole))
      local b3, c3 = ctxFor(doc, rh)
      nb, err = f15.apply(b3, d15.check(b3, c3)[1], c3, 1)
      t.ok(nb == nil and err.key == 'fix.F15.unmeasured' and err.params.n > 0, 'points non mesurés')
    end
  )

  -- Donington GP réel, en lecture seule (sauté si le circuit n'est pas installé) -------------------------------
  test('Donington GP installé : D15 à 2 825–3 734 m, vrais bords fiables, F15 résout le passage', function()
    local base = 'D:\\SteamLibrary\\steamapps\\common\\assettocorsa\\content\\tracks'
    local dir = base .. '\\fn_donington\\layout_gp'
    -- Ligne d'origine : la copie gardée par l'app si le tracé a déjà été corrigé en jeu (essai du 18/12/2026).
    local data = platform.readFile(dir .. '\\ai\\WHK_AILineStudio\\fast_lane.original.ai')
      or platform.readFile(dir .. '\\ai\\fast_lane.ai')
    if not data then
      io.write('    (Donington GP absent : test sauté)\n')
      return
    end
    local doc = assert(spline.read(data))
    local t0 = os.clock()
    local rs = te.forLayout({ circuit = 'fn_donington', layout = 'layout_gp', dir = dir }, base, doc)
    local dt = os.clock() - t0
    t.eq(rs.state, 'ready')
    t.ok(rs.result.usable, 'utilisable')
    local bundle, ctx = ctxFor(doc, rs)
    local probs = d15.check(bundle, ctx)
    t.eq(#probs, 1)
    t.near(probs[1].where.sFrom, 2825, 5)
    t.near(probs[1].where.sTo, 3734, 5)
    local t1 = os.clock()
    local nb, diff = f15.apply(bundle, probs[1], ctx, 1)
    local dt2 = os.clock() - t1
    t.ok(nb, diff and diff.key)
    t.eq(#d15.runs(geometry.line(nb.fast, true)), 0)
    io.write(
      ('    Donington GP : mesure %.2f s (écart médian %.2f m, %.0f %% à 0,5 m), F15 %.2f s\n'):format(
        dt,
        rs.result.median,
        rs.result.share * 100,
        dt2
      )
    )
  end)

  test(
    'D17 : bords de 1,5 m sur tout le tour, base « piste », F17 rend la vraie largeur ; fichier sain : rien',
    function()
      local doc = ringLine(function()
        return 1.5
      end)
      local rs = measure(doc)
      t.eq(rs.state, 'ready')
      local re = rs.result
      t.eq(re.basis, 'track')
      t.ok(re.usable, 'utilisable sans le fichier')
      t.ok(re.median >= 4, 'écart du fichier ' .. tostring(re.median))
      local bundle, ctx = ctxFor(doc, rs)
      local probs = d17.check(bundle, ctx)
      t.eq(#probs, 1)
      t.eq(probs[1].fixId, 'F17')
      t.near(probs[1].metrics.fileWidth, 3, 1e-6)
      t.near(probs[1].metrics.realWidth, 2 * HALF, 0.3)
      local nb, diff = f17.apply(bundle, probs[1], ctx, 1)
      t.ok(nb, diff and diff.key)
      local n = doc.n
      for i = 0, n - 1 do
        local v, v0 = nb.fast.extra[i].v, doc.extra[i].v
        t.near(v[F.sideLeft], HALF, 0.15)
        t.near(v[F.sideRight], HALF, 0.15)
        for f = 0, 17 do
          if f ~= F.sideLeft and f ~= F.sideRight then
            t.ok(v[f] == v0[f] or (v[f] ~= v[f] and v0[f] ~= v0[f]), 'champ inchangé ' .. f)
          end
        end
        t.eq(nb.fast.points[i].x, doc.points[i].x)
      end
      -- Ligne corrigée analysée avec la MÊME mesure (aperçu « après », analyse suivant la correction) : écarts
      -- recalculés avec les nouveaux bords, plus de D17 ; la ligne mesurée elle-même garde les valeurs de la mesure.
      t.eq(#d17.check(ctxFor(nb.fast, rs)), 0)
      local nm, ns, gap = d17.gaps(nb.fast, geometry.line(nb.fast, true), re)
      t.ok(nm < d17.NARROW_MEDIAN_MIN_M and ns < d17.NARROW_SHARE_MIN, 'écarts après correction')
      t.ok(gap < 0.5, 'écart aux vrais bords après correction ' .. tostring(gap))
      local m0, s0, g0 = d17.gaps(doc, geometry.line(doc, true), re)
      t.eq(m0, re.narrowMedian)
      t.eq(s0, re.narrowShare)
      t.eq(g0, re.median)
      -- Ligne corrigée : plus de D17 avec une mesure refaite.
      local rs2 = measure(nb.fast)
      t.eq(rs2.result.basis, 'file')
      local b2, c2 = ctxFor(nb.fast, rs2)
      t.eq(#d17.check(b2, c2), 0)
      -- Fichier sain : base « fichier », rien à signaler ; mesure en cours : non évalué.
      local good = ringLine(function()
        return HALF
      end)
      local rs3 = measure(good)
      local b3, c3 = ctxFor(good, rs3)
      t.eq(#d17.check(b3, c3), 0)
      local _, skip = d17.check(ctxFor(good, { state = 'loading' }))
      t.eq(skip.key, 'diag.D17.skip.loading')
    end
  )

  test('F17 : dégagement asphalté (saut puis retour) écarté, élargissement progressif ou long gardé', function()
    local n = 400
    local line = { n = n, s = {}, total = n, closed = true }
    local meas = {}
    for i = 0, n - 1 do
      line.s[i] = i
      -- Gauche : palier de dégagement 5 → 18 m sur [100 ; 160[ ; droite : élargissement progressif 4 → 12 m.
      local l = (i >= 100 and i < 160) and 18 or 5
      local r = 4 + math.min(8, math.max(0, i - 200) * 0.1)
      meas[i] = { l, r }
    end
    -- Palier à cheval sur le point 0 : [390 ; 10[.
    for i = 390, 399 do meas[i][1] = 18 end
    for i = 0, 9 do meas[i][1] = 18 end
    -- Bords du fichier : 5 m à gauche, 4 m à droite partout.
    local orig = {}
    for i = 0, n - 1 do
      orig[i] = { 5, 4 }
    end
    local runL, runR = f17.runoffs(meas, 1, line, orig), f17.runoffs(meas, 2, line, orig)
    t.eq(runL[99], nil)
    t.eq(runL[100], true)
    t.eq(runL[159], true)
    t.ok(runL[160] ~= true)
    t.eq(runL[395], true)
    t.eq(runL[5], true)
    for i = 0, n - 1 do
      t.ok(runR[i] ~= true)
    end
    -- Palier plus long que PLATEAU_MAX_M : vraie piste plus large, gardée.
    local long = { n = 2000, s = {}, total = 2000, closed = false }
    local m2 = {}
    for i = 0, 1999 do
      long.s[i] = i
      m2[i] = { (i >= 100 and i < 1000) and 15 or 5, 5 }
    end
    local o2 = {}
    for i = 0, 1999 do
      o2[i] = { 5, 5 }
    end
    local r2 = f17.runoffs(m2, 1, long, o2)
    t.ok(r2[150] ~= true)
  end)

  test('F17 : mesure isolée entre deux zones sans mesure écartée, suites longues et bords du tableau gardés', function()
    local n = 200
    local line = { n = n, s = {}, total = n, closed = true }
    local acc = {}
    for i = 0, n - 1 do
      line.s[i] = i
      acc[i] = 5
    end
    -- Sans mesure sur [20 ; 40[ et [60 ; 80[, sauf un écho sur [30 ; 33[ ; suite de 20 m sur [40 ; 60[ gardée.
    for i = 20, 79 do acc[i] = nil end
    for i = 30, 32 do acc[i] = 14 end
    for i = 40, 59 do acc[i] = 8 end
    -- Écho à cheval sur le point 0 : [198 ; 2[ entre [190 ; 198[ et [2 ; 10[ sans mesure.
    for i = 190, 197 do acc[i] = nil end
    for i = 2, 9 do acc[i] = nil end
    local iso = f17.isolated(acc, line)
    t.eq(iso[30], true)
    t.eq(iso[32], true)
    t.eq(iso[199], true)
    t.eq(iso[1], true)
    t.eq(iso[45], nil)
    t.eq(iso[100], nil)
    -- Tour ouvert : une suite sans point sans mesure après elle n'est pas bordée.
    local open = { n = 10, s = {}, total = 10, closed = false }
    local a2 = {}
    for i = 0, 9 do open.s[i] = i end
    a2[8], a2[9] = 3, 3
    t.eq(next(f17.isolated(a2, open)), nil)
  end)

  test(
    'F17 : côté par côté, zones ouvertes et bords non mesurés gardés, refus au-delà de la moitié du tour',
    function()
      local pts = synth.stadium(300, 60, 5)
      local doc = synth.doc(pts)
      local line = geometry.line(doc, true)
      local n = line.n
      local saved = te.measureAt
      local ok, err = pcall(function()
        -- Mesures simulées : 4 m de chaque côté ; zone ouverte à gauche (30 m) sur [0,6 n ; 0,8 n[ ; rien à droite sur
        -- [0,7 n ; 0,8 n[.
        local idx = {}
        for i = 0, n - 1 do
          local x, _, z = line:pos(i)
          idx[('%.3f|%.3f'):format(x, z)] = i
        end
        te.measureAt = function(_, x, _, z)
          local i = idx[('%.3f|%.3f'):format(x, z)]
          local l = (i >= 0.6 * n and i < 0.8 * n) and 30 or 4
          local r = not (i >= 0.7 * n and i < 0.8 * n) and 4 or nil
          return l, r
        end
        local ctx = { fast = line, realEdges = { state = 'ready', result = { usable = true } } }
        local nb, diff = f17.apply({ fast = doc }, {}, ctx, 1)
        t.ok(nb, diff and diff.key)
        for i = 0, n - 1 do
          local a, b = doc.extra[i].v, nb.fast.extra[i].v
          local open = i >= 0.6 * n and i < 0.8 * n
          local noRight = i >= 0.7 * n and i < 0.8 * n
          t.eq(b[F.sideLeft], open and a[F.sideLeft] or 4, 'gauche ' .. i)
          t.eq(b[F.sideRight], noRight and a[F.sideRight] or 4, 'droite ' .. i)
        end
        -- Plus de la moitié du tour sans mesure : refus, rien n'est modifié.
        te.measureAt = function()
          return nil, nil
        end
        local nb2, e2 = f17.apply({ fast = doc }, {}, ctx, 1)
        t.eq(nb2, nil)
        t.eq(e2.key, 'fix.F17.unmeasured')
      end)
      te.measureAt = saved
      assert(ok, err)
    end
  )

  test(
    'ensembles candidats : adhérence réduite (route à 0,7–0,8) ajoutée, tracés ordinaires inchangés',
    function()
      local keys = {
        ROAD = { friction = 0.7, valid = true },
        TRM = { friction = 0.8, valid = true },
        KERB = { friction = 0.65, valid = true },
        GRASS = { friction = 0.5, valid = true },
        OUT = { friction = 1.0, valid = true },
        WALL = { friction = 1.0, valid = true },
      }
      local function names(c)
        local l = {}
        for k in pairs(c.set) do
          l[#l + 1] = k
        end
        table.sort(l)
        return table.concat(l, ',')
      end
      local plain = te.candidates(keys)
      t.eq(#plain, #te.FRICTIONS * 2)
      t.eq(names(plain[1]), 'OUT')
      -- Friction sous la ligne au-dessus des seuils absolus : exactement les mêmes ensembles.
      t.eq(#te.candidates(keys, 0.9, 0.98), #plain)
      local low = te.candidates(keys, 0.7, 0.8)
      t.eq(#low, (#te.FRICTIONS + #te.LOW_GRIP_RATIOS) * 2)
      -- Du plus large au plus strict ; plafond relatif : OUT (1,0) écarté des ensembles à adhérence réduite.
      t.eq(names(low[1]), 'ROAD,TRM')
      t.eq(names(low[#low]), 'OUT')
      t.ok(low[1].friction < low[3].friction)
    end
  )

  test('Nordschleife installée, bords mis à 1,5 m : D17 signalé, F17 retrouve les bords Kunos', function()
    local base = 'D:\\SteamLibrary\\steamapps\\common\\assettocorsa\\content\\tracks'
    local dir = base .. '\\ks_nordschleife\\nordschleife'
    local data = platform.readFile(dir .. '\\ai\\fast_lane.ai')
    if not data then
      io.write('    (Nordschleife absente : test sauté)\n')
      return
    end
    local good = assert(spline.read(data))
    local doc = spline.clone(good)
    for i = 0, doc.n - 1 do
      doc.extra[i].v[F.sideLeft], doc.extra[i].v[F.sideRight] = 1.5, 1.5
    end
    local t0 = os.clock()
    local rs = te.forLayout({ circuit = 'ks_nordschleife', layout = 'nordschleife', dir = dir }, base, doc)
    local dt = os.clock() - t0
    t.eq(rs.state, 'ready')
    t.eq(rs.result.basis, 'track')
    local bundle, ctx = ctxFor(doc, rs)
    local probs = d17.check(bundle, ctx)
    t.eq(#probs, 1)
    local t1 = os.clock()
    local nb, diff = f17.apply(bundle, probs[1], ctx, 1)
    local dt2 = os.clock() - t1
    t.ok(nb, diff and diff.key)
    local d = {}
    for i = 0, doc.n - 1 do
      local v, g = nb.fast.extra[i].v, good.extra[i].v
      d[#d + 1] = math.abs(v[F.sideLeft] - g[F.sideLeft])
      d[#d + 1] = math.abs(v[F.sideRight] - g[F.sideRight])
    end
    table.sort(d)
    local med = d[math.floor(#d / 2) + 1]
    t.ok(med <= 0.2, 'écart médian aux bords Kunos ' .. med)
    io.write(
      ('    Nordschleife 1,5 m : mesure %.2f s, F17 %.2f s, écart aux bords Kunos %.2f m, %d gardé(s)\n'):format(
        dt,
        dt2,
        med,
        diff.kept
      )
    )
  end)

  test('BTGB installé : aires des stands (IS_PITLANE) en zone ouverte, D17 et F17', function()
    local base = 'D:\\SteamLibrary\\steamapps\\common\\assettocorsa\\content\\tracks'
    local dir = base .. '\\ks_nordschleife\\AE NordTouristBTGB'
    local data = platform.readFile(dir .. '\\ai\\fast_lane.ai')
    if not data then
      io.write('    (BTGB absent : test sauté)\n')
      return
    end
    local doc = assert(spline.read(data))
    local rs = te.forLayout({ circuit = 'ks_nordschleife', layout = 'AE NordTouristBTGB', dir = dir }, base, doc)
    t.eq(rs.state, 'ready')
    t.eq(rs.result.basis, 'track')
    t.ok(rs.result.cover >= te.COVER_MIN_SHARE, 'couverture ' .. tostring(rs.result.cover))
    local bundle, ctx = ctxFor(doc, rs)
    local probs = d17.check(bundle, ctx)
    t.eq(#probs, 1)
    local nb, diff = f17.apply(bundle, probs[1], ctx, 1)
    t.ok(nb, diff and diff.key)
  end)

  test('D21 : côté élargi au-delà de l’origine et de la vraie piste signalé, F21 le ramène ; tracé non modifié, '
    .. 'élargissement jusqu’à la vraie piste : rien', function()
    local d21 = require('src/core/diagnostics/d21')
    local f21 = require('src/core/fixes/f21')
    local origin = ringLine(function()
      return HALF
    end)
    local rs = measure(origin)
    t.eq(rs.state, 'ready')
    local function check(doc, orig, state)
      local bundle = { fast = doc, hints = hints.read('') }
      local ctx = diagnostics.context(bundle, {}, { realEdges = state or rs, origin = { fast = orig } })
      return bundle, ctx, d21.check(bundle, ctx)
    end
    local _, _, none = check(origin, origin)
    t.eq(#none, 0)
    -- Côté droit annoncé 5 m plus large que la piste sur les points 40 à 80 (environ 125 m).
    local wide = spline.clone(origin)
    for i = 40, 80 do
      wide.extra[i].v[F.sideRight] = HALF + 5
    end
    local bundle, ctx, probs = check(wide, origin)
    t.eq(#probs, 1)
    t.eq(probs[1].fixId, 'F21')
    t.eq(probs[1].metrics.side, 2)
    t.near(probs[1].metrics.excess, 5, 0.3)
    t.ok(probs[1].metrics.length > 100, 'longueur ' .. probs[1].metrics.length)
    local nb, diff = f21.apply(bundle, probs[1], ctx, 1)
    t.ok(nb, diff and diff.key)
    for i = 0, N - 1 do
      local v, v0 = nb.fast.extra[i].v, wide.extra[i].v
      t.ok(v[F.sideRight] <= HALF + 0.3, ('bord droit %d : %.2f'):format(i, v[F.sideRight]))
      t.ok(v[F.sideRight] <= v0[F.sideRight], 'jamais élargi')
      for f = 0, 17 do
        if f ~= F.sideRight then
          t.ok(v[f] == v0[f] or (v[f] ~= v[f] and v0[f] ~= v0[f]), 'champ inchangé ' .. f)
        end
      end
      t.eq(nb.fast.points[i].x, wide.points[i].x)
    end
    local _, _, after = check(nb.fast, origin)
    t.eq(#after, 0)
    -- Bords d'origine trop étroits (1,5 m) élargis jusqu'à la vraie piste (cas de F17) : rien.
    local narrow = ringLine(function()
      return 1.5
    end)
    local rsN = measure(narrow)
    local full = spline.clone(narrow)
    for i = 0, N - 1 do
      full.extra[i].v[F.sideLeft], full.extra[i].v[F.sideRight] = HALF, HALF
    end
    local _, _, legit = check(full, narrow, rsN)
    t.eq(#legit, 0)
    -- Mesure en cours : non évalué.
    local _, _, skipped, skip = nil, nil, d21.check(check(wide, origin, { state = 'loading' }))
    t.eq(skipped, nil)
    t.eq(skip.key, 'diag.D17.skip.loading')
  end)

  test('Spa F1 2026 – WHK installée : origine sauvegardée lue, D21 couvre les tête-à-queue du 22/12, F21 en un clic',
    function()
    local backup = require('src/core/backup')
    local json = require('src/core/json')
    local base = 'D:\\SteamLibrary\\steamapps\\common\\assettocorsa\\content\\tracks'
    local dir = base .. '\\spa\\layout_f1_2026_whk_whk'
    local f = io.open(dir .. '\\ai\\fast_lane.ai', 'rb')
    local m = io.open(dir .. '\\ai\\WHK_AILineStudio\\manifest.json', 'rb')
    if not f or not m then
      if f then f:close() end
      if m then m:close() end
      return -- copie absente : rien à vérifier
    end
    local data = f:read('*a')
    local manifest = json.decode(m:read('*a'))
    f:close()
    m:close()
    -- État de sauvegarde construit en lecture seule (backup.open remettrait en état des fichiers du tracé).
    local st = { ctx = backup.layout(dir), manifest = manifest,
      current = { fast_lane = { sha256 = platform.sha256(data) } } }
    local pristine = backup.pristineFast(st)
    t.ok(pristine, 'origine sauvegardée lue')
    local doc = spline.read(data)
    local rs = te.forLayout({ circuit = 'spa', layout = 'layout_f1_2026_whk_whk', dir = dir }, base, doc)
    t.eq(rs.state, 'ready')
    -- Chemin de l'app : origine du document de travail = fichier en jeu, origine sauvegardée dans loaded.
    local bundle = { fast = doc, hints = hints.read('') }
    local loaded = { pristineFast = pristine }
    local ctx = diagnostics.context(bundle, loaded, { realEdges = rs, origin = { fast = doc } })
    local d21 = require('src/core/diagnostics/d21')
    local probs = d21.check(bundle, ctx)
    if #probs == 0 then
      io.write('    Spa WHK : bords déjà ramenés, rien à vérifier\n')
      return
    end
    -- Endroits des tête-à-queue relevés par AdvancedIA (m depuis la ligne).
    for _, s in ipairs({ 2488, 3320, 4500, 6709, 6760 }) do
      local hit = false
      for _, p in ipairs(probs) do
        if p.where.sFrom <= s and s <= p.where.sTo then
          hit = true
        end
      end
      t.ok(hit, 'passage signalé à ' .. s .. ' m')
    end
    local nb, diff = require('src/core/fixes/f21').apply(bundle, probs[1], ctx, 1)
    t.ok(nb, diff and diff.key)
    t.eq(diff.passages, #probs)
    local c2 = diagnostics.context(nb, loaded, { realEdges = rs, origin = { fast = doc } })
    t.eq(#d21.check(nb, c2), 0)
  end)

  test('D21 : excès continu sur toute la boucle, même si le seuil fort est franchi seulement à la couture', function()
    local d21 = require('src/core/diagnostics/d21')
    local f21 = require('src/core/fixes/f21')
    local origin = ringLine(function() return HALF end)
    local wide = spline.clone(origin)
    local rs = measure(origin)
    for i = 0, N - 1 do
      wide.extra[i].v[F.sideLeft] = HALF + 5
      wide.extra[i].v[F.sideRight] = HALF + ((i < 3 or i >= N - 3) and 5 or 1)
    end
    local bundle = { fast = wide, hints = hints.read('') }
    local ctx = diagnostics.context(bundle, {}, { realEdges = rs, origin = { fast = origin } })
    local probs = d21.check(bundle, ctx)
    t.eq(#probs, 2, 'les deux côtés sont à corriger')
    for _, problem in ipairs(probs) do
      t.near(problem.metrics.length, ctx.fast.total, 1e-4)
    end
    local out = assert(f21.apply(bundle, probs[1], ctx, 1))
    for i = 0, N - 1 do
      t.ok(out.fast.extra[i].v[F.sideLeft] <= HALF + 0.3)
      t.ok(out.fast.extra[i].v[F.sideRight] <= HALF + 0.3)
    end
    local c2 = diagnostics.context(out, {}, { realEdges = rs, origin = { fast = origin } })
    t.eq(#d21.check(out,c2), 0)
  end)

  test('D21 : ne propose aucune réduction sur une zone sans mesure, même hors des bords originaux',function()
    local d21 = require('src/core/diagnostics/d21')
    local origin = ringLine(function() return HALF end)
    local wide = spline.clone(origin)
    for i = 30, 50 do wide.extra[i].v[F.sideLeft] = HALF + 5 end
    local rs = { state='ready', result={usable=true} }
    local b = { fast=wide, hints=hints.read('') }
    local c = diagnostics.context(b, {}, { realEdges=rs, origin={fast=origin} })
    local measureAt = te.measureAt
    te.measureAt = function() return nil, nil end
    local ok, probs = pcall(d21.check, b, c)
    te.measureAt = measureAt
    t.ok(ok, tostring(probs))
    t.eq(#probs,0)
  end)

  test('D21 : la référence sauvegardée respecte le sens ouvert puis fermé sans fuite de contexte',function()
    local d21 = require('src/core/diagnostics/d21')
    local origin = ringLine(function() return HALF end)
    local ctx = { pristineFast=origin, fast=geometry.line(spline.clone(origin),false) }
    t.ok(not d21.reference(ctx).closed)
    ctx.fast = geometry.line(spline.clone(origin),true)
    t.ok(d21.reference(ctx).closed)
  end)
    test('D21 : une boucle de largeur excessive avec un point faible est parcourue une seule fois', function()
        local d21 = require('src/core/diagnostics/d21')
        local doc = ringLine(function() return HALF end)
        local line = geometry.line(doc, true)
        local allowed = {}
        for i = 0, N - 1 do
            doc.extra[i].v[F.sideLeft] = HALF + (i == N - 2 and 1 or 5)
            allowed[i] = { HALF, HALF }
        end
        local calls, segLen = 0, line.segLen
        function line:segLen(i)
            calls = calls + 1
            assert(calls <= 3 * N, 'passage déjà traité')
            return segLen(self, i)
        end
        local runs = d21.passages(line, allowed)
        t.eq(#runs, 1)
        t.ok(runs[1].full)
        t.eq(runs[1].i1, 0)
        t.eq(runs[1].i2, N - 1)
        t.eq(runs[1].len, line.total)
    end)
  test('D21 : recalcul après déplacement sur le même document et changement de topologie',function()
    local d21 = require('src/core/diagnostics/d21')
    local origin = geometry.line(ringLine(function() return HALF end),true)
    local line = geometry.line(spline.clone(origin.doc),true)
    local re, calls = {usable=true},0
    local measureAt = te.measureAt
    te.measureAt = function() calls=calls+1;return HALF,HALF end
    local ok,err=xpcall(function()
      d21.allowed(line,origin,re)
      t.eq(calls,N)
      d21.allowed(line,origin,re)
      t.eq(calls,N,'seconde lecture en cache')
      line.doc.points[0].x=line.doc.points[0].x+0.01
      line:update()
      d21.allowed(line,origin,re)
      t.eq(calls,2*N,'nouvelle géométrie')
      d21.allowed(geometry.line(line.doc,false),origin,re)
      t.eq(calls,3*N,'nouvelle topologie')
    end,debug.traceback)
    te.measureAt = measureAt
    assert(ok,err)
  end)
end
