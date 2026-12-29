-- Enregistrement « Nouveau circuit » (PDR §14.2, v1.2), sur disque simulé : noms affichés, copie intégrale,
-- circuit d'origine intact octet pour octet, écritures limitées au nouveau dossier, versions et copies de l'app
-- non recopiées, second tracé ajouté ensuite, cible étrangère refusée, panne en cours de copie.
local t = require('tests/lib')
local synth = require('tests/synth')
local mockfs = require('tests/mockfs')
local json = require('src/core/json')
local cc = require('src/core/circuit_copy')

local TRACKS = 'D:\\ac\\content\\tracks'
local C = TRACKS .. '\\don'
local GP = { circuit = 'don', layout = 'gp', dir = C .. '\\gp', name = 'Donington GP' }
local NAT = { circuit = 'don', layout = 'national', dir = C .. '\\national', name = 'Donington National' }

local ORIGINAL = synth.ai({ n = 60 })
local MODIFIED = synth.ai({ n = 80 })
local NATFIX = synth.ai({ n = 70 })

local function setup()
  local fs = mockfs.new()
  fs:put(C..'\\gp\\ai\\fast_lane_payloads.bin','generated')
  fs:put(C..'\\gp\\ai\\PIT_LANE.AI.CANDIDATE','unconfirmed')
  fs:put(C..'\\gp\\ai\\my_fast_lane.ai.candidate','custom')
  fs:put(C..'\\gp\\data\\pit_lane_payloads.bin','custom')
  fs:put(C .. '\\don.kn5', 'KN5-VISUEL')
  fs:put(C .. '\\physics.kn5', 'KN5-PHYSIQUE')
  fs:put(C .. '\\models_gp.ini', '[MODEL_0]\nFILE=don.kn5\n')
  fs:put(C .. '\\models_national.ini', '[MODEL_0]\nFILE=don.kn5\n')
  fs:put(C .. '\\extension\\ext_config.ini', '[X]\n')
  fs:put(C .. '\\gp\\ai\\fast_lane.ai', ORIGINAL)
  fs:put(C .. '\\gp\\ai\\WHK_AILineStudio\\fast_lane.original.ai', ORIGINAL)
  fs:put(C .. '\\gp\\data\\surfaces.ini', '[SURFACE_0]\nKEY=ROAD\n')
  fs:put(C .. '\\national\\ai\\fast_lane.ai', ORIGINAL)
  fs:put(C .. '\\ui\\gp\\ui_track.json', '{\n  "name": "Donington Park GP",\n  "pitboxes": "30",\n}\n')
  fs:put(C .. '\\ui\\gp\\preview.png', 'PREVIEW')
  fs:put(C .. '\\ui\\national\\ui_track.json', '{"name":"Donington Park National"}')
  -- Tracé déjà créé par l'app dans le circuit d'origine : jamais recopié.
  fs:put(C .. '\\gp_whk_old\\ai\\fast_lane.ai', MODIFIED)
  fs:put(C .. '\\gp_whk_old\\ai\\WHK_AILineStudio\\copy.json',
    json.encode({ app = 'WHK AI LineStudio', source = 'gp', id = 'gp_whk_old' }))
  fs:put(C .. '\\models_gp_whk_old.ini', 'x')
  fs:put(C .. '\\ui\\gp_whk_old\\ui_track.json', '{"name":"Old"}')
  return fs:install()
end

local function snapshot(fs)
  local s = {}
  for k, f in pairs(fs.files) do
    s[k] = f.data
  end
  return s
end

return function(test)
  test('noms affichés : le nom choisi remplace la partie commune ; tracé unique : le nom choisi', function()
    local m = cc.layoutNames({ 'Donington Park 2026 GP', 'Donington Park 2026 National' }, 'Donington WHK')
    t.eq(m['Donington Park 2026 GP'], 'Donington WHK GP')
    t.eq(m['Donington Park 2026 National'], 'Donington WHK National')
    m = cc.layoutNames({ 'Brands Hatch GP', 'Brands Hatch Indy' }, 'BH')
    t.eq(m['Brands Hatch Indy'], 'BH Indy')
    -- Partie commune au milieu d'un mot : coupée au mot précédent.
    m = cc.layoutNames({ 'Spa 2020', 'Spa 2021' }, 'Spa WHK')
    t.eq(m['Spa 2020'], 'Spa WHK 2020')
    t.eq(cc.layoutNames({ 'Monza' }, 'Monza WHK').Monza, 'Monza WHK')
    m = cc.layoutNames({ 'Alpha', 'Beta' }, 'X')
    t.eq(m.Alpha, 'X – Alpha')
    local tg = assert(cc.target(GP, TRACKS, 'Donington WHK'))
    t.eq(tg.id, 'don_whk_donington_whk')
    t.eq(tg.layoutDir, TRACKS .. '\\don_whk_donington_whk\\gp')
  end)

  test(
    'nouveau circuit : copie intégrale renommée, origine intacte, écritures dans le nouveau dossier seulement',
    function()
      local fs = setup()
      local before = snapshot(fs)
      local logStart = #fs.log
      local progress = {}
      local res = cc.save(GP, TRACKS, 'Donington WHK', { fast_lane = MODIFIED }, {
        name = 'Validé',
        progress = function(done, total)
          progress[#progress + 1] = { done, total }
        end,
      })
      mockfs.uninstall()
      t.ok(res.ok, res.error and res.error.key)
      t.ok(res.created)
      local N = TRACKS .. '\\don_whk_donington_whk'
      for k, data in pairs(before) do
        t.ok(fs.files[k] and fs.files[k].data == data, 'intact : ' .. k)
      end
      t.eq(fs:get(N .. '\\don.kn5'), 'KN5-VISUEL')
      t.eq(fs:get(N..'\\gp\\ai\\fast_lane_payloads.bin'),nil)
      t.eq(fs:get(N..'\\gp\\ai\\pit_lane.ai.candidate'),nil)
      t.eq(fs:get(N..'\\gp\\ai\\my_fast_lane.ai.candidate'),'custom')
      t.eq(fs:get(N..'\\gp\\data\\pit_lane_payloads.bin'),'custom')
      t.eq(fs:get(C..'\\gp\\ai\\fast_lane_payloads.bin'),'generated')
      t.eq(fs:get(C..'\\gp\\ai\\pit_lane.ai.candidate'),'unconfirmed')
      t.eq(fs:get(N .. '\\physics.kn5'), 'KN5-PHYSIQUE')
      t.eq(fs:get(N .. '\\models_gp.ini'), '[MODEL_0]\nFILE=don.kn5\n')
      t.eq(fs:get(N .. '\\extension\\ext_config.ini'), '[X]\n')
      t.eq(fs:get(N .. '\\gp\\ai\\fast_lane.ai'), MODIFIED, 'tracé courant corrigé')
      t.eq(fs:get(N .. '\\national\\ai\\fast_lane.ai'), ORIGINAL, 'autre tracé tel quel')
      t.eq(fs:get(N .. '\\ui\\gp\\preview.png'), 'PREVIEW')
      t.eq(fs:get(N .. '\\ui\\gp\\ui_track.json'), '{\n  "name": "Donington WHK GP",\n  "pitboxes": "30",\n}\n')
      t.eq(fs:get(N .. '\\ui\\national\\ui_track.json'), '{"name":"Donington WHK National"}')
      -- Ni les versions de l'app, ni ses copies de tracé ne sont recopiées ; la copie a ses propres sauvegardes.
      t.eq(fs:get(N .. '\\gp_whk_old\\ai\\fast_lane.ai'), nil)
      t.eq(fs:get(N .. '\\models_gp_whk_old.ini'), nil)
      t.eq(fs:get(N .. '\\ui\\gp_whk_old\\ui_track.json'), nil)
      t.eq(fs:get(N .. '\\gp\\ai\\WHK_AILineStudio\\fast_lane.original.ai'), ORIGINAL, 'origine de la copie')
      local m = json.decode(fs:get(N .. '\\' .. cc.MARKER))
      t.eq(m.source, 'don')
      t.ok(#progress > 0 and progress[#progress][1] == progress[#progress][2], 'progression jusqu’au bout')
      for k = logStart + 1, #fs.log do
        local op, path = fs.log[k]:match('^(%a+) (.*)$')
        if op ~= 'read' and op ~= 'list' then
          local lp, r = path:lower(), N:lower()
          t.ok(lp == r or lp:sub(1, #r + 1) == r .. '\\', 'écriture hors cible : ' .. fs.log[k])
        end
      end
    end
  )

  test('second tracé ajouté au même circuit ; sans modification : fichiers actuels du tracé source', function()
    local fs = setup()
    t.ok(cc.save(GP, TRACKS, 'Donington WHK', { fast_lane = MODIFIED }, {}).ok)
    local N = TRACKS .. '\\don_whk_donington_whk'
    fs:put(C .. '\\don.kn5', 'KN5-CHANGÉ') -- copie existante : rien n'est recopié
    local res = cc.save(NAT, TRACKS, 'Donington WHK', { fast_lane = NATFIX }, {})
    t.ok(res.ok, res.error and res.error.key)
    t.eq(res.created, false)
    t.eq(fs:get(N .. '\\national\\ai\\fast_lane.ai'), NATFIX)
    t.eq(fs:get(N .. '\\gp\\ai\\fast_lane.ai'), MODIFIED)
    t.eq(fs:get(N .. '\\don.kn5'), 'KN5-VISUEL')
    -- Tracé source corrigé sur place puis envoyé sans modification en cours.
    local fixed = synth.ai({ n = 75 })
    fs:put(C .. '\\national\\ai\\fast_lane.ai', fixed)
    res = cc.save(NAT, TRACKS, 'Donington WHK', {}, {})
    t.ok(res.ok, res.error and res.error.key)
    t.eq(fs:get(N .. '\\national\\ai\\fast_lane.ai'), fixed)
    res = cc.save(NAT, TRACKS, 'Donington WHK', {}, {})
    t.eq(res.error and res.error.key, 'save.err.nothing')
    mockfs.uninstall()
  end)

  test('cible étrangère : refus sans aucune écriture ; panne en cours de copie : tout est retiré', function()
    local fs = setup()
    fs:put(TRACKS .. '\\don_whk_autre\\readme.txt', 'x')
    local ops = fs.ops
    local r = cc.save(GP, TRACKS, 'Autre', { fast_lane = MODIFIED }, {})
    t.eq(r.ok, false)
    t.eq(r.error.key, 'save.copy.err.exists')
    t.eq(fs.ops, ops, 'aucune écriture')
    local before = snapshot(fs)
    fs.failures[#fs.failures + 1] = { op = 'copy', match = 'preview.png', error = 'disque plein' }
    r = cc.save(GP, TRACKS, 'Donington WHK', { fast_lane = MODIFIED }, {})
    t.eq(r.ok, false)
    for k in pairs(fs.files) do
      t.ok(before[k] ~= nil, 'fichier resté après la panne : ' .. k)
    end
    t.eq(fs.dirs[(TRACKS .. '\\don_whk_donington_whk'):lower()], nil)
    fs.failures = {}
    local again = cc.save(GP, TRACKS, 'Donington WHK', { fast_lane = MODIFIED }, { addPits = true })
    t.ok(again.ok, 'nouvel essai')
    t.eq(again.pits.err.key, 'pits.err.incomplete', 'KN5-VISUEL illisible signalé, enregistrement fait')
    mockfs.uninstall()
  end)
end
