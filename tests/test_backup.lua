-- R1–R8 sur un système de fichiers simulé, pannes et plantages compris.
local t = require('tests/lib')
local mockfs = require('tests/mockfs')
local backup = require('src/core/backup')
local versions = require('src/core/versions')
local json = require('src/core/json')

local L = 'D:\\AC\\content\\tracks\\circuit\\tracé A'
local AI = L .. '\\ai\\'
local DATA = L .. '\\data\\'
local WHK = AI .. 'WHK_AILineStudio\\'

local FAST = ('F'):rep(3000)
local PIT = ('P'):rep(800)
local HINTS = '[HINT_0]\r\nSTART=0.1\r\nEND=0.2\r\nVALUE=0.9\r\n'
local THIRD = {
  [AI .. 'fast_lane.ai.bak'] = 'bak tiers',
  [AI .. 'fast_lane.ai.candidate'] = 'candidat tiers',
  [L .. '\\ai\\autre_outil\\v1\\fast_lane.ai'] = "version d'un autre outil",
}

local function layout(opts)
  opts = opts or {}
  local fs = mockfs.new():install()
  fs:put(AI .. 'fast_lane.ai', FAST)
  fs:put(AI .. 'pit_lane.ai', PIT)
  fs:put(DATA .. 'drs_zones.ini', '[ZONE_0]\r\n')
  if not opts.noHints then
    fs:put(DATA .. 'ai_hints.ini', HINTS)
  end
  for p, d in pairs(THIRD) do
    fs:put(p, d)
  end
  return fs
end

local function thirdPartyIntact(fs)
  for p, d in pairs(THIRD) do
    t.eq(fs:get(p), d, 'fichier tiers modifié : ' .. p)
  end
end

local function originsIntact(fs)
  t.eq(fs:get(WHK .. 'fast_lane.original.ai'), FAST)
  t.eq(fs:get(WHK .. 'pit_lane.original.ai'), PIT)
end

local function count(events, kind)
  local n = 0
  for _, e in ipairs(events) do
    if e.kind == kind then
      n = n + 1
    end
  end
  return n
end

-- Aucune opération destructrice ne vise une origine.
local function noOriginTouched(fs)
  for _, line in ipairs(fs.log) do
    local op, p = line:match('^(%S+) (.*)$')
    if (op == 'delete' or op == 'move' or op == 'copy') and p:lower():find('%.original%.') then
      t.ok(p:lower():find('%.whk%.tmp$'), 'opération ' .. op .. ' sur une origine : ' .. p)
    end
  end
end

return function(test)
  test('un changement de session pendant la validation annule les deux écritures',function()
    local fs=layout()
    local st=assert(backup.open(L))
    local current=true
    local result=versions.save(st,{fast_lane='A',pit_lane='B'},{
      active=function() return current end,
      validate={pit_lane=function() current=false;return true end},
    })
    t.eq(result.ok,false)
    t.eq(fs:get(AI..'fast_lane.ai'),FAST)
    t.eq(fs:get(AI..'pit_lane.ai'),PIT)
  end)
  test('une sauvegarde concurrente après archivage reste intacte',function()
    local fs=layout()
    local st=assert(backup.open(L))
    local other=('X'):rep(#PIT)
    local result=versions.save(st,{fast_lane='A',pit_lane='B'},{validate={
      pit_lane=function() fs:put(AI..'pit_lane.ai',other);return true end,
    }})
    t.eq(result.ok,false)
    t.eq(fs:get(AI..'fast_lane.ai'),FAST)
    t.eq(fs:get(AI..'pit_lane.ai'),other)
  end)
  test('retour arrière, ne pas écraser une écriture tierce sur la première ligne',function()
    local fs=layout()
    local st=assert(backup.open(L))
    local result=versions.save(st,{fast_lane='A',pit_lane='B'},{validate={
      pit_lane=function() fs:put(AI..'fast_lane.ai','modifiée');return false end,
    }})
    t.eq(result.ok,false)
    t.eq(fs:get(AI..'fast_lane.ai'),'modifiée')
    t.eq(result.notRestored[1],'fast_lane')
    t.ok(st.manifest.pending)
  end)
  test('grille, exception du lecteur KN5 et mise à jour concurrente du modèle',function()
    local fs=layout()
    local layouts=require('src/core/layout_versions')
    local kn5=require('src/core/kn5_io')
    local st={whk={root=L,m=L..'\\models.ini',u=L..'\\ui\\ui_track.json',oldm='old',oldu=false}}
    fs:put(st.whk.m,'old')
    local old=kn5.load
    kn5.load=function() error('lecteur interrompu') end
    local ok,res=pcall(layouts.write,st,{m='A',u=false,files={['whkgrid_test.kn5']='image'}},function() end)
    kn5.load=old
    t.ok(ok and not res.ok)
    t.eq(fs:get(L..'\\whkgrid_test.kn5'),nil)
    t.eq(fs:get(st.whk.m),'old')
    res=layouts.write(st,{m='A',u=false},function()
      fs:put(st.whk.m,'autre')
      return {ok=false,error='interrompu'}
    end)
    t.eq(res.ok,false)
    t.eq(fs:get(st.whk.m),'autre')
    t.eq(res.notRestored[1],st.whk.m)
  end)
  test('validation interrompue au deuxième fichier, restitution complète',function()
    local fs=layout()
    local st=assert(backup.open(L))
    local opts={mode='version',validate={pit_lane=function() error('lecture interrompue') end}}
    local r=versions.save(st,{fast_lane='new',pit_lane='pit'},opts)
    t.ok(not r.ok)
    t.eq(fs:get(AI..'fast_lane.ai'),FAST)
    t.eq(fs:get(AI..'pit_lane.ai'),PIT)
    t.eq(fs:get(AI..'pit_lane.ai.whk.tmp'),nil)
    t.eq(st.manifest.pending,nil)
    thirdPartyIntact(fs)
  end)

  test('R1 : première ouverture, origines identiques, absence notée, fichiers tiers intacts', function()
    local fs = layout({ noHints = true })
    t.eq(backup.exists(L), false, 'aucune origine avant le premier import')
    local st, e = backup.open(L)
    t.ok(st, e and e.message)
    t.eq(backup.exists(L), true, 'origine trouvée sur le disque (écran Importer après redémarrage)')
    originsIntact(fs)
    t.eq(fs:get(WHK .. 'ai_hints.original.ini'), nil)
    t.eq(fs:get(WHK .. 'ideal_line.original.ai'), nil)
    local m = json.decode(fs:get(WHK .. 'manifest.json'))
    t.eq(m.files.ai_hints.origins[1].absent, true)
    t.eq(m.files.ideal_line.origins[1].absent, true)
    t.eq(m.files.fast_lane.origins[1].sha256, require('src/core/sha256').hex(FAST))
    t.eq(m.files.fast_lane.origins[1].size, #FAST)
    t.eq(m.appVersion, require('src/core/app_info').VERSION)
    t.eq(count(st.events, 'firstImport'), 1)
    thirdPartyIntact(fs)
    -- Réouverture : rien ne change.
    local before = fs:get(WHK .. 'manifest.json')
    local st2 = backup.open(L)
    t.eq(#st2.events, 0)
    t.eq(fs:get(WHK .. 'manifest.json'), before)
  end)

  test('R1 sur un vrai fichier de fixture : copie octet pour octet', function()
    local fs = mockfs.new():install()
    local real = t.readFile('tests/fixtures/ks_laguna_seca/ai/fast_lane.ai')
    fs:put(AI .. 'fast_lane.ai', real)
    t.ok(backup.open(L))
    t.eq(fs:get(WHK .. 'fast_lane.original.ai'), real)
  end)

  test("R2 : copie d'origine existante (manifeste perdu) adoptée, jamais écrasée", function()
    local fs = layout()
    fs:put(WHK .. 'fast_lane.original.ai', 'ORIGINE PLUS ANCIENNE')
    fs:put(WHK .. 'fast_lane.original.20250101-1200.ai', 'ORIGINE DATÉE')
    local st, e = backup.open(L)
    t.ok(st, e and e.message)
    t.eq(fs:get(WHK .. 'fast_lane.original.ai'), 'ORIGINE PLUS ANCIENNE')
    t.eq(fs:get(WHK .. 'fast_lane.original.20250101-1200.ai'), 'ORIGINE DATÉE')
    t.ok(count(st.events, 'adopted') >= 2)
    -- Le fichier en jeu diffère des origines adoptées : nouvelle origine datée (R4), rien d'écrasé.
    t.eq(count(st.events, 'newOrigin'), 1)
    local o = backup.currentOrigin(st, 'fast_lane')
    t.eq(fs:get(WHK .. o.file), FAST)
    noOriginTouched(fs)
  end)

  test("R3 : fichier écrit par l'app, réouverture sans nouvelle origine", function()
    local fs = layout()
    local st = assert(backup.open(L))
    local res = versions.save(st, { fast_lane = 'NOUVELLE LIGNE' }, { mode = 'overwrite' })
    t.ok(res.ok, res.error)
    t.eq(fs:get(AI .. 'fast_lane.ai'), 'NOUVELLE LIGNE')
    local st2 = assert(backup.open(L))
    t.eq(count(st2.events, 'newOrigin'), 0)
    originsIntact(fs)
    thirdPartyIntact(fs)
  end)

  test("R3 : jeu fermé à chaque étape d'un enregistrement, réouverture cohérente", function()
    local fs = layout()
    assert(backup.open(L))
    fs.ops = 0
    local st = assert(backup.open(L))
    local ops0 = fs.ops
    assert(versions.save(st, { fast_lane = 'LIGNE V2', ai_hints = HINTS .. '; v2\r\n' }, { mode = 'version' }).ok)
    local K = fs.ops - ops0
    mockfs.uninstall()
    t.ok(K > 5, 'opérations : ' .. K)
    for k = 1, K do
      fs = layout()
      assert(backup.open(L))
      st = assert(backup.open(L))
      fs.ops = 0
      fs.crashAt = k
      local ok, err = pcall(versions.save, st, { fast_lane = 'LIGNE V2', ai_hints = HINTS .. '; v2\r\n' }, {
        mode = 'version',
        name = 'v2',
      })
      t.ok(not ok and err == 'CRASH', "plantage attendu à l'étape " .. k)
      local st2, e = backup.open(L)
      t.ok(st2, 'étape ' .. k .. ' : ' .. tostring(e and e.message))
      if st2 then
        t.eq(count(st2.events, 'newOrigin'), 0, "fausse nouvelle origine à l'étape " .. k)
      end
      local f = fs:get(AI .. 'fast_lane.ai')
      t.ok(f == FAST or f == 'LIGNE V2', 'étape ' .. k)
      local h = fs:get(DATA .. 'ai_hints.ini')
      t.ok(h == HINTS or h == HINTS .. '; v2\r\n', 'étape ' .. k)
      originsIntact(fs)
      thirdPartyIntact(fs)
      for key in pairs(fs.files) do
        t.ok(not key:find('%.whk%.'), "temporaire restant à l'étape " .. k .. ' : ' .. key)
      end
      mockfs.uninstall()
    end
  end)

  test('R4 : mod mis à jour, nouvelle origine datée, ancienne gardée, signalé une seule fois', function()
    local fs = layout()
    assert(backup.open(L))
    fs.clock = fs.clock + 86400
    fs:put(AI .. 'fast_lane.ai', 'LIGNE DU MOD V2')
    local st = assert(backup.open(L))
    t.eq(count(st.events, 'newOrigin'), 1)
    local o = backup.currentOrigin(st, 'fast_lane')
    t.ok(o.file:match('^fast_lane%.original%.%d%d%d%d%d%d%d%d%-%d%d%d%d%.ai$'), o.file)
    t.eq(fs:get(WHK .. o.file), 'LIGNE DU MOD V2')
    t.eq(o.reason, 'modUpdate')
    originsIntact(fs)
    local st2 = assert(backup.open(L))
    t.eq(count(st2.events, 'newOrigin'), 0)
    -- Deux mises à jour dans la même minute : noms distincts.
    fs:put(AI .. 'fast_lane.ai', 'LIGNE DU MOD V3')
    local st3 = assert(backup.open(L))
    local o3 = backup.currentOrigin(st3, 'fast_lane')
    t.ok(o3.file ~= o.file)
    t.eq(fs:get(WHK .. o3.file), 'LIGNE DU MOD V3')
    t.eq(fs:get(WHK .. o.file), 'LIGNE DU MOD V2')
  end)

  test('R4 : fichier supprimé par une mise à jour, absence enregistrée sans rien effacer', function()
    local fs = layout()
    assert(backup.open(L))
    fs.files[(DATA .. 'ai_hints.ini'):lower()] = nil
    local st = assert(backup.open(L))
    t.eq(count(st.events, 'newOrigin'), 1)
    t.eq(backup.currentOrigin(st, 'ai_hints').absent, true)
    t.eq(fs:get(WHK .. 'ai_hints.original.ini'), HINTS)
  end)

  test('R5 : archivage avant enregistrement, versions nommées, rétention', function()
    local fs = layout()
    local st = assert(backup.open(L))
    assert(versions.setRetention(st, 3))
    for i = 1, 6 do
      fs.clock = fs.clock + 60
      local res = versions.save(st, { fast_lane = 'LIGNE ' .. i }, { mode = 'version', name = 'essai ' .. i })
      t.ok(res.ok, res.error)
    end
    local list = assert(versions.list(st))
    t.eq(#list, 3)
    t.eq(list[1].name, 'essai 6')
    t.eq(list[1].kind, 'save')
    -- Les fichiers des versions retenues existent et sont exacts.
    for _, e in ipairs(list) do
      local r = e.files.fast_lane
      t.eq(require('src/core/sha256').hex(fs:get(WHK .. r.path:gsub('/', '\\'))), r.sha256)
    end
    -- Les fichiers des versions retirées ont disparu, les origines restent.
    local n = 0
    for k in pairs(fs.files) do
      if k:find('\\versions\\', 1, true) then
        n = n + 1
      end
    end
    t.ok(n <= 3, 'fichiers de versions restants : ' .. n)
    originsIntact(fs)
    thirdPartyIntact(fs)
    noOriginTouched(fs)
  end)

  test('R5 : une version épinglée échappe à la rétention', function()
    local fs = layout()
    local st = assert(backup.open(L))
    assert(versions.setRetention(st, 1))
    fs.clock = fs.clock + 60
    assert(versions.save(st, { fast_lane = 'A' }, { mode = 'version', name = 'garder' }).ok)
    local keep = versions.list(st)[1]
    assert(versions.setPinned(st, keep.id, true))
    for i = 1, 3 do
      fs.clock = fs.clock + 60
      assert(versions.save(st, { fast_lane = 'B' .. i }, { mode = 'version', name = 'x' }).ok)
    end
    local found = false
    for _, e in ipairs(versions.list(st)) do
      found = found or e.id == keep.id
    end
    t.ok(found)
    t.eq(fs:get(WHK .. keep.files.fast_lane.path:gsub('/', '\\')), 'A')
  end)

  test('versions : renommer, supprimer (fichiers partagés gardés, origines intactes)', function()
    local fs = layout()
    local st = assert(backup.open(L))
    fs.clock = fs.clock + 60
    assert(versions.save(st, { fast_lane = 'A' }, { mode = 'version', name = 'a' }).ok)
    fs.clock = fs.clock + 60
    assert(versions.save(st, { fast_lane = 'B' }, { mode = 'version', name = 'b' }).ok)
    local list = versions.list(st)
    local n0 = #list
    local last = list[1]
    assert(versions.rename(st, last.id, 'renommée\n'))
    t.eq(versions.list(st)[1].name, 'renommée', 'caractères de contrôle retirés')
    t.eq(select(2, versions.rename(st, last.id, '   ')), 'nom vide')
    local victim = list[2]
    assert(versions.remove(st, victim.id))
    t.eq(#versions.list(st), n0 - 1)
    t.eq(select(2, versions.remove(st, victim.id)), 'version introuvable')
    -- Les fichiers encore utilisés par une autre entrée restent.
    for _, e in ipairs(versions.list(st)) do
      for _, r in pairs(e.files) do
        if r.path then
          t.ok(fs:get(WHK .. r.path:gsub('/', '\\')) ~= nil, 'fichier manquant : ' .. r.path)
        end
      end
    end
    -- Relecture depuis le disque : index valide.
    local st2 = assert(backup.open(L))
    t.eq(#assert(versions.list(st2)), n0 - 1)
    originsIntact(fs)
    noOriginTouched(fs)
  end)

  test("R6 : disque plein pendant l'enregistrement, fichier en jeu intact, message", function()
    local fs = layout()
    local st = assert(backup.open(L))
    fs.capacity = fs:used() + 2000
    local res = versions.save(st, { fast_lane = ('Z'):rep(5000) }, { mode = 'overwrite' })
    t.ok(not res.ok)
    t.ok(type(res.error) == 'string' and #res.error > 0)
    t.eq(fs:get(AI .. 'fast_lane.ai'), FAST)
    originsIntact(fs)
    -- Le cache d'empreintes n'annonce pas un contenu jamais écrit.
    local sha = require('src/core/sha256').hex
    t.eq(st.current.fast_lane.sha256, sha(FAST))
    fs.capacity = math.huge
    local st2 = assert(backup.open(L))
    t.eq(st2.current.fast_lane.sha256, sha(FAST))
    t.eq(count(st2.events, 'newOrigin'), 0)
  end)

  test('R6 : enregistrement de plusieurs fichiers, échec au second : tout ou rien', function()
    local fs = layout()
    local st = assert(backup.open(L))
    fs:fail('moveto', 'pit_lane.ai', 'accès refusé')
    local res = versions.save(st, { fast_lane = 'NOUVELLE', pit_lane = 'NOUVEAUX STANDS' }, { mode = 'version' })
    fs:clearFailures()
    t.ok(not res.ok)
    t.eq(res.failed, 'pit_lane')
    t.eq(#res.notRestored, 0)
    t.eq(fs:get(AI .. 'fast_lane.ai'), FAST, 'fast_lane remis')
    t.eq(fs:get(AI .. 'pit_lane.ai'), PIT)
    local sha = require('src/core/sha256').hex
    local st2 = assert(backup.open(L))
    t.eq(st2.current.fast_lane.sha256, sha(FAST))
    t.eq(count(st2.events, 'newOrigin'), 0)
    -- Même chose quand le premier fichier écrit était absent avant (ai_hints créé puis retiré).
    fs.files[(DATA .. 'ai_hints.ini'):lower()] = nil
    st = assert(backup.open(L))
    fs:fail('moveto', 'pit_lane.ai', 'accès refusé')
    res = versions.save(st, { pit_lane = 'X', ai_hints = HINTS }, { mode = 'overwrite' })
    fs:clearFailures()
    t.ok(not res.ok)
    t.eq(fs:get(DATA .. 'ai_hints.ini'), nil)
  end)

  test("R6 : fichier en jeu en lecture seule, rien n'est perdu", function()
    local fs = layout()
    local st = assert(backup.open(L))
    fs:fail('move', 'fast_lane.ai', 'accès refusé')
    local res = versions.save(st, { fast_lane = 'X' }, { mode = 'overwrite' })
    fs:clearFailures()
    t.ok(not res.ok)
    t.eq(fs:get(AI .. 'fast_lane.ai'), FAST)
    t.eq(st.current.fast_lane.sha256, require('src/core/sha256').hex(FAST))
  end)

  test("R7 : restauration de l'origine, y compris suppression d'un fichier créé par l'app", function()
    local fs = layout({ noHints = true })
    local st = assert(backup.open(L))
    assert(versions.save(st, { fast_lane = 'MODIF', ai_hints = HINTS }, { mode = 'version', name = 'm' }).ok)
    t.eq(fs:get(DATA .. 'ai_hints.ini'), HINTS)
    local res = versions.restore(st, { origin = 'first' })
    t.ok(res.ok, res.error)
    t.eq(fs:get(AI .. 'fast_lane.ai'), FAST)
    t.eq(fs:get(DATA .. 'ai_hints.ini'), nil)
    t.eq(res.archived.kind, 'beforeRestore')
    -- L'état d'avant restauration est lui-même restaurable.
    local back = versions.restore(st, { id = res.archived.id })
    t.ok(back.ok, back.error)
    t.eq(fs:get(AI .. 'fast_lane.ai'), 'MODIF')
    t.eq(fs:get(DATA .. 'ai_hints.ini'), HINTS)
    -- Réouverture : aucune fausse origine (suppression et contenus connus).
    local st2 = assert(backup.open(L))
    t.eq(count(st2.events, 'newOrigin'), 0)
    originsIntact(fs)
  end)

  test('R7 : copie endommagée, restauration refusée avant toute écriture', function()
    local fs = layout()
    local st = assert(backup.open(L))
    assert(versions.save(st, { fast_lane = 'MODIF' }, { mode = 'overwrite' }).ok)
    -- Altération d'une origine sur le disque (hors app).
    fs.files[(WHK .. 'fast_lane.original.ai'):lower()].data = 'ALTÉRÉ'
    local res = versions.restore(st, { origin = 'first' })
    t.ok(not res.ok and res.error:find('endommagée', 1, true))
    t.eq(fs:get(AI .. 'fast_lane.ai'), 'MODIF')
    t.eq(fs:get(WHK .. 'fast_lane.original.ai'), 'ALTÉRÉ', "jamais réécrite par l'app")
  end)

  test('R8 : disque plein au premier import, édition bloquée, fichiers en jeu intacts', function()
    local fs = layout()
    fs.capacity = fs:used() + 1000
    local st, e = backup.open(L)
    t.eq(st, nil)
    t.eq(e.code, 'E_ORIGIN')
    t.ok(e.blocked)
    t.eq(fs:get(AI .. 'fast_lane.ai'), FAST)
    thirdPartyIntact(fs)
    -- Une fois de la place libérée : l'import se fait.
    fs.capacity = math.huge
    t.ok(backup.open(L))
    originsIntact(fs)
  end)

  test('R8 : dossier de sauvegarde impossible à créer (droits)', function()
    local fs = layout()
    fs:fail('mkdir', 'whk_ailinestudio', 'accès refusé')
    local st, e = backup.open(L)
    t.eq(st, nil)
    t.eq(e.code, 'E_ORIGIN')
    t.ok(e.message:find('accès refusé', 1, true))
  end)

  test('manifeste endommagé : édition bloquée, manifeste jamais réécrit', function()
    local fs = layout()
    assert(backup.open(L))
    for _, bad in ipairs({ '{', '[]', '{"schema":1}', '{"schema":2,"files":{}}', ('\0'):rep(10) }) do
      fs:put(WHK .. 'manifest.json', bad)
      local st, e = backup.open(L)
      t.eq(st, nil)
      t.eq(e.code, 'E_MANIFEST')
      t.eq(fs:get(WHK .. 'manifest.json'), bad)
    end
  end)

  test("index des versions piégé : chemins hors dossier refusés, rien n'est supprimé", function()
    local fs = layout()
    local st = assert(backup.open(L))
    local evil = json.encode({
      schema = 1,
      retention = 1,
      entries = {
        {
          id = 'x',
          name = 'x',
          date = 1,
          kind = 'save',
          files = {
            fast_lane = { path = '../../fast_lane.ai', sha256 = ('0'):rep(64), size = 1 },
            pit_lane = { absent = true },
            ideal_line = { absent = true },
            ai_hints = { absent = true },
          },
        },
      },
    })
    fs:put(WHK .. 'versions.json', evil)
    local ok, e = versions.load(st)
    t.eq(ok, nil)
    t.ok(e:find('endommagé', 1, true))
    local res = versions.save(st, { fast_lane = 'X' }, { mode = 'overwrite' })
    t.ok(not res.ok)
    t.eq(fs:get(AI .. 'fast_lane.ai'), FAST)
    t.eq(fs:get(WHK .. 'versions.json'), evil)
  end)

  test('manifeste piégé : origine hors dossier, restauration refusée', function()
    local fs = layout()
    assert(backup.open(L))
    local m = json.decode(fs:get(WHK .. 'manifest.json'))
    m.files.fast_lane.origins[1].file = '..\\..\\..\\autre\\ai\\fast_lane.ai'
    fs:put(WHK .. 'manifest.json', json.encode(m))
    fs:put('D:\\AC\\content\\tracks\\circuit\\autre\\ai\\fast_lane.ai', FAST)
    local st = assert(backup.open(L))
    local res = versions.restore(st, { origin = 'first' })
    t.ok(not res.ok)
  end)

  test('dossier de tracé invalide', function()
    mockfs.new():install()
    for _, p in ipairs({ 'relatif', '\\\\serveur\\x', 'D:\\a\\..\\b', '' }) do
      local st, e = backup.open(p)
      t.eq(st, nil)
      t.eq(e.code, 'E_LAYOUT')
    end
  end)

  test('lien symbolique dans le dossier de sauvegarde : écriture refusée', function()
    local fs = layout()
    fs.links[(L .. '\\ai\\WHK_AILineStudio'):lower()] = true
    fs.dirs[(L .. '\\ai\\WHK_AILineStudio'):lower()] = true
    local st, e = backup.open(L)
    t.eq(st, nil)
    t.ok(e.blocked)
    t.eq(fs:get(AI .. 'fast_lane.ai'), FAST)
  end)

  test('J9 C1 : mod mis à jour pendant l’édition : nouvelle origine gardée, rien écrit', function()
    local fs = layout()
    local st = assert(backup.open(L))
    local MODV2 = ('M'):rep(3100)
    fs:put(AI .. 'fast_lane.ai', MODV2)
    local res = versions.save(st, { fast_lane = 'MA LIGNE' }, { mode = 'overwrite' })
    t.eq(res.ok, false)
    t.ok(res.newOrigin and res.newOrigin[1] == 'fast_lane', 'nouvelle origine signalée')
    t.eq(fs:get(AI .. 'fast_lane.ai'), MODV2, 'ligne du mod non écrasée')
    local origins = st.manifest.files.fast_lane.origins
    t.eq(#origins, 2)
    t.eq(fs:get(WHK .. origins[2].file:gsub('/', '\\')), MODV2, 'nouvelle origine copiée')
    -- Second essai, en connaissance de cause : écrit, la ligne du mod reste dans les origines.
    t.ok(versions.save(st, { fast_lane = 'MA LIGNE' }, { mode = 'overwrite' }).ok)
    t.eq(fs:get(AI .. 'fast_lane.ai'), 'MA LIGNE')
    originsIntact(fs)
  end)

  test('J9 C2 : une seule écriture à la fois sur un tracé', function()
    local fs = layout()
    local jobs = require('src/core/jobs')
    local platform = require('src/core/platform')
    local yield = platform.yield
    platform.yield = function()
      if jobs.inJob() then
        coroutine.yield()
      end
    end
    local st = assert(backup.open(L))
    assert(versions.save(st, { fast_lane = ('1'):rep(3000) }, { mode = 'version', name = 'v1' }).ok)
    local v1 = versions.list(st)[1]
    local job = jobs.start('save', function()
      return versions.save(st, { fast_lane = ('2'):rep(3000) }, { mode = 'overwrite' })
    end)
    job:step(os.clock, 0)
    t.ok(not job.done, 'enregistrement en cours sur plusieurs reprises')
    local ok, e = versions.remove(st, v1.id)
    t.eq(ok, false)
    t.eq(e, versions.BUSY)
    t.eq(versions.restore(st, { origin = 'first' }).busy, true)
    t.eq((versions.setRetention(st, 1)), false)
    while not job.done do
      job:step(os.clock, 1)
    end
    platform.yield = yield
    t.ok(job.result.ok, job.result.error)
    t.ok(versions.remove(st, v1.id), 'libre après la fin')
    t.eq(fs:get(AI .. 'fast_lane.ai'), ('2'):rep(3000))
  end)

  test('J9 C3 : deux instances sur le même tracé : la seconde refuse d’écrire', function()
    layout()
    local a = assert(backup.open(L))
    local b = assert(backup.open(L))
    assert(versions.save(a, { fast_lane = 'A' }, { mode = 'version', name = 'de A' }).ok)
    local res = versions.save(b, { fast_lane = 'B' }, { mode = 'overwrite' })
    t.eq(res.ok, false)
    t.ok(res.error:find('ailleurs', 1, true), res.error)
    t.eq((versions.rename(b, versions.list(a)[1].id, 'x')), false)
    -- Réimport : la seconde instance repart de l'état réel et peut écrire.
    local b2 = assert(backup.open(L))
    t.ok(versions.save(b2, { fast_lane = 'B' }, { mode = 'overwrite' }).ok)
    t.eq(#b2.manifest.files.fast_lane.origins, 1, 'pas de fausse nouvelle origine')
  end)

  test('J9 C5 : rétention 1 et mode version : l’état d’avant reste restaurable', function()
    local fs = layout()
    local st = assert(backup.open(L))
    assert(versions.setRetention(st, 1))
    local S1 = ('1'):rep(3000)
    assert(versions.save(st, { fast_lane = S1 }, { mode = 'version', name = 'v1' }).ok)
    local r = versions.save(st, { fast_lane = ('2'):rep(3000) }, { mode = 'version', name = 'v2' })
    t.ok(r.ok)
    t.ok(versions.restore(st, { id = r.archived.id }).ok, 'archive « avant » restaurable')
    t.eq(fs:get(AI .. 'fast_lane.ai'), S1)
  end)

  test('J9 C9 : jeu fermé pendant un enregistrement : signalé au prochain import', function()
    local fs = layout()
    local st = assert(backup.open(L))
    fs:fail('move', 'pit_lane.ai', 'jeu fermé')
    local res = versions.save(st, { fast_lane = 'N', pit_lane = 'NP' }, { mode = 'overwrite' })
    fs:clearFailures()
    t.eq(res.ok, false)
    -- Retour arrière complet : rien à signaler.
    local st2 = assert(backup.open(L))
    t.eq(count(st2.events, 'interrupted'), 0)
    -- Repère laissé (fermeture brutale entre deux fichiers) : signalé une fois.
    st2.manifest.pending = { archive = 'x', date = 1 }
    fs:put(WHK .. 'manifest.json', json.encode(st2.manifest))
    local st3 = assert(backup.open(L))
    t.eq(count(st3.events, 'interrupted'), 1)
    t.eq(count(assert(backup.open(L)).events, 'interrupted'), 0, 'signalé une seule fois')
  end)

  test('J9 M2 : rétention altérée dans versions.json : valeur par défaut, aucune version perdue', function()
    local fs = layout()
    local st = assert(backup.open(L))
    for i = 1, 4 do
      fs.clock = fs.clock + 60
      assert(versions.save(st, { fast_lane = ('V'):rep(3000 + i) }, { mode = 'version', name = 'v' .. i }).ok)
    end
    local n = #versions.list(st)
    local path = WHK .. versions.INDEX
    for _, bad in ipairs({ 0, -1, 0.5 }) do
      local idx = json.decode(fs:get(path))
      idx.retention = bad
      fs:put(path, json.encode(idx))
      local st2 = assert(backup.open(L))
      t.eq(versions.load(st2).retention, versions.RETENTION_DEFAULT)
      fs.clock = fs.clock + 60
      assert(versions.save(st2, { fast_lane = 'X' .. bad }, { mode = 'overwrite' }).ok)
      t.ok(#versions.list(st2) >= n, 'versions gardées')
      n = #versions.list(st2)
    end
  end)

  test('D21 : une ligne originale remplacée hors de l’application ne sert jamais de référence',function()
    local fs = layout()
    local s = require('tests/synth')
    local a, b = s.ai({n=200,radius=80}), s.ai({n=200,radius=130})
    local name = 'fast_lane.original.ai'
    fs:put(WHK .. name, a)
    local st = { ctx = {whk=WHK:sub(1,-2)}, current={},
      manifest={files={fast_lane={origins={{file=name, size=#a, sha256=require('src/core/sha256').hex(a)}}}}} }
    local ok1 = backup.pristineFast(st)
    fs:put(WHK .. name, b)
    local ok2 = backup.pristineFast(st)
    mockfs.uninstall()
    t.ok(ok1 ~= nil)
    t.ok(ok2 == nil)
  end)
end
