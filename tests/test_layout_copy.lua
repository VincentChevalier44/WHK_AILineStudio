-- Enregistrement « Nouveau tracé » (PDR §14.1, v1.2), sur disque simulé : identifiant, refus (tracé à la racine,
-- cible étrangère), copie complète et renommée, tracé d'origine intact octet pour octet, écritures limitées aux
-- trois cibles permises, mise à jour d'une copie de l'app, panne en cours de copie (tout est retiré).
local t = require('tests/lib')
local synth = require('tests/synth')
local mockfs = require('tests/mockfs')
local json = require('src/core/json')
local lc = require('src/core/layout_copy')

local C = 'D:\\ac\\content\\tracks\\don'
local LAYOUT = { circuit = 'don', layout = 'gp', dir = C .. '\\gp', name = 'Donington GP' }

local ORIGINAL = synth.ai({ n = 60 })
local MODIFIED = synth.ai({ n = 80 })

local function setup()
  local fs = mockfs.new()
  fs:put(C..'\\gp\\ai\\fast_lane_payloads.bin','generated')
  fs:put(C..'\\gp\\ai\\PIT_LANE.AI.CANDIDATE','unconfirmed')
  fs:put(C..'\\gp\\ai\\my_fast_lane.ai.candidate','custom')
  fs:put(C..'\\gp\\data\\pit_lane_payloads.bin','custom')
  fs:put(C .. '\\don.kn5', 'KN5-VISUEL')
  fs:put(C .. '\\gp\\ai\\fast_lane.ai', ORIGINAL)
  fs:put(C .. '\\gp\\ai\\WHK_AILineStudio\\versions.json', 'SRC')
  fs:put(C .. '\\gp\\data\\surfaces.ini', '[SURFACE_0]\nKEY=ROAD\n')
  fs:put(C .. '\\gp\\map.png', 'PNG')
  fs:put(C .. '\\gp\\extension\\ext_config.ini', '[X]\n')
  fs:put(C .. '\\models_gp.ini', '[MODEL_0]\nFILE=don.kn5\n')
  fs:put(C .. '\\ui\\gp\\ui_track.json', '{\n  "name": "Donington GP",\n  "tags": ["gp",],\n}\n')
  fs:put(C .. '\\ui\\gp\\preview.png', 'PREVIEW')
  fs:put(C .. '\\national\\ai\\fast_lane.ai', ORIGINAL)
  fs:put(C .. '\\ui\\national\\ui_track.json', '{"name":"National"}')
  return fs:install()
end

-- Instantané des fichiers existants (clé -> données).
local function snapshot(fs)
  local s = {}
  for k, f in pairs(fs.files) do
    s[k] = f.data
  end
  return s
end

local function under(p, roots)
  for _, r in ipairs(roots) do
    r = r:lower()
    if p == r or p:sub(1, #r + 1) == r .. '\\' then
      return true
    end
  end
  return false
end

return function(test)
  test('échec partiel du nom ou du repère, reprise possible',function()
    for _,dest in ipairs({'ui_track.json','copy.json'}) do
      local fs=setup()
      local target=assert(lc.target(LAYOUT,'Essai'))
      local put=require('src/core/platform').writeFile
      local api=require('src/core/platform')
      api.writeFile=function(path,data)
        if path:sub(-#dest)==dest then put(path,data:sub(1,2));return false,'disque plein' end
        return put(path,data)
      end
      local ok,r=pcall(lc.save,LAYOUT,'Essai',{fast_lane=ORIGINAL},{})
      api.writeFile=put
      t.ok(ok and not r.ok)
      t.eq(lc.state(target,LAYOUT),'new',dest)
      t.ok(lc.save(LAYOUT,'Essai',{fast_lane=ORIGINAL},{}).ok)
      t.eq(fs:get(C..'\\gp\\ai\\fast_lane.ai'),ORIGINAL)
    end
  end)

  test(
    'identifiant : accents repliés, caractères refusés, longueur bornée ; tracé à la racine refusé',
    function()
      t.eq(lc.slug('GP corrigé – Été', 40), 'gp_corrige_ete')
      t.eq(lc.slug('  ***  ', 40), nil)
      t.eq(lc.slug('ÉCOLE', 40), 'ecole')
      t.eq(lc.cut('aé', 2), 'a', 'caractère accentué jamais coupé en deux')
      t.eq(lc.cut('aé', 3), 'aé')
      t.eq(lc.cut('€€', 4), '€')
      local tg = assert(lc.target(LAYOUT, string.rep('a', 200)))
      t.ok(#tg.id <= lc.ID_MAX, 'identifiant borné')
      t.eq(tg.id:sub(1, 7), 'gp_whk_')
      t.eq(tg.displayName, 'Donington GP – ' .. string.rep('a', 60))
      local _, e = lc.target({ circuit = 'x', layout = '', dir = 'D:\\ac\\content\\tracks\\x' }, 'WHK')
      t.eq(e.key, 'save.copy.err.root')
      _, e = lc.target(LAYOUT, '%%%')
      t.eq(e.key, 'save.copy.err.name')
    end
  )

  test('ui_track.json : seul le nom change, JSON non strict et guillemets échappés compris', function()
    t.eq(lc.renameUi('{"name": "A \\"B\\"", "x": 1,}', 'C "D"'), '{"name": "C \\"D\\"", "x": 1,}')
    t.eq(lc.renameUi('{"title": "A"}', 'B'), nil)
    t.eq(lc.renameUi('{"name": "coupé', 'B'), nil)
  end)

  test(
    'nouveau tracé : copie complète et renommée, origine intacte, écritures dans les trois cibles seulement',
    function()
      local fs = setup()
      local before = snapshot(fs)
      local logStart = #fs.log
      local res = lc.save(LAYOUT, 'Corrigé', { fast_lane = MODIFIED }, { name = 'Corrigé' })
      mockfs.uninstall()
      t.ok(res.ok, res.error and res.error.key)
      t.ok(res.created, 'créé')
      local id = res.target.id
      t.eq(id, 'gp_whk_corrige')
      local N = C .. '\\' .. id
      -- Tracé d'origine (et tout le reste du circuit) identique octet pour octet.
      for k, data in pairs(before) do
        t.ok(fs.files[k] and fs.files[k].data == data, 'intact : ' .. k)
      end
      -- Copie.
      t.eq(fs:get(N .. '\\ai\\fast_lane.ai'), MODIFIED)
      t.eq(fs:get(N..'\\ai\\fast_lane_payloads.bin'),nil)
      t.eq(fs:get(N..'\\ai\\pit_lane.ai.candidate'),nil)
      t.eq(fs:get(N..'\\ai\\my_fast_lane.ai.candidate'),'custom')
      t.eq(fs:get(N..'\\data\\pit_lane_payloads.bin'),'custom')
      t.eq(fs:get(C..'\\gp\\ai\\fast_lane_payloads.bin'),'generated')
      t.eq(fs:get(C..'\\gp\\ai\\pit_lane.ai.candidate'),'unconfirmed')
      t.eq(fs:get(N .. '\\map.png'), 'PNG')
      t.eq(fs:get(N .. '\\extension\\ext_config.ini'), '[X]\n')
      t.eq(fs:get(N .. '\\data\\surfaces.ini'), '[SURFACE_0]\nKEY=ROAD\n')
      t.eq(fs:get(C .. '\\models_' .. id .. '.ini'), '[MODEL_0]\nFILE=don.kn5\n')
      t.eq(fs:get(C .. '\\ui\\' .. id .. '\\preview.png'), 'PREVIEW')
      local ui = fs:get(C .. '\\ui\\' .. id .. '\\ui_track.json')
      t.eq(ui, '{\n  "name": "Donington GP – Corrigé",\n  "tags": ["gp",],\n}\n')
      -- Versions du tracé d'origine non recopiées ; la copie a ses propres sauvegardes, origine = copie.
      t.eq(fs:get(N .. '\\ai\\WHK_AILineStudio\\versions.json') == 'SRC', false)
      t.eq(fs:get(N .. '\\ai\\WHK_AILineStudio\\fast_lane.original.ai'), ORIGINAL)
      local m = json.decode(fs:get(N .. '\\ai\\WHK_AILineStudio\\copy.json'))
      t.eq(m.source, 'gp')
      t.eq(m.id, id)
      -- Toutes les opérations qui modifient le disque sont dans les trois cibles.
      local roots = { N, C .. '\\models_' .. id .. '.ini', C .. '\\ui\\' .. id }
      for k = logStart + 1, #fs.log do
        local op, path = fs.log[k]:match('^(%a+) (.*)$')
        if op ~= 'read' and op ~= 'list' then
          t.ok(under(path:lower(), roots), 'écriture hors cible : ' .. fs.log[k])
        end
      end
    end
  )

  test(
    'copie de l’app existante : mise à jour sans recopie ; cible étrangère : refus sans aucune écriture',
    function()
      local fs = setup()
      local first = lc.save(LAYOUT, 'Corrigé', { fast_lane = MODIFIED }, { name = 'v1' })
      t.ok(first.ok, first.error and first.error.key)
      fs:put(C .. '\\gp\\map.png', 'PNG2') -- l'original change : la copie existante n'est pas recopiée
      local again = synth.ai({ n = 90 })
      local res = lc.save(LAYOUT, 'Corrigé', { fast_lane = again }, { name = 'v2' })
      t.ok(res.ok, res.error and res.error.key)
      t.eq(res.created, false)
      t.eq(fs:get(C .. '\\gp_whk_corrige\\ai\\fast_lane.ai'), again)
      t.eq(fs:get(C .. '\\gp_whk_corrige\\map.png'), 'PNG')
      -- Cible occupée par autre chose (dossier sans marqueur, ou models_*.ini isolé).
      fs:put(C .. '\\gp_whk_autre\\readme.txt', 'x')
      fs:put(C .. '\\models_gp_whk_tiers.ini', 'y')
      local snap = snapshot(fs)
      local ops = fs.ops
      for _, name in ipairs({ 'Autre', 'Tiers' }) do
        local r = lc.save(LAYOUT, name, { fast_lane = MODIFIED }, {})
        t.eq(r.ok, false)
        t.eq(r.error.key, 'save.copy.err.exists')
      end
      t.eq(fs.ops, ops, 'aucune écriture')
      for k, data in pairs(snap) do
        t.ok(fs.files[k] and fs.files[k].data == data, 'intact : ' .. k)
      end
      mockfs.uninstall()
    end
  )

  test('panne pendant la copie : tout ce qui a été créé est retiré, l’origine est intacte', function()
    local fs = setup()
    local before = snapshot(fs)
    fs.failures[#fs.failures + 1] = { op = 'copy', match = 'preview.png', error = 'disque plein' }
    local res = lc.save(LAYOUT, 'Corrigé', { fast_lane = MODIFIED }, {})
    t.eq(res.ok, false)
    t.eq(res.error.key, 'save.copy.err.write')
    for k in pairs(fs.files) do
      t.ok(before[k] ~= nil, 'fichier resté après la panne : ' .. k)
    end
    for k, data in pairs(before) do
      t.ok(fs.files[k] and fs.files[k].data == data, 'intact : ' .. k)
    end
    t.eq(fs.dirs[(C .. '\\gp_whk_corrige'):lower()], nil)
    t.eq(fs.dirs[(C .. '\\ui\\gp_whk_corrige'):lower()], nil)
    -- Nouvel essai après la panne : la cible est libre, la copie se fait.
    fs.failures = {}
    local ok = lc.save(LAYOUT, 'Corrigé', { fast_lane = MODIFIED }, {})
    t.ok(ok.ok, ok.error and ok.error.key)
    mockfs.uninstall()
  end)

  test(
    'sans modification : la copie reprend les fichiers corrigés, le source est remis à l’origine (état archivé)',
    function()
      local backup = require('src/core/backup')
      local versions = require('src/core/versions')
      local fs = setup()
      fs.files[(C .. '\\gp\\ai\\WHK_AILineStudio\\versions.json'):lower()] = nil
      local st = assert(backup.open(LAYOUT.dir))
      t.eq(versions.describe(st).kind, 'origin')
      -- Correction enregistrée dans le tracé lui-même (mode « Version dans ce tracé »).
      local saved = versions.save(st, { fast_lane = MODIFIED }, { mode = 'version', name = 'Corrigé' })
      t.ok(saved.ok, saved.error)
      local d = versions.describe(st)
      t.eq(d.kind, 'version')
      t.eq(d.entry.name, 'Corrigé')
      -- Rien à enregistrer sur une copie existante : refus ; à la création : copie des fichiers actuels.
      local res = lc.save(LAYOUT, 'Validé', {}, { name = 'Validé', resetSource = st })
      t.ok(res.ok, res.error and res.error.key)
      t.ok(res.created)
      t.eq(#res.written, 0)
      t.eq(fs:get(C .. '\\gp_whk_valide\\ai\\fast_lane.ai'), MODIFIED, 'la copie garde la correction')
      t.eq(fs:get(C .. '\\gp_whk_valide\\ai\\WHK_AILineStudio\\fast_lane.original.ai'), MODIFIED)
      t.ok(res.reset and res.reset.ok, res.reset and res.reset.error)
      t.eq(fs:get(C .. '\\gp\\ai\\fast_lane.ai'), ORIGINAL, 'source remis à l’origine')
      t.eq(versions.describe(st).kind, 'origin')
      local list = versions.list(st)
      t.eq(list[1].kind, 'beforeRestore', 'état corrigé archivé avant la remise à l’origine')
      local again = lc.save(LAYOUT, 'Validé', {}, {})
      t.eq(again.ok, false)
      t.eq(again.error.key, 'save.err.nothing')
      mockfs.uninstall()
    end
  )

  test('ui_track.json sans nom : refus avant toute écriture', function()
    local fs = setup()
    fs:put(C .. '\\ui\\gp\\ui_track.json', '{"description":"x"}')
    local ops = fs.ops
    local res = lc.save(LAYOUT, 'Corrigé', { fast_lane = MODIFIED }, {})
    mockfs.uninstall()
    t.eq(res.ok, false)
    t.eq(res.error.key, 'save.copy.err.ui')
    t.eq(fs.ops, ops, 'aucune écriture')
  end)
end
