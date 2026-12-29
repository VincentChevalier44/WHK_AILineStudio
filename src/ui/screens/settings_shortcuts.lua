-- Réglages › Raccourcis (PDR §15.6) : chaque raccourci de l'app, sa portée, sa combinaison et son état (libre, en
-- conflit avec sa source, désactivé faute de T-15 / T-16). « Changer » attend la prochaine combinaison au clavier :
-- elle est validée par shortcuts.validate (touches interdites refusées à la saisie) puis enregistrée.
local draw = require('src/ui/draw')
local i18n = require('src/i18n/init')
local settings = require('src/core/settings')
local shortcuts = require('src/core/shortcuts')
local theme = require('src/ui/theme')
local widgets = require('src/ui/widgets')
local upper = require('src/i18n/init').upper

local M = {}
local c = theme.c
local t = i18n.t

M.PAD = 28 -- px logiques
M.ROW_H = 40 -- px logiques
M.NONE_MIN_W = 46 -- px logiques : bouton « Aucun », élargi si son libellé ne tient pas
M.NONE_PAD = 16 -- px logiques : marges intérieures du bouton (6 px de chaque côté dans widgets.button) et jeu
M.SCOPES = { 'global', 'window', 'editor', 'pits' }

local MODIFIERS = {
  [shortcuts.KEY.Shift] = true,
  [shortcuts.KEY.Control] = true,
  [shortcuts.KEY.Menu] = true,
}

local function stateColor(e)
  if e.state == 'active' then
    return c.ok
  elseif e.state == 'conflict' then
    return c.error
  elseif e.state == 'disabled' then
    return c.warn
  end
  return c.text3
end

local function saveUser(st, user)
  settings.set(st.settings, 'shortcuts', shortcuts.encodeUser(user))
end

-- Attente d'une combinaison : première touche non modificatrice appuyée, avec les modificateurs tenus.
local function capture(app, u)
  local st = app.state()
  local K = shortcuts.KEY
  if ui.keyboardButtonPressed(K.Escape, false) then
    u.capturing = nil
    return
  end
  for _, code in pairs(K) do
    if not MODIFIERS[code] and code ~= K.Escape and ui.keyboardButtonPressed(code, false) then
      local combo = shortcuts.combo(
        code,
        ui.keyboardButtonDown(K.Control),
        ui.keyboardButtonDown(K.Menu),
        ui.keyboardButtonDown(K.Shift)
      )
      local ok, err = shortcuts.validate(u.capturing, combo)
      if ok then
        local user = shortcuts.decodeUser(settings.get(st.settings, 'shortcuts'))
        user[u.capturing] = combo
        saveUser(st, user)
        u.msg = nil
      else
        u.msg = err
      end
      u.capturing = nil
      return
    end
  end
end

function M.draw(app, x, y, w, h)
  local st = app.state()
  st.ui.shortcuts = st.ui.shortcuts or { scroll = 0 }
  local u = st.ui.shortcuts
  -- Échap pendant la saisie annule la saisie, pas l'écran (voir app.windowKeys).
  st.capturingKeys = u.capturing ~= nil
  if u.capturing then
    capture(app, u)
  end
  local state = app.shortcuts()
  local x0, cw = x + M.PAD, w - 2 * M.PAD
  draw.textBox(upper(t('settings.tab.shortcuts')), 'title', 18, x0, y + 18, cw, 26, 'start', 'center', false, c.text)
  local info = st.controlsInfo or { status = 'missing' }
  local note = t('shortcuts.controls.' .. (info.status or 'missing'))
  draw.textBox(note, 'body', 11.5, x0, y + 46, cw, 30, 'start', 'start', true, c.text2)
  local cy = y + 80
  for _, name in ipairs(info.modifierBound or {}) do
    draw.textBox(
      t('shortcuts.controls.modifierBound', { name = name }),
      'body',
      11,
      x0,
      cy,
      cw,
      30,
      'start',
      'start',
      true,
      c.warnText
    )
    cy = cy + 32
  end
  if info.modifierBoundMore then
    draw.textBox(
      t('shortcuts.controls.more', { n = info.modifierBoundMore }),
      'body',
      11,
      x0,
      cy,
      cw,
      20,
      'start',
      'start',
      false,
      c.warnText
    )
    cy = cy + 24
  end
  if u.msg then
    draw.textBox(t(u.msg.key, u.msg.params), 'body', 12, x0, cy, cw, 30, 'start', 'start', true, c.errorText)
    cy = cy + 32
  end
  local user = shortcuts.decodeUser(settings.get(st.settings, 'shortcuts'))
  local rows = {}
  for _, scope in ipairs(M.SCOPES) do
    rows[#rows + 1] = { scope = scope }
    for _, e in ipairs(state.entries) do
      if e.scope == scope then
        rows[#rows + 1] = { entry = e }
      end
    end
  end
  local maxRows = math.max(1, math.floor((y + h - cy - 20) / M.ROW_H))
  u.scroll = math.max(0, math.min(u.scroll or 0, #rows - maxRows))
  draw.clip(x0, cy, cw, maxRows * M.ROW_H)
  for i = u.scroll + 1, math.min(#rows, u.scroll + maxRows) do
    local r = rows[i]
    if r.scope then
      widgets.caption(t('shortcuts.scope.' .. r.scope), x0, cy + 18, c.accentText, 10.5)
    else
      local e = r.entry
      draw.rect(x0, cy + 2, cw, M.ROW_H - 4, c.bgField)
      draw.rect(x0, cy + 2, 3, M.ROW_H - 4, stateColor(e))
      draw.textBox(
        t(e.label),
        'bodySemi',
        12.5,
        x0 + 12,
        cy + 2,
        cw * 0.3,
        M.ROW_H - 4,
        'start',
        'center',
        false,
        c.text
      )
      local keyText = u.capturing == e.id and t('shortcuts.capture') or shortcuts.label(e.combo, t)
      local kx = x0 + cw * 0.31
      draw.frame(kx, cy + 8, cw * 0.16, M.ROW_H - 16, u.capturing == e.id and c.accent or c.line2, 1, 3)
      draw.textBox(keyText, 'mono', 11.5, kx, cy + 8, cw * 0.16, M.ROW_H - 16, 'center', 'center', false, c.text)
      local stText = e.state == 'active' and t('shortcuts.state.active') or t(e.msg.key, e.msg.params)
      draw.textBox(
        stText,
        'body',
        11,
        x0 + cw * 0.49,
        cy + 2,
        cw * 0.3,
        M.ROW_H - 4,
        'start',
        'center',
        false,
        stateColor(e)
      )
      if not e.fixed then
        local noneLabel = upper(t('shortcuts.none'))
        local noneW = math.max(M.NONE_MIN_W, widgets.buttonWidth(noneLabel, 10.5, M.NONE_PAD))
        local bx = x0 + cw - (92 + 4 + noneW + 4 + 46)
        if
          widgets.button('##scChange' .. e.id, upper(t('shortcuts.change')), bx, cy + 6, 92, 28, 'dark', false, 10.5)
        then
          u.capturing, u.msg = e.id, nil
        end
        if widgets.button('##scNone' .. e.id, noneLabel, bx + 96, cy + 6, noneW, 28, 'dark', not e.combo, 10.5) then
          user[e.id] = false
          saveUser(st, user)
        end
        if widgets.button('##scDef' .. e.id, '↺', bx + 100 + noneW, cy + 6, 46, 28, 'amber', not e.custom, 12) then
          user[e.id] = nil
          saveUser(st, user)
        end
      else
        draw.textBox(
          t('shortcuts.fixed'),
          'body',
          10.5,
          x0 + cw - 196,
          cy + 2,
          192,
          M.ROW_H - 4,
          'end',
          'center',
          false,
          c.text3
        )
      end
    end
    cy = cy + M.ROW_H
  end
  draw.unclip()
  if #rows > maxRows then
    if widgets.button('##scUp', '▲', x0 + cw - 64, y + 18, 30, 28, 'dark', u.scroll == 0, 10) then
      u.scroll = u.scroll - 1
    end
    if widgets.button('##scDn', '▼', x0 + cw - 30, y + 18, 30, 28, 'dark', u.scroll >= #rows - maxRows, 10) then
      u.scroll = u.scroll + 1
    end
  end
end

return M
