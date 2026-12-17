-- Réglages › WHK Racing (PDR §15.7, maquette « APropos ») : l'éditeur de l'app, Patreon (URL codée en dur, jamais
-- lue d'un fichier ; rien n'est envoyé depuis le jeu), les autres apps gratuites (« Installée » si le dossier
-- existe dans apps/lua), à propos, mise à jour (§15.8, onglet de l'updater) et journal pour signaler un problème.
local app_info = require('src/core/app_info')
local draw = require('src/ui/draw')
local i18n = require('src/i18n/init')
local log = require('src/core/log')
local paths = require('src/core/paths')
local platform = require('src/core/platform')
local theme = require('src/ui/theme')
local updater = require('src/core/updater')
local widgets = require('src/ui/widgets')
local upper = require('src/i18n/init').upper

local M = {}
local c = theme.c
local t = i18n.t

M.PAD = 28 -- px logiques
M.PATREON = 'https://www.patreon.com/c/WHKRacing'
M.PATREON_SHORT = 'patreon.com/c/WHKRacing'
-- Autres apps gratuites : dossier dans apps/lua et page du dépôt (adresses relevées dans le code de ces apps).
M.APPS = {
  { id = 'setuplab', dir = 'SetupLab', url = 'https://github.com/VincentChevalier44/SetupLab' },
  { id = 'advancedia', dir = 'AdvancedIA', url = 'https://github.com/VincentChevalier44/AdvancedIA' },
  { id = 'spotter', dir = 'SpotterEngineer', url = 'https://github.com/VincentChevalier44/SpotterEngineer' },
}

local installedCache

local function installed(st, dir)
  if not st.appsDir then
    return false
  end
  installedCache = installedCache or {}
  if installedCache[dir] == nil then
    installedCache[dir] = platform.dirExists(paths.join(st.appsDir, dir))
  end
  return installedCache[dir]
end

local function openURL(url)
  if platform.openURL then
    return platform.openURL(url)
  end
  return false
end

local function card(x, y, w, h)
  draw.rect(x, y, w, h, c.bgPanel)
  draw.frame(x, y, w, h, c.line)
end

-- Colonne gauche : WHK Racing et Patreon.
local function support(x, y, w, u)
  card(x, y, w, 330)
  local cx, cw = x + 20, w - 40
  widgets.caption(t('about.publisher'), cx, y + 16, c.text3, 10)
  draw.image(theme.ASSETS.whk, cx, y + 36, 56, 56)
  draw.textBox('WHK Racing', 'title', 22, cx + 68, y + 40, cw - 68, 26, 'start', 'center', false, c.text)
  draw.textBox(t('about.tagline'), 'body', 12, cx + 68, y + 66, cw - 68, 22, 'start', 'center', false, c.text2)
  draw.textBox(t('about.free'), 'body', 12.5, cx, y + 104, cw, 40, 'start', 'start', true, c.textButton)
  local tw = (cw - 10) / 2
  for i, tier in ipairs({ 'support', 'engineer' }) do
    local tx = cx + (i - 1) * (tw + 10)
    draw.rect(tx, y + 152, tw, 84, c.bgField)
    draw.rect(tx, y + 152, tw, 2, i == 2 and c.accent or c.line2)
    draw.textBox(
      t('about.tier.' .. tier),
      'bodySemi',
      13,
      tx + 12,
      y + 160,
      tw - 24,
      18,
      'start',
      'center',
      false,
      c.text
    )
    draw.textBox(
      t('about.tier.' .. tier .. '.price'),
      'title',
      18,
      tx + 12,
      y + 180,
      tw - 24,
      22,
      'start',
      'center',
      false,
      c.accentText
    )
    draw.textBox(
      t('about.tier.' .. tier .. '.desc'),
      'body',
      11,
      tx + 12,
      y + 204,
      tw - 24,
      30,
      'start',
      'start',
      true,
      c.text2
    )
  end
  if widgets.button('##patreon', upper(t('about.patreon')), cx, y + 248, cw * 0.62, 36, 'gold', false, 12.5) then
    u.msg = openURL(M.PATREON) and nil or 'about.openFailed'
  end
  local copyL = upper(t(u.copied and 'about.copied' or 'about.copy'))
  if widgets.button('##copylink', copyL, cx + cw * 0.62 + 8, y + 248, cw * 0.38 - 8, 36, 'dark', false, 11.5) then
    u.copied = platform.setClipboard and platform.setClipboard(M.PATREON) or false
  end
  draw.textBox(
    u.msg and t(u.msg) or t('about.linkNote', { url = M.PATREON_SHORT }),
    'body',
    11,
    cx,
    y + 292,
    cw,
    30,
    'start',
    'start',
    true,
    u.msg and c.warnText or c.text3
  )
end

-- Autres apps gratuites.
local function apps(st, x, y, w)
  card(x, y, w, 64 + #M.APPS * 78)
  local cx, cw = x + 20, w - 40
  widgets.caption(t('about.apps'), cx, y + 16, c.text3, 10)
  draw.textBox(t('about.appsDetected'), 'body', 11, cx, y + 16, cw, 14, 'end', 'center', false, c.text3)
  local ay = y + 40
  for _, a in ipairs(M.APPS) do
    draw.image(theme.ASSETS[a.id], cx, ay + 4, 44, 44)
    draw.textBox(t('about.app.' .. a.id), 'bodySemi', 13.5, cx + 56, ay, cw - 200, 20, 'start', 'center', false, c.text)
    draw.textBox(
      t('about.app.' .. a.id .. '.desc'),
      'body',
      11,
      cx + 56,
      ay + 20,
      cw - 200,
      32,
      'start',
      'start',
      true,
      c.text2
    )
    local inst = installed(st, a.dir)
    draw.textBox(
      inst and t('about.installed') or t('about.free2'),
      'body',
      11,
      cx + 56,
      ay + 52,
      cw - 200,
      16,
      'start',
      'center',
      false,
      inst and c.ok or c.text3
    )
    if
      widgets.button('##app' .. a.id, upper(t('about.appPage')), cx + cw - 130, ay + 10, 130, 30, 'dark', false, 11)
    then
      openURL(a.url)
    end
    ay = ay + 78
  end
end

-- Mise à jour de l'app (PDR §15.8) : recherche sur clic seulement, puis téléchargement vérifié, installation avec
-- sauvegarde, redémarrage ; retour à la version précédente tant que sa sauvegarde existe.
local function updateBlock(app, cx, y, cw)
  local st = app.state()
  local up = st.updater
  local uu = st.ui.about
  widgets.caption(t('update.title'), cx, y, c.text3, 10)
  local ry = y + 22
  if not up then
    draw.textBox(t('update.err.unavailable'), 'body', 11.5, cx, ry, cw, 20, 'start', 'center', false, c.text3)
    return ry + 26
  end
  draw.textBox(
    t('update.installed', { version = up.installed or app_info.VERSION }),
    'body',
    12,
    cx,
    ry,
    cw,
    20,
    'start',
    'center',
    false,
    c.text2
  )
  ry = ry + 22
  local r = up.release
  if r then
    draw.textBox(
      t('update.latest', { version = r.version, date = r.published }),
      'body',
      12,
      cx,
      ry,
      cw,
      20,
      'start',
      'center',
      false,
      c.text2
    )
    ry = ry + 22
  end
  local phase = up.phase
  local col = (phase == 'failed' or phase == 'broken') and c.errorText
    or ((phase == 'available' or phase == 'installed') and c.ok or c.text)
  local status = t(updater.phaseKey(up), { version = r and r.version or '' })
  if up.error then
    status = status .. ' ' .. t(up.error.key, up.error.params)
  end
  draw.textBox(status, 'bodySemi', 12, cx, ry, cw, 34, 'start', 'start', true, col)
  ry = ry + 38
  if updater.busy(up) then
    draw.rect(cx, ry, cw, 4, c.bgField)
    draw.rect(cx, ry, cw * math.max(0, math.min(1, up.progress or 0)), 4, c.accent)
    ry = ry + 12
  end
  -- Bouton principal selon la phase.
  local main, mainAct
  if phase == 'available' then
    main, mainAct = t('update.download', { version = r.version }), updater.download
  elseif phase == 'ready' then
    main, mainAct = t('update.install'), updater.install
  elseif phase == 'installed' or phase == 'rolledBack' then
    main, mainAct =
      t('update.restart'), function(x)
        local ok, e = updater.restart(x)
        uu.updateMsg = (not ok) and e or nil
      end
  else
    main, mainAct = t('update.check'), updater.check
  end
  local bw = math.min(cw, widgets.buttonWidth(main, 11.5, 40))
  if widgets.button('##upMain', upper(main), cx, ry, bw, 32, 'gold', updater.busy(up), 11.5) then
    mainAct(up)
  end
  local bx = cx + bw + 8
  if up.previous and not updater.busy(up) and phase ~= 'installed' then
    local rl = t('update.rollback', { version = up.previous })
    local rw = widgets.buttonWidth(rl, 11, 28)
    if widgets.button('##upBack', upper(rl), bx, ry, rw, 32, 'amber', false, 11) then
      app.dialog({
        title = t('update.title'),
        body = rl .. ' ?',
        color = c.warn,
        buttons = {
          { label = t('common.cancel'), style = 'dark' },
          {
            label = rl,
            style = 'amber',
            action = function()
              updater.rollback(up)
            end,
          },
        },
      })
    end
    bx = bx + rw + 8
  end
  local pl = t('update.openPage')
  local pw = widgets.buttonWidth(pl, 11, 28)
  if bx + pw <= cx + cw and widgets.button('##upPage', upper(pl), bx, ry, pw, 32, 'dark', false, 11) then
    updater.openPage(up)
  end
  ry = ry + 40
  if uu.updateMsg then
    draw.textBox(
      t(uu.updateMsg.key, uu.updateMsg.params),
      'body',
      11,
      cx,
      ry,
      cw,
      18,
      'start',
      'center',
      false,
      c.errorText
    )
    ry = ry + 20
  end
  if r and #r.notes > 0 and (phase == 'available' or phase == 'ready') then
    draw.textBox(t('update.notes'), 'label', 10, cx, ry, cw, 16, 'start', 'center', false, c.text3)
    ry = ry + 18
    for i = 1, math.min(#r.notes, 6) do
      draw.textBox('· ' .. r.notes[i], 'body', 11, cx, ry, cw, 16, 'start', 'center', false, c.text2)
      ry = ry + 17
    end
  end
  draw.textBox(
    t('update.manual') .. ' ' .. t('update.safety'),
    'body',
    10.5,
    cx,
    ry + 4,
    cw,
    44,
    'start',
    'start',
    true,
    c.text3
  )
  return ry + 52
end

-- À propos, mise à jour et signalement.
local function aboutCard(app, x, y, w, h)
  card(x, y, w, h)
  local cx, cw = x + 20, w - 40
  widgets.caption(t('about.about'), cx, y + 16, c.text3, 10)
  local rows = {
    { t('about.version'), app_info.VERSION },
    { t('about.compat'), t('about.compat.value') },
    { t('about.mode'), t('about.mode.value') },
    { t('about.fonts'), t('about.fonts.value') },
  }
  local ry = y + 40
  for _, r in ipairs(rows) do
    draw.textBox(r[1], 'body', 12, cx, ry, cw * 0.4, 20, 'start', 'center', false, c.text2)
    draw.textBox(r[2], 'bodySemi', 12, cx + cw * 0.4, ry, cw * 0.6, 20, 'end', 'center', false, c.text)
    ry = ry + 24
  end
  ry = updateBlock(app, cx, ry + 14, cw) + 6
  draw.textBox(t('about.report'), 'bodySemi', 12.5, cx, ry, cw, 20, 'start', 'center', false, c.text)
  draw.textBox(t('about.reportNote'), 'body', 11, cx, ry + 20, cw, 30, 'start', 'start', true, c.text3)
  -- Journal (§15.8) : écrit d'abord sur disque, puis montré dans l'Explorateur ou copié (déjà nettoyé des chemins
  -- personnels et identifiants par src/core/log.lua).
  local st = app.state()
  local uu = st.ui.about
  ry = ry + 56
  local sl, cl = t('about.log.show'), t('about.log.copy')
  local sw, cw2 = widgets.buttonWidth(sl, 11, 28), widgets.buttonWidth(cl, 11, 28)
  local dir = st.settings.dir
  if widgets.button('##logShow', upper(sl), cx, ry, sw, 30, 'dark', not dir, 11) then
    log.flush()
    local file = dir and paths.join(dir, log.FILES[1])
    uu.logMsg = (file and platform.showInExplorer(file)) and nil or 'about.log.failed'
  end
  if widgets.button('##logCopy', upper(cl), cx + sw + 8, ry, cw2, 30, 'dark', false, 11) then
    local ok = platform.setClipboard(log.export())
    uu.logMsg = ok and 'about.log.copied' or 'about.log.failed'
  end
  if uu.logMsg then
    local col = uu.logMsg == 'about.log.copied' and c.ok or c.warnText
    draw.textBox(t(uu.logMsg), 'body', 11, cx, ry + 34, cw, 18, 'start', 'center', false, col)
  end
end

function M.draw(app, x, y, w, h)
  local st = app.state()
  st.ui.about = st.ui.about or {}
  local u = st.ui.about
  local x0, cw = x + M.PAD, w - 2 * M.PAD
  local colW = (cw - 20) / 2
  support(x0, y + 22, colW, u)
  apps(st, x0, y + 22 + 330 + 16, colW)
  aboutCard(app, x0 + colW + 20, y + 22, colW, h - 44)
end

return M
