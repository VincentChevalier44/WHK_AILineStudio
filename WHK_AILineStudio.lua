-- WHK AI LineStudio — point d'entrée CSP (PDR §4).
-- Branche la plateforme CSP sur le noyau, puis délègue l'affichage à src/ui/app.lua.
-- Toute erreur d'affichage est attrapée : l'app montre le message et n'écrit rien.
local platform = require('src/core/platform')
local platform_csp = require('src/core/platform_csp')

platform.set(platform_csp.impl())

-- Mise à jour interrompue (jeu fermé, plantage pendant la copie) : reprise avant de charger le reste de l'app, qui
-- pourrait être à moitié copié (PDR §15.8).
local paths = require('src/core/paths')
local probe = require('src/game/probe')
local appDir, stateDir = probe.folder(ac.FolderID.ScriptOrigin), probe.folder(ac.FolderID.ExtCfgState)
local recovered
local marker=stateDir and paths.join(stateDir,'WHK_AILineStudio-update','installing.json')
if appDir and marker and platform.exists(marker) then
  local ok, r = pcall(function() return require('src/core/updater').recover(appDir,stateDir) end)
  recovered = ok and r or nil
  if recovered and recovered.restart then
    platform.restartApp()
  end
end

local app = require('src/ui/app')
local i18n = require('src/i18n/init')
local sim = require('src/game/sim')
local window = require('src/game/window')

-- Mesure du coût par frame (PDR §3), moyenne glissante en ms, affichée dans Réglages › Auto-test.
local PERF_SMOOTH = 0.05 -- poids de la nouvelle mesure
local perf = { update = 0, draw = 0, draw3D = 0 }
-- os.preciseClock (CSP) : haute résolution ; os.clock en repli (résolution d'une milliseconde sous Windows).
local clock = os.preciseClock or os.clock
local function measure(key, t0)
  perf[key] = perf[key] + ((clock() - t0) * 1000 - perf[key]) * PERF_SMOOTH
end

window.limits()
window.ensureSetupOpen()

local started, startError = pcall(function()
  app.init({
    tracksDir = probe.tracksDir(),
    settingsDir = probe.settingsDir(),
    documentsDir = probe.documentsDir(),
    appsDir = probe.appsDir(),
    controlsPath = probe.controlsPath(),
    appDir = appDir,
    stateDir = stateDir,
    recovered = recovered,
    online = probe.online(),
    inGame = probe.inGame(),
    game = probe.game,
    sim = sim,
    window = window,
    perf = perf,
    env = probe.env(),
  })
end)

local lastError
local log = require('src/core/log')
-- Relevé des E/S de CSP au démarrage (diagnostic en jeu : inventaire des circuits, tailles de fichiers).
pcall(function()
  log.info('io', platform_csp.selfCheck(nil))
end)

-- Erreur attrapée : affichée, et notée une fois dans le journal (pas à chaque frame).
local function caught(e)
  local msg = tostring(e)
  if msg ~= lastError then
    log.error('caught', { message = msg })
  end
  lastError = msg
end

-- Fermeture ou rechargement de l'app : dernière sauvegarde de session et vidage du journal.
if ac.onRelease then
  ac.onRelease(function()
    if started then
      pcall(app.release)
    end
  end)
end

-- Rendu 3D de la ligne (manifest : [RENDER_CALLBACKS] TRANSPARENT = draw3D).
function script.draw3D()
  if not started or not app.wants3D() then
    perf.draw3D=0
    return
  end
  local t0 = clock()
  local ok, e = pcall(app.draw3D)
  measure('draw3D', t0)
  if not ok then
    caught(e)
  end
end

-- Frame de rendu de l'interface (ui.frameCount), qui avance aussi jeu en pause, quand update() n'est plus appelé.
local updates = 0
local function frameIndex()
  local ok, n = pcall(ui.frameCount)
  return ok and type(n) == 'number' and n or updates
end

function script.update(dt)
  updates = updates + 1
  if not started then
    return
  end
  local t0 = clock()
  window.update()
  local ok, e = pcall(app.update, dt)
  measure('update', t0)
  if not ok then
    caught(e)
  end
end

local function drawWindow(id)
  local size = ui.windowSize()
  if not window.claim(id, frameIndex()) then
    ui.drawRectFilled(vec2(0, 0), size, rgbm(0.043, 0.055, 0.067, 1))
    ui.setCursor(vec2(16, 16))
    ui.textWrapped(i18n.t('common.otherWindow'))
    return
  end
  if not started then
    ui.drawRectFilled(vec2(0, 0), size, rgbm(0.043, 0.055, 0.067, 1))
    ui.setCursor(vec2(16, 16))
    ui.textWrapped(i18n.t('common.startError', { message = tostring(startError) }))
    return
  end
  local t0 = clock()
  -- Fenêtre en cours de dessin : l'écran Setup n'a pas de bouton de fermeture (il ne pourrait pas la rouvrir).
  local cur = app.state()
  if cur then
    cur.windowId = id
  end
  local ok, e = pcall(app.draw, size.x, size.y)
  measure('draw', t0)
  -- Échantillon de l'éditeur réellement dessiné, conservé en ouvrant À propos.
  if ok and cur and cur.screen=='editor' and cur.ws and t0 >= (perf.nextSample or 0) then
    perf.nextSample = t0 + 0.5
    perf.editorFps, perf.editorMs = sim.fps(), perf.draw
  end
  if not ok then
    caught(e)
  end
  if lastError then
    ui.setCursor(vec2(16, size.y - 28))
    ui.textColored(i18n.t('common.crash', { message = lastError }), rgbm(1, 0.54, 0.57, 1))
  end
  local st = app.state()
  if st and st.closeRequested then
    st.closeRequested = false
    window.close(id)
  end
end

function script.windowMain()
  drawWindow('main')
end

function script.windowGame()
  drawWindow('game')
end
