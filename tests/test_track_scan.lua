local t = require('tests/lib')
local realfs = require('tests/realfs')
local mockfs = require('tests/mockfs')
local scan = require('src/core/track_scan')
local drs = require('src/core/drs_io')

local function fixturesDir()
  return realfs.cwd() .. '\\tests\\fixtures'
end

local function byKey(list)
  local m = {}
  for _, l in ipairs(list) do
    m[l.circuit .. '/' .. l.layout] = l
  end
  return m
end

return function(test)
  test('métadonnées AC et CM, séparateurs, unités, tracés ouverts et noms Unicode',function()
    local fs=mockfs.new():install()
    local dir='D:\\AC\\content\\tracks\\units'
    local function metadata(length,run)
      local data='{"nested":{"name":"ignore","length":"20"},"name":"Montr\\u00e9al \\uD83C\\uDFC1",'
        ..'"run":"'..(run or 'clockwise')..'","length":'..length..',"pitboxes": 36,}'
      fs:put(dir..'\\ui\\ui_track.json',data)
      return scan.layouts(dir)[1].ui
    end
    local ui=metadata('"5.543m"')
    t.eq(ui.length,5543)
    t.eq(ui.name,'Montréal 🏁')
    t.eq(ui.pitboxes,36)
    t.eq(ui.pointToPoint,false)
    t.eq(metadata('"60,720m"').length,60720)
    t.eq(metadata('"3.602"').length,3602)
    t.eq(metadata('"4 233 m"').length,4233)
    t.eq(metadata('"4,75 km"').length,4750)
    t.eq(metadata('"3.5 mi"').length,3.5*1609.344)
    t.eq(metadata('"42.5 m"').length,42.5)
    t.eq(metadata('800').length,800)
    t.eq(metadata('"300 kmh"').length,nil)
    for _,run in ipairs({'point-to-point','A to B','hillclimb','downhill'}) do
      t.ok(metadata('2000',run).pointToPoint)
    end
    t.eq(scan.jsonField('{"name":"caf\233 \150 piste"}','name'),'café – piste')
    t.eq(scan.jsonField('{"name":"'..('é'):rep(70)..'"}','name'),('é'):rep(60))
  end)
  test('A2B et drag sans raccord fictif, Tourist en boucle, tracé endommagé toujours bloquant', function()
    local synth = require('tests/synth')
    local geometry = require('src/core/geometry')
    local diagnostics = require('src/core/diagnostics')
    local d01 = require('src/core/diagnostics/d01')
    local spline = require('src/core/spline_io')
    local fs = mockfs.new():install()
    local base = 'D:\\AC\\content\\tracks\\sprint'
    local pts = {}
    for i = 1, 200 do pts[i] = { x = (i - 1) * 2, z = 0, speed = 20 } end
    local fast = synth.fromXZ(pts)
    local function loadRoute(ui, data)
      fs:put(base .. '\\ui\\ui_track.json', ui)
      fs:put(base .. '\\ai\\fast_lane.ai', data)
      local l = scan.load(scan.layouts(base)[1])
      local b = { fast = l.fast, hints = l.hints }
      local c = diagnostics.context(b, l)
      return c.fast, d01.check(b, c)
    end
    local open = '{"tags": ["road", "A2B"], "run":"clockwise"}'
    for _, meta in ipairs({ open, '{"tags":["p2p"]}', '{"run":"dragstrip"}' }) do
      local line, problems = loadRoute(meta, fast)
      t.ok(not line.closed)
      t.near(line.total, 398, 1e-6)
      t.eq(line:wrapS(500), 398)
      t.eq(line:separation(0, 396), 396)
      t.eq(#problems, 0)
      t.eq(spline.write(line.doc), fast)
      t.ok(not geometry.line(spline.clone(line.doc), true).closed)
      t.near(require('src/core/corner_ops').lapTime(line), 398 / 20, 1e-5)
      local where = { { sStart = 30, sEnd = 50 }, { sStart = 300, sEnd = 320 } }
      t.eq(line:turnAt(where, 51), where[1])
      local after = require('src/core/diagnostics/d07').afterDrs
      t.ok(not after(line, { { start = 0.6, finish = 0.8 } }, 2))
      local target = require('src/core/fixes/f06').span(line, 390, 396, 140)
      t.eq(target[1], 195)
      t.eq(target[#target], 199)
      local measured = require('src/core/diagnostics/d10').measure(line, { start = 0.9, finish = 0.2 })
      t.near(measured.zoneLen, 39.8, 1e-6)
    end
    local loop, closedProblems = loadRoute(open, synth.ai({ n = 400, radius = 150 }))
    t.ok(loop.closed)
    t.eq(#closedProblems, 0)
    local damaged, issues = loadRoute('{"name":"Circuit", "tags":["race"]}', fast)
    t.ok(damaged.closed and not issues[1].safe and not issues[1].fixId)
    mockfs.uninstall()
  end)

  test('inventaire des fixtures : tracés, noms, fichiers', function()
    realfs.install()
    local all = scan.listAll(fixturesDir())
    local m = byKey(all)
    -- Tracé unique à la racine.
    local laguna = assert(m['ks_laguna_seca/'], 'laguna')
    t.ok(laguna.hasLine)
    t.ok(laguna.files.ai_hints.exists)
    t.ok(laguna.name:find('Laguna', 1, true), laguna.name)
    t.eq(laguna.ui.pitboxes ~= nil, true)
    -- Plusieurs tracés.
    t.ok(m['ks_brands_hatch/gp'] and m['ks_brands_hatch/indy'])
    t.eq(m['ks_brands_hatch/gp'].name, 'Brands Hatch - GP')
    t.eq(m['ks_brands_hatch/gp'].ui.pitboxes, 24)
    t.eq(m['ks_brands_hatch/gp'].ui.run, 'clockwise')
    -- Racine et tracé supplémentaire dans le même circuit.
    t.ok(m['monaco_2020/'], 'monaco racine')
    -- Tracé déclaré dans ui/ mais sans dossier copié dans les fixtures : ignoré.
    t.eq(m['ks_silverstone/national'], nil)
    -- Grille plate et fichiers anormaux sont listés (le diagnostic les jugera).
    t.ok(m['fn_donington/layout_national'].hasLine)
    t.ok(m['drift/'].hasLine)
    t.ok(m['fn_nurburgring/nordschleife_gp_arena'].hasLine)
    t.eq(#all, 11, 'tracés listés')
    -- Chaque tracé a un dossier normalisé, à l'intérieur du dossier des circuits.
    for _, l in ipairs(all) do
      t.ok(require('src/core/paths').checkInside(fixturesDir(), l.dir .. '\\ai'), l.dir)
    end
  end)

  test('chargement : lisibles, illisibles et absents distingués', function()
    realfs.install()
    local m = byKey(scan.listAll(fixturesDir()))
    local r = scan.load(m['ks_laguna_seca/'])
    t.ok(r.fast and r.pit, 'laguna lisible')
    t.ok(#r.hints.zones > 0)
    t.eq(r.pitSpeedKmh, scan.PIT_SPEED_DEFAULT_KMH)
    t.eq(r.pitSpeedKnown, false)
    local d = scan.load(m['drift/'])
    t.eq(d.fast, nil)
    t.eq(d.fastError.code, 'E_TOO_SHORT')
    local nb = scan.load(m['fn_nurburgring/nordschleife_gp_arena'])
    t.eq(nb.fastError.code, 'E_TRUNCATED')
    local sil = scan.load(m['ks_silverstone/gp'])
    t.ok(sil.fast)
    t.ok(sil.ideal and sil.ideal.legacy)
    t.eq(sil.ideal.version, 2)
    t.eq(sil.idealError, nil)
    local preview = scan.load(m['ks_silverstone/gp'], nil, true)
    t.eq(preview.ideal.n, sil.ideal.n)
    t.ok(preview.ideal.legacy)
    local game = scan.load(m['ks_brands_hatch/indy'], { pitSpeedKmh = 60 })
    t.eq(game.pitSpeedKmh, 60)
    t.ok(game.pitSpeedKnown)
  end)

  test('Autre dossier : circuit valide accepté, dossier quelconque refusé', function()
    realfs.install()
    local base = fixturesDir()
    t.ok(scan.validateFolder(base .. '\\ks_laguna_seca'))
    local l = scan.validateFolder(base .. '\\ks_brands_hatch\\indy')
    t.ok(l and l.layout == 'indy')
    local no, why = scan.validateFolder(base .. '\\ks_brands_hatch\\indy\\data')
    t.eq(no, nil)
    t.ok(why and #why > 0)
    t.eq((scan.validateFolder('C:\\Windows\\..\\x')), nil)
    -- §17 : un dossier quelconque qui contient seulement ai/ est refusé ; avec une ligne lisible ou un modèle, accepté.
    local fs = mockfs.new():install()
    fs:put('D:\\Docs\\perso\\ai\\notes.txt', 'x')
    t.eq((scan.validateFolder('D:\\Docs\\perso')), nil, 'dossier avec ai/ seulement')
    fs:put('D:\\Docs\\perso\\ai\\fast_lane.ai', 'pas une ligne')
    t.eq((scan.validateFolder('D:\\Docs\\perso')), nil, 'fast_lane.ai illisible')
    fs:put('D:\\Mods\\piste\\ai\\fast_lane.ai', require('tests/synth').ai({ n = 50 }))
    t.ok(scan.validateFolder('D:\\Mods\\piste'), 'ligne lisible : circuit mal rangé accepté')
    fs:put('D:\\Mods\\piste2\\ai\\x.txt', 'x')
    fs:put('D:\\Mods\\piste2\\piste2.kn5', 'kn5')
    t.ok(scan.validateFolder('D:\\Mods\\piste2'), 'modèle .kn5 : accepté')
    mockfs.uninstall()
  end)

  test('ui_track.json de mods : JSON non strict, échappements, noms longs', function()
    t.eq(scan.jsonField('{"name": "A \\"B\\" \\u00e9",}', 'name'), 'A "B" é')
    t.eq(scan.jsonField('{ "name" : "" }', 'name'), '')
    t.eq(scan.jsonField('{"name":"", "country":"x"}', 'name'), '', 'valeur vide : pas le champ suivant')
    t.eq(scan.jsonField('{"name":"a\\\\"}', 'name'), 'a\\')
    t.eq(scan.jsonField('{"x":1}', 'name'), nil)
    local long = scan.jsonField('{"name":"' .. ('é'):rep(100) .. '"}', 'name')
    t.ok(#long <= scan.MAX_NAME and long:sub(-2) == 'é', 'coupure UTF-8')
    t.eq(scan.jsonField('{"name":"a\nb"}', 'name'), 'a b')
  end)

  test('ui_track.json géant ou piégé : ignoré sans erreur', function()
    local fs = mockfs.new():install()
    local C = 'D:\\AC\\content\\tracks\\piege'
    fs:put(C .. '\\ui\\ui_track.json', ('x'):rep(scan.MAX_UI_JSON + 1))
    fs:put(C .. '\\ai\\fast_lane.ai', 'x')
    t.eq(#scan.layouts(C), 0, 'ui_track.json trop gros : tracé ignoré')
    fs:put(C .. '\\ui\\ui_track.json', '{"name": 12, "length": "abc"}')
    local l = scan.layouts(C)
    t.eq(#l, 1)
    t.eq(l[1].name, 'piege', 'nom illisible : nom du dossier')
    t.eq(l[1].ui.length, nil)
    fs:put('D:\\AC\\content\\tracks\\vide\\models.ini', '')
    t.eq(#scan.layouts('D:\\AC\\content\\tracks\\vide'), 0)
  end)

  test('drs_zones.ini : zones valides seulement, zone passant la ligne', function()
    local z = drs.read(
      '[ZONE_1]\nDETECTION=0.9\nSTART=0.95\nEND=0.05\n[ZONE_0]\nSTART=0.2\nEND=0.3\n'
        .. '[ZONE_2]\nSTART=abc\nEND=0.4\n[ZONE_3]\nSTART=1.5\nEND=0.4\n'
    )
    t.eq(#z, 2)
    t.eq(z[1].index, 0)
    t.near(drs.span(z[2]), 0.1, 1e-9)
    t.ok(drs.contains(z[2], 0.99) and drs.contains(z[2], 0.01))
    t.ok(not drs.contains(z[2], 0.5))
    t.eq(#drs.read(nil), 0)
  end)

  test('J9 B2 : ai_hints.ini ou drs_zones.ini géants : jamais lus, édition bloquée pour les consignes', function()
    local fs = mockfs.new():install()
    local D = 'D:\\AC\\content\\tracks\\piste\\data\\'
    fs:put(D .. 'ai_hints.ini', ('\r'):rep(scan.MAX_INI_BYTES + 1))
    fs:put(D .. 'drs_zones.ini', ('\n'):rep(scan.MAX_INI_BYTES + 1))
    local function f(name, exists)
      return { exists = exists, path = D .. name }
    end
    local layout = {
      files = {
        fast_lane = f('x', false),
        pit_lane = f('x', false),
        ideal_line = f('x', false),
        ai_hints = f('ai_hints.ini', true),
        drs_zones = f('drs_zones.ini', true),
      },
    }
    local r = scan.load(layout)
    t.eq(r.hintsError, 'E_TOO_BIG')
    t.eq(r.hints.existed, true)
    t.eq(#r.drs, 0)
    -- Fichier présent mais illisible : même blocage.
    fs:put(D .. 'ai_hints.ini', '[HINT_0]\r\n')
    fs:fail('read', 'ai_hints.ini', 'verrouillé')
    t.eq(scan.load(layout).hintsError, 'E_READ')
    mockfs.uninstall()
  end)
end
