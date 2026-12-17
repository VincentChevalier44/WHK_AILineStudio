-- WHK AI LineStudio — point d'entrée CSP (PDR §4).
-- Branche la plateforme CSP sur le noyau, puis délègue l'affichage à src/ui/app.lua.
-- Toute erreur d'affichage est attrapée : l'app montre le message et n'écrit rien.
local platform = require('src/core/platform')
local platform_csp = require('src/core/platform_csp')

platform.set(platform_csp.impl())

local app = require('src/ui/app')
local i18n = require('src/i18n/init')
local probe = require('src/game/probe')
local sim = require('src/game/sim')

local started, startError = pcall(function()
  app.init({
    tracksDir = probe.tracksDir(),
    settingsDir = probe.settingsDir(),
    online = probe.online(),
    inGame = probe.inGame(),
    game = probe.game,
    sim = sim,
    env = probe.env(),
  })
end)

local lastError

-- Rendu 3D de la ligne (manifest : [RENDER_CALLBACKS] TRANSPARENT = draw3D).
function script.draw3D()
  if not started then
    return
  end
  local ok, e = pcall(app.draw3D)
  if not ok then
    lastError = tostring(e)
  end
end

function script.update(dt)
  if not started then
    return
  end
  local ok, e = pcall(app.update, dt)
  if not ok then
    lastError = tostring(e)
  end
end

function script.windowMain()
  local size = ui.windowSize()
  if not started then
    ui.drawRectFilled(vec2(0, 0), size, rgbm(0.043, 0.055, 0.067, 1))
    ui.setCursor(vec2(16, 16))
    ui.textWrapped(i18n.t('common.startError', { message = tostring(startError) }))
    return
  end
  local ok, e = pcall(app.draw, size.x, size.y)
  if not ok then
    lastError = tostring(e)
  end
  if lastError then
    ui.setCursor(vec2(16, size.y - 28))
    ui.textColored(i18n.t('common.crash', { message = lastError }), rgbm(1, 0.54, 0.57, 1))
  end
  local st = app.state()
  if st and st.closeRequested then
    st.closeRequested = false
    ac.setWindowOpen('main', false)
  end
end
