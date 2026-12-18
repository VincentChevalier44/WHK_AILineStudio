-- Carte 2D (vue de dessus) : ligne de course colorée par la vitesse, bords, voie des stands, zones DRS, repères.
-- Calculs dans src/core/view2d.lua ; ici seulement le dessin et la souris.
local draw = require('src/ui/draw')
local scale = require('src/ui/scale')
local i18n = require('src/i18n/init')
local spline = require('src/core/spline_io')
local theme = require('src/ui/theme')
local view2d = require('src/core/view2d')
local realView = require('src/ui/real_view')
local surfaceMap = require('src/ui/surface_map')

local M = {}
local c = theme.c
local F = spline.F

M.WHEEL_STEP = 1.18 -- facteur de zoom par cran de molette
M.MARKER_R = 11 -- rayon des repères numérotés (logique)
M.MARKER_R_SEL = 14
M.KMH_PER_MS = 3.6

local WHITE = rgbm(1, 1, 1, 1)

local function alpha(col, a)
  return rgbm(col.r, col.g, col.b, a)
end

-- Trace une polyligne déjà en coordonnées écran logiques (une seule commande de dessin).
local function stroke(xs, ys, color, thickness, colors)
  if #xs < 2 then
    return
  end
  for j = 1, #xs do
    if colors then
      ui.pathSetColor(colors[j])
    end
    ui.pathLineTo(draw.vf(xs[j], ys[j]))
  end
  ui.pathStroke(color, false, math.max(1, thickness * scale.k))
  if colors then
    ui.pathSetColor(WHITE)
  end
end

-- Bord de piste (côté +1 : sideLeft, −1 : sideRight) aux sommets décimés.
local function edge(view, line, idx, side)
  local xs, ys = {}, {}
  local p, e = line.doc.points, line.doc.extra
  for j = 1, #idx do
    local i = idx[j]
    local w = side > 0 and e[i].v[F.sideLeft] or e[i].v[F.sideRight]
    local nx, nz = line:leftNormal(i)
    xs[j], ys[j] = view:toScreen(p[i].x + side * nx * w, p[i].z + side * nz * w)
  end
  return xs, ys
end

-- Indices de la plage d'abscisses [s1, s2] (boucle : s1 > s2 passe par la ligne de départ).
local function rangeIdx(line, s1, s2)
  local list = line:indicesBetween(s1, s2)
  if #list < 2 then
    local i = line:locate(s1)
    list = { i, line:wrap(i + 1) }
  end
  return list
end

-- Polyligne écran d'une liste d'indices, décimée.
local function polyOf(view, line, list)
  local p = line.doc.points
  local xs, ys = {}, {}
  local lx, ly
  for j, i in ipairs(list) do
    local sx, sy = view:toScreen(p[i].x, p[i].z)
    if not lx or j == #list or (sx - lx) ^ 2 + (sy - ly) ^ 2 >= view2d.DECIMATE ^ 2 then
      xs[#xs + 1], ys[#ys + 1] = sx, sy
      lx, ly = sx, sy
    end
  end
  return xs, ys
end

---@class map2d.Layers
---@field fast geometry.Line?
---@field pit geometry.Line?
---@field ghost geometry.Line?      -- ligne « avant » (rouge, fine)
---@field speed boolean?            -- couleur par vitesse (champ speed, m/s)
---@field edges boolean?
---@field realEdges {x:number, z:number}[][]?   -- bords réels mesurés sur le modèle physique (morceaux monde)
---@field surfaces table?          -- fond de carte : résultat de la mesure des bords réels (PDR §10.2b)
---@field photo table?             -- vue réelle : triangles classés du circuit (PDR §10.2c)
---@field trees boolean?           -- vue réelle : arbres affichés
---@field drs table[]?              -- zones DRS (fractions du tour)
---@field highlight {sFrom:number, sTo:number, line:string}?
---@field hideFast boolean?   -- ligne de course chargée pour les bords seulement (calque éteint)
---@field markers {x:number, z:number, num:integer|string, color:rgbm, selected:boolean, id:any}[]?
---@field ranges {sFrom:number, sTo:number, line:string?, color:rgbm, width:number?}[]?  -- passages surlignés
---@field polylines {pts:{x:number, z:number}[], color:rgbm, width:number?}[]?           -- tracés monde
---@field dots {x:number, z:number, color:rgbm, r:number?}[]?                           -- points (logique)
---@field rings {x:number, z:number, radius:number, color:rgbm}[]?                     -- cercles (rayon en m)
---@field ghostColor rgbm?

---Dessine la carte dans le cadre de la vue.
---@param view view2d.View
---@param L map2d.Layers
function M.draw(view, L)
  draw.rect(view.x, view.y, view.w, view.h, c.bgField)
  draw.clip(view.x, view.y, view.w, view.h)
  if L.surfaces then
    -- Sous une vue réelle prête, seule la couche douce du fond généré reste utile (zones coupées).
    surfaceMap.draw(view, L.surfaces, L.photo ~= nil and realView.state(L.photo) == 'ready')
  end
  if L.photo then
    -- Une erreur de prise de vue ne doit pas bloquer la carte : vue réelle arrêtée, fond généré seul.
    local ok, err = pcall(realView.draw, view, L.photo, L.trees)
    if not ok then
      realView.fail(err)
    end
  end
  local fast = L.fast
  local fx, fy, fidx
  if fast and fast.n > 1 then
    fx, fy, fidx = view2d.decimate(view, fast)
    if fast.closed then
      fx[#fx + 1], fy[#fy + 1], fidx[#fidx + 1] = fx[1], fy[1], fidx[1]
    end
    if L.edges then
      local lx, ly = edge(view, fast, fidx, 1)
      local rx, ry = edge(view, fast, fidx, -1)
      stroke(lx, ly, c.edgeLeft, 1.5)
      stroke(rx, ry, c.edgeRight, 1.5)
    end
    for _, z in ipairs(L.drs or {}) do
      local xs, ys = polyOf(view, fast, rangeIdx(fast, z.start * fast.total, z.finish * fast.total))
      stroke(xs, ys, alpha(c.drs, 0.35), 9)
    end
  end
  if L.pit and L.pit.n > 1 then
    local px_, py_ = view2d.decimate(view, L.pit)
    stroke(px_, py_, c.pit, 2)
  end
  if L.ghost and L.ghost.n > 1 then
    local gx, gy = view2d.decimate(view, L.ghost)
    stroke(gx, gy, L.ghostColor or alpha(c.brake, 0.9), 2)
  end
  if fx and not L.hideFast then
    local colors
    if L.speed then
      colors = {}
      local e = fast.doc.extra
      for j = 1, #fidx do
        colors[j] = theme.speedColor(e[fidx[j]].v[F.speed] * M.KMH_PER_MS)
      end
    end
    stroke(fx, fy, L.speed and WHITE or c.text2, 2.5, colors)
    -- Ligne de départ : petit trait perpendiculaire au premier point.
    local nx, nz = fast:leftNormal(0)
    local p0 = fast.doc.points[0]
    local ax, ay = view:toScreen(p0.x + nx * 8, p0.z + nz * 8)
    local bx, by = view:toScreen(p0.x - nx * 8, p0.z - nz * 8)
    ui.drawLine(draw.vf(ax, ay), draw.vf(bx, by), c.text, math.max(1, 2 * scale.k))
  end
  for _, r in ipairs(L.ranges or {}) do
    local line = r.line == 'pit' and L.pit or fast
    if line and line.n > 1 then
      local xs, ys = polyOf(view, line, rangeIdx(line, r.sFrom, r.sTo))
      stroke(xs, ys, r.color, r.width or 6)
    end
  end
  for _, piece in ipairs(L.realEdges or {}) do
    local xs, ys = {}, {}
    for j, q in ipairs(piece) do
      xs[j], ys[j] = view:toScreen(q.x, q.z)
    end
    stroke(xs, ys, c.realEdge, 1.5)
  end
  for _, pl in ipairs(L.polylines or {}) do
    local xs, ys = {}, {}
    for j, q in ipairs(pl.pts) do
      xs[j], ys[j] = view:toScreen(q.x, q.z)
    end
    stroke(xs, ys, pl.color, pl.width or 2)
  end
  for _, rg in ipairs(L.rings or {}) do
    local sx, sy = view:toScreen(rg.x, rg.z)
    ui.drawCircle(draw.vf(sx, sy), math.max(2, rg.radius * view.k * scale.k), rg.color, 48, math.max(1, 1.5 * scale.k))
  end
  for _, d in ipairs(L.dots or {}) do
    local sx, sy = view:toScreen(d.x, d.z)
    draw.circle(sx, sy, d.r or 3.5, d.color)
  end
  local h = L.highlight
  if h then
    local line = h.line == 'pit' and L.pit or fast
    if line then
      local xs, ys = polyOf(view, line, rangeIdx(line, h.sFrom, h.sTo))
      stroke(xs, ys, alpha(c.accent, 0.85), 6)
    end
  end
  M.hoveredMarker = nil
  local mx, my = draw.mouse()
  for _, m in ipairs(L.markers or {}) do
    local sx, sy = view:toScreen(m.x, m.z)
    local r = m.selected and M.MARKER_R_SEL or M.MARKER_R
    if m.selected then
      draw.circle(sx, sy, r + 3, c.accent)
    end
    draw.circle(sx, sy, r + 1.5, c.bgWindow)
    draw.circle(sx, sy, r, m.color)
    draw.textBox(
      tostring(m.num),
      'cond',
      m.selected and 15 or 13,
      sx - r,
      sy - r,
      2 * r,
      2 * r,
      'center',
      'center',
      false,
      c.bgWindow
    )
    if mx and view:contains(mx, my) and (mx - sx) ^ 2 + (my - sy) ^ 2 <= (r + 2) ^ 2 then
      M.hoveredMarker = m
    end
  end
  draw.unclip()
  draw.frame(view.x, view.y, view.w, view.h, c.line)
  M.lastFast = fx and { fx, fy, fidx } or nil
end

---Souris sur la carte : molette = zoom au curseur, glisser = déplacer, double-clic = tout voir.
---Renvoie le repère cliqué (ou nil), et l'indice de point de la ligne cliqué (hors repère).
---@param id string
---@param view view2d.View
---@param fit function   -- recadrage complet
---@return table? marker, integer? index
function M.interact(id, view, fit)
  if draw.inert then
    return nil
  end
  ui.setCursor(draw.v(view.x, view.y))
  ui.invisibleButton(id, draw.v(view.w, view.h) - draw.v(0, 0))
  local hovered, active = ui.itemHovered(), ui.itemActive()
  local mx, my = draw.mouse()
  if hovered and mx then
    local wheel = ui.mouseWheel()
    if wheel ~= 0 then
      view:zoomAt(mx, my, M.WHEEL_STEP ^ wheel)
    end
    if ui.mouseDoubleClicked(ui.MouseButton.Left) then
      fit()
      return nil
    end
  end
  local k = scale.k
  if active and ui.isMouseDragging(ui.MouseButton.Left, 3) then
    local d = ui.mouseDelta()
    view:pan(-d.x / k, -d.y / k)
    M.dragged = true
    return nil
  end
  if hovered and (ui.mouseDown(ui.MouseButton.Right) or ui.mouseDown(ui.MouseButton.Middle)) then
    local d = ui.mouseDelta()
    view:pan(-d.x / k, -d.y / k)
  end
  if hovered and ui.mouseReleased(ui.MouseButton.Left) then
    if M.dragged then
      M.dragged = false
      return nil
    end
    if M.hoveredMarker then
      return M.hoveredMarker
    end
    if M.lastFast and mx then
      local i = view2d.pick(M.lastFast[1], M.lastFast[2], M.lastFast[3], mx, my, 8)
      return nil, i
    end
  end
  if not ui.mouseDown(ui.MouseButton.Left) then
    M.dragged = false
  end
  if hovered and M.hoveredMarker and M.hoveredMarker.tip then
    ui.setTooltip(M.hoveredMarker.tip)
  end
  return nil
end

---État de la souris sur la carte pour les outils de l'éditeur. Bouton droit ou milieu : déplacer la vue ;
---double-clic : tout voir ; molette : zoom (sauf si wheelZoom est faux et Ctrl n'est pas enfoncé : la molette est
---alors rendue à l'outil). Le bouton gauche est rendu à l'outil (sauf leftPans : il déplace la vue).
---@param id string
---@param view view2d.View
---@param fit function
---@param opts {leftPans:boolean?, wheelZoom:boolean?}?
---@return table ptr
function M.pointer(id, view, fit, opts)
  opts = opts or {}
  local ptr = { hovered = false, wheel = 0 }
  if draw.inert then
    return ptr
  end
  ui.setCursor(draw.v(view.x, view.y))
  ui.invisibleButton(id, draw.v(view.w, view.h) - draw.v(0, 0))
  ptr.hovered, ptr.active = ui.itemHovered(), ui.itemActive()
  local mx, my = draw.mouse()
  if not mx then
    return ptr
  end
  ptr.x, ptr.y = mx, my
  ptr.wx, ptr.wz = view:toWorld(mx, my)
  ptr.ctrl = ui.keyboardButtonDown(ui.KeyIndex.Control)
  ptr.shift = ui.keyboardButtonDown(ui.KeyIndex.Shift)
  local k = scale.k
  if ptr.hovered then
    local wheel = ui.mouseWheel()
    if wheel ~= 0 then
      if opts.wheelZoom ~= false or ptr.ctrl then
        view:zoomAt(mx, my, M.WHEEL_STEP ^ wheel)
      else
        ptr.wheel = wheel
      end
    end
    if ui.mouseDoubleClicked(ui.MouseButton.Left) then
      fit()
      ptr.doubleClicked = true
      return ptr
    end
    if ui.mouseDown(ui.MouseButton.Right) or ui.mouseDown(ui.MouseButton.Middle) then
      local d = ui.mouseDelta()
      view:pan(-d.x / k, -d.y / k)
    end
    ptr.pressed = ui.mouseClicked(ui.MouseButton.Left)
  end
  ptr.down = ptr.active and ui.mouseDown(ui.MouseButton.Left)
  ptr.released = ui.mouseReleased(ui.MouseButton.Left)
  ptr.dragging = ptr.active and ui.isMouseDragging(ui.MouseButton.Left, 3)
  if opts.leftPans and ptr.dragging then
    local d = ui.mouseDelta()
    view:pan(-d.x / k, -d.y / k)
  end
  return ptr
end

M.LEGEND_SWATCH_W = 20 -- longueur du trait d'exemple (unités logiques)
M.LEGEND_GAP = 14 -- espace entre deux éléments
M.LEGEND_ROW_H = 18 -- hauteur d'une rangée

---Éléments de légende des lignes réellement dessinées par draw(L), puis extra ({ color, label, width? }).
---@return {color:rgbm?, speed:boolean?, width:number, label:string}[]
function M.legendItems(L, extra)
  local t = i18n.t
  local items = {}
  local hasFast = L.fast and L.fast.n > 1
  if hasFast then
    if not L.hideFast then
      items[#items + 1] = L.speed and { speed = true, width = 3, label = t('map.legend.fastSpeed') }
        or { color = c.text2, width = 3, label = t('map.legend.fast') }
    end
    if L.edges then
      items[#items + 1] = { color = c.edgeLeft, width = 2, label = t('map.legend.edgeLeft') }
      items[#items + 1] = { color = c.edgeRight, width = 2, label = t('map.legend.edgeRight') }
    end
    if L.drs and #L.drs > 0 then
      items[#items + 1] = { color = alpha(c.drs, 0.35), width = 7, label = t('map.legend.drs') }
    end
  end
  if L.realEdges and #L.realEdges > 0 then
    items[#items + 1] = { color = c.realEdge, width = 2, label = t('map.legend.realEdges') }
  end
  if L.pit and L.pit.n > 1 then
    items[#items + 1] = { color = c.pit, width = 2, label = t('map.legend.pit') }
  end
  if L.ghost and L.ghost.n > 1 then
    items[#items + 1] = { color = L.ghostColor or alpha(c.brake, 0.9), width = 2, label = t('map.legend.ghost') }
  end
  if L.highlight then
    items[#items + 1] = { color = alpha(c.accent, 0.85), width = 5, label = t('map.legend.highlight') }
  end
  for _, e in ipairs(extra or {}) do
    items[#items + 1] = { color = e[1], width = e[3] or 3, label = e[2] }
  end
  return items
end

---Légende des lignes, posée au-dessus de bottomY (rangées repliées sur maxW). Renvoie sa hauteur.
---@return number
function M.lineLegend(L, x, bottomY, maxW, extra)
  local items = M.legendItems(L, extra)
  if #items == 0 then
    return 0
  end
  -- Placement : rangées successives, de gauche à droite.
  local rows, rx, row = {}, 0, {}
  for _, it in ipairs(items) do
    local w = M.LEGEND_SWATCH_W + 6 + draw.measure(it.label, 'body', 10.5)
    if rx > 0 and rx + w > maxW - 16 then
      rows[#rows + 1], row, rx = row, {}, 0
    end
    row[#row + 1] = { it = it, x = rx, w = w }
    rx = rx + w + M.LEGEND_GAP
  end
  rows[#rows + 1] = row
  local h = #rows * M.LEGEND_ROW_H + 6
  local wMax = 0
  for _, r in ipairs(rows) do
    local last = r[#r]
    wMax = math.max(wMax, last.x + last.w)
  end
  local y0 = bottomY - h
  draw.rect(x, y0, wMax + 16, h, alpha(c.bgWindow, 0.85))
  for k, r in ipairs(rows) do
    local ry = y0 + 3 + (k - 1) * M.LEGEND_ROW_H
    for _, e in ipairs(r) do
      local it, sx, sy = e.it, x + 8 + e.x, ry + M.LEGEND_ROW_H / 2
      if it.speed then
        local seg = M.LEGEND_SWATCH_W / 3
        for j, kmh in ipairs({ 80, 170, 280 }) do
          draw.line(sx + (j - 1) * seg, sy, sx + j * seg, sy, theme.speedColor(kmh), it.width)
        end
      else
        draw.line(sx, sy, sx + M.LEGEND_SWATCH_W, sy, it.color, it.width)
      end
      draw.textBox(
        it.label,
        'body',
        10.5,
        sx + M.LEGEND_SWATCH_W + 6,
        ry,
        e.w - M.LEGEND_SWATCH_W - 6 + 2,
        M.LEGEND_ROW_H,
        'start',
        'center',
        false,
        c.text2
      )
    end
  end
  return h
end

---Légende des couleurs de vitesse (petite frise).
function M.speedLegend(x, y, w)
  local steps = 24
  for j = 0, steps - 1 do
    local kmh = 60 + (300 - 60) * j / (steps - 1)
    draw.rect(x + w * j / steps, y, w / steps + 0.5, 6, theme.speedColor(kmh))
  end
  draw.textBox(i18n.format(60 / M.KMH_PER_MS, 'kmh'), 'mono', 10, x, y + 8, w / 2, 14, 'start', 'start', false, c.text3)
  draw.textBox(
    i18n.format(300 / M.KMH_PER_MS, 'kmh'),
    'mono',
    10,
    x + w / 2,
    y + 8,
    w / 2,
    14,
    'end',
    'start',
    false,
    c.text3
  )
end

return M
