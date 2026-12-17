-- Réglages › WHK Racing (PDR §15.7, maquette « APropos ») : l'éditeur de l'app, Patreon (URL codée en dur, jamais
-- lue d'un fichier ; rien n'est envoyé depuis le jeu), les autres apps gratuites (« Installée » si le dossier
-- existe dans apps/lua), à propos, mise à jour (§15.8, onglet de l'updater) et journal pour signaler un problème.
local app_info = require('src/core/app_info')
local draw = require('src/ui/draw')
local i18n = require('src/i18n/init')
local paths = require('src/core/paths')
local platform = require('src/core/platform')
local theme = require('src/ui/theme')
local widgets = require('src/ui/widgets')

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
  if widgets.button('##patreon', t('about.patreon'):upper(), cx, y + 248, cw * 0.62, 36, 'gold', false, 12.5) then
    u.msg = openURL(M.PATREON) and nil or 'about.openFailed'
  end
  local copyL = t(u.copied and 'about.copied' or 'about.copy'):upper()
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
      widgets.button('##app' .. a.id, t('about.appPage'):upper(), cx + cw - 130, ay + 10, 130, 30, 'dark', false, 11)
    then
      openURL(a.url)
    end
    ay = ay + 78
  end
end

-- À propos, mise à jour et signalement.
local function aboutCard(x, y, w, h)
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
  ry = ry + 10
  draw.textBox(t('about.report'), 'bodySemi', 12.5, cx, ry, cw, 20, 'start', 'center', false, c.text)
  draw.textBox(t('about.reportNote'), 'body', 11, cx, ry + 20, cw, 30, 'start', 'start', true, c.text3)
end

function M.draw(app, x, y, w, h)
  local st = app.state()
  st.ui.about = st.ui.about or {}
  local u = st.ui.about
  local x0, cw = x + M.PAD, w - 2 * M.PAD
  local colW = (cw - 20) / 2
  support(x0, y + 22, colW, u)
  apps(st, x0, y + 22 + 330 + 16, colW)
  aboutCard(x0 + colW + 20, y + 22, colW, h - 44)
end

return M
