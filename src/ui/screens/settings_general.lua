-- Réglages › Général et affichage (PDR §15.4, maquette « Reglages ») : langue (packs installés seulement), unités,
-- niveau d'aide, sauvegardes (toujours actives, affichées), versions gardées, taille de la fenêtre ; affichage en
-- piste ; édition. Chaque valeur est bornée par settings.SCHEMA et s'applique tout de suite.
local draw = require('src/ui/draw')
local i18n = require('src/i18n/init')
local langpacks = require('src/core/langpacks')
local scale = require('src/ui/scale')
local settings = require('src/core/settings')
local theme = require('src/ui/theme')
local widgets = require('src/ui/widgets')
local upper = require('src/i18n/init').upper

local M = {}
local c = theme.c
local t = i18n.t

M.PAD = 28 -- px logiques
M.GAP = 32 -- px logiques entre les deux colonnes
M.LABEL_H = 18

-- Langues proposées : intégrées et packs installés (src/core/langpacks.lua), rien d'autre.
local function installedLanguages(st)
  local list = {}
  if st.langpacks then
    for _, l in ipairs(langpacks.languages(st.langpacks)) do
      list[#list + 1] = l.code
    end
  else
    for _, l in ipairs(i18n.BUILTIN) do
      list[#list + 1] = l
    end
  end
  return list
end

local function section(num, title, x, y, w)
  widgets.plate(num, x, y, true, 34, 24)
  draw.textBox(upper(title), 'title', 16, x + 44, y, w - 44, 24, 'start', 'center', false, c.text)
  draw.rect(x, y + 32, w, 1, c.line)
  return y + 44
end

local function label(text, x, y, w)
  draw.textBox(text, 'bodySemi', 12.5, x, y, w, M.LABEL_H, 'start', 'center', false, c.textButton)
  return y + M.LABEL_H + 6
end

-- Rangée de puces pour un réglage énuméré.
local function chips(store, key, values, labelOf, x, y)
  local cx = x
  for _, v in ipairs(values) do
    local clicked, w = widgets.chip('##set' .. key .. v, labelOf(v), cx, y, 28, settings.get(store, key) == v)
    if clicked then
      settings.set(store, key, v)
      if key == 'language' then
        i18n.setLanguage(v)
      elseif key == 'units' then
        i18n.setUnits(v)
      end
    end
    cx = cx + w + 6
  end
  return y + 38
end

-- Curseur avec valeur affichée à droite du libellé.
local function slider(store, key, text, fmt, step, x, y, w, factor)
  local spec = settings.SCHEMA[key]
  local v = settings.get(store, key)
  factor = factor or 1
  draw.textBox(text, 'bodySemi', 12.5, x, y, w * 0.65, M.LABEL_H, 'start', 'center', false, c.textButton)
  draw.textBox(
    i18n.format(v * factor, fmt),
    'monoSemi',
    12,
    x + w * 0.65,
    y,
    w * 0.35,
    M.LABEL_H,
    'end',
    'center',
    false,
    c.text
  )
  local nv = widgets.slider('##sl' .. key, v, spec[3], spec[4], step, x, y + M.LABEL_H + 4, w, 22)
  if nv ~= v then
    settings.set(store, key, nv)
  end
  return y + M.LABEL_H + 36
end

local function toggleRow(store, key, text, x, y, w)
  draw.textBox(text, 'bodySemi', 12.5, x, y, w - 48, 22, 'start', 'center', false, c.textButton)
  if widgets.toggle('##tg' .. key, settings.get(store, key), x + w - 36, y + 2) then
    settings.set(store, key, not settings.get(store, key))
  end
  return y + 32
end

-- Ligne « toujours » (sauvegardes non désactivables, PDR §15.4).
local function always(text, x, y, w)
  draw.textBox(text, 'body', 12.5, x, y, w - 90, 22, 'start', 'center', false, c.textButton)
  draw.textBox(upper(t('settings.always')), 'cond', 11, x + w - 90, y, 90, 22, 'end', 'center', false, c.ok)
  return y + 28
end

function M.draw(app, x, y, w, h)
  local st = app.state()
  local store = st.settings
  local colW = (w - 2 * M.PAD - M.GAP) / 2
  local x1, x2 = x + M.PAD, x + M.PAD + colW + M.GAP
  -- Colonne 1 : général.
  local cy = section('01', t('settings.sec.general'), x1, y + 22, colW)
  cy = label(t('settings.language'), x1, cy, colW)
  local langs=installedLanguages(st)
  if #langs<2 or #langs>4 then
    if widgets.button('##languageManage',t('settings.tab.langs')..'   ›',x1,cy,colW,28,'dark',false,12) then
      st.screens.settings.open(app,'langs')
    end
    cy=cy+36
  else
  cy = chips(store, 'language', langs, function(v)
    return st.langpacks and langpacks.name(st.langpacks, v) or t('lang.name.' .. v)
  end, x1, cy)
  end
  draw.textBox(t('settings.languageHint'), 'body', 11, x1, cy - 8, colW, 30, 'start', 'start', true, c.text3)
  cy = cy + 26
  cy = label(t('settings.units'), x1, cy, colW)
  cy = chips(store, 'units', { 'metric', 'imperial' }, function(v)
    return t('settings.units.' .. v)
  end, x1, cy)
  cy = label(t('settings.help'), x1, cy, colW)
  cy = chips(store, 'helpLevel', { 'guided', 'expert' }, function(v)
    return t('settings.help.' .. v)
  end, x1, cy)
  draw.textBox(
    t('settings.help.' .. settings.get(store, 'helpLevel') .. '.desc'),
    'body',
    11,
    x1,
    cy - 8,
    colW,
    30,
    'start',
    'start',
    true,
    c.text3
  )
  cy = cy + 26
  cy = label(t('settings.backups'), x1, cy, colW)
  cy = always(t('settings.backup.session'), x1, cy, colW)
  cy = always(t('settings.backup.origin'), x1, cy, colW)
  cy = always(t('settings.backup.export'), x1, cy, colW)
  cy = slider(store, 'retention', t('settings.retention'), 'int', 1, x1, cy + 6, colW)
  -- Fenêtre : échelle courante et retour à 100 %.
  cy = slider(store, 'uiDensity', t('maj.density'), 'pct', 0.05, x1, cy, colW)
  cy = label(t('settings.window'), x1, cy, colW)
  local pct = math.floor(scale.k * 100 + 0.5)
  draw.textBox(
    t('settings.windowSize', { pct = pct }),
    'body',
    12.5,
    x1,
    cy,
    colW - 110,
    28,
    'start',
    'center',
    false,
    c.text
  )
  if widgets.button('##scale100', '100 %', x1 + colW - 100, cy, 100, 28, 'dark', not st.window, 12) then
    st.window.setScale(1)
  end
  cy = cy + 36
  draw.textBox(t('settings.windowHint'), 'body', 11, x1, cy, colW, 44, 'start', 'start', true, c.text3)
  -- Colonne 2 : affichage en piste, édition.
  cy = section('02', t('settings.sec.display'), x2, y + 22, colW)
  cy = label(t('ontrack.color'), x2, cy, colW)
  cy = chips(store, 'lineColor', { 'speed', 'gold', 'white' }, function(v)
    return t('ontrack.color.' .. v)
  end, x2, cy)
  cy = slider(store, 'lineWidth', t('ontrack.opt.lineWidth'), 'm', 0.05, x2, cy, colW)
  cy = slider(store, 'lineOpacity', t('ontrack.opt.lineOpacity'), 'pct', 0.05, x2, cy, colW)
  cy = slider(store, 'lineDistance', t('ontrack.opt.lineDistance'), 'm', 50, x2, cy, colW)
  cy = toggleRow(store, 'showBrakeMarkers', t('settings.showBrakeMarkers'), x2, cy, colW)
  cy = toggleRow(store, 'showGhost', t('settings.showGhost'), x2, cy, colW)
  cy = cy + 10
  cy = label(t('settings.sec.edit'), x2, cy, colW)
  cy = slider(store, 'pointStep', t('settings.pointStep'), 'm', 0.5, x2, cy, colW)
  cy = slider(store, 'brushStrength', t('settings.smoothDefault'), 'pct', 0.05, x2, cy, colW)
  slider(store, 'edgeMargin', t('settings.edgeMargin'), 'm', 0.1, x2, cy, colW)
  -- Réinitialiser (confirmation).
  local rl = upper(t('settings.reset'))
  local rw = widgets.buttonWidth(rl, 12, 36)
  if widgets.button('##setReset', rl, x + w - M.PAD - rw, y + h - 52, rw, 34, 'amber', false, 12) then
    app.dialog({
      title = t('settings.reset'),
      body = t('settings.resetBody'),
      color = c.warn,
      buttons = {
        { label = t('common.cancel') },
        {
          label = t('settings.reset'),
          style = 'amber',
          action = function()
            for key, spec in pairs(settings.SCHEMA) do
              settings.set(store, key, spec[2])
            end
            i18n.setLanguage(settings.get(store, 'language'))
            i18n.setUnits(settings.get(store, 'units'))
          end,
        },
      },
    })
  end
end

return M
