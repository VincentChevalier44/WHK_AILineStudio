-- Liaison avec la suite VC : ce que l'app publie est lu par le vrai code des autres apps installées (SetupLab,
-- SpotterEngineer, AdvancedIA), chargé en lecture seule dans un bac à sable (rien n'est exécuté d'autre que leurs
-- fonctions de lecture). Sans ces apps sur la machine, ces vérifications sont sautées.
local t = require('tests/lib')
local synth = require('tests/synth')
local mockfs = require('tests/mockfs')
local geometry = require('src/core/geometry')
local markers = require('src/core/spotter_markers')
local suite = require('src/core/suite')

local BASE = 'D:/SteamLibrary/steamapps/common/assettocorsa/apps/lua/'

-- Module d'une autre app : ses « src/… » sont lus dans son dossier, les dépendances sans rapport sont remplacées.
local function foreign(app, name, stubs)
  local dir = BASE .. app
  local f = io.open(dir .. '/' .. name .. '.lua', 'rb')
  if not f then return nil end
  f:close()
  local cache, env = {}, setmetatable({}, { __index = _G })
  local function req(n)
    if stubs[n] then return stubs[n] end
    if n:sub(1, 4) ~= 'src/' then return require(n) end
    if cache[n] == nil then
      local chunk = assert(loadfile(dir .. '/' .. n .. '.lua'))
      setfenv(chunk, env)
      cache[n] = chunk() or true
    end
    return cache[n]
  end
  env.require = req
  return req(name)
end

local SetupLab = foreign('SetupLab', 'src/companion', { ['src/bridge_layout'] = {} })
local Spotter = foreign('SpotterEngineer', 'src/markers', {
  ['src/position'] = {}, ['src/hazards'] = {}, ['src/link'] = {},
  ['src/say'] = { as = function() return function() end end },
})
local Ails = foreign('AdvancedIA', 'src/ails', { ['src/zones'] = {} })

-- Jeu imité : ac.store / ac.load, canal partagé.
local function fakeSim()
  local s = { store = {}, sent = {}, listeners = {}, disposed = 0 }
  s.storeText = function(k, v) s.store[k] = v; return true end
  s.loadText = function(k) return s.store[k] end
  s.broadcastShared = function(ch, text) s.sent[#s.sent + 1] = { ch = ch, text = text }; return true end
  s.listenShared = function(ch, fn) s.listeners[#s.listeners + 1] = { ch = ch, fn = fn }; return 'd' end
  s.disposeShared = function() s.disposed = s.disposed + 1 end
  return s
end

local function list(n)
  local out = {}
  for i = 1, n do out[i] = { pos = (i - 0.5) / n, kind = markers.KINDS[(i - 1) % #markers.KINDS + 1] } end
  return out
end

return function(test)
  test('bonjour toutes les 10 s jusqu’à une réponse, réponses des autres apps notées, écoute rendue', function()
    local sim, s = fakeSim(), suite.new('2.0.1')
    local heard = {}
    s.onApp = function(name) heard[#heard + 1] = name end
    suite.tick(s, sim, 0.016)
    t.eq(#sim.listeners, 1)
    t.eq(sim.listeners[1].ch, 'VC_SUITE_SYNC_V1')
    t.eq(#sim.sent, 1)
    t.eq(sim.sent[1].text, 'v=1;type=hello;from=AILineStudio;release=2.0.1')
    for _ = 1, 600 do suite.tick(s, sim, 0.016) end -- 9,6 s
    t.eq(#sim.sent, 1)
    for _ = 1, 30 do suite.tick(s, sim, 0.016) end
    t.eq(#sim.sent, 2, 'deuxième bonjour après 10 s')
    sim.listeners[1].fn('v=1;type=ack;from=SetupLab;release=2.0.4')
    sim.listeners[1].fn('v=1;type=ack;from=SetupLab;release=2.0.4')
    sim.listeners[1].fn('v=1;type=hello;from=AILineStudio;release=2.0.1')
    sim.listeners[1].fn('pas un message')
    for _ = 1, 1000 do suite.tick(s, sim, 0.016) end
    t.eq(#sim.sent, 2, 'plus de bonjour après une réponse')
    t.eq(#heard, 1)
    t.eq(s.apps.SetupLab.release, '2.0.4')
    t.eq(#sim.listeners, 1, 'écoute ouverte une fois')
    suite.release(s, sim)
    t.eq(sim.disposed, 1)
  end)

  test('le bonjour est compris par SetupLab, SpotterEngineer et AdvancedIA, et leurs réponses par l’app', function()
    if not (SetupLab and Spotter and Ails) then return end
    local hello = suite.helloText('2.0.1')
    local sent = {}
    local host = { ac = { broadcastSharedEvent = function(_, text) sent[#sent + 1] = text; return true end } }
    local sl = SetupLab.suiteNew()
    sl.release = '2.0.4'
    t.ok(SetupLab.suiteMessage(sl, host, hello, 0), 'SetupLab répond')
    local ack = Spotter.onMessage(Spotter.new(), hello, 100, 'Beta 2.2.0')
    t.ok(ack, 'SpotterEngineer répond')
    local a = Ails.new()
    Ails.message(a, hello)
    t.eq(a.hellos, 1, 'AdvancedIA compte le bonjour')
    local s = suite.new('2.0.1')
    for _, text in ipairs({ sent[1], ack, Ails.ackText('Beta 3.1.0') }) do suite.onMessage(s, text) end
    t.eq(s.apps.SetupLab ~= nil and s.apps.SpotterEngineer ~= nil and s.apps.AdvancedIA ~= nil, true)
    t.eq(s.apps.SpotterEngineer.release, 'Beta 2.2.0')
    t.ok(s.answered)
    -- Le message des marqueurs n'est pas pris pour un bonjour ni une demande de zones par AdvancedIA.
    Ails.message(a, markers.message('ks_vallelunga__club_circuit', 4))
    t.eq(a.hellos, 1)
    t.eq(a.event, nil)
  end)

  test('ligne donnée aux IA : SetupLab la signale au changement de série, tracé avec espaces compris', function()
    if not SetupLab then return end
    for _, ids in ipairs({ { track = 'ks_vallelunga', layout = 'club_circuit' }, { track = 'rt_x', layout = 'gp 2020' },
        { track = 'ks_red_bull_ring', layout = '' } }) do
      local sim, s = fakeSim(), suite.new('2.0.1')
      local host = { ac = {
        getTrackID = function() return ids.track end,
        getTrackLayout = function() return ids.layout end,
        load = function(k) return sim.store[k] end,
      } }
      sim.trackIds = function() return ids end
      local sl = SetupLab.suiteNew()
      t.eq(SetupLab.suiteStep(sl, host, 0, '2.0.4'), nil, 'clé absente')
      suite.tick(s, sim, 0.016) -- lancement : série 0
      t.eq(SetupLab.suiteStep(sl, host, 1.5, '2.0.4'), nil, 'série 0 : départ, pas signalée')
      t.ok(suite.lineGiven(s, sim, ids))
      local got = SetupLab.suiteStep(sl, host, 3, '2.0.4')
      t.eq(got, suite.setupLabKey(ids), 'première ligne signalée : ' .. ids.track .. '/' .. ids.layout)
      t.eq(SetupLab.suiteStep(sl, host, 4.5, '2.0.4'), nil, 'une seule fois')
      t.ok(suite.lineGiven(s, sim, ids))
      t.eq(SetupLab.suiteStep(sl, host, 6, '2.0.4'), suite.setupLabKey(ids), 'deuxième ligne signalée')
    end
    t.eq(suite.setupLabKey({ track = 'rt_x', layout = 'gp 2020' }), 'rt_x__gp_2020')
    t.eq(suite.setupLabKey({ track = '' }), nil)
    -- App rechargée : la série en mémoire n'est pas remise à 0 et la suivante passe au-dessus.
    local sim = fakeSim()
    sim.trackIds = function() return { track = 'a', layout = '' } end
    sim.store['AILineStudio.reload.suite'] = 'v=1;what=spline;key=a;serial=41'
    local s2 = suite.new('2.0.1')
    suite.tick(s2, sim, 0.016)
    t.eq(sim.store['AILineStudio.reload.suite'], 'v=1;what=spline;key=a;serial=41')
    suite.lineGiven(s2, sim, { track = 'a', layout = '' })
    t.eq(sim.store['AILineStudio.reload.suite'], 'v=1;what=spline;key=a;serial=42')
  end)

  test('clé des marqueurs lue par SpotterEngineer : 240 octets, 16 au plus, triés, fin de tour ramenée à 0', function()
    if not Spotter then return end
    local key96 = string.rep('k', 96)
    for _, n in ipairs({ 0, 1, 5, 16, 20, 64 }) do
      for _, key in ipairs({ 'ks_vallelunga__club_circuit', key96 }) do
        local text, inKey = markers.keyText(key, 7, list(n))
        t.ok(#text <= 240, n .. ' marqueurs : ' .. #text .. ' octets')
        local p = assert(Spotter.parse(text), 'illisible : ' .. text)
        t.eq(p.key, key)
        t.eq(p.serial, 7)
        t.eq(p.count, n)
        t.eq(#p.list, inKey)
        t.ok(inKey <= 16 and inKey <= n)
        if n > 0 and key ~= key96 then t.ok(inKey >= math.min(n, 12), 'place mal utilisée : ' .. inKey) end
        for i = 2, #p.list do t.ok(p.list[i].pos >= p.list[i - 1].pos) end
      end
    end
    t.eq(markers.pos01(0.99996), 0)
    t.eq(markers.pos01(0.9999), 0.9999)
    local p = Spotter.parse((markers.keyText('a', 1, { { pos = markers.pos01(0.99996), kind = 'blind' } })))
    t.eq(p.list[1].pos, 0)
    t.eq(p.list[1].kind, 'blind')
  end)

  test('fichier des marqueurs lu par SpotterEngineer : notes accentuées, X/Y/Z ignorés, au moins autant que la clé',
    function()
      if not Spotter then return end
      local src = {
        { pos = 0.73456789, kind = 'narrow', note = 'Chicane étroite ; attention = freins', x = 10.5, y = 2, z = -3 },
        { pos = 0.1, kind = 'pitexit' },
        { pos = 0.5, kind = 'blind', note = string.rep('é', 30) },
      }
      local text = markers.encodeFile(src)
      t.ok(text:find('\r\n', 1, true) and text:sub(1, 3) ~= '\239\187\191', 'CRLF sans BOM')
      local got = Spotter.parseFile(text)
      t.eq(#got, 3)
      t.eq(got[1].kind, 'pitexit')
      t.eq(got[3].note, 'Chicane étroite ; attention = freins')
      t.near(got[3].pos, 0.73457, 1e-9)
      t.eq(#got[2].note, 40, 'note coupée à 40 octets sans casser un caractère')
      local back = markers.parseFile(text)
      t.eq(back[3].x, 10.5)
      t.eq(back[3].z, -3)
      -- Lecture complète par SpotterEngineer : clé du circuit chargé, puis fichier de la même publication.
      local sim, s = fakeSim(), suite.new('2.0.1')
      t.ok(suite.publishMarkers(s, sim, 'ks_vallelunga__club_circuit', src))
      t.eq(sim.sent[1].text, 'v=1;type=markers;from=AILineStudio;key=ks_vallelunga__club_circuit;serial=1')
      local m, said = Spotter.new(), {}
      local ctx = { recall = function(k) return sim.store[k] end, trackKey = 'ks_vallelunga__club_circuit',
        markersFile = function() return text end, journal = function(x) said[#said + 1] = x end }
      Spotter.read(m, ctx, 10)
      t.eq(#m.list, 3)
      t.eq(m.list[3].note, 'Chicane étroite ; attention = freins')
      t.eq(m.serial, 1)
      t.ok(said[1] and said[1]:find('3 marqueurs', 1, true))
    end)

  test('liste écrite sous Documents/Assetto Corsa/AILineStudio/markers, relue, illisible = rien de modifiable',
    function()
      local fs = mockfs.new():install()
      local docs = 'D:\\Docs\\Assetto Corsa'
      fs:put(docs .. '\\keep.txt', 'x')
      local l = list(3)
      l[1].note = 'Note'
      t.ok(markers.save(docs, 'ks_vallelunga__club_circuit', l))
      local path = docs .. '\\AILineStudio\\markers\\ks_vallelunga__club_circuit.ini'
      t.ok(fs:get(path))
      local back = assert(markers.load(docs, 'ks_vallelunga__club_circuit'))
      t.eq(#back, 3)
      t.eq(back[1].note, 'Note')
      t.eq(#assert(markers.load(docs, 'autre')), 0, 'pas encore de liste')
      t.eq(markers.load(docs, '..\\evil'), nil)
      t.eq((markers.save(docs, '..\\evil', l)), false)
      fs:put(path, string.rep('x', markers.FILE_BYTES + 1))
      t.eq(markers.load(docs, 'ks_vallelunga__club_circuit'), nil, 'trop gros : illisible, pas une liste vide')
      mockfs.uninstall()
    end)

  test('sortie des stands proposée et marqueurs replacés sur la ligne chargée', function()
    local fast = synth.doc(synth.stadium(300, 60, 2.5))
    local line = geometry.line(fast, true)
    -- Ligne des stands : 60 points sur la droite basse, à 12 m de la ligne, finissant à 1/8 du tour.
    local tx, ty, tz = line:pointAt(line.total / 8)
    local pts = {}
    for i = 1, 60 do pts[i] = { x = tx - (60 - i) * 2, z = tz - 12 } end
    local pit = synth.doc(pts)
    local p = assert(markers.pitExit(line, pit))
    t.near(p.pos * line.total, line.total / 8, 3)
    t.near(p.dist, 12, 1.5)
    t.near(p.x, tx, 3)
    t.eq(ty ~= nil, true)
    t.eq(markers.pitExit(line, nil), nil)
    -- Ligne décalée de 30 m le long du tour : le marqueur posé suit son point X/Z.
    local m = { { pos = 0.25, kind = 'blind' } }
    m[1].x, m[1].y, m[1].z = line:pointAt(0.25 * line.total)
    t.eq(markers.reproject(line, m), 0, 'même ligne : rien ne bouge')
    m[1].pos = 0.25 + 30 / line.total
    t.eq(markers.reproject(line, m), 1)
    t.near(m[1].pos, 0.25, 1e-3)
    t.eq(markers.reproject(line, { { pos = 0.5, kind = 'other' } }), 0, 'sans X/Y/Z : gardé')
  end)

  test('marqueurs invalides ou incomplets, conserver le fichier au lieu de publier une liste vide', function()
    local fs = mockfs.new():install()
    local docs = 'D:\\Docs\\Assetto Corsa'
    local file = docs .. '\\AILineStudio\\markers\\spa.ini'
    local data = markers.encodeFile(list(1)) .. '[MARKER_1]\r\nKIND=blind\r\nPOS=abc\r\n'
    fs:put(file, data)
    local result = markers.load(docs,'spa')
    local after = fs:get(file)
    mockfs.uninstall()
    t.eq(result,nil)
    t.eq(after,data)
    t.eq(markers.parseFile('x\0y'),nil)
    t.eq(markers.parseFile('[MARKER_0]\nPOS=2\nKIND=pitexit\n'),nil)
    t.eq(#markers.parseFile(markers.encodeFile({})),0)
  end)

  test('sortie et marqueur à la fin d’un tracé ouvert, jamais reportés à son départ', function()
    local pts = {}
    for i = 1, 120 do pts[i] = {x=i, z=2} end
    local line = geometry.line(synth.doc(pts), false)
    local pos = markers.posOf(line, 120, 2)
    t.ok(pos > 0.999 and pos < 1)
    -- Voie des stands séparée (jusqu'à 29 m) qui rejoint la ligne à son dernier point.
    local pit = {}
    for i = 1, 60 do pit[i] = { x = 60 + i, z = 2 + (60 - i) * 0.5 } end
    local q = assert(markers.pitExit(line, synth.doc(pit)))
    t.ok(q.x > 119.9)
    -- Voie des stands copiée de la ligne (Nordschleife Tourist BTGB) : aucune sortie proposée.
    t.eq(markers.pitExit(line, line.doc), nil)
    t.eq(markers.pitApart(line, line.doc), false)
    t.eq(markers.pos01(1),0)
  end)

  test('marqueurs modifiés ailleurs ou dossier redirigé, édition interrompue sans écraser',function()
    local fs = mockfs.new():install()
    local docs = 'D:\\Docs\\Assetto Corsa'
    local file = docs .. '\\AILineStudio\\markers\\spa.ini'
    fs:put(file, markers.encodeFile(list(2)))
    local loaded = assert(markers.load(docs,'spa'))
    t.ok(markers.save(docs,'spa',loaded))
    fs:put(file, markers.encodeFile(list(1)))
    local saved = markers.save(docs,'spa',loaded)
    local remaining = fs:get(file)
    fs.links[(docs .. '\\AILineStudio'):lower()] = true
    local redirected = markers.save(docs,'spa',list(4))
    mockfs.uninstall()
    t.ok(not saved)
    t.ok(not redirected)
    t.eq(remaining,markers.encodeFile(list(1)))
  end)
  test('Les séries partagées restent lisibles après une valeur invalide ou la série maximale', function()
    local sim = fakeSim()
    local ids = {track='spa'}
    for _,v in ipairs({'serial='..string.rep('9',400), 'serial=999999999999', 'noserial=35', 'serial=1e4'}) do
      sim.store[suite.RELOAD_KEY] = 'v=1;what=spline;key=spa;'..v
      t.ok(suite.lineGiven(suite.new('2.0.3'),sim,ids))
      t.eq(sim.store[suite.RELOAD_KEY], 'v=1;what=spline;key=spa;serial=1')
    end
    local lk = require('src/core/lines_key')
    sim.store[lk.KEY] = 'v=1;key=spa;active=0;serial='..string.rep('9',400)
    local c = assert(lk.claim(sim,ids,2))
    t.ok(sim.store[lk.KEY]:match(';serial=%d+$'))
    lk.release(sim,c)
  end)
  test('Marqueurs, coupure entre deux renommages et modification externe pendant la copie',function()
    local fs = mockfs.new():install()
    local docs = 'D:\\Docs\\Assetto Corsa'
    local file = docs .. '\\AILineStudio\\markers\\spa.ini'
    local atomic = require('src/core/atomic')
    local platform = require('src/core/platform')
    local old = file .. atomic.OLD
    local previous = markers.encodeFile(list(3))
    local external = markers.encodeFile(list(5))
    fs:put(old, previous)
    local loaded = assert(markers.load(docs,'spa'))
    local n, intact = #loaded, fs:get(old)==previous
    loaded[#loaded+1] = {pos=0.07,kind='narrow'}
    local ok = markers.save(docs,'spa',loaded)
    local reopened = assert(markers.load(docs,'spa'))
    local write = platform.writeFile
    platform.writeFile = function(path, data)
      local saved, err = write(path, data)
      fs:put(file,external)
      return saved,err
    end
    local saved, why = markers.save(docs,'spa',reopened)
    platform.writeFile = write
    local final = fs:get(file)
    mockfs.uninstall()
    t.eq(n,3)
    t.ok(intact and ok)
    t.eq(#reopened,4)
    t.eq(saved,false)
    t.eq(why,'changed')
    t.eq(final,external)
  end)
end
