-- Réglages (PDR §15.4, maquette « Reglages ») : rail d'onglets à gauche, contenu à droite. Onglets : Général et
-- affichage, Langues, Versions et restauration, Raccourcis, Auto-test (§22-8), WHK Racing. Chaque onglet est un
-- module qui expose draw(app, x, y, w, h). Les réglages s'appliquent tout de suite et sont écrits par app.update.
local app_info = require('src/core/app_info')
local draw = require('src/ui/draw')
local i18n = require('src/i18n/init')
local theme = require('src/ui/theme')
local widgets = require('src/ui/widgets')
local upper = require('src/i18n/init').upper

local M = {}
local c = theme.c
local t = i18n.t

M.RAIL_W = 260 -- px logiques
M.ROW_H = 44 -- px logiques, ligne d'onglet

-- Onglets : id, module (chargé à la première ouverture).
M.TABS = {
  { id = 'general', module = 'src/ui/screens/settings_general' },
  { id = 'langs', module = 'src/ui/screens/settings_langs' },
  { id = 'versions', module = 'src/ui/screens/settings_versions' },
  { id = 'shortcuts', module = 'src/ui/screens/settings_shortcuts' },
  { id = 'autotest', module = 'src/ui/screens/settings_autotest' },
  { id = 'about', module = 'src/ui/screens/settings_about' },
}

local loaded = {}

local function tabModule(tab)
  loaded[tab.id] = loaded[tab.id] or require(tab.module)
  return loaded[tab.id]
end

---Ouvre les réglages sur un onglet donné.
function M.open(app, tab)
  local st = app.state()
  st.ui.settings = st.ui.settings or {}
  st.ui.settings.tab = tab
  app.go('settings')
end

---Mise à jour à chaque frame (onglets qui suivent une tâche ou le clavier).
function M.update(app, dt)
  for _, tab in ipairs(M.TABS) do
    local m = loaded[tab.id]
    if m and m.update then
      m.update(app, dt)
    end
  end
end

---Dessine l'écran.
function M.draw(app, x, y, w, h)
  local st = app.state()
  st.ui.settings = st.ui.settings or {}
  local u = st.ui.settings
  u.tab = u.tab or 'general'
  draw.rect(x, y, M.RAIL_W, h, c.bgPanel)
  draw.rect(x + M.RAIL_W - 1, y, 1, h, c.line)
  draw.textBox(
    upper(t('settings.title')),
    'title',
    20,
    x + 22,
    y + 18,
    M.RAIL_W - 44,
    28,
    'start',
    'center',
    false,
    c.text
  )
  local ry = y + 62
  for i, tab in ipairs(M.TABS) do
    local on = u.tab == tab.id
    local clicked, hov = draw.hit('##stab' .. tab.id, x, ry, M.RAIL_W, M.ROW_H)
    if on then
      draw.rect(x, ry, M.RAIL_W, M.ROW_H, c.bgSelected)
      draw.rect(x, ry, 3, M.ROW_H, c.accent)
    elseif hov then
      draw.rect(x, ry, M.RAIL_W, M.ROW_H, c.bgHover)
    end
    widgets.plate(('%02d'):format(i), x + 18, ry + 10, on, 30, 24)
    local label = t('settings.tab.' .. tab.id)
    draw.textBox(
      label,
      'bodySemi',
      13.5,
      x + 58,
      ry,
      M.RAIL_W - 70,
      M.ROW_H,
      'start',
      'center',
      false,
      on and c.text or c.textButton
    )
    if clicked then
      u.tab = tab.id
      st.capturingKeys = nil
      if st.ui.shortcuts then
        st.ui.shortcuts.capturing = nil
      end
    end
    ry = ry + M.ROW_H
  end
  -- Pied du rail : version de l'app et dossier des réglages.
  local fy = y + h - 64
  draw.textBox(t('settings.savedIn'), 'body', 11, x + 22, fy, M.RAIL_W - 44, 34, 'start', 'start', true, c.text3)
  draw.textBox(
    ('v%s · WHK Racing'):format(app_info.VERSION),
    'mono',
    10.5,
    x + 22,
    fy + 36,
    M.RAIL_W - 44,
    18,
    'start',
    'center',
    false,
    c.text3
  )
  if st.settingsError then
    draw.textBox(
      t('settings.saveError', { message = st.settingsError }),
      'body',
      11,
      x + 22,
      fy - 40,
      M.RAIL_W - 44,
      36,
      'start',
      'start',
      true,
      c.errorText
    )
  end
  local cx, cw = x + M.RAIL_W, w - M.RAIL_W
  draw.clip(cx, y, cw, h)
  for _, tab in ipairs(M.TABS) do
    if tab.id == u.tab then
      tabModule(tab).draw(app, cx, y, cw, h)
    end
  end
  draw.unclip()
end

return M
