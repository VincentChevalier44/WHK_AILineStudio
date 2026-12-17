-- Réglages › Langues (PDR §15.8, maquette « Langues ») : langues intégrées, packs installés et packs publiés sur le
-- dépôt officiel. La recherche ne part que sur clic ; installation, mise à jour et désinstallation passent par
-- src/core/langpacks.lua (HTTPS, empreinte SHA-256, textes connus uniquement, écriture atomique).
local draw = require('src/ui/draw')
local i18n = require('src/i18n/init')
local langpacks = require('src/core/langpacks')
local theme = require('src/ui/theme')
local widgets = require('src/ui/widgets')
local upper = require('src/i18n/init').upper

local M = {}
local c = theme.c
local t = i18n.t

M.PAD = 28 -- px logiques
M.ROW_H = 56 -- px logiques

local function statusText(row)
  if row.job == 'downloading' then
    return t('langs.downloading'), c.accentText
  elseif row.job == 'verifying' then
    return t('langs.verifying'), c.accentText
  elseif row.job == 'done' then
    return t('langs.done'), c.ok
  elseif row.error then
    return t(row.error.key, row.error.params), c.errorText
  elseif row.builtin then
    return t('langs.builtin'), c.text2
  elseif row.installed then
    return t('langs.installed', { version = row.installed }), c.ok
  elseif row.available then
    return t('langs.available', { version = row.available }), c.text2
  end
  return t('langs.notInstalled'), c.text3
end

function M.draw(app, x, y, w, h)
  local st = app.state()
  local m = st.langpacks
  st.ui.langs = st.ui.langs or {}
  local u = st.ui.langs
  local x0, cw = x + M.PAD, w - 2 * M.PAD
  draw.textBox(upper(t('langs.title')), 'title', 18, x0, y + 18, cw, 26, 'start', 'center', false, c.text)
  draw.textBox(t('langs.source'), 'body', 11.5, x0, y + 46, cw, 34, 'start', 'start', true, c.text2)
  if not m then
    return
  end
  local cy = y + 86
  local checking = m.phase == 'checking'
  local bw = widgets.buttonWidth(t('langs.check'), 12, 40)
  if
    widgets.button('##lgCheck', upper(t('langs.check')), x0, cy, bw, 32, 'gold', checking or langpacks.busy(m), 12)
  then
    langpacks.check(m)
  end
  local note, col
  if checking then
    note, col = t('langs.checking'), c.accentText
  elseif m.phase == 'failed' and m.error then
    note, col = t(m.error.key, m.error.params), c.errorText
  end
  if note then
    draw.textBox(note, 'body', 11.5, x0 + bw + 14, cy, cw - bw - 14, 32, 'start', 'center', true, col)
  end
  cy = cy + 46
  if u.msg then
    draw.textBox(t(u.msg.key, u.msg.params), 'body', 11.5, x0, cy, cw, 22, 'start', 'center', false, c.errorText)
    cy = cy + 26
  end
  local busy = langpacks.busy(m)
  for _, row in ipairs(langpacks.catalog(m, st.settings)) do
    if cy + M.ROW_H > y + h - 40 then
      break
    end
    draw.rect(x0, cy, cw, M.ROW_H - 6, row.isDefault and c.bgSelected or c.bgField)
    if row.isDefault then
      draw.rect(x0, cy, 3, M.ROW_H - 6, c.accent)
    end
    widgets.plate(upper(row.code), x0 + 14, cy + 13, row.isDefault, 34, 24)
    draw.textBox(row.name, 'bodySemi', 14, x0 + 60, cy + 4, cw * 0.3, 24, 'start', 'center', false, c.text)
    local s, scol = statusText(row)
    draw.textBox(s, 'body', 11, x0 + 60, cy + 26, cw * 0.55, 20, 'start', 'center', false, scol)
    -- Actions, de droite à gauche.
    local bx = x0 + cw - 12
    local function action(id, label, style, disabled)
      local w2 = widgets.buttonWidth(label, 11, 28)
      bx = bx - w2
      local hit = widgets.button('##lg' .. id .. row.code, upper(label), bx, cy + 10, w2, 30, style, disabled, 11)
      bx = bx - 8
      return hit
    end
    if row.removable and action('Del', t('langs.uninstall'), 'red', busy) then
      local code, name = row.code, row.name
      app.dialog({
        title = t('langs.uninstall'),
        body = t('langs.confirmUninstall', { name = name }),
        color = c.error,
        buttons = {
          { label = t('common.cancel'), style = 'dark' },
          {
            label = t('langs.uninstall'),
            style = 'red',
            action = function()
              local ok, e = langpacks.uninstall(m, code, st.settings)
              u.msg = (not ok) and e or nil
            end,
          },
        },
      })
    end
    if row.action == 'install' and action('Inst', t('langs.install'), 'gold', busy) then
      local ok, e = langpacks.install(m, row.code)
      u.msg = (not ok) and e or nil
    elseif row.action == 'update' and action('Upd', t('langs.update', { version = row.available }), 'gold', busy) then
      local ok, e = langpacks.install(m, row.code)
      u.msg = (not ok) and e or nil
    end
    if row.isDefault then
      draw.textBox(
        t('langs.default'),
        'label',
        10,
        bx - 160,
        cy,
        160,
        M.ROW_H - 6,
        'end',
        'center',
        false,
        c.accentText
      )
    elseif (row.builtin or row.installed) and action('Def', t('langs.setDefault'), 'dark', busy) then
      local ok, e = langpacks.setDefault(m, st.settings, row.code)
      u.msg = (not ok) and e or nil
    end
    cy = cy + M.ROW_H
  end
  draw.textBox(t('langs.selectorHint'), 'body', 11, x0, y + h - 34, cw, 20, 'start', 'center', false, c.text3)
end

return M
