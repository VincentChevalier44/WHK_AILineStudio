-- Tests de fumée de l'interface : les écrans se dessinent hors jeu (faux CSP), à plusieurs tailles, sans erreur
-- Lua et sans clé de traduction manquante. Lecture seule des fixtures (session « en ligne » : aucune écriture).
local t = require('tests/lib')
local fakecsp = require('tests/fakecsp')
local realfs = require('tests/realfs')

local SIZES = { { 1440, 900 }, { 1008, 630 }, { 2304, 1440 }, { 1920, 1080 } }

local function freshModules()
  for name in pairs(package.loaded) do
    if name:match('^src/ui/') then
      package.loaded[name] = nil
    end
  end
end

-- Fait avancer toutes les tâches jusqu'à la fin (budget large : hors jeu, rien d'autre à faire).
local function drain(app, st)
  local jobs = require('src/core/jobs')
  for _ = 1, 100000 do
    if #st.jobs == 0 then
      return
    end
    st.jobs = jobs.stepAll(st.jobs, os.clock, 1)
  end
  error('tâches sans fin')
  return app
end

local function missingKeys()
  local i18n = require('src/i18n/init')
  local ref = i18n.reference()
  local miss = {}
  for _, s in ipairs(fakecsp.texts) do
    -- Une clé non traduite est rendue telle quelle : « domaine.quelquechose » sans espace.
    if type(s) == 'string' and s:match('^[%a]+%.[%w%.]+$') and not ref[s] and s:find('%a%.%a') then
      if not s:match('%.ai$') and not s:match('%.ini$') then
        miss[#miss + 1] = s
      end
    end
  end
  return miss
end

local truncated = {}

-- Vrai si le texte traduit de key a été dessiné pendant la dernière frame.
local function drew(key)
  local s = require('src/i18n/init').t(key)
  for _, x in ipairs(fakecsp.texts) do
    if x == s then
      return true
    end
  end
  return false
end

local function drawAll(app, st)
  local c0 = os.clock()
  for _, sz in ipairs(SIZES) do
    fakecsp.texts = {}
    app.draw(sz[1], sz[2])
    t.eq(st.ui.crash, nil, ('écran %s à %dx%d'):format(st.screen, sz[1], sz[2]))
    local miss = missingKeys()
    t.eq(#miss, 0, 'clés manquantes : ' .. table.concat(miss, ', '))
    -- Texte raccourci : toujours entre deux mots (jamais au milieu d'un mot), relevé pour la revue.
    local draw = require('src/ui/draw')
    for _, full in ipairs(draw.truncated) do
      truncated[('%s %dx%d : %s'):format(st.screen, sz[1], sz[2], full)] = true
    end
  end
  if os.getenv('WHK_SMOKE_VERBOSE') then
    print(('  drawAll %s %.3f s'):format(st.screen, os.clock() - c0))
  end
end

return function(test)
  test('écrans Import et Diagnostic dessinés hors jeu (Vallelunga club, Monaco)', function()
    fakecsp.install()
    freshModules()
    realfs.install()
    local ok, err = pcall(function()
      local app = require('src/ui/app')
      local st = app.init({
        tracksDir = realfs.cwd() .. '\\tests\\fixtures',
        settingsDir = nil,
        online = true,
        inGame = { circuit = 'ks_vallelunga', layout = 'club_circuit' },
        env = 'test',
      })
      drain(app, st)
      t.ok(st.session.library, 'bibliothèque')
      drawAll(app, st)
      local import = st.screens.import
      for _, target in ipairs({ { 'ks_vallelunga', 'club_circuit' }, { 'monaco_2020', '' } }) do
        local layout
        for _, g in ipairs(st.session.library) do
          for _, l in ipairs(g.layouts) do
            if l.circuit == target[1] and l.layout == target[2] then
              layout = l
            end
          end
        end
        t.ok(layout, 'tracé ' .. target[1])
        import.startImport(app, layout)
        drain(app, st)
        t.eq(st.screen, 'diagnostic')
        t.ok(st.session.current.readOnly, 'en ligne : lecture seule')
        -- Première frame : lance le diagnostic ; puis on le laisse finir.
        app.draw(1440, 900)
        drain(app, st)
        t.ok(st.ws and st.ws.result, 'diagnostic fait')
        if os.getenv('WHK_SMOKE_VERBOSE') then
          print(target[1], #st.ws.result.problems, #st.ws.result.skipped, #fakecsp.texts)
          for _, sk in ipairs(st.ws.result.skipped) do
            print('  skip', sk.id, sk.reason.key, sk.reason.params and sk.reason.params.message)
          end
        end
        drawAll(app, st)
        -- Légende des lignes de la carte (demande en jeu) : course colorée par la vitesse, voie des stands.
        t.ok(drew('map.legend.fastSpeed'), 'légende : ligne de course')
        t.ok(drew('map.legend.pit'), 'légende : voie des stands')
        -- Chaque problème sélectionné à tour de rôle, et chaque filtre.
        local u = st.ui.diagnostic
        for _, p in ipairs(st.ws.result.problems) do
          u.sel = p.uid
          app.draw(1440, 900)
          t.eq(st.ui.crash, nil, 'problème ' .. p.uid)
        end
        for _, f in ipairs({ 'grave', 'review', 'advice', 'all' }) do
          u.filter = f
          drawAll(app, st)
        end
        -- Ligne abîmée exprès (points écartés de 6 m, fin de boucle coupée) : des problèmes à afficher.
        local spline = require('src/core/spline_io')
        local workspace = require('src/core/workspace')
        local doc = spline.clone(st.ws.bundle.fast)
        for i = 200, 204 do
          doc.points[i].x = doc.points[i].x + 6
        end
        doc.n = doc.n - 40
        local broken = { fast = doc, pit = st.ws.bundle.pit, hints = st.ws.bundle.hints }
        t.ok(workspace.commit(st.ws, { key = 'diag.ui.cmdSafe', params = { n = 1 } }, broken))
        app.draw(1440, 900)
        drain(app, st)
        t.ok(#st.ws.result.problems > 0, 'problèmes détectés sur la ligne abîmée')
        for _, p in ipairs(st.ws.result.problems) do
          u.sel = p.uid
          drawAll(app, st)
        end
        -- Ignorer puis réafficher.
        local first = st.ws.result.problems[1]
        workspace.ignore(st.ws, first.uid, true)
        app.draw(1440, 900)
        drain(app, st)
        u.sel = first.uid
        drawAll(app, st)
        t.ok(#st.ws.result.ignored >= 1)
        workspace.ignore(st.ws, first.uid, false)
        t.ok(workspace.undo(st.ws), 'annulation')
        t.eq(workspace.dirty(st.ws), false, 'tout annulé : document revenu à l’origine')
        t.eq(#workspace.changedFiles(st.ws), 0)
        app.draw(1440, 900)
        drain(app, st)
        -- F1 cochée à Vallelunga, restaurée à Monaco. Un second clic la désélectionne.
        local restored = target[1] == 'monaco_2020'
        t.eq(st.ws.cats.f1, restored, 'sélection restaurée au changement de circuit')
        fakecsp.clicks['##catf1'] = true
        app.draw(1440, 900)
        drain(app, st)
        app.draw(1440, 900)
        t.eq(st.ws.cats.f1, not restored, 'interrupteur F1')
        t.eq(require('src/core/settings').cats(st.settings).f1, not restored)
        if restored then
          fakecsp.clicks['##catf1'] = true
          app.draw(1440, 900)
          drain(app, st)
          t.ok(st.ws.cats.f1, 'F1 cochée')
        end
        t.eq(st.ui.crash, nil)
        -- Écran Éditer : chaque virage, chaque courbe, chaque outil.
        app.go('editor')
        t.eq(st.screen, 'editor')
        drawAll(app, st)
        t.ok(drew('map.legend.edgeLeft'), 'légende éditeur : bord gauche')
        t.ok(drew('map.legend.edgeRight'), 'légende éditeur : bord droit')
        t.ok(drew('map.legend.brake'), 'légende éditeur : zones de freinage')
        local eu = st.ui.editor
        fakecsp.clicks['##viewracerelief']=true
        drawAll(app,st)
        t.ok(eu.view.road)
        fakecsp.clicks['##viewraceraise']=true
        drawAll(app,st)
        t.eq(eu.view.tilt,57)
        fakecsp.clicks['##viewraceflat']=true
        drawAll(app,st)
        t.eq(eu.view.road,nil)
        fakecsp.clicks['##raillayers']=true
        drawAll(app,st)
        t.eq(eu.leftPage,'layers')
        -- Calques : allumés tant qu'on ne clique pas (essai en jeu : ils s'éteignaient seuls), un clic les inverse.
        t.eq(eu.layers.line, true, 'calque ligne resté allumé')
        t.eq(eu.layers.pit, true, 'calque stands resté allumé')
        fakecsp.clicks['##laycourseline'] = true
        drawAll(app, st)
        t.eq(eu.layers.line, false, 'un clic éteint')
        fakecsp.clicks['##laycourseline'] = true
        drawAll(app, st)
        t.eq(eu.layers.line, true, 'un second clic rallume')
        -- Bords de piste : calque à part ; ligne éteinte, bords toujours là (et l'inverse).
        fakecsp.clicks['##laycourseline'] = true
        drawAll(app, st)
        t.ok(drew('map.legend.edgeLeft') and not drew('map.legend.fastSpeed'), 'bords seuls')
        fakecsp.clicks['##laycourseline'] = true
        fakecsp.clicks['##laycourseedges'] = true
        drawAll(app, st)
        t.eq(eu.layers.edges, false, 'calque bords éteint')
        t.ok(drew('map.legend.fastSpeed') and not drew('map.legend.edgeLeft'), 'ligne seule')
        fakecsp.clicks['##laycourseedges'] = true
        drawAll(app, st)
        fakecsp.clicks['##railtools']=true
        drawAll(app,st)
        for i = 1, #eu.cache.turns do
          eu.sel = i
          app.draw(1440, 900)
          t.eq(st.ui.crash, nil, 'virage ' .. i)
        end
        for _, mode in ipairs({ 'pedals', 'delta', 'speed' }) do
          eu.chart = mode
          drawAll(app, st)
        end
        for _, tool in ipairs({ 'draw', 'smooth', 'brake', 'speed', 'width', 'select' }) do
          eu.tool = tool
          drawAll(app, st)
        end
        -- Inspecteur en écriture (document de travail seulement : rien n'est écrit sur disque).
        st.ws.readOnly = false
        eu.sel = 1
        -- Inspecteur › Consignes : liste, ajout sur le virage, valeur, suppression (annulés plus bas).
        st.ui.editor.panel = 'hints'
        drawAll(app, st)
        local n0 = #st.ws.stack.undoList
        fakecsp.clicks['##hzAdd'] = true
        drawAll(app, st)
        t.eq(#st.ws.stack.undoList, n0 + 1, 'zone ajoutée (commande annulable)')
        st.ui.hintsPanel.sel = 1
        drawAll(app, st)
        fakecsp.clicks['##hzT+'] = true
        drawAll(app, st)
        fakecsp.clicks['##hzDel'] = true
        drawAll(app, st)
        t.eq(#st.ws.stack.undoList, n0 + 3, 'borne puis suppression')
        st.ui.editor.panel = 'corner'
        fakecsp.clicks['##smoothT'] = true
        app.draw(1440, 900)
        t.eq(st.ui.crash, nil)
        drawAll(app, st)
        while workspace.undo(st.ws) do
        end
        t.eq(workspace.dirty(st.ws), false, 'éditeur : tout annulé')
        -- Mode Stands : chaque outil, réglages, validation (document de travail seulement).
        eu.mode = 'pits'
        drawAll(app, st)
        for _, tool in ipairs({ 'gates', 'limiter', 'boxes', 'draw', 'select' }) do
          eu.pits.tool = tool
          drawAll(app, st)
        end
        eu.pits.white = 'entry'
        drawAll(app, st)
        eu.pits.white = nil
        fakecsp.clicks['##pitApply'] = true
        app.draw(1440, 900)
        t.eq(st.ui.crash, nil)
        drawAll(app, st)
        while workspace.undo(st.ws) do
        end
        t.eq(workspace.dirty(st.ws), false, 'stands : tout annulé')
        eu.mode = 'race'
        -- Écran Enregistrer : en lecture seule, puis avec une modification (plan préparé, rien n'est écrit :
        -- la session en ligne n'a pas d'état de sauvegarde).
        app.go('verify')
        t.eq(st.screen, 'verify')
        drawAll(app, st)
        drain(app, st)
        drawAll(app, st)
        st.ws.readOnly = false
        eu.sel = 1
        local d0 = spline.clone(st.ws.bundle.fast)
        d0.points[10].x = d0.points[10].x + 0.5
        workspace.commit(
          st.ws,
          { key = 'editor.cmd.move', params = { n = 1 } },
          { fast = d0, pit = st.ws.bundle.pit, hints = st.ws.bundle.hints }
        )
        app.draw(1440, 900)
        drain(app, st)
        drawAll(app, st)
        drain(app, st)
        drawAll(app, st)
        t.ok(st.ui.verify.plan, 'plan préparé')
        -- Mode « Nouveau tracé » : aperçu de la cible ou raison du refus, dessinés sans erreur.
        t.eq(st.ui.verify.mode,layout.layout=='' and 'newCircuit' or 'newLayout')
        t.ok(not st.ui.verify.expanded)
        t.ok(st.ui.verify.copyCheck ~= nil, 'cible du nouveau tracé évaluée')
        fakecsp.clicks['##vmodenewCircuit'] = true
        drawAll(app, st)
        t.eq(st.ui.verify.mode, 'newCircuit')
        t.eq(st.ui.verify.copyCheck.mode, 'newCircuit', 'cible du nouveau circuit évaluée')
        fakecsp.clicks['##saveOptions']=true
        drawAll(app,st)
        t.ok(st.ui.verify.expanded)
        fakecsp.clicks['##vmodeversion'] = true
        drawAll(app, st)
        t.eq(st.ui.verify.mode, 'version')
        fakecsp.clicks['##voptideal']=true
        drawAll(app,st)
        t.ok(st.ui.verify.opts.ideal)
        fakecsp.clicks['##vsave'] = true
        app.draw(1440, 900)
        drain(app, st)
        t.eq(st.ui.crash, nil)
        t.eq(st.ui.verify.saveJob,nil,'aucune écriture en ligne')
        while workspace.undo(st.ws) do
        end
        -- Écran En piste hors jeu : chaque mode, sans simulation.
        app.go('ontrack')
        t.eq(st.screen, 'ontrack')
        drawAll(app, st)
        st.ui.ontrack.mode = 'record'
        drawAll(app, st)
        app.update(0.016)
        -- Panneau du test en piste avec des mesures (dessiné dans l'écran Enregistrer plus bas).
        local car = { offs = 1, contacts = 0, cuts = 2, overtakes = 3, pitStops = 0, maxAccel = 6, maxDecel = 12 }
        car.laps, car.bestMs = 2, 91234
        st.ui.ontrack.run = { cars = { [1] = car }, elapsed = 120, done = false }
        app.go('verify')
        drawAll(app, st)
        t.ok(not st.ui.verify.expanded and not st.ui.verify.opts.ideal)
        t.eq(st.ui.verify.mode,layout.layout=='' and 'newCircuit' or 'newLayout')
        st.ui.ontrack.run.done = true
        drawAll(app, st)
        st.ui.ontrack.run = nil
        -- Réglages : la roue dentée ouvre l'écran, chaque onglet se dessine.
        fakecsp.clicks['##gear'] = true
        drawAll(app, st)
        t.eq(st.screen, 'settings')
        -- Hors des 4 étapes, l'étape 01 n'est pas allumée et reste cliquable (essai en jeu du 29/12/2026).
        fakecsp.clicks['##step1'] = true
        drawAll(app, st)
        t.eq(st.screen, 'import', 'étape 01 cliquable depuis les réglages')
        fakecsp.clicks['##gear'] = true
        drawAll(app, st)
        t.eq(st.screen, 'settings')
        local settingsStore = require('src/core/settings')
        local before = {}
        for k, spec in pairs(settingsStore.SCHEMA) do
          if spec[1] == 'bool' then
            before[k] = settingsStore.get(st.settings, k)
          end
        end
        for _, tab in ipairs({ 'general', 'langs', 'versions', 'shortcuts', 'autotest', 'about' }) do
          st.ui.settings.tab = tab
          drawAll(app, st)
        end
        for k, v in pairs(before) do
          t.eq(settingsStore.get(st.settings, k), v, 'réglage ' .. k .. ' inchangé sans clic')
        end
        -- Raccourcis : « Changer » attend une combinaison ; « Aucun » enregistre l'écart au défaut.
        st.ui.settings.tab = 'shortcuts'
        fakecsp.clicks['##scChangeundo'] = true
        drawAll(app, st)
        t.eq(st.ui.shortcuts.capturing, 'undo', 'saisie en attente')
        app.go('import')
        t.eq(st.ui.shortcuts.capturing, nil, 'saisie annulée en quittant')
        app.go('settings')
        fakecsp.clicks['##scNoneredo'] = true
        drawAll(app, st)
        t.eq(require('src/core/settings').get(st.settings, 'shortcuts'), 'redo:none')
        t.eq(app.shortcuts().byId.redo.state, 'unbound')
        fakecsp.clicks['##scDefredo'] = true
        drawAll(app, st)
        t.eq(require('src/core/settings').get(st.settings, 'shortcuts'), '')
        st.ui.settings.tab='about'
        drawAll(app,st)
        t.ok(drew('about.guide'))
        t.eq(st.updater,nil)
        fakecsp.clicks['##logCopy'] = true
        drawAll(app, st)
        t.ok(st.ui.about.msg ~= nil, 'copie du journal : message affiché')
        st.ui.settings.tab = 'general'
        app.update(0.016)
        st.ws.readOnly = true
        app.go('diagnostic')
      end
    end)
    if os.getenv('WHK_SMOKE_VERBOSE') then
      local list = {}
      for k in pairs(truncated) do
        list[#list + 1] = k
      end
      table.sort(list)
      print(('  textes raccourcis : %d'):format(#list))
      for _, k in ipairs(list) do
        print('    ' .. k)
      end
    end
    fakecsp.uninstall()
    freshModules()
    if not ok then
      error(err, 0)
    end
  end)
end
