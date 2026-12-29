-- Carte 2D (vue de dessus) : ligne de course colorée par la vitesse, bords, voie des stands, zones DRS, repères.
-- Calculs dans src/core/view2d.lua ; ici seulement le dessin et la souris.
local draw = require('src/ui/draw')
local scale = require('src/ui/scale')
local i18n = require('src/i18n/init')
local spline = require('src/core/spline_io')
local drs = require('src/core/drs_io')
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

-- Rejeter seulement les segments dont les deux extrémités sont du même côté du cadre.
-- Conserver les traversées et séparer les morceaux éloignés pour ne pas créer de raccourcis.
local xmin,xmax,ymin,ymax
local function stroke(xs,ys,color,thickness,colors)
  local open=false
  local width=math.max(1,thickness*scale.k)
  local setColor=colors and ui.pathSetColor
  for j=2,#xs do
    local x,y=xs[j],ys[j]
    local a,b=xs[j-1],ys[j-1]
    if (x<xmin and a<xmin) or (x>xmax and a>xmax) or (y<ymin and b<ymin) or (y>ymax and b>ymax) then
      if open then ui.pathStroke(color,false,width); open=false end
    elseif colors and not setColor then
      -- Le SDK public 0.2.11 n'expose pas la couleur par sommet.
      ui.drawLine(draw.vf(a,b),draw.vf(x,y),colors[j-1],width)
    else
      if not open then
        if setColor then setColor(colors[j-1]) end
        ui.pathLineTo(draw.vf(a,b))
        open=true
      end
      if setColor then setColor(colors[j]) end
      ui.pathLineTo(draw.vf(x,y))
    end
  end
  if open then ui.pathStroke(color,false,width) end
  if setColor then setColor(WHITE) end
end

-- Bord de piste (côté +1 : sideLeft, −1 : sideRight) aux sommets décimés.
local function edge(view, line, idx, side)
  local xs, ys = {}, {}
  local p, e = line.doc.points, line.doc.extra
  for j = 1, #idx do
    local i = idx[j]
    local w = side > 0 and e[i].v[F.sideLeft] or e[i].v[F.sideRight]
    local nx, nz = line:leftNormal(i)
    xs[j], ys[j] = view:toScreen(p[i].x + side * nx * w, p[i].z + side * nz * w, p[i].y)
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
    local sx, sy = view:toScreen(p[i].x, p[i].z, p[i].y)
    if not lx or j == #list or (sx - lx) ^ 2 + (sy - ly) ^ 2 >= view2d.DECIMATE ^ 2 then
      xs[#xs + 1], ys[#ys + 1] = sx, sy
      lx, ly = sx, sy
    end
  end
  return xs, ys
end

-- Exact endpoints even when a short zone contains no stored vertex.
local function rangePoly(view,line,a,b)
  local xs,ys=polyOf(view,line,line:indicesBetween(a,b))
  local x0,y0,z0=line:pointAt(a)
  local x1,y1,z1=line:pointAt(b)
  local sx,sy=view:toScreen(x0,z0,y0)
  table.insert(xs,1,sx);table.insert(ys,1,sy)
  sx,sy=view:toScreen(x1,z1,y1);xs[#xs+1],ys[#ys+1]=sx,sy
  return xs,ys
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
local cache=setmetatable({},{__mode='k'})
local geo=require('src/core/geometry')
local function projected(v,l)
  local p=cache[l]
  if not p or p.s~=l.s or p.tilt~=v.tilt or p.elevation~=v.elevation or p.k~=v.k or p.rot~=v.rot or p.x~=v.x or p.y~=v.y
    or p.w~=v.w or p.h~=v.h or p.cx~=v.cx or p.cz~=v.cz or p.side~=geo.SIDE_SIGN or p.dec~=v.decimate then
    local x,y,i=view2d.decimate(v,l,nil,nil,v.decimate)
    if l.closed and #i>1 then x[#x+1],y[#y+1],i[#i+1]=x[1],y[1],i[1] end
    p={tilt=v.tilt,elevation=v.elevation,xs=x,ys=y,idx=i,x=v.x,y=v.y,w=v.w,h=v.h,k=v.k,
      rot=v.rot,cx=v.cx,cz=v.cz,s=l.s,side=geo.SIDE_SIGN,dec=v.decimate}
    cache[l]=p
  end
  return p.xs,p.ys,p.idx,p
end

local pieces=setmetatable({},{__mode='k'})
local function paintPiece(view,piece,color,width,stable)
  local p=stable and pieces[piece]
  if not p or p.tilt~=view.tilt or p.road~=view.road or p.elevation~=view.elevation or p.k~=view.k
    or p.rot~=view.rot or p.cx~=view.cx or p.cz~=view.cz
    or p.x~=view.x or p.y~=view.y or p.w~=view.w or p.h~=view.h then
    p={tilt=view.tilt,road=view.road,elevation=view.elevation,xs={},ys={},k=view.k,rot=view.rot,
      cx=view.cx,cz=view.cz,x=view.x,y=view.y,w=view.w,h=view.h}
    local a,b
    for j,q in ipairs(piece) do
      local x,y=view:toScreen(q.x,q.z,q.y)
      if not a or j==#piece or (a-x)^2+(b-y)^2>=1 then
        p.xs[#p.xs+1],p.ys[#p.ys+1]=x,y
        a,b=x,y
      end
    end
    if stable then pieces[piece]=p end
  end
  stroke(p.xs,p.ys,color,width)
end

-- AI footprint only. Never invent kerbs where the model is unavailable.
local function footprint(view,line)
  local _,_,idx,p=projected(view,line)
  if not p.lx then
    p.lx,p.ly=edge(view,line,idx,1)
    p.rx,p.ry=edge(view,line,idx,-1)
  end
  local tint=alpha(c.text2b,0.26)
  local v=line.doc.extra
  local last=false
  for j,i in ipairs(idx) do
    local l,r=v[i].v[F.sideLeft],v[i].v[F.sideRight]
    local ok=l>0 and r>0 and l<=40 and r<=40
    local k=j-1
    if last and ok and math.max(p.lx[j],p.rx[j],p.lx[k],p.rx[k])>=xmin
      and math.min(p.lx[j],p.rx[j],p.lx[k],p.rx[k])<=xmax
      and math.max(p.ly[j],p.ry[j],p.ly[k],p.ry[k])>=ymin and math.min(p.ly[j],p.ry[j],p.ly[k],p.ry[k])<=ymax then
      ui.drawQuadFilled(draw.vf(p.lx[k],p.ly[k]),draw.vf(p.lx[j],p.ly[j]),
        draw.vf(p.rx[j],p.ry[j]),draw.vf(p.rx[k],p.ry[k]),tint)
    end
    last=ok
  end
end

function M.draw(view, L)
  xmin,xmax,ymin,ymax=view.x-12,view.x+view.w+12,view.y-12,view.y+view.h+12
  draw.rect(view.x, view.y, view.w, view.h, c.bgField)
  draw.clip(view.x, view.y, view.w, view.h)
  if view.road then
    -- Chaussée projetée à son altitude et repères verticaux jusqu'au plan de base.
    local line = view.road
    local _,_,indices = projected(view,line)
    local step = math.max(1,math.ceil(#indices/52))
    local wall = alpha(c.text3,0.22)
    for j=1,#indices,step do
      local x,y,z = line:pos(indices[j])
      local sx,sy = view:toScreen(x,z,y)
      if sx>=xmin and sx<=xmax then
        local _,base = view:toScreen(x,z,view.low-2)
        ui.drawLine(draw.vf(sx,sy),draw.vf(sx,base),wall,1)
      end
    end
    footprint(view,line)
  else
  if L.cachedSurface then pcall(surfaceMap.cached,view,L.cachedSurface) end
  if not L.cachedSurface and M.failedSurface~=L.surfaces then M.failedSurface=nil end
  if L.surfaces then
    -- Fond physique sous la mosaïque, même en cas de capture incomplète.
    if M.failedSurface~=L.surfaces and not pcall(surfaceMap.draw,view,L.surfaces,false,L.photo~=nil) then
      M.failedSurface=L.surfaces
    end
  end
  if L.photo then
    -- Une erreur de prise de vue ne doit pas bloquer la carte : vue réelle arrêtée, fond généré seul.
    local ok, err = pcall(realView.draw, view, L.photo, L.trees)
    if not ok then
      realView.fail(err)
    elseif L.surfaces and M.failedSurface~=L.surfaces then
      -- Show the classified surface overlay even over an opaque photograph.
      pcall(surfaceMap.cached,view,L.surfaces,0.48)
    end
  end
  if L.roadGuide and (not L.surfaces or M.failedSurface==L.surfaces or surfaceMap.state(L.surfaces)=='none') then
    footprint(view,L.roadGuide)
  end
  end
  local fast = L.fast
  local fx, fy, fidx, projectedFast
  if fast and fast.n > 1 then
    fx, fy, fidx, projectedFast = projected(view, fast)
    if L.edges then
      local p=projectedFast
      if not p.lx then
        p.lx,p.ly=edge(view,fast,fidx,1)
        p.rx,p.ry=edge(view,fast,fidx,-1)
      end
      local lx,ly,rx,ry=p.lx,p.ly,p.rx,p.ry
      stroke(lx,ly,L.activeSide==1 and c.accentTop or c.edgeLeft,L.activeSide==1 and 3.5 or 1.5)
      stroke(rx,ry,L.activeSide==-1 and c.accentTop or c.edgeRight,L.activeSide==-1 and 3.5 or 1.5)
    end
    for _, z in ipairs(L.drs or {}) do
      local a,b=z.start*fast.total,drs.endpoint(z,fast.closed)*fast.total
      local xs,ys=rangePoly(view,fast,a,b)
      stroke(xs, ys, alpha(c.drs, 0.35), 9)
    end
  end
  if L.pit and L.pit.n > 1 then
    local px_, py_ = projected(view, L.pit)
    stroke(px_, py_, c.pit, 2)
  end
  if L.ghost and L.ghost.n > 1 then
    local gx, gy = projected(view, L.ghost)
    stroke(gx, gy, L.ghostColor or alpha(c.brake, 0.9), 2)
  end
  if fx and not L.hideFast then
    local colors
    if L.speed and projectedFast.clean==L.cleanSpeed and projectedFast.colors then
      colors=projectedFast.colors
    elseif L.speed then
      colors = {}
      projectedFast.clean,projectedFast.colors=L.cleanSpeed,colors
      local e = fast.doc.extra
      for j = 1, #fidx do
        colors[j] = theme.speedColor((L.cleanSpeed and L.cleanSpeed[fidx[j]] or e[fidx[j]].v[F.speed]) * M.KMH_PER_MS)
      end
    end
    stroke(fx, fy, L.speed and WHITE or c.text2, 2.5, colors)
    -- Ligne de départ : petit trait perpendiculaire au premier point.
    local nx, nz = fast:leftNormal(0)
    local p0 = fast.doc.points[0]
    local ev=fast.doc.extra[0].v
    local l,r=ev[F.sideLeft],ev[F.sideRight]
    if l<0.5 or l>25 then l=8 end; if r<0.5 or r>25 then r=8 end
    local ax, ay = view:toScreen(p0.x + nx * l, p0.z + nz * l)
    local bx, by = view:toScreen(p0.x - nx * r, p0.z - nz * r)
    ui.drawLine(draw.vf(ax, ay), draw.vf(bx, by), c.text, math.max(1, 2 * scale.k))
  end
  for _, r in ipairs(L.ranges or {}) do
    local line = r.line == 'pit' and L.pit or fast
    if line and line.n > 1 then
      local xs,ys
      if r.exact then xs,ys=rangePoly(view,line,r.sFrom,r.sTo)
      else xs,ys=polyOf(view,line,rangeIdx(line,r.sFrom,r.sTo)) end
      stroke(xs, ys, r.color, r.width or 6)
    end
  end
  for _,piece in ipairs(L.realEdges or {}) do paintPiece(view,piece,c.realEdge,1.5,true) end
  for _,pl in ipairs(L.polylines or {}) do paintPiece(view,pl.pts,pl.color,pl.width or 2,pl.stable) end
  for _, rg in ipairs(L.rings or {}) do
    local sx, sy = view:toScreen(rg.x, rg.z)
    ui.drawCircle(draw.vf(sx, sy), math.max(2, rg.radius * view.k * scale.k), rg.color, 48, math.max(1, 1.5 * scale.k))
  end
  for _, d in ipairs(L.dots or {}) do
    local sx, sy = view:toScreen(d.x, d.z, d.y)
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
    local sx, sy = view:toScreen(m.x, m.z, m.y)
    local r = m.brake and (m.selected and 10 or 8) or (m.selected and M.MARKER_R_SEL or M.MARKER_R)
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
  ptr.wx,ptr.wz,ptr.height = view:toWorld(mx,my)
  ptr.ctrl = ui.keyboardButtonDown(ui.KeyIndex.Control)
  ptr.shift = ui.keyboardButtonDown(ui.KeyIndex.Shift)
  local k = scale.k
  if ptr.hovered then
    local wheel = ui.mouseWheel()
    if wheel ~= 0 then
      if ptr.shift then
        view:rotateAt(mx, my, math.rad(10) * wheel)
      elseif opts.wheelZoom ~= false or ptr.ctrl then
        view:zoomAt(mx, my, M.WHEEL_STEP ^ wheel)
      else
        ptr.wheel = wheel
      end
    end
    if not opts.drawing and not opts.brakeMode and ui.mouseDoubleClicked(ui.MouseButton.Left) then
      fit()
      ptr.doubleClicked = true
      return ptr
    end
    if ui.mouseDown(ui.MouseButton.Middle) then
      local d = ui.mouseDelta(); view:rotateAt(view.x + view.w / 2, view.y + view.h / 2, d.x * 0.008)
    elseif ui.mouseDown(ui.MouseButton.Right) and (not opts.brakeMode
      or ui.isMouseDragging(ui.MouseButton.Right,4)) then
      local d = ui.mouseDelta(); view:pan(-d.x / k, -d.y / k)
    end
    if opts.brakeMode then
      ptr.rightPressed=ui.mouseClicked(ui.MouseButton.Right)
      ptr.rightReleased=ui.mouseReleased(ui.MouseButton.Right)
      ptr.rightDown=ui.mouseDown(ui.MouseButton.Right)
      ptr.rightDragged=ptr.rightDown and ui.isMouseDragging(ui.MouseButton.Right,4)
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
  if ptr.hovered and (ptr.wheel~=0 or ui.mouseDown(ui.MouseButton.Middle) or ui.mouseDown(ui.MouseButton.Right)) then
    ptr.wx,ptr.wz,ptr.height=view:toWorld(mx,my)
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
