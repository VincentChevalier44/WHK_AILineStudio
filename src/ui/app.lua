-- Contrôleur de la fenêtre principale : état de l'interface, en-tête (4 étapes), routeur d'écrans, dialogues,
-- tâches de fond. Aucune lecture ni écriture de fichier ici : tout passe par src/core (PDR §4).
local draw = require('src/ui/draw')
local i18n = require('src/i18n/init')
local jobs = require('src/core/jobs')
local scale = require('src/ui/scale')
local selftest = require('src/core/selftest')
local session = require('src/core/session')
local autosave = require('src/core/autosave')
local langpacks = require('src/core/langpacks')
local log = require('src/core/log')
local platform = require('src/core/platform')
local settings = require('src/core/settings')
local shortcutsCore = require('src/core/shortcuts')
local theme = require('src/ui/theme')
local widgets = require('src/ui/widgets')
local upper = require('src/i18n/init').upper

local M = {}
local c = theme.c
local t = i18n.t

M.HEADER_H = 44 -- px logiques
M.SETTINGS_DELAY_S = 1 -- s : délai avant l'écriture des réglages modifiés
M.FOOTER_H = 28

---@class app.State
---@field session session.State
---@field settings settings.Store
---@field screen string
---@field screens table<string, table>
---@field dialog table?
---@field jobs jobs.Job[]
---@field ui table           -- état propre à chaque écran
---@field closeRequested boolean
---@field selftest selftest.Store
---@field env string

local state
local autosaveTick

---Initialise l'app (une fois).
---@param opts table -- tracksDir, settingsDir, online, inGame, game (fonction), sim (src/game/sim.lua), env
---@return app.State
function M.init(opts)
  -- Journal local (§15.8) : ouvert d'abord, pour noter la suite du lancement.
  if opts.settingsDir then
    log.open(opts.settingsDir)
  end
  local g = opts.inGame
  log.info('start', {
    version = require('src/core/app_info').VERSION,
    env = opts.env,
    inGame = g and (tostring(g.circuit) .. '/' .. tostring(g.layout)) or 'non',
  })
  local store = settings.load(opts.settingsDir)
  require('src/ui/real_view').setGuardDir(opts.settingsDir)
  -- Packs de langue installés chargés avant d'appliquer la langue réglée (sinon retour silencieux à l'anglais).
  local packs = langpacks.new(opts.settingsDir)
  langpacks.scan(packs)
  local preferred=settings.get(store,'language')
  langpacks.localCatalog(packs,opts.appDir,preferred)
  if not i18n.setLanguage(preferred) then
    i18n.setLanguage('en')
    settings.set(store,'language','en')
  end
  i18n.setUnits(settings.get(store, 'units'))
  if not opts.tracksDir then
    error(t('common.noTracks'), 0)
  end
  local tests = selftest.load(opts.settingsDir)
  opts.canWrite = function()
    return selftest.passed(tests, 'T-01', opts.env)
  end
  state = {
    session = session.new(opts),
    selftest = tests,
    env = opts.env,
    settings = store,
    screen = 'import',
    screens = {
      import = require('src/ui/screens/import'),
      diagnostic = require('src/ui/screens/diagnostic'),
      editor = require('src/ui/screens/editor'),
      verify = require('src/ui/screens/verify'),
      ontrack = require('src/ui/screens/ontrack'),
      settings = require('src/ui/screens/settings'),
    },
    jobs = {},
    ui = {},
    game = opts.game,
    sim = opts.sim, -- src/game/sim.lua en jeu ; nil hors jeu
    window = opts.window, -- src/game/window.lua en jeu
    appDir = opts.appDir,
    appsDir = opts.appsDir, -- apps/lua (autres apps WHK Racing)
    controlsPath = opts.controlsPath,
    perf = opts.perf, -- coût par frame mesuré par le point d'entrée (ms)
    actions = { restartSession = opts.sim and opts.sim.restartSession or nil },
    documentsDir = opts.documentsDir, -- Documents/Assetto Corsa (marqueurs de la suite)
    suite = require('src/core/suite').new(require('src/core/app_info').VERSION),
  }
  state.suite.onApp = function(name, release) log.info('suite.ack', { app = name, release = release }) end
  state.suite.onPublish = log.info
  state.langpacks = packs
  if opts.recovered then
    local r = opts.recovered
    log.warn('update.recover', { outcome = r.outcome, from = r.from, to = r.to })
    M.dialog({
      title = t('update.title'),
      body = t('update.recover.' .. r.outcome, { from = r.from or '', to = r.to or '' }),
      color = r.outcome == 'failed' and c.error or c.accent,
      buttons = { { label = t('common.ok'), style = 'gold' } },
    })
  end
  -- Combinaisons prises (liste interdite du §15.6 et controls.ini), lues une fois au lancement.
  state.taken, state.controlsInfo = shortcutsCore.collectTaken(opts.controlsPath, 'WHK_AILineStudio')
  M.run(session.scanLibrary(state.session))
  return state
end

---Raccourcis résolus (choix de l'utilisateur, conflits, vérifications T-15 / T-16), recalculés seulement quand
---l'un de ces éléments change.
---@return shortcuts.State
function M.shortcuts()
  local st = state
  local text = settings.get(st.settings, 'shortcuts')
  local p15 = selftest.passed(st.selftest, 'T-15', st.env)
  local p16 = selftest.passed(st.selftest, 'T-16', st.env)
  if st.shortcutsKey~=text or st.localKeys~=p15 or st.globalKeys~=p16 or not st.shortcutsState then
    local user = shortcutsCore.decodeUser(text)
    st.shortcutsState = shortcutsCore.resolve(nil, user, st.taken, { ['T-15'] = p15, ['T-16'] = p16 })
    st.shortcutsKey,st.localKeys,st.globalKeys=text,p15,p16
  end
  return st.shortcutsState
end

-- Clavier de la fenêtre (ImGui) et clavier global (CSP), au format attendu par shortcuts.pressed.
M.WINDOW_KEYS = {
  down = function(k)
    return ui.keyboardButtonDown(k)
  end,
  pressed = function(k)
    return ui.keyboardButtonPressed(k, false)
  end,
}
local GLOBAL_SCOPE = {global=true}
local GLOBAL_KEYS = {
  down = function(k)
    return ac.isKeyDown(k)
  end,
  pressed = function(k)
    return ac.isKeyPressed(k)
  end,
}

---@return app.State
function M.state()
  return state
end

---Ajoute une tâche à faire avancer à chaque frame.
---@param job jobs.Job
function M.run(job)
  state.jobs[#state.jobs + 1] = job
end

-- Sauvegarde automatique de la session (§16) ---------------------------------------------------------------------
-- Pour chaque nouveau document : recherche d'une session à reprendre (tâche), proposition, puis seulement ensuite
-- sauvegardes toutes les autosave.INTERVAL_S s si le document a changé. Ses tâches ont leur propre liste : elles ne
-- bloquent ni annuler / rétablir ni l'indicateur des tâches de l'utilisateur.

local function autosaveJob(as, name, fn, done)
  local job = jobs.start(name, fn)
  job.onDone = function(j)
    as.job = nil
    done(j.ok, j.ok and j.result or tostring(j.error))
  end
  as.job = job
end

local function autosaveActive(as, sess)
  as.sess = sess or autosave.new(state.settings.dir, as.circuit, as.layout)
  as.phase = as.sess and 'active' or 'off'
end

local function autosaveOffer(as, info)
  local ws = as.ws
  local dir = state.settings.dir
  local date = info.savedAt and os.date('%d/%m/%Y %H:%M', info.savedAt) or '—'
  M.dialog({
    title = t('autosave.title'),
    body = t('autosave.offer', { date = date, undo = info.undo or 0 })
      .. (info.truncated and ('\n' .. t('autosave.truncated')) or ''),
    buttons = {
      {
        label = t('autosave.ignore'),
        style = 'dark',
        action = function()
          log.info('autosave.ignored')
          autosaveActive(as)
        end,
      },
      {
        label = t('autosave.resume'),
        style = 'gold',
        action = function()
          as.phase = 'loading'
          autosaveJob(as, 'autosave', function()
            return { autosave.load(dir, as.circuit, as.layout, ws) }
          end, function(ok, r)
            local sess, why = ok and r[1], ok and r[2] or r
            if sess then
              log.info('autosave.restored', { undo = type(why) == 'table' and why.undo or nil })
              autosaveActive(as, sess)
            else
              log.warn('autosave.loadFailed', { reason = tostring(why), detail = ok and r[3] or nil })
              autosaveActive(as)
              M.dialog({
                title = t('autosave.title'),
                body = t('autosave.loadFailed', { reason = t('autosave.why.' .. tostring(why)) }),
                color = c.error,
                buttons = { { label = t('common.ok'), style = 'gold' } },
              })
            end
          end)
        end,
      },
    },
  })
end

autosaveTick = function()
  local ws, dir = state.ws, state.settings.dir
  local as = state.autosave
  if not ws or not dir or not ws.layout then
    return
  end
  if not as or as.ws ~= ws then
    local lay = ws.layout
    as = { ws = ws, circuit = lay.circuit or '', layout = lay.layout or '', phase = 'checking' }
    state.autosave = as
    if ws.readOnly then
      as.phase = 'off'
      return
    end
    -- Rien n'est écrit avant la décision : une session en attente ne doit pas être écrasée.
    autosaveJob(as, 'autosave', function()
      return { autosave.peek(dir, as.circuit, as.layout, ws) }
    end, function(ok, r)
      if state.autosave ~= as then
        return
      end
      if ok and r[1] then
        as.phase = 'offer'
        autosaveOffer(as, r[1])
      elseif ok and (r[2] == 'none' or r[2] == 'stale') then
        -- Aucune session, ou une session d'avant une mise à jour du mod (R4, inutilisable) : nouvelle session.
        if r[2] == 'stale' then
          log.info('autosave.peek', { reason = 'stale' })
        end
        autosaveActive(as)
      else
        -- Session illisible, d'un autre tracé, ou erreur de lecture passagère : rien n'est écrasé, pas de
        -- sauvegarde automatique pour ce document.
        log.warn('autosave.peek', { reason = tostring(ok and r[2] or r), detail = ok and r[3] or nil })
        as.phase = 'off'
      end
    end)
  end
  if as.job then
    jobs.stepAll({ as.job },nil,0.001)
  elseif as.phase == 'active' and as.sess and as.sess.savedVersion ~= ws.version
      and autosave.due(as.sess, platform.now(), ws) then
    local sess = as.sess
    autosaveJob(as, 'autosave', function()
      return { autosave.save(sess, ws) }
    end, function(ok, r)
      if not (ok and r[1]) then
        log.warn('autosave.saveFailed', { detail = tostring(ok and r[2] or r) })
      end
    end)
  end
end

---Session enregistrée dans les fichiers du jeu : la sauvegarde automatique du tracé n'a plus lieu d'être.
function M.autosaveClear()
  local as = state.autosave
  if as and as.sess then
    if as.job then
      as.job:cancel()
      as.job = nil
    end
    local ok, e = autosave.clear(state.settings.dir, as.circuit, as.layout, as.sess)
    if not ok then
      log.warn('autosave.clearFailed', { detail = tostring(e) })
    end
    as.phase = 'off'
  end
end

---Fermeture de l'app (ac.onRelease) : dernière sauvegarde de la session si le document a changé, puis journal.
function M.release()
  if not state then
    return
  end
  if state.screens.ontrack then state.screens.ontrack.release(M) end
  if state.ui.autotest then
    local autotestScreen=require('src/ui/screens/settings_autotest')
    if state.ui.autotest.loaded then autotestScreen.reset(M) end
    autotestScreen.release(M)
  end
  if state.ui.editor and state.ui.editor.build then require('src/ui/rebuild').checkpoint(M,true) end
  local as = state.autosave
  if as and as.phase == 'active' and as.sess and as.ws == state.ws and as.sess.savedVersion ~= as.ws.version then
    local ok, e = autosave.save(as.sess, as.ws)
    if not ok then
      log.warn('autosave.saveFailed', { detail = tostring(e) })
    end
  end
  require('src/ui/surface_map').reset()
  require('src/ui/real_view').reset()
  require('src/core/suite').release(state.suite,state.sim)
  log.info('stop')
  log.close()
end

---Fait avancer les tâches (appelé depuis script.update).
function M.update(dt)
  if not state then
    return
  end
  state.frameDt=dt
  state.jobsUpdated=true
  -- Un seul budget de temps pour toutes les tâches de la frame.
  if #state.jobs>0 then
    state.jobs = jobs.stepAll(state.jobs,nil,(dt or 0)>0.020 and 0.001 or 0.0025)
  end
  -- Réglages modifiés : écrits une seconde après la dernière modification (pas d'écriture à chaque frame).
  local store = state.settings
  if store.dirty then
    local now = os.clock()
    if store.dirtySince == nil then
      store.dirtySince = now
    elseif now - store.dirtySince >= M.SETTINGS_DELAY_S then
      store.dirtySince = nil
      local ok, e = settings.save(store)
      if not ok then
        store.dirty = false
        state.settingsError = tostring(e)
      end
    end
  end
  autosaveTick()
  if state.ui.editor and state.ui.editor.build then require('src/ui/rebuild').checkpoint(M,false) end
  log.update()
  -- Raccourcis globaux Ctrl+Alt (en jeu seulement, actifs après T-16), même fenêtre fermée.
  local observing=state.screen=='settings' and state.ui.settings and state.ui.settings.tab=='autotest'
  if state.sim and ac and ac.isKeyDown and not state.capturingKeys and not observing
      and selftest.passed(state.selftest,'T-16',state.env) and shortcutsCore.globalHeld(GLOBAL_KEYS) then
    for _, id in ipairs(shortcutsCore.pressed(M.shortcuts(), GLOBAL_KEYS, GLOBAL_SCOPE)) do
      if id == 'toggleApp' then
        if state.window then
          state.window.toggle()
        end
      elseif state.screens.ontrack then
        state.screens.ontrack.globalShortcut(M, id)
      end
    end
  end
  -- Apps de la suite (bonjour, réponses) et marqueurs du circuit en jeu, même fenêtre fermée.
  if state.sim then
    require('src/core/suite').tick(state.suite,state.sim,dt)
    require('src/core/lines_key').retry(state.sim,dt or 0)
    require('src/ui/markers_panel').publishOnLaunch(M)
  end
  -- Écrans qui suivent la simulation (enregistrement, test en piste), même fenêtre fermée.
  state.screens.ontrack.update(M,dt or 0)
  state.screens.settings.update(M,dt or 0)
end

function M.wants3D()
  local u=state and state.ui.ontrack
  return u and (u.show3D or u.edgeL or u.edgeR) and state.ws~=nil
end

function M.draw3D()
  if state then state.screens.ontrack.draw3D(M) end
end

---Ouvre un dialogue modal : { title, body, buttons = { {label, style, action} } }.
function M.dialog(d)
  state.dialog = d
end

---Change d'écran (l'écran quitté est retenu pour « Retour »).
local function planDraft()
  local u=state.ui.editor
  local a=u and u.build
  if a and a.ws==state.ws and a.draft then return a end
end
local function history(ws,redo)
  local a=planDraft()
  if a then
    if state.screen=='editor' and state.ui.editor.mode=='build' then require('src/ui/rebuild').history(a,redo) end
    return
  end
  local op=require('src/core/workspace')
  if redo then op.redo(ws) else op.undo(ws) end
end
function M.go(screen)
  if screen~='editor' and state.screen=='editor' and planDraft() then
    state.ui.editor.mode='build';state.ui.editor.leftPage='tools'
    M.dialog({title=t('rebuild.title'),body=t('studio.resolveDraft'),color=c.warn,
      buttons={{label=t('common.ok'),style='dark'}}})
    return
  end
  if state.screens[screen] then
    if state.screen ~= screen then
      if screen=='verify' and state.ui.verify and not state.ui.verify.saveJob then
        state.ui.verify.reopen=true
      end
      if state.screen=='editor' and state.ui.editor then
        local u=state.ui.editor
        u.stroke,u.deleteB,u.drsDrag,u.drsDraft=nil,nil,nil,nil
        if u.pits then u.pits.stroke=nil end
      end
      state.previous = state.screen
      state.capturingKeys = nil -- une saisie de raccourci ne survit pas au changement d'écran
      if state.ui.shortcuts then
        state.ui.shortcuts.capturing = nil
      end
    end
    state.screen = screen
  end
end

local STEP_SCREENS = { 'import', 'diagnostic', 'editor', 'verify' }

local function header(w)
  local h = M.HEADER_H
  draw.rect(0, 0, w, h, c.bgHeader)
  draw.rect(0, h - 1, w, 1, c.line)
  draw.vgradient(0, 0, w * 0.5, 2, c.accent, c.accent)
  -- Damier à gauche.
  draw.rect(0, 0, 44, h, c.bgPanel)
  for i = 0, 5 do
    for j = 0, 5 do
      if (i + j) % 2 == 0 then
        draw.rect(i * 7.3, 2 + j * 7, 7.3, 7, c.line)
      end
    end
  end
  draw.rect(44, 0, 1, h, c.line)
  draw.image(theme.ASSETS.emblem, 62, 8, 28, 28)
  draw.text('WHK', 'title', 18, 96, 12, c.text)
  local wx = draw.measure('WHK ', 'title', 18)
  draw.text('AI LINE', 'title', 18, 96 + wx, 12, c.accentText)
  local lx = 96 + wx + draw.measure('AI LINE', 'title', 18) + 8
  draw.cut(lx, 13, 62, 19, c.accent, 5, c.accentTop)
  draw.textBox('STUDIO', 'title', 12, lx, 13, 62, 19, 'center', 'center', false, c.onAccent)
  local sx = lx + 62 + 18
  draw.rect(sx, 0, 1, h, c.line)
  -- Hors des 4 étapes (réglages, en piste), aucune n'est allumée : toutes restent cliquables.
  local cur
  for i, id in ipairs(STEP_SCREENS) do
    if state.screen == id then
      cur = i
    end
  end
  local labels = { t('step.import'), t('step.diagnostic'), t('step.edit'), t('step.save') }
  local steps = {}
  for i, id in ipairs(STEP_SCREENS) do
    steps[i] = { label = labels[i], enabled = state.screens[id] ~= nil and (i == 1 or state.session.current ~= nil) }
  end
  local clicked, stepsEnd = widgets.steps(steps, cur, sx, 0, h)
  if clicked then
    M.go(STEP_SCREENS[clicked])
  end
  M.docBar(stepsEnd or (sx + 520), w - 88, h)
  -- Réglages (roue dentée dessinée au trait).
  local gx = w - 76
  local ghit, ghov = draw.hit('##gear', gx, 8, 28, 28)
  local gc = (state.screen == 'settings' or ghov) and c.accentText or c.text2
  draw.arc(gx + 14, 22, 5.5, 0, math.pi * 2, gc, 1.6)
  for k = 0, 7 do
    local a = k * math.pi / 4
    draw.line(
      gx + 14 + math.cos(a) * 7.5,
      22 + math.sin(a) * 7.5,
      gx + 14 + math.cos(a) * 10,
      22 + math.sin(a) * 10,
      gc,
      2
    )
  end
  if ghit then
    if state.screen == 'settings' then
      M.go(state.previous or 'import')
    else
      M.go('settings')
    end
  end
  -- Fermer : en jeu seulement (la fenêtre de l'écran Setup ne pourrait pas être rouverte).
  if state.windowId ~= 'main' then
    local hit = draw.hit('##close', w - 40, 8, 28, 28)
    draw.line(w - 32, 16, w - 20, 28, c.text2, 1.5)
    draw.line(w - 20, 16, w - 32, 28, c.text2, 1.5)
    if hit then
      state.closeRequested = true
    end
  end
end

-- Flèche d'annulation (dir = −1) ou de rétablissement (dir = 1), dessinée au trait.
local function undoIcon(x, y, dir, color)
  local cx, cy = x + 16, y + 15
  if dir < 0 then
    draw.arc(cx, cy, 6, -math.pi * 0.95, math.pi * 0.55, color, 1.6)
    draw.line(cx - 6, cy, cx - 9, cy - 4, color, 1.6)
    draw.line(cx - 6, cy, cx - 2, cy - 3, color, 1.6)
  else
    draw.arc(cx, cy, 6, math.pi * 0.45, math.pi * 1.95, color, 1.6)
    draw.line(cx + 6, cy, cx + 9, cy - 4, color, 1.6)
    draw.line(cx + 6, cy, cx + 2, cy - 3, color, 1.6)
  end
end

---Barre du document en cours (en-tête, à droite des étapes) : fichiers modifiés, annuler / rétablir, enregistrer.
---@param x0 number   -- début de la zone libre
---@param x1 number   -- fin de la zone libre (avant le bouton Fermer)
---@param h number
function M.docBar(x0, x1, h)
  local a=planDraft()
  local ws=a and a.draft or state.ws
  if not ws then return end
  local workspace = require('src/core/workspace')
  -- Enregistrer (étape 04) : actif quand l'écran existe et que le document a changé.
  local saveLabel = upper(t('header.save'))
  local sw = widgets.buttonWidth(saveLabel, 13, 36)
  local bx = x1 - 12 - sw
  local canSave = not a and state.screens.verify ~= nil and workspace.dirty(ws) and not ws.readOnly
  if widgets.button('##save', saveLabel, bx, 7, sw, 30, 'green', not canSave, 13) then
    M.go('verify')
  end
  -- Rétablir, annuler.
  local rx = bx - 10 - 32
  local canRedo, canUndo = ws.stack:canRedo(), ws.stack:canUndo()
  for _, b in ipairs({ { rx, 1, canRedo, '##redo' }, { rx - 34, -1, canUndo, '##undo' } }) do
    local hit, hov = draw.hit(b[4], b[1], 8, 32, 28)
    draw.rect(b[1], 8, 32, 28, (hov and b[3]) and c.line2 or c.bgButton)
    undoIcon(b[1], 8, b[2], b[3] and c.text or c.text3)
    if hit and b[3] then
      if b[2] < 0 then
        history(ws,false)
      else
        history(ws,true)
      end
    end
    if hov then
      local u, r = ws.stack:peek()
      local cmd = b[2] < 0 and u or r
      if cmd and cmd.label then
        ui.setTooltip(t(b[2] < 0 and 'header.undo' or 'header.redo', { what = t(cmd.label.key, cmd.label.params) }))
      end
    end
  end
  -- Fichiers modifiés et nombre de modifications.
  local tx1 = rx - 34 - 14
  local files = workspace.changedFiles(ws)
  local names = {}
  for _, f in ipairs(files) do
    names[#names + 1] = f=='KN5' and 'KN5' or f=='AC_START' and 'AC_START · KN5' or f
      .. ((f == 'ai_hints' or f == 'drs_zones') and '.ini' or '.ai')
  end
  local n = #ws.stack.undoList
  local label = a and t('studio.planDraft') or (#names > 0 and table.concat(names, ' · ') or t('header.noChange'))
  local edits = n > 0 and (' · ' .. (n == 1 and t('header.edits1') or t('header.edits', { n = n }))) or ''
  local ew = draw.measure(edits, 'mono', 11.5)
  draw.textBox(edits, 'mono', 11.5, tx1 - ew, 0, ew, h, 'end', 'center', false, c.warn)
  local lw = math.max(0, tx1 - ew - x0 - 24)
  draw.textBox(label, 'mono', 11.5, x0 + 24, 0, lw, h, 'end', 'center', false, c.text)
  if #names > 0 then
    -- draw.measure rend largeur et hauteur : parenthèses, sinon math.min prend aussi la hauteur et le carré
    -- tombe sur le nom du fichier (essai en jeu du 29/12/2026).
    local mw = math.min(lw, (draw.measure(label, 'mono', 11.5)))
    draw.rect(tx1 - ew - mw - 16, h / 2 - 3, 6, 6, c.accent)
  end
end

local function dialogLayer(w, h)
  local d = state.dialog
  draw.rect(0, 0, w, h, c.shade)
  local dw=math.min(w-32,d.width or 520)
  local _,bh=draw.measure(d.body or '','body',13.5,dw-48)
  local dh=math.min(h-24,math.max(220,math.ceil(bh or 0)+134))
  local x, y = (w - dw) / 2, (h - dh) / 2
  draw.rect(x, y, dw, dh, c.bgPanel)
  draw.frame(x, y, dw, dh, c.line2)
  draw.rect(x, y, dw, 2, d.color or c.accent)
  draw.textBox(d.title or '', 'title', 22, x + 24, y + 18, dw - 48, 30, 'start', 'center', false, c.text)
  draw.textBox(d.body or '', 'body', 13.5, x + 24, y + 56, dw - 48, dh - 120, 'start', 'start', true, c.textButton)
  local bx = x + dw - 24
  for i = #(d.buttons or {}), 1, -1 do
    local b = d.buttons[i]
    local label = upper(b.label)
    local bw = widgets.buttonWidth(label, 12.5, 40)
    bx = bx - bw
    if widgets.button('##dlg' .. i, label, bx, y + dh - 58, bw, 36, b.style or 'dark', false, 12.5) then
      state.dialog = nil
      if b.action then
        b.action()
      end
    end
    bx = bx - 8
  end
end

-- Clavier de la fenêtre active (PDR §15.5, §15.6) : dans un dialogue, Entrée = dernier bouton (action proposée),
-- Échap = premier (annuler) ; ailleurs, Échap quitte les réglages, puis annuler / rétablir / enregistrer selon les
-- raccourcis résolus (src/core/shortcuts.lua).
local function windowKeys()
  if not (ui.windowFocused and ui.windowFocused()) or ui.anyItemActive() or draw.nav.consumed then
    return -- touche déjà prise par la navigation au clavier (Tab, Entrée sur le focus, Échap)
  end
  local K = ui.KeyIndex
  local d = state.dialog
  if d then
    local buttons = d.buttons or {}
    local b
    if ui.keyboardButtonPressed(K.Escape, false) then
      b = buttons[1]
    elseif ui.keyboardButtonPressed(K.Return, false) then
      b = buttons[#buttons]
    end
    if b then
      state.dialog = nil
      if b.action then
        b.action()
      end
    end
    return
  end
  if state.capturingKeys then
    return -- saisie d'un raccourci en cours (Réglages › Raccourcis) : les touches lui reviennent
  end
  if state.screen == 'settings' and ui.keyboardButtonPressed(K.Escape, false) then
    M.go(state.previous or 'import')
    return
  end
  -- Annuler, rétablir, enregistrer : écrans Diagnostic et Éditeur seulement, et jamais pendant une tâche de fond
  -- (une écriture en cours ne voit pas le document changer sous elle). Les autres raccourcis sont dans editor.lua.
  if #state.jobs > 0 or (state.screen ~= 'diagnostic' and state.screen ~= 'editor') then
    return
  end
  local ws = state.ws
  local workspace = require('src/core/workspace')
  for _, id in ipairs(shortcutsCore.pressed(M.shortcuts(), M.WINDOW_KEYS, { window = true })) do
    if ws and id == 'undo' then
      history(ws,false)
    elseif ws and id == 'redo' then
      history(ws,true)
    elseif ws and id == 'save' and state.screens.verify and workspace.dirty(ws) and not ws.readOnly then
      M.go('verify')
    end
  end
end

---Dessine la fenêtre principale. w, h : taille en pixels.
function M.draw(wpx, hpx)
  -- CSP can stop script.update while the setup screen is paused.
  if not state.jobsUpdated and #state.jobs>0 then state.jobs=jobs.stepAll(state.jobs,nil,0.002) end
  state.jobsUpdated=false
  scale.set(wpx, hpx)
  scale.k = scale.k * settings.get(state.settings, 'uiDensity')
  draw.navLocked = state.capturingKeys == true
  draw.beginFrame()
  require('src/ui/surface_map').beginFrame(state.frameDt)
  local w, h = wpx / scale.k, hpx / scale.k
  draw.rect(0, 0, w, h, c.bgWindow)
  draw.inert = state.dialog ~= nil
  header(w)
  local screen = state.screens[state.screen]
  local ok, err = pcall(screen.draw, M, 0, M.HEADER_H, w, h - M.HEADER_H)
  if not ok then
    state.ui.crash = tostring(err)
    draw.textBox(
      t('common.crash', { message = state.ui.crash }),
      'body',
      13,
      24,
      M.HEADER_H + 24,
      w - 48,
      200,
      'start',
      'start',
      true,
      c.errorText
    )
  end
  draw.inert = false
  if state.dialog then
    dialogLayer(w, h)
  end
  windowKeys()
end

return M
