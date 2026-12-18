-- Primitives de dessin en coordonnées logiques (1440 × 900), converties par scale.px().
-- Toutes les positions sont locales à la fenêtre ; les zones cliquables passent par ui.invisibleButton pour que
-- la fenêtre capte la souris (le jeu ne reçoit pas le clic).
local scale = require('src/ui/scale')
local theme = require('src/ui/theme')

local M = {}
local px = scale.px

-- Décalage qui ramène l'origine de la fenêtre sur un pixel entier : après un redimensionnement, CSP peut placer
-- la fenêtre entre deux pixels, et tout le texte serait rééchantillonné (flou).
local ox, oy = 0, 0

---À appeler au début de chaque frame, dans la fenêtre.
-- Navigation au clavier (PDR §15.5) : Tab / Maj+Tab parcourent les zones cliquables dans l'ordre du dessin, Entrée ou
-- Espace actionnent celle qui a le focus, ← / → règlent un curseur, Échap ou un clic de souris retirent le focus.
-- Codes ui.KeyIndex.
local KEY_TAB, KEY_RETURN, KEY_SPACE, KEY_ESC = 9, 13, 32, 27
local KEY_LEFT, KEY_RIGHT, KEY_SHIFT, KEY_CTRL, KEY_ALT = 37, 39, 16, 17, 18
M.nav = { index = nil, count = 0, prevCount = 0, activate = false, delta = 0, consumed = false }
M.navLocked = false -- saisie d'un raccourci en cours : les touches ne servent pas à naviguer

local function key(k, rep)
  local ok, v = pcall(ui.keyboardButtonPressed, k, rep)
  return ok and v == true
end
local function down(k)
  local ok, v = pcall(ui.keyboardButtonDown, k)
  return ok and v == true
end

local function beginNav()
  local n = M.nav
  n.prevCount, n.count, n.activate, n.delta, n.consumed = n.count, 0, false, 0, false
  local focused = ui.windowFocused and ui.windowFocused()
  if M.navLocked or not focused or ui.anyItemActive() then
    return
  end
  if n.index and ui.mouseClicked and ui.mouseClicked(0) then
    n.index = nil
  end
  if down(KEY_CTRL) or down(KEY_ALT) then
    return -- Ctrl+Tab, Ctrl+← … : raccourcis, pas navigation
  end
  if key(KEY_TAB, true) then
    local total = math.max(1, n.prevCount)
    local back = down(KEY_SHIFT)
    if not n.index then
      n.index = back and total or 1
    else
      n.index = (n.index - 1 + (back and -1 or 1)) % total + 1
    end
    n.consumed = true
  elseif n.index then
    if key(KEY_RETURN, false) or key(KEY_SPACE, false) then
      n.activate, n.consumed = true, true
    elseif key(KEY_ESC, false) then
      n.index, n.consumed = nil, true
    elseif key(KEY_LEFT, true) then
      n.delta = -1
    elseif key(KEY_RIGHT, true) then
      n.delta = 1
    end
  end
end

function M.beginFrame()
  M.truncated = {}
  beginNav()
  local ok, wp = pcall(ui.windowPos)
  if ok and wp then
    ox, oy = math.floor(wp.x + 0.5) - wp.x, math.floor(wp.y + 0.5) - wp.y
  else
    ox, oy = 0, 0
  end
end

local function v(x, y)
  return vec2(px(x) + ox, px(y) + oy)
end
M.v = v

---Point logique → pixels sans arrondi (tracés de lignes : courbes régulières).
function M.vf(x, y)
  return vec2(x * scale.k + ox, y * scale.k + oy)
end

---Passage logique → écran : écran = logique × k + (ox, oy). Pour les boucles de dessin qui calculent elles-mêmes.
---@return number k, number ox, number oy
function M.transform()
  return scale.k, ox, oy
end

---Position de la souris en coordonnées logiques (ou nil si indisponible).
---@return number?, number?
function M.mouse()
  local m = ui.mouseLocalPos()
  if m.x < 0 and m.y < 0 then
    return nil
  end
  return (m.x - ox) / scale.k, (m.y - oy) / scale.k
end

---Rectangle plein.
function M.rect(x, y, w, h, color, rounding)
  if w > 0 and h > 0 then
    ui.drawRectFilled(v(x, y), v(x + w, y + h), color, rounding and px(rounding) or 0)
  end
end

---Contour (épaisseur ≥ 1 px).
function M.frame(x, y, w, h, color, thickness, rounding)
  ui.drawRect(v(x, y), v(x + w, y + h), color, rounding and px(rounding) or 0, nil, math.max(1, px(thickness or 1)))
end

---Dégradé vertical.
function M.vgradient(x, y, w, h, top, bottom)
  ui.drawRectFilledMultiColor(v(x, y), v(x + w, y + h), top, top, bottom, bottom)
end

---Trait.
function M.line(x1, y1, x2, y2, color, thickness)
  ui.drawLine(v(x1, y1), v(x2, y2), color, math.max(1, px(thickness or 1)))
end

---Parallélogramme (bouton coupé, PDR §15.2 : coupe de 9 px). Dégradé simulé par deux bandes.
function M.cut(x, y, w, h, color, cut, top)
  cut = cut or 9
  ui.drawQuadFilled(v(x + cut, y), v(x + w, y), v(x + w - cut, y + h), v(x, y + h), color)
  if top then
    -- Bande claire en haut : rappel du dégradé or/vert/ambre de la maquette.
    local hh = h * 0.42
    local c2 = cut * (hh / h)
    ui.drawQuadFilled(v(x + cut, y), v(x + w, y), v(x + w - c2, y + hh), v(x + cut - c2, y + hh), top)
  end
end

---Cercle plein.
function M.circle(x, y, r, color)
  ui.drawCircleFilled(v(x, y), math.max(1, px(r)), color, 16)
end

---Arc de cercle (anneau de la note) : angles en radians, 0 = droite, sens horaire à l'écran.
function M.arc(x, y, r, a0, a1, color, thickness)
  local segs = math.max(8, math.floor(math.abs(a1 - a0) * 12))
  ui.pathArcTo(M.vf(x, y), r * scale.k, a0, a1, segs)
  ui.pathStroke(color, false, math.max(1, px(thickness or 1)))
end

---Texte à une position (police, taille logique).
function M.text(str, face, size, x, y, color)
  ui.pushDWriteFont(theme.font(face))
  ui.dwriteDrawText(str, scale.font(size), v(x, y), color or theme.c.text)
  ui.popDWriteFont()
end

---Texte dans un cadre, aligné ('start' | 'center' | 'end'), avec retour à la ligne facultatif.
---Sans retour à la ligne, la position est calculée ici et arrondie au pixel (texte net) ; le texte qui déborde
---est rogné au cadre.
function M.textBox(str, face, size, x, y, w, h, ha, va, wrap, color)
  local fontPx = scale.font(size)
  ui.pushDWriteFont(theme.font(face))
  if wrap == true then
    -- Coin haut gauche entier ; le retour à la ligne reste confié à DirectWrite.
    local A = ui.Alignment
    ui.dwriteDrawTextClipped(
      str,
      fontPx,
      v(x, y),
      v(x + w, y + h),
      A.Start,
      va == 'center' and A.Center or va == 'end' and A.End or A.Start,
      true,
      color or theme.c.text
    )
  else
    local size2 = ui.measureDWriteText(str, fontPx, -1)
    local x0, y0 = px(x), px(y)
    local bw, bh = px(x + w) - x0, px(y + h) - y0
    -- Trop long pour le cadre : coupé à la fin d'un mot avec « … », texte entier en infobulle (§15.1 : jamais
    -- tronqué au milieu d'un mot).
    if size2.x > bw + 1 and bw > 0 then
      local full = str
      str, size2 = M.fitWords(str, fontPx, bw)
      M.truncated[#M.truncated + 1] = full
      if M.hovered(x, y, w, h) and ui.setTooltip then
        ui.setTooltip(full)
      end
    end
    local tx = ha == 'center' and math.floor((bw - size2.x) / 2 + 0.5)
      or ha == 'end' and math.floor(bw - size2.x + 0.5)
      or 0
    local ty = (va == nil or va == 'center') and math.floor((bh - size2.y) / 2 + 0.5)
      or va == 'end' and math.floor(bh - size2.y + 0.5)
      or 0
    ui.pushClipRect(vec2(x0 + ox, y0 + oy), vec2(x0 + bw + ox, y0 + bh + oy), true)
    ui.dwriteDrawText(str, fontPx, vec2(x0 + math.max(0, tx) + ox, y0 + ty + oy), color or theme.c.text)
    ui.popClipRect()
  end
  ui.popDWriteFont()
end

M.ELLIPSIS = '…'
M.truncated = {} -- textes raccourcis pendant la frame (contrôle des tests ; vidé par beginFrame)

---Plus long début du texte, coupé entre deux mots, qui tient dans maxPx avec « … ». Un seul mot trop long est
---gardé entier (rogné par le cadre) : on ne coupe jamais dans un mot.
---@return string, vec2
function M.fitWords(str, fontPx, maxPx)
  local words = {}
  for w in str:gmatch('%S+') do
    words[#words + 1] = w
  end
  local best, bestSize
  local lo, hi = 1, #words - 1
  while lo <= hi do
    local mid = math.floor((lo + hi) / 2)
    local cand = table.concat(words, ' ', 1, mid) .. M.ELLIPSIS
    local sz = ui.measureDWriteText(cand, fontPx, -1)
    if sz.x <= maxPx then
      best, bestSize, lo = cand, sz, mid + 1
    else
      hi = mid - 1
    end
  end
  if not best then
    best = words[1] or str
    if #words > 1 then
      best = best .. M.ELLIPSIS
    end
    bestSize = ui.measureDWriteText(best, fontPx, -1)
  end
  return best, bestSize
end

---Taille d'un texte en unités logiques.
---@return number w, number h
function M.measure(str, face, size, wrapWidth)
  ui.pushDWriteFont(theme.font(face))
  local s = ui.measureDWriteText(str, scale.font(size), wrapWidth and px(wrapWidth) or -1)
  ui.popDWriteFont()
  return s.x / scale.k, s.y / scale.k
end

---Hauteur (unités logiques) d'un texte replié sur la largeur w, bornée à maxLines lignes : sert à placer ce qui
---suit au lieu d'une hauteur fixe qui rognait les titres longs (essais en jeu).
---@return number
function M.wrapHeight(str, face, size, w, maxLines)
  local _, h = M.measure(str, face, size, w)
  local _, one = M.measure('Ag', face, size)
  local lines = math.max(1, math.floor(h / math.max(one, 1) + 0.5))
  return one * math.min(lines, maxLines or lines) + 2
end

---Image (chemin relatif à l'app).
function M.image(path, x, y, w, h, color)
  ui.drawImage(path, v(x, y), v(x + w, y + h), color or rgbm.colors.white)
end

-- Quand un dialogue est ouvert, l'écran en dessous est inerte : ses zones ne réagissent plus.
M.inert = false

---Zone cliquable : renvoie cliqué, survolé.
---@return boolean clicked, boolean hovered
function M.hit(id, x, y, w, h)
  M.lastFocused = false
  if M.inert then
    return false, false
  end
  ui.setCursor(v(x, y))
  local clicked = ui.invisibleButton(id, vec2(math.max(1, px(w)), math.max(1, px(h))))
  local hovered = ui.itemHovered()
  if hovered then
    ui.setMouseCursor(ui.MouseCursor.Hand)
  end
  -- Focus clavier : cadre visible autour de la zone, Entrée / Espace valent un clic.
  local n = M.nav
  n.count = n.count + 1
  M.lastFocused = n.index == n.count
  if M.lastFocused then
    ui.drawRect(v(x - 2, y - 2), v(x + w + 2, y + h + 2), theme.c.accentTop, 2, nil, 1.5)
    if n.activate then
      clicked, n.activate = true, false
    end
  end
  return clicked == true, hovered
end

---Rognage dans un cadre logique.
function M.clip(x, y, w, h)
  ui.pushClipRect(v(x, y), v(x + w, y + h), true)
end

function M.unclip()
  ui.popClipRect()
end

---La souris est-elle dans le cadre ?
function M.hovered(x, y, w, h)
  return ui.rectHovered(v(x, y), v(x + w, y + h), true)
end

---Rayures jaunes sous les zones de réglage (PDR §15.2).
function M.hatch(x, y, w, h)
  local c = rgbm(theme.c.accent.r, theme.c.accent.g, theme.c.accent.b, 0.45)
  M.clip(x, y, w, h)
  local step = 20
  for i = -1, math.ceil(w / step) + 1 do
    local x0 = x + i * step
    ui.drawQuadFilled(v(x0, y + h), v(x0 + 10, y + h), v(x0 + 10 + h * 0.58, y), v(x0 + h * 0.58, y), c)
  end
  M.unclip()
end

return M
