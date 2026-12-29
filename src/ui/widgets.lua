-- Composants de la maquette (PDR §15.2) : boutons coupés, plaques numérotées, puces, champ de recherche,
-- bandeau d'étapes, barre de progression, interrupteurs. Coordonnées logiques.
local draw = require('src/ui/draw')
local scale = require('src/ui/scale')
local theme = require('src/ui/theme')
local upper = require('src/i18n/init').upper

local M = {}
local c = theme.c

-- Styles de bouton : fond, bande haute, texte. Vert = valider, ambre = revenir, rouge = abandonner (§15.2).
local STYLES = {
  gold = { c.accent, c.accentTop, c.onAccent },
  dark = { c.bgButton, nil, c.textButton },
  green = { c.okMid, c.okTop, rgbm(0.02, 0.1, 0.05, 1) },
  amber = { c.warn, c.amberTop, c.onAccent },
  red = { c.redBottom, c.redTop, rgbm(1, 1, 1, 1) },
}

---Bouton en parallélogramme. Renvoie true au clic. disabled : grisé, aucun clic.
---@return boolean
function M.button(id, label, x, y, w, h, style, disabled, size)
  local s = STYLES[style or 'dark'] or STYLES.dark
  local clicked, hovered = draw.hit(id, x, y, w, h)
  local bg, top, fg = s[1], s[2], s[3]
  if disabled then
    bg, top, fg = c.bgButton, nil, c.text3
  elseif hovered and style == 'dark' then
    bg = c.line2
  end
  draw.cut(x, y, w, h, bg, h > 30 and 9 or 7, top)
  draw.textBox(label, 'cond', size or 12, x + 6, y, w - 12, h, 'center', 'center', false, fg)
  return clicked and not disabled
end

---Largeur logique conseillée pour un bouton.
---@return number
function M.buttonWidth(label, size, pad)
  local w = draw.measure(label, 'cond', size or 12)
  return math.ceil(w + (pad or 32))
end

---Plaque numérotée (01, 02…).
function M.plate(text, x, y, active, w, h)
  w, h = w or 34, h or 24
  if active then
    draw.cut(x, y, w, h, c.accent, 6, c.accentTop)
  else
    draw.cut(x, y, w, h, c.line2, 6)
  end
  draw.textBox(text, 'title', h * 0.58, x, y, w, h, 'center', 'center', false, active and c.onAccent or c.textButton)
end

---Puce de filtre ou d'option (radio). Renvoie true au clic.
---@return boolean
function M.chip(id, label, x, y, h, on, size)
  local w = M.buttonWidth(label, size or 11.5, 28)
  local clicked, hovered = draw.hit(id, x, y, w, h)
  local bg = on and c.accent or (hovered and c.line2 or c.bgButton)
  draw.cut(x, y, w, h, bg, 7, on and c.accentTop or nil)
  draw.textBox(label, 'cond', size or 11.5, x, y, w, h, 'center', 'center', false, on and c.onAccent or c.textButton)
  return clicked, w
end

---Petit libellé en capitales (classe .k de la maquette).
function M.caption(text, x, y, color, size)
  draw.text(upper(text), 'label', size or 11, x, y, color or c.text3)
end

---Champ de texte (recherche). Renvoie le texte et un booléen « modifié ».
---@return string, boolean
function M.input(id, value, placeholder, x, y, w, h)
  draw.rect(x, y, w, h, c.bgPanel)
  draw.frame(x, y, w, h, c.line2)
  ui.setCursor(draw.v(x + 8, y + (h - 22) / 2))
  ui.setNextItemWidth(scale.px(w - 16))
  ui.pushStyleColor(ui.StyleColor.FrameBg, rgbm(0, 0, 0, 0))
  ui.pushStyleColor(ui.StyleColor.FrameBgHovered, rgbm(0, 0, 0, 0))
  ui.pushStyleColor(ui.StyleColor.FrameBgActive, rgbm(0, 0, 0, 0))
  ui.pushStyleColor(ui.StyleColor.Text, c.text)
  local flags = bit.bor(ui.InputTextFlags.Placeholder, ui.InputTextFlags.ClearButton)
  local text, changed = ui.inputText(placeholder .. '##' .. id, value, flags)
  ui.popStyleColor(4)
  return text, changed
end

---Bandeau des 4 étapes (en-tête). Renvoie l'étape cliquée (ou nil) et l'abscisse de fin du bandeau.
---@param steps {label:string, enabled:boolean}[]
---@param current integer? -- nil hors des 4 étapes : aucune allumée
---@return integer?, number
function M.steps(steps, current, x, y, h)
  local clicked
  for i, st in ipairs(steps) do
    local label = upper(st.label)
    local tw = draw.measure(label, 'title', 12)
    local w = tw + 22 + 8 + 32
    local on = i == current
    local hit = draw.hit('##step' .. i, x, y, w, h)
    if hit and st.enabled and not on then
      clicked = i
    end
    M.plate(('%02d'):format(i), x + 16, y + (h - 16) / 2, on, 22, 16)
    draw.textBox(
      label,
      'title',
      12,
      x + 16 + 30,
      y,
      tw + 4,
      h,
      'start',
      'center',
      false,
      on and c.text or (st.enabled and c.text2b or c.text3)
    )
    if on then
      draw.rect(x, y + h - 2, w, 2, c.accent)
    end
    x = x + w
  end
  return clicked, x
end

---Barre de progression.
function M.progress(x, y, w, h, fraction)
  draw.rect(x, y, w, h, c.line)
  draw.rect(x, y, w * math.max(0, math.min(1, fraction or 0)), h, c.accent)
end

---Interrupteur 34 × 18. Renvoie la nouvelle valeur.
---@return boolean
---Interrupteur. Renvoie vrai quand il est cliqué (l'appelant inverse la valeur) : les appelants le lisent ainsi.
---Il renvoyait la nouvelle valeur ; un calque allumé s'éteignait donc seul à la première frame (essai en jeu :
---carte de l'éditeur vide) et un réglage allumé s'inversait à chaque frame.
---@return boolean clicked
function M.toggle(id, value, x, y, disabled)
  local w, h = 34, 18
  local clicked = draw.hit(id, x, y, w, h) and not disabled
  local shown = (value and true or false) ~= (clicked and true or false)
  draw.rect(x, y, w, h, shown and c.accent or c.line2, 9)
  draw.circle(shown and (x + w - 9) or (x + 9), y + 9, 6.5, shown and c.onAccent or c.text2b)
  return clicked and true or false
end

---Encadré d'information (barre colorée à gauche).
function M.note(x, y, w, h, color, title, body)
  draw.rect(x, y, w, h, c.bgField)
  draw.rect(x, y, 3, h, color)
  local text = title and (title .. ' ' .. (body or '')) or body
  draw.textBox(text, 'body', 12.5, x + 12, y + 8, w - 22, h - 16, 'start', 'start', true, c.textButton)
end

---Pastille de statut (rond coloré + texte).
function M.status(x, y, w, h, color, text)
  local tw = draw.measure(text, 'body', 12)
  local tx = x + w - tw
  draw.circle(tx - 11, y + h / 2, 4, color)
  draw.textBox(text, 'body', 12, tx - 2, y, tw + 4, h, 'start', 'center', false, color)
end

---Curseur horizontal (piste dorée, bouton rond). Renvoie la valeur (bornée, arrondie au pas), un booléen
---« en cours de glissement » et un booléen « relâché » (valider la modification une seule fois).
---@return number value, boolean dragging, boolean released
function M.slider(id, value, minV, maxV, step, x, y, w, h, disabled)
  h = h or 24
  local frac = (maxV > minV) and (value - minV) / (maxV - minV) or 0
  frac = math.max(0, math.min(1, frac))
  local released = false
  local dragging = false
  if not draw.inert and not disabled then
    draw.hit(id, x, y, w, h)
    local active = ui.itemActive()
    -- Curseur au focus clavier : ← / → d'un pas (ou d'un centième de la plage), validé aussitôt.
    if draw.lastFocused and draw.nav.delta ~= 0 then
      local st = (step and step > 0) and step or (maxV - minV) / 100
      value = math.max(minV, math.min(maxV, value + draw.nav.delta * st))
      frac = (maxV > minV) and (value - minV) / (maxV - minV) or 0
      draw.nav.delta = 0
      released = true
    elseif active then
      local mx = draw.mouse()
      if mx then
        frac = math.max(0, math.min(1, (mx - x) / w))
        local v = minV + frac * (maxV - minV)
        if step and step > 0 then
          v = math.floor(v / step + 0.5) * step
        end
        value = math.max(minV, math.min(maxV, v))
        frac = (value - minV) / (maxV - minV)
        dragging = true
      end
    end
    released = released or (ui.itemDeactivated and ui.itemDeactivated()) or false
  end
  local cy = y + h / 2
  draw.rect(x, cy - 2, w, 4, c.line2, 2)
  if not disabled then
    draw.rect(x, cy - 2, w * frac, 4, c.accent, 2)
  end
  draw.circle(x + w * frac, cy, 7, disabled and c.text3 or c.accentTop)
  return value, dragging, released == true
end

return M
