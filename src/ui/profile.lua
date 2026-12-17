-- Profil du tour (PDR §10.4) : vitesse, gaz / frein ou écart au temps sur le tour, ligne courante pleine et
-- origine en pointillé, virages repérés, virage choisi surligné. Données : corner_ops.profile.
local draw = require('src/ui/draw')
local i18n = require('src/i18n/init')
local scale = require('src/ui/scale')
local theme = require('src/ui/theme')

local M = {}
local c = theme.c

M.DASH = 6 -- px logiques : longueur d'un tiret de la courbe d'origine
M.MIN_TOP_MS = 300 / 3.6 -- m/s : haut de l'axe des vitesses au moins à 300 km/h
M.DELTA_MIN_S = 0.5 -- s : demi-hauteur minimale de l'axe des écarts

local function alpha(col, a)
  return rgbm(col.r, col.g, col.b, a)
end

-- Courbe : xs en fraction 0–1, ys en valeurs ; map(v) → y écran.
local function curve(x, w, frac, vals, map, color, thick, dashed)
  local n = #vals
  if n < 2 then
    return
  end
  if not dashed then
    for j = 1, n do
      ui.pathLineTo(draw.vf(x + frac[j] * w, map(vals[j])))
    end
    ui.pathStroke(color, false, math.max(1, thick * scale.k))
    return
  end
  -- Pointillé : un tiret toutes les 2 × DASH unités logiques.
  local acc, on = 0, true
  local px, py = x + frac[1] * w, map(vals[1])
  ui.pathLineTo(draw.vf(px, py))
  for j = 2, n do
    local qx, qy = x + frac[j] * w, map(vals[j])
    acc = acc + math.sqrt((qx - px) ^ 2 + (qy - py) ^ 2)
    if on then
      ui.pathLineTo(draw.vf(qx, qy))
    end
    if acc >= M.DASH then
      acc = 0
      if on then
        ui.pathStroke(color, false, math.max(1, thick * scale.k))
      else
        ui.pathLineTo(draw.vf(qx, qy))
      end
      on = not on
    end
    px, py = qx, qy
  end
  if on then
    ui.pathStroke(color, false, math.max(1, thick * scale.k))
  else
    ui.pathClear()
  end
end

---Dessine le profil. Renvoie l'indice du virage cliqué (ou nil).
---@param id string
---@param x number
---@param y number
---@param w number
---@param h number
---@param mode string        -- 'speed' | 'pedals' | 'delta'
---@param cur table          -- corner_ops.profile de la ligne courante
---@param orig table?        -- idem pour l'origine
---@param turns geometry.Turn[]
---@param sel integer?       -- indice du virage choisi
---@param opts {limit:number?, band:number[]?}?  -- limite de vitesse (m/s, ligne ambre), bande [a, b] en fractions
---@return integer?
function M.draw(id, x, y, w, h, mode, cur, orig, turns, sel, opts)
  opts = opts or {}
  draw.rect(x, y, w, h, c.bgField)
  local axisW = 34
  local gx, gw = x + axisW, w - axisW - 8
  local gy, gh = y + 8, h - 30
  -- Virage choisi : bande.
  local total = cur.total
  if opts.band then
    local a, b = opts.band[1], opts.band[2]
    draw.rect(gx + a * gw, gy, math.max(2, (b - a) * gw), gh, alpha(c.warn, 0.10))
  end
  if sel and turns[sel] and total > 0 then
    local tr = turns[sel]
    local a, b = tr.sStart / total, tr.sEnd / total
    if b < a then
      b = 1
    end
    draw.rect(gx + a * gw, gy, math.max(2, (b - a) * gw), gh, alpha(c.accent, 0.10))
  end
  local map
  if mode == 'speed' then
    local top = M.MIN_TOP_MS
    for _, v in ipairs(cur.speed) do
      top = math.max(top, v)
    end
    if opts.limit then
      top = math.max(top, opts.limit * 1.25)
    end
    map = function(v)
      return gy + gh - math.max(0, math.min(1, v / top)) * gh
    end
    draw.textBox(i18n.format(top, 'kmh'), 'mono', 9.5, x, gy - 4, axisW - 4, 12, 'end', 'center', false, c.text3)
    draw.textBox(i18n.format(0, 'kmh'), 'mono', 9.5, x, gy + gh - 8, axisW - 4, 12, 'end', 'center', false, c.text3)
    if orig then
      curve(gx, gw, orig.frac, orig.speed, map, c.text3, 1.2, true)
    end
    if opts.limit then
      draw.rect(gx, map(opts.limit), gw, 1, c.warn)
    end
    curve(gx, gw, cur.frac, cur.speed, map, c.accent, 1.8)
  elseif mode == 'pedals' then
    map = function(v)
      return gy + gh - math.max(0, math.min(1, v)) * gh
    end
    if orig then
      curve(gx, gw, orig.frac, orig.gas, map, alpha(c.ok, 0.45), 1, true)
      curve(gx, gw, orig.frac, orig.brake, map, alpha(c.brake, 0.45), 1, true)
    end
    curve(gx, gw, cur.frac, cur.gas, map, c.ok, 1.6)
    curve(gx, gw, cur.frac, cur.brake, map, c.brake, 1.6)
    draw.textBox(i18n.format(1, 'pct'), 'mono', 9.5, x, gy - 4, axisW - 4, 12, 'end', 'center', false, c.text3)
  else
    -- Écart au temps : courant − origine, à la même fraction du tour.
    local d = {}
    local span = M.DELTA_MIN_S
    for j = 1, #cur.time do
      d[j] = cur.time[j] - (orig and orig.time[j] or cur.time[j])
      span = math.max(span, math.abs(d[j]))
    end
    map = function(v)
      return gy + gh / 2 - v / span * gh / 2
    end
    draw.rect(gx, gy + gh / 2, gw, 1, c.line2)
    curve(gx, gw, cur.frac, d, map, c.accent, 1.8)
    draw.textBox(i18n.format(span, 's'), 'mono', 9.5, x, gy - 4, axisW - 4, 12, 'end', 'center', false, c.text3)
    draw.textBox(i18n.format(-span, 's'), 'mono', 9.5, x, gy + gh - 8, axisW - 4, 12, 'end', 'center', false, c.text3)
  end
  -- Repères des virages.
  for i, tr in ipairs(turns) do
    if total > 0 then
      local tx = gx + tr.sApex / total * gw
      draw.rect(tx, gy + gh, 1, 4, c.line2)
      draw.textBox(
        tr.name,
        'cond',
        11,
        tx - 16,
        gy + gh + 4,
        32,
        16,
        'center',
        'center',
        false,
        i == sel and c.accentText or c.text3
      )
    end
  end
  draw.frame(x, y, w, h, c.line)
  -- Clic : virage le plus proche.
  local clicked = draw.hit(id, gx, gy, gw, gh + 22)
  if clicked and total > 0 then
    local mx = draw.mouse()
    if mx then
      local f = (mx - gx) / gw
      local best, bd
      for i, tr in ipairs(turns) do
        local dd = math.abs(tr.sApex / total - f)
        if not bd or dd < bd then
          best, bd = i, dd
        end
      end
      return best
    end
  end
  return nil
end

return M
