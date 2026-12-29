-- Modules purs de J3 : tâches de fond, traductions, réglages, session (bibliothèque, import, statuts).
local t = require('tests/lib')
local mockfs = require('tests/mockfs')
local realfs = require('tests/realfs')
local i18n = require('src/i18n/init')
local jobs = require('src/core/jobs')
local platform = require('src/core/platform')
local session = require('src/core/session')
local settings = require('src/core/settings')
local synth = require('tests/synth')
local scan = require('src/core/track_scan')

local TRACKS = 'D:\\AC\\content\\tracks'
local CFG = 'D:\\Docs\\cfg\\apps\\whk_ailinestudio'

local function readAll(p)
  local f = assert(io.open(p, 'rb'))
  local s = f:read('*a')
  f:close()
  return s
end

-- Fichiers Lua d'un dossier (récursif), via cmd (hors jeu seulement).
local function luaFiles(dir)
  local out = {}
  local h = io.popen('dir /s /b "' .. dir .. '\\*.lua" 2>nul')
  for line in h:lines() do
    out[#out + 1] = line
  end
  h:close()
  return out
end

local function track(fs, circuit, layout, name, withLine, length)
  local base = TRACKS .. '\\' .. circuit
  local dir = layout ~= '' and (base .. '\\' .. layout) or base
  local uiPath = layout ~= '' and (base .. '\\ui\\' .. layout .. '\\ui_track.json') or (base .. '\\ui\\ui_track.json')
  fs:put(uiPath, '{ "name": "' .. name .. '", "length": "' .. (length or 5000) .. '", "pitboxes": "20" }')
  if withLine then
    fs:put(dir .. '\\ai\\fast_lane.ai', synth.ai({ n = 50 }))
  else
    fs:put(dir .. '\\data\\surfaces.ini', '')
  end
  return dir
end

return function(test)
  test('tâches : reprise par tranches, progression, erreur attrapée', function()
    local steps = 0
    local job = jobs.start('x', function(j)
      for i = 1, 5 do
        steps = i
        j:report(i / 5, 'k')
        platform.yield()
        coroutine.yield()
      end
      return 'fin'
    end)
    -- Budget nul : une reprise par appel.
    local clock = function()
      return 0
    end
    t.eq(job:step(clock, -1), false)
    t.eq(steps, 1)
    t.eq(job.progress, 0.2)
    t.eq(job.label.key, 'k')
    local ok, res = job:finish()
    t.eq(ok, true)
    t.eq(res, 'fin')
    t.eq(job.progress, 1)
    local bad = jobs.start('y', function()
      error('boum', 0)
    end)
    local ok2, e = bad:finish()
    t.eq(ok2, false)
    t.ok(e:find('boum', 1, true))
  end)

  test('tâches : budget commun, annulation, inJob', function()
    local now = 0
    local clock = function()
      return now
    end
    local function worker(name, log)
      return jobs.start(name, function()
        for _ = 1, 3 do
          log[#log + 1] = name
          t.ok(jobs.inJob(), 'dans la tâche')
          now = now + 0.005 -- 5 ms de travail par tranche
          coroutine.yield()
        end
        return name
      end)
    end
    local log, done = {}, {}
    local a, b = worker('a', log), worker('b', log)
    a.onDone = function()
      done[#done + 1] = 'a'
    end
    b.onDone = function()
      done[#done + 1] = 'b'
    end
    -- Budget de 8 ms pour la frame : une tranche par tâche, sans affamer b.
    local list = jobs.stepAll({ a, b }, clock, 0.008)
    t.eq(#list, 2)
    t.eq(table.concat(log), 'ab')
    t.eq(list[1],b,'priorité inversée au prochain passage')
    b:cancel()
    for _ = 1, 5 do
      list = jobs.stepAll(list, clock, 0.008)
    end
    t.eq(#list, 0)
    t.eq(table.concat(done), 'a', 'onDone non appelé pour la tâche annulée')
    t.eq(b.cancelled, true)
    t.eq(jobs.inJob(), false, 'hors tâche')
    -- Une coroutine étrangère n'est pas une tâche.
    local co = coroutine.create(function()
      return jobs.inJob()
    end)
    local _, inside = coroutine.resume(co)
    t.eq(inside, false)
  end)

  test('traductions : FR complet, mêmes paramètres, pack validé', function()
    local en = i18n.reference()
    local strings={}
    for _, d in ipairs(i18n.DOMAINS) do
      local okEn, modEn = pcall(require, 'src/i18n/en/' .. d)
      local okFr, modFr = pcall(require, 'src/i18n/fr/' .. d)
      t.eq(okEn, okFr, 'domaine ' .. d .. ' présent dans les deux langues')
      if okEn then
        for k, v in pairs(modEn) do
          t.ok(modFr[k], 'clé FR manquante : ' .. k)
          t.ok(not strings[k], 'clé en double : '..k)
          strings[k]=modFr[k]
          t.eq(i18n.placeholders(modFr[k]), i18n.placeholders(v), 'paramètres de ' .. k)
        end
        for k in pairs(modFr) do
          t.ok(en[k], 'clé FR inconnue en anglais : ' .. k)
        end
      end
    end
    local text=require('src/core/json').encode({lang='fr',name='Français',version='2.0.0',strings=strings})
    t.ok(i18n.parsePack(text,true))
    t.eq(i18n.loadPack(text),'fr')
    t.ok(i18n.setLanguage('fr'))
    t.eq(i18n.t('step.edit'), 'Éditer')
    t.eq(i18n.t('import.status.warn', { n = 3 }), '3 problèmes')
    t.eq(i18n.t('clé.absente'), 'clé.absente')
    -- Pack : clés inconnues, paramètres changés, valeurs non texte et trop longues rejetées.
    local pack = '{"lang":"it","strings":{"step.edit":"Modifica","import.status.warn":"{x} problemi",'
      .. '"inconnue":"x","common.ok":5,"common.back":"'
      .. ('a'):rep(700)
      .. '"}}'
    local lang, rejected = i18n.loadPack(pack)
    t.eq(lang, 'it')
    t.eq(rejected, 4)
    t.ok(i18n.setLanguage('it'))
    t.eq(i18n.t('step.edit'), 'Modifica')
    t.eq(i18n.t('import.status.warn', { n = 2 }), '2 problems') -- retombe sur l'anglais
    t.eq(i18n.loadPack('{"lang":"en","strings":{}}'), nil)
    t.eq(i18n.loadPack('{"lang":"../x","strings":{}}'), nil)
    t.eq(i18n.loadPack('pas du json'), nil)
    i18n.unloadPack('it')
    i18n.unloadPack('fr')
    i18n.setLanguage('en')
  end)

  test('traductions : paramètres typés et unités', function()
    i18n.setLanguage('en')
    t.eq(i18n.format(7.24, 'm'), '7.2 m')
    t.eq(i18n.format(120, 'm'), '120 m')
    t.eq(i18n.format(25, 'kmh'), '90 km/h')
    t.eq(i18n.format(0.96, 'pct'), '96 %')
    t.eq(i18n.format(math.rad(12), 'deg'), '12°')
    t.eq(i18n.format(0 / 0, 'm'), '—')
    t.eq(i18n.format('x', 'm'), 'x')
    i18n.setUnits('imperial')
    t.eq(i18n.format(25, 'kmh'), '56 mph')
    t.eq(i18n.format(10, 'm'), '33 ft')
    i18n.setUnits('metric')
    t.eq(i18n.loadPack('{"lang":"fr","strings":{"common.ok":"OK"}}'),'fr')
    t.ok(i18n.setLanguage('fr'))
    t.eq(i18n.format(7.24, 'm'), '7,2 m')
    i18n.unloadPack('fr')
    t.eq(i18n.placeholders('a {gap:m} b {v:kmh} {n}'), 'gap:m,n,v:kmh')
    i18n.setLanguage('en')
  end)

  test('traductions : toute clé utilisée par l’interface existe', function()
    local en = i18n.reference()
    local fr = {}
    for _, d in ipairs(i18n.DOMAINS) do
      local ok, mod = pcall(require, 'src/i18n/fr/' .. d)
      if ok then
        for k, v in pairs(mod) do
          fr[k] = v
        end
      end
    end
    local root = realfs.cwd()
    local used = 0
    for _, dir in ipairs({ root .. '\\src\\ui', root .. '\\src\\core', root .. '\\src\\game' }) do
      for _, p in ipairs(luaFiles(dir)) do
        local src = readAll(p)
        for key in src:gmatch("[^%w_]t%('([%w_%.]+)'%s*[%),]") do
          used = used + 1
          t.ok(en[key], 'clé EN absente : ' .. key .. ' (' .. p .. ')')
          t.ok(fr[key], 'clé FR absente : ' .. key)
        end
        for key in src:gmatch("report%([^,]+, '([%w_%.]+)'") do
          t.ok(en[key] and fr[key], 'clé de tâche absente : ' .. key)
        end
      end
    end
    t.ok(used > 40, 'clés trouvées : ' .. used)
    -- Clés composées dans l'écran Importer.
    for i = 1, 4 do
      t.ok(en['import.s' .. i .. '.title'] and en['import.s' .. i .. '.text'])
    end
    for _, f in ipairs({ 'all', 'warn', 'ok', 'none' }) do
      t.ok(en['import.filter.' .. f] and fr['import.filter.' .. f], f)
    end
    for _, k in ipairs({ 'ok', 'warn', 'offset', 'none', 'unknown', 'unreadable' }) do
      t.ok(en['import.status.' .. k] and fr['import.status.' .. k], k)
    end
    for _, k in ipairs({ 'firstImport', 'newOrigin', 'adopted', 'recovered' }) do
      t.ok(en['import.ev.' .. k] and fr['import.ev.' .. k], k)
    end
    for _, k in ipairs({ 'E_LAYOUT', 'E_MANIFEST', 'E_ORIGIN', 'E_READ' }) do
      t.ok(en['backup.err.' .. k] and fr['backup.err.' .. k], k)
    end
    for _, k in ipairs({ 'notFound', 'link', 'notTrack' }) do
      t.ok(en['import.folder.' .. k] and fr['import.folder.' .. k], k)
    end
    -- Chaque étape de T-01 a son texte : identifiants relevés dans le module.
    local src = readAll(root .. '\\src\\core\\selftest.lua')
    local steps = 0
    for id in src:gmatch("step%(%s*'([%w]+)'") do
      steps = steps + 1
      t.ok(en['selftest.step.' .. id] and fr['selftest.step.' .. id], 'étape ' .. id)
    end
    t.ok(steps >= 15, 'étapes trouvées : ' .. steps)
    t.ok(en['selftest.step.crash'] and fr['selftest.step.crash'])
  end)

  test('réglages : bornes, valeurs illisibles, écriture atomique dans le dossier', function()
    local fs = mockfs.new():install()
    fs:put(
      CFG .. '\\settings.ini',
      '; mes notes\r\n[SETTINGS]\r\nretention=500\r\nlanguage=x1\r\n'
        .. 'lineWidth=nan\r\nshowGhost=0\r\nautre=garde\r\n'
    )
    local s = settings.load(CFG)
    t.eq(settings.get(s, 'retention'), 100)
    t.eq(settings.get(s, 'language'), 'en')
    t.eq(settings.get(s, 'lineWidth'), 0.6)
    t.eq(settings.get(s, 'showGhost'), false)
    t.eq(settings.set(s, 'pointStep', -4), 1.0)
    t.eq(settings.set(s, 'retention', 12.6), 13)
    t.ok(not pcall(settings.set, s, 'inconnu', 1))
    t.ok(settings.save(s))
    local text = fs:get(CFG .. '\\settings.ini')
    t.ok(text:find('; mes notes', 1, true), 'commentaire gardé')
    t.ok(text:find('autre=garde', 1, true), 'clé inconnue gardée')
    t.ok(text:find('retention=13', 1, true))
    t.eq(fs:get(CFG .. '\\settings.ini.whk.tmp'), nil)
    local again = settings.load(CFG)
    t.eq(settings.get(again, 'pointStep'), 1)
    t.eq(settings.cats(again).gt3, true)
    t.eq(settings.cats(again).f1, false)
    for mask = 0, 7 do
      local cats = { f1 = mask >= 4, gt3 = mask % 4 >= 2, touring = mask % 2 == 1 }
      settings.setCats(again, cats)
      t.ok(settings.save(again))
      local reload = settings.cats(settings.load(CFG))
      for k, v in pairs(cats) do t.eq(reload[k], v) end
    end
    -- Sans dossier : valeurs par défaut, aucune écriture.
    local none = settings.load(nil)
    t.eq(settings.get(none, 'units'), 'metric')
    t.eq(settings.save(none), false)
  end)

  test('session : bibliothèque groupée, statut, import avec sauvegarde', function()
    local fs = mockfs.new():install()
    track(fs, 'alpha', '', 'Alpha Ring', true)
    track(fs, 'beta', 'gp', 'Beta Park - GP', true)
    track(fs, 'beta', 'club', 'Beta Park - Club', false, 3200)
    local s = session.new({ tracksDir = TRACKS, settingsDir = CFG, inGame = { circuit = 'BETA', layout = 'gp' } })
    local ok, n = session.scanLibrary(s):finish()
    t.ok(ok, n)
    t.eq(n, 3)
    t.eq(#s.library, 2)
    t.eq(s.library[1].name, 'Alpha Ring')
    local beta = s.library[2]
    t.eq(beta.name, 'Beta Park')
    t.eq(beta.lengthM, 3200, 'plus court tracé')
    t.eq(beta.lengthMaxM, 5000, 'plus long tracé')
    t.eq(#beta.layouts, 2)
    local gp, club
    for _, l in ipairs(beta.layouts) do
      if l.layout == 'gp' then
        gp = l
      else
        club = l
      end
    end
    t.eq(session.layoutLabel(gp), 'GP')
    t.ok(session.isInGame(s, gp))
    t.ok(not session.isInGame(s, club))
    t.eq(session.statusOf(s, club).kind, 'none')
    t.eq(session.statusOf(s, gp).kind, 'unknown')
    -- Import : origine sauvegardée, fichiers lus.
    local ok2, r = session.import(s, gp, nil):finish()
    t.ok(ok2, r)
    t.ok(r.backup, 'sauvegarde faite')
    t.eq(r.readOnly, false)
    t.ok(r.loaded.fast and r.loaded.fast.n == 50)
    t.ok(fs:get(TRACKS .. '\\beta\\gp\\ai\\WHK_AILineStudio\\fast_lane.original.ai'), 'origine copiée')
    t.eq(s.current, r)
    -- Statut enregistré, relu, puis périmé si le fichier change de taille.
    session.recordStatus(s, gp, { problems = 2 })
    local s2 = session.new({ tracksDir = TRACKS, settingsDir = CFG })
    t.eq(session.statusOf(s2, gp).kind, 'warn')
    t.eq(session.statusOf(s2, gp).problems, 2)
    gp.files.fast_lane.size = gp.files.fast_lane.size + 20
    t.eq(session.statusOf(s2, gp).kind, 'unknown')
  end)

  test('circuit en jeu : trouvé, ou construit s’il est mal rangé', function()
    local fs = mockfs.new():install()
    track(fs, 'alpha', '', 'Alpha Ring', true)
    -- Mod sans ui_track.json : AC l'a chargé, l'app doit le proposer.
    fs:put(TRACKS .. '\\modx\\ai\\fast_lane.ai', synth.ai({ n = 60 }))
    local s = session.new({ tracksDir = TRACKS, inGame = { circuit = 'ModX', layout = '' } })
    session.scanLibrary(s):finish()
    t.ok(s.inGameLayout, 'tracé en jeu résolu')
    t.eq(s.inGameLayout.circuit:lower(), 'modx')
    t.ok(s.inGameLayout.hasLine)
    local found = false
    for _, g in ipairs(s.library) do
      found = found or g.circuit:lower() == 'modx'
    end
    t.ok(found, 'ajouté à la bibliothèque')
    -- Tracé déclaré : c'est le même objet que dans la liste.
    local s2 = session.new({ tracksDir = TRACKS, inGame = { circuit = 'ALPHA', layout = '' } })
    session.scanLibrary(s2):finish()
    t.eq(s2.inGameLayout, s2.library[1].layouts[1])
    -- Identifiants dangereux refusés.
    t.eq(scan.layoutFor(TRACKS, '..', ''), nil)
    t.eq(scan.layoutFor(TRACKS, 'alpha', '..\\..'), nil)
    t.eq(scan.layoutFor(TRACKS, 'absent', ''), nil)
  end)

  test('« Autre dossier… » : dossier du tracé déduit du fichier choisi', function()
    local fs = mockfs.new():install()
    local B = TRACKS .. '\\beta'
    t.eq(scan.folderFromFile(B .. '\\gp\\ai\\fast_lane.ai'), B .. '\\gp')
    t.eq(scan.folderFromFile(B .. '\\gp\\data\\ai_hints.ini'), B .. '\\gp')
    t.eq(scan.folderFromFile(B .. '\\ui\\ui_track.json'), B)
    t.eq(scan.folderFromFile(B .. '\\ui\\gp\\ui_track.json'), B .. '\\gp')
    t.eq(scan.folderFromFile(B .. '\\gp\\models.ini'), B .. '\\gp')
    t.eq(scan.folderFromFile('..\\x'), nil)
    -- Tracé déclaré, puis tracé sans ui_track.json mais avec ai/.
    track(fs, 'beta', 'gp', 'Beta Park - GP', true)
    local l = scan.validateFolder(scan.folderFromFile(B .. '\\gp\\ai\\fast_lane.ai'))
    t.ok(l and l.layout == 'gp')
    fs:put(TRACKS .. '\\loose\\ai\\fast_lane.ai', synth.ai({ n = 60 }))
    local l2, why = scan.validateFolder(TRACKS .. '\\loose')
    t.ok(l2, why)
    t.eq(l2.layout, '')
    t.eq(l2.circuit, 'loose')
    fs:put(B .. '\\club\\ai\\fast_lane.ai', synth.ai({ n = 60 }))
    local l3 = scan.validateFolder(B .. '\\club')
    t.ok(l3 and l3.circuit == 'beta' and l3.layout == 'club', 'tracé du circuit parent')
    fs:put(TRACKS .. '\\rien\\x.txt', '')
    local l4, why4 = scan.validateFolder(TRACKS .. '\\rien')
    t.eq(l4, nil)
    t.eq(why4, 'notTrack')
  end)

  test('session : en ligne, lecture seule et aucune écriture', function()
    local fs = mockfs.new():install()
    local dir = track(fs, 'alpha', '', 'Alpha Ring', true)
    local s = session.new({ tracksDir = TRACKS, online = true })
    session.scanLibrary(s):finish()
    local before = fs.ops
    local ok, r = session.import(s, s.library[1].layouts[1], nil):finish()
    t.ok(ok, r)
    t.eq(r.readOnly, true)
    t.eq(r.backup, nil)
    t.eq(fs.ops, before, 'aucune opération d’écriture')
    t.eq(fs:get(dir .. '\\ai\\WHK_AILineStudio\\fast_lane.original.ai'), nil)
  end)

  test('session : statut illisible ignoré, cache borné', function()
    local fs = mockfs.new():install()
    fs:put(CFG .. '\\status.json', '{"layouts":{"a/":{"size":"x"},"b/":{"size":10,"problems":0}}, "z": [')
    local s = session.new({ tracksDir = TRACKS, settingsDir = CFG })
    t.eq(next(s.status), nil, 'JSON invalide : cache vide')
    fs:put(CFG .. '\\status.json', '{"layouts":{"a/":{"size":"x"},"b/":{"size":10,"problems":0}}}')
    s = session.new({ tracksDir = TRACKS, settingsDir = CFG })
    t.eq(s.status['a/'], nil)
    t.eq(s.status['b/'].problems, 0)
    local old = session.STATUS_MAX
    session.STATUS_MAX = 3
    for i = 1, 6 do
      fs.clock = fs.clock + 1
      session.recordStatus(s, { circuit = 'c' .. i, layout = '', files = { fast_lane = { size = i } } }, {})
    end
    session.STATUS_MAX = old
    local count = 0
    for _ in pairs(s.status) do
      count = count + 1
    end
    t.eq(count, 3)
    t.ok(s.status['c6/'] and not s.status['c1/'])
  end)
end
