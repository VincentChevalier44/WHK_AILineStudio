local mapTools = require('src/ui/map_tools')
-- Écran 03 Éditer (PDR §10, maquette « Main ») : outils V D S B T M, calques, carte, profil du tour,
-- inspecteur du virage. Toute modification passe par une commande annulable du document de travail ;
-- rien n'est écrit sur disque avant l'étape 04.
local brakeEditor=require('src/ui/brake_editor')
local course=require('src/core/course_tools')
local bar=require('src/ui/course_bar')
local corner = require('src/core/corner_ops')
local diagnosticScreen = require('src/ui/screens/diagnostic')
local draw = require('src/ui/draw')
local edit = require('src/core/edit')
local geometry = require('src/core/geometry')
local trackEdges = require('src/core/track_edges')
local i18n = require('src/i18n/init')
local map2d = require('src/ui/map2d')
local pits = require('src/ui/screens/pits')
local profile = require('src/ui/profile')
local redraw = require('src/core/redraw')
local shortcutsCore = require('src/core/shortcuts')
local settings = require('src/core/settings')
local speedHints = require('src/core/speed_hints')
local hintsPanel = require('src/ui/hints_panel')
local spline = require('src/core/spline_io')
local realView = require('src/ui/real_view')
local surfaceMap = require('src/ui/surface_map')
local theme = require('src/ui/theme')
local view2d = require('src/core/view2d')
local widgets = require('src/ui/widgets')
local workspace = require('src/core/workspace')
local upper = require('src/i18n/init').upper

local M = {}
local drsCore = require('src/core/drs_io')
local limitsCore = require('src/core/track_limits')
local jobs = require('src/core/jobs')
local c = theme.c
local t = i18n.t
local F = spline.F

M.LEFT_W = 212 -- px logiques (maquette)
M.RIGHT_W = 336
M.PROFILE_H = 196
M.FOOTER_H = 28
M.PICK_R = 10 -- unités logiques : rayon de prise d'un point ou d'un repère
M.DRAW_MIN_M = 1.0 -- m entre deux points du tracé libre
M.BRUSH_STEP = 5 -- m par cran de molette
M.BRUSH_ITERS = 1 -- itérations de lissage par frame de pinceau

M.TOOLS = {
  { id = 'select', key = 'V' },
  { id = 'draw', key = 'D' },
  { id = 'smooth', key = 'S' },
  { id = 'brake', key = 'B' },
  { id = 'speed', key = 'T' },
  { id = 'width', key = 'M' },
}
-- Raccourcis (src/core/shortcuts.lua) → outil de l'éditeur, ou lettre de l'outil des stands.
local TOOL_BY_SHORTCUT = {
  toolSelect = 'select',
  toolDraw = 'draw',
  toolSmooth = 'smooth',
  toolBrake = 'brake',
  toolSpeed = 'speed',
  toolWidth = 'width',
}
local PIT_TOOL_BY_SHORTCUT = { pitsSelect = 'V', pitsGates = 'E', pitsLimiter = 'L', pitsBoxes = 'X' }
-- Options de chaque outil (PDR §15.3b) : réglage, format, pas, bornes d'affichage.
M.OPTIONS = {
  select = { { 'selectRadius', 'm', 5 }, { 'selectFalloff', 'enum' }, { 'selectSnap', 'm', 0.1 } },
  draw = { { 'drawSmooth', 'pct', 0.05 }, { 'drawJoin', 'm', 5 }, { 'drawStayOnTrack', 'bool' } },
  smooth = { { 'brushSize', 'm', 5 }, { 'brushStrength', 'pct', 0.05 }, { 'brushKeepApex', 'bool' } },
  brake = { { 'brakeStep', 'm', 1 }, { 'brakeLinkedHint', 'bool' }, { 'brakeCat', 'enum' } },
  speed = { { 'paintValue', 'pct', 0.01 }, { 'paintMinLen', 'm', 10 }, { 'paintTransition', 'm', 5 } },
  width = { { 'marginA', 'm', 0.1 }, { 'marginB', 'm', 0.1 }, { 'marginGuard', 'm', 0.1 } },
}
M.LAYER_ROW = 21 -- hauteur d'une ligne de calque (12 calques)
M.LAYERS = {
  { id = 'photo', color = c.surfSand },
  { id = 'trees', color = c.surfGrass },
  { id = 'surface', color = c.kerbRed },
  { id = 'line', color = c.accent },
  { id = 'edges', color = c.edgeLeft },
  { id = 'real', color = c.realEdge },
  { id = 'pit', color = c.pit },
  { id = 'brake', color = c.brake },
  { id = 'drs', color = c.drs },
  { id = 'marks', color = c.text },
  { id = 'ghost', color = c.text2b },
}

local function ui_(app)
  local st = app.state()
  st.ui.editor = st.ui.editor
    or {
      tool = 'select',
      chart = 'speed',
      sel = 1,
      view = view2d.new(),
      layers = {
        photo = settings.get(st.settings,'coursePhoto'),
        trees = false,
        surface = settings.get(st.settings,'courseSurface'),
        line = true,
        edges = true,
        real = true,
        pit = true,
        brake = true,
        drs = true,
        marks = settings.get(st.settings, 'showBrakeMarkers'),
        ghost = settings.get(st.settings, 'showGhost'),
      },
      points = {},
    }
  return st.ui.editor
end

local function alpha(col, a)
  return rgbm(col.r, col.g, col.b, a)
end

-- Vues géométriques du document courant et de l'origine, recalculées à chaque version.
local function data(ws, u)
  local cache = u.cache
  if cache and cache.version == ws.version and cache.ws == ws and cache.game==ws.game then
    return cache
  end
  cache = { version = ws.version, ws = ws, game=ws.game }
  local ctx = workspace.fresh(ws) and ws.result.ctx or workspace.context(ws)
  cache.ctx = ctx
  cache.line = ctx.fast
  cache.origin = ws.origin.fast and ctx.origin.fast or nil
  cache.pit = ctx.pit
  cache.turns = ctx.turns
  if cache.line and cache.line.total<=0 then cache.line=nil end
  if cache.line then
    cache.prof = corner.profile(cache.line)
    cache.cleanSpeed,cache.seam=cache.prof.cleanSpeed,cache.prof.seam
    cache.origProf = cache.origin and cache.origin ~= cache.line and corner.profile(cache.origin) or cache.prof
  end
  u.cache = cache
  return cache
end

-- Remplace fast_lane par doc dans une commande annulable.
local function commitFast(ws, key, doc, params)
  local b = ws.bundle
  return workspace.commit(ws, { key = key, params = params }, { fast = doc, pit = b.pit, hints = b.hints })
end

local function commitHints(ws, key, hd, params)
  local b = ws.bundle
  return workspace.commit(ws, { key = key, params = params }, { fast = b.fast, pit = b.pit, hints = hd })
end

-- Valeur d'une option affichée (paramètres typés, voir i18n.format).
local function optValue(store, key, kind)
  local v = settings.get(store, key)
  if kind == 'bool' then
    return v and t('common.yes') or t('common.no')
  elseif kind == 'enum' then
    return t('editor.opt.' .. key .. '.' .. tostring(v))
  end
  return i18n.format(v, kind)
end

---Bascule Course / Stands en haut du rail d'outils. Renvoie le bas du bloc.
---@return number
function M.modeSwitch(app, x, y, w)
  local u = ui_(app)
  local hw = w / 4
  for k, mode in ipairs({ 'race', 'pits','grid','build' }) do
    local on = (u.mode or 'race') == mode
    local bx = x + (k - 1) * hw
    local clicked = draw.hit('##mode' .. mode, bx, y, hw, 28)
    if on then
      draw.vgradient(bx, y, hw, 28, c.accentTop, c.accentBottom)
    else
      draw.rect(bx, y, hw, 28, c.bgButton)
    end
    draw.textBox(
      upper(t('editor.mode.' .. mode)),
      'cond',
      12,
      bx,
      y,
      hw,
      28,
      'center',
      'center',
      false,
      on and c.onAccent or c.textButton
    )
    if clicked and mode~='build' and u.build and u.build.draft then
      u.build.msg=t('studio.resolveDraft');u.leftPage='tools'
    elseif clicked then
      if u.grid then
        u.grid.scPlace,u.grid.scSwap,u.grid.scDelete=nil,nil,nil
        u.grid.pitDrag=nil
        u.grid.drag,u.grid.add,u.grid.gesture,u.grid.first,u.grid.creating=nil,nil,nil,nil,nil
      end
      u.leftPage='tools'
      if u.grid then u.grid.placePit=nil end
      u.mode, u.stroke,u.drsCreate,u.deleteB = mode, nil,nil,nil
    end
  end
  return y + 28
end

-- Morceaux des bords réels à dessiner (nil tant que la mesure n'est pas prête ou si elle n'est pas fiable).
local function realPieces(ctx)
  local rs = ctx and ctx.realEdges
  if rs and rs.state == 'ready' and rs.result and rs.result.usable then
    return trackEdges.polylines(rs.result)
  end
  return nil
end

-- Résultat de la mesure des bords réels, s'il est prêt (fond de carte : même s'il n'est pas « fiable » pour les
-- bords, ses triangles physiques restent justes).
local function physics(ctx)
  local rs = ctx and ctx.realEdges
  return rs and rs.state == 'ready' and rs.result or nil
end

local function currentLayout(st,ws)
  return st.session and ws and ws.layout and ws.layout.circuit
    and require('src/core/session').isInGame(st.session,ws.layout)
end
local function photoLayerLabel(map,available,enabled)
  local base = t('editor.layer.photo')
  if not available then return base..' · '..t('maj.photoLoadTrack') end
  if not realView.available() then return base..' · '..t('editor.layer.surfaceNone') end
  if not enabled then return base end
  local st = map and realView.state(map) or 'loading'
  local done,total,missing=realView.progress(map)
  if st=='partial' then
    return base..' · '..(missing and missing>0 and ('−'..missing) or '!')
  end
  if done and total>0 and done<total then
    return base..(' · %d/%d'):format(done,total)..(missing>0 and ' !' or '')
  end
  if st == 'none' then
    return base .. ' · ' .. t('editor.layer.surfaceNone')
  elseif st ~= 'ready' then
    return base .. ' · ' .. t('editor.layer.surfaceLoading')
  end
  return base
end

local function surfaceLayerLabel(rs)
  local base = t('editor.layer.surface')
  local st = (rs and rs.state == 'error') and 'none'
    or surfaceMap.state(rs and rs.state == 'ready' and rs.result or nil)
  if st == 'none' and rs and rs.state ~= 'loading' then
    return t('rebuild.aiRoad')
  elseif st ~= 'ready' then
    return base .. ' · ' .. t('editor.layer.surfaceLoading')
  end
  return rs and rs.result and rs.result.inferred and t('rebuild.meshRoad') or base
end

-- Libellé du calque des bords réels, avec l'état de la mesure (loaded.realEdges).
local function realLayerLabel(rs)
  if not rs or rs.state == 'loading' then
    return t('editor.layer.real') .. ' · ' .. t('editor.layer.realLoading')
  elseif rs.state ~= 'ready' or not (rs.result and rs.result.usable) then
    return t('editor.layer.real') .. ' · ' .. t('editor.layer.realNone')
  end
  return t('editor.layer.real')
end

function M.layerRows(app,u,key,px0,cy,cw)
  local st=app.state()
  local realState = st.ws and st.ws.loaded and st.ws.loaded.realEdges
  for _, l in ipairs(M.LAYERS) do
    local on = u.layers[l.id]
    local photoState=l.id=='photo' and on and u.photoMap and currentLayout(st,st.ws)
      and realView.available() and realView.state(u.photoMap)
    local partial=photoState=='partial' or photoState=='none'
    draw.rect(px0, cy + 9, 10, 4, l.color)
    draw.textBox(
      l.id == 'real' and realLayerLabel(realState)
        or l.id == 'surface' and surfaceLayerLabel(realState)
        or l.id == 'photo' and photoLayerLabel(u.photoMap,currentLayout(st,st.ws),on)
        or t('editor.layer.' .. l.id),
      'body',
      12,
      px0 + 16,
      cy,
      cw - (partial and 119 or 56),
      22,
      'start',
      'center',
      false,
      on and c.text or c.text3
    )
    if partial and widgets.button('##retryTiles'..key,t('studio.retryTiles'),px0+cw-100,cy,62,21,'amber',false,10) then
      realView.retry(u.photoMap)
    end
    if widgets.toggle('##lay' .. key .. l.id, on, px0 + cw - 34, cy + 2) then
      u.layers[l.id] = not on
      if l.id=='photo' or l.id=='surface' then
        settings.set(st.settings,key..(l.id=='photo' and 'Photo' or 'Surface'),not on)
      end
      if l.id=='photo' and on then realView.reset() end
      if not u.layers.surface and not u.layers.photo then surfaceMap.reset() end
    end
    cy = cy + M.LAYER_ROW
  end
  return cy+4
end

local function leftRail(app, x, y, w, h)
  local u = ui_(app)
  local st = app.state()
  draw.rect(x, y, w, h, c.bgPanel)
  draw.rect(x + w - 1, y, 1, h, c.line)
  local px0, cw = x + 14, w - 28
  local rail=require('src/ui/aux_layers')
  local cy,panelOnly=rail.header(app,u,'course',px0,y+14,cw)
  if panelOnly then return end
  for _, tool in ipairs(M.TOOLS) do
    local on = u.tool == tool.id
    local clicked=rail.tool(tool.id,upper(t('editor.tool.'..tool.id)),px0,cy,cw,on,tool.key)
    if clicked then
      bar.choose(u,tool.id)
    end
    cy = cy + 33
  end
  -- Astuce et options de l'outil actif.
  cy = cy + 6
  -- Niveau d'aide « Expert » : l'astuce de l'outil n'est plus affichée (les messages restent).
  local guided = settings.get(st.settings, 'helpLevel') == 'guided'
  local drawHint=u.tool=='draw' and t('course.'..(u.drawMode or 'curve')..'Help')
  local hint = u.courseJob and t('maj.working') or u.msg and t(u.msg.key, u.msg.params) or (guided
    and (drawHint or t('editor.hint.' .. u.tool)) or '')
  draw.textBox(hint, 'body', 11.5, px0, cy, cw, 48, 'start', 'start', true, u.msg and c.warnText or c.text2)
  cy = cy + 52
  if u.tool=='draw' and u.drawMode~='free' then
    cy=bar.actions(u,px0,cy,cw,'race')
  end
  local options=M.OPTIONS[u.tool] or {}
  if #options>0 then
    if widgets.button('##advancedCourse',t(u.advanced and 'studio.less'
      or 'studio.more'),px0,cy,cw,24,'dark',false,11) then
      u.advanced=not u.advanced
    end
    cy=cy+28
  end
  for _, opt in ipairs(u.advanced and options or {}) do
    local key, kind, step = opt[1], opt[2], opt[3]
    local spec = settings.SCHEMA[key]
    draw.textBox(t('editor.opt.' .. key), 'body', 11, px0, cy, cw * 0.62, 16, 'start', 'center', false, c.text2b)
    draw.textBox(
      optValue(st.settings, key, kind),
      'monoSemi',
      11,
      px0 + cw * 0.6,
      cy,
      cw * 0.4,
      16,
      'end',
      'center',
      false,
      c.text
    )
    cy = cy + 17
    if kind == 'bool' or kind == 'enum' then
      local clicked = draw.hit('##opt' .. key, px0, cy - 17, cw, 30)
      if clicked then
        local v = settings.get(st.settings, key)
        if kind == 'bool' then
          settings.set(st.settings, key, not v)
        else
          local list = spec[3]
          for i, e in ipairs(list) do
            if e == v then
              settings.set(st.settings, key, list[i % #list + 1])
              break
            end
          end
        end
      end
      cy = cy + 12
    else
      local v = settings.get(st.settings, key)
      local nv = widgets.slider('##sl' .. key, v, spec[3], spec[4], step, px0, cy - 2, cw, 18)
      if nv ~= v then
        settings.set(st.settings, key, nv)
      end
      cy = cy + 20
    end
  end
  -- En piste.
  local by = y + h - 98
  if by > cy + 8 then
    draw.rect(px0, by, cw, 86, c.bgWindow)
    draw.frame(px0, by, cw, 86, c.line2)
    draw.textBox(
      upper(t('editor.ontrack')),
      'cond',
      13,
      px0 + 10,
      by + 6,
      cw - 20,
      18,
      'start',
      'center',
      false,
      c.text
    )
    draw.textBox(t('editor.ontrackHint'), 'body', 11, px0 + 10, by + 24, cw - 20, 28, 'start', 'start', true, c.text2)
    local can = st.screens.ontrack ~= nil
    if
      widgets.button('##ontrack', upper(t('editor.ontrackGo')), px0 + 10, by + 52, cw - 20, 28, 'dark', not can, 11)
    then
      app.go('ontrack')
    end
  end
end

-- One index for marks, handles and the painted segments. Each sample
-- covers the outgoing segment, including a one-sample tap or the finish seam.
local function addBraking(app,d,u,L)
  if not u.layers.brake then return end
  d.zones=d.zones or require('src/core/brake_zones').index(d.line)
  local list=d.zones.list
  local estimated=#list==0
  if estimated then
    local cat=settings.get(app.state().settings,'brakeCat')
    if d.predictCat~=cat then
      if d.predJob then d.predJob:cancel() end
      d.predictCat,d.predicted=cat,nil
      local job=jobs.start('brakeOverlay',function() return course.predicted(d.line,d.ctx,cat) end)
      d.predJob=job
      job.onDone=function(j)
        if d.predJob==j then d.predicted=j.ok and j.result or {};d.predJob=nil end
      end
      app.run(job)
    end
    list=d.predicted or {}
  end
  L.brakeLabel=not estimated and 'map.legend.brake' or d.predJob and 'maj.working'
      or #list==0 and 'course.noZones' or 'course.predicted'
  L.brakeColor=estimated and c.warn or c.brake
  local line=d.line
  for _,z in ipairs(list) do
    local function range(a,b)
      L.ranges[#L.ranges+1]={sFrom=line.s[a],sTo=line.s[b],exact=true,color=alpha(L.brakeColor,0.92),width=8}
    end
    if not line.closed then
      range(z.a,math.min(z.b+1,line.n-1))
    elseif z.count==line.n then
      local mid=math.floor(line.n/2)
      range(0,mid);range(mid,0)
    else range(z.a,(z.b+1)%line.n) end
    if z.len and z.len*u.view.k<6 or not z.len and z.count<=2 then
      local x,_,z0=line:pos(z.a)
      L.dots[#L.dots+1]={x=x,z=z0,r=4,color=L.brakeColor}
    end
  end
end

local function layerPhoto(app,ws,d,u)
  local photo
  if u.view and u.view.road then return nil end
  if u.layers.photo and currentLayout(app.state(),ws) and realView.available() then
    if not u.photoMap or u.photoMap.lineFallback then
      local physical = surfaceMap.prepared(physics(d.ctx))
      u.photoMap = realView.photoMap(u.photoMap, physical, d.origin or d.line, d.pit)
    end
    photo=u.photoMap
  else
    if u.photoMap then realView.reset();u.photoMap=nil end
  end
  return photo
end

function M.applyLayers(app,ws,d,u,L)
  local layers=u.layers
  L.photo=layerPhoto(app,ws,d,u)
  L.roadGuide=layers.surface and (d.origin or d.line) or nil
  L.surfaces=layers.surface and physics(d.ctx) or nil
  L.trees=layers.trees
  L.realEdges=layers.real and realPieces(d.ctx) or nil
  L.ranges=L.ranges or {}
  L.dots=L.dots or {}
  L.markers=L.markers or {}
  L.polylines=L.polylines or {}
  L.fast=(layers.line or layers.edges or layers.brake or layers.drs) and d.line or nil
  L.hideFast=not layers.line
  L.edges=layers.edges
  L.speed,L.cleanSpeed=true,d.cleanSpeed
  L.drs=layers.drs and d.ctx.drs or nil
  L.pit=layers.pit and (L.pit or d.pit) or nil
  if layers.ghost and d.origin and (d.origin~=d.line or not layers.line) then
    L.ghost,L.ghostColor=d.origin,alpha(c.text2b,0.6)
  end
  addBraking(app,d,u,L)
  if layers.marks then brakeEditor.paint(d,u,L,false) end
end

local function setMsg(u, key, params)
  u.msg = key and { key = key, params = params } or nil
end

-- Abscisse sur la ligne du point écran (projection), ou nil si trop loin.
local function sOnLine(view, line, x, y)
  local wx, wz = view:toWorld(x, y)
  local pr = line:project(wx, wz)
  if not pr or pr.dist * view.k > 3 * M.PICK_R then
    return nil
  end
  return pr.s
end

-- Outils sur la carte.
local function tools(app, ws, d, ptr)
  local u = ui_(app)
  local store = app.state().settings
  local line = d.line
  local edges = d.ctx.edges
  if u.courseJob and not u.courseJob.done then return end
  local side=bar.side(u)
  local tool = u.tool
  local st = u.stroke
  if st and st.version==nil then st.version=ws.version end
  if ws.readOnly then
    if ptr.pressed then
      setMsg(u, 'editor.readOnly')
    end
    return
  end
  local function pick(x,y)
    if not x or not u.view:contains(x,y) then return nil end
    local wx,wz=u.view:toWorld(x,y)
    local hit=course.pick(d,side,wx,wz,u.view.k,14)
    if not hit and side~=0 and tool=='draw' and u.magnet~=false then
      local q=require('src/core/plan_edges').point(line,wx,wz,side>0 and 1 or -1,line.measured,2)
      if q and q.source then return q.i end
    end
    return hit
  end
  if math.abs(side)==2 and not (line.measured and line.measured.usable) then
    if ptr.pressed then setMsg(u,'course.noMeasure') end
    u.stroke=nil;return
  end
  if ptr.pressed and (math.abs(side)==2 and not u.layers.real
      or (tool=='width' or math.abs(side)==1) and not u.layers.edges
      or (tool~='width' and side==0 and not u.layers.line)) then
    setMsg(u,'course.hidden');return
  end
  if tool == 'select' then
    if ptr.pressed then
      local i = pick(ptr.x, ptr.y)
      if i then
        setMsg(u,nil)
        if ptr.shift then
          local found
          for k, j in ipairs(u.points) do
            if j == i then
              found = k
            end
          end
          if found then
            table.remove(u.points, found)
          else
            u.points[#u.points + 1] = i
          end
        elseif
          #u.points <= 1
          or not (function()
            for _, j in ipairs(u.points) do
              if j == i then
                return true
              end
            end
          end)()
        then
          u.points = { i }
        end
        u.stroke = { kind = 'move',version=ws.version, wx = ptr.wx, wz = ptr.wz }
      else
        u.points = {}
      end
    elseif st and st.kind=='move' and ptr.dragging and ptr.x then
      st.doc=course.move(line,side,u.points,ptr.wx-st.wx,ptr.wz-st.wz,
        settings.get(store,'selectRadius'),settings.get(store,'selectFalloff'),settings.get(store,'selectSnap'))
    elseif st and ptr.released then
      if st.doc and ptr.x and u.view:contains(ptr.x,ptr.y) then
        if side==0 then edit.refresh(st.doc,true,0,line.n-1) end
        commitFast(ws,side==0 and 'editor.cmd.move' or 'course.editEdge',st.doc,{n=#u.points})
      end
      u.stroke=nil
    end
  elseif tool=='draw' then
    local mode=u.drawMode or 'curve'
    local guided=mode~='free'
    local function finish(b)
      if not b then
        if not guided then u.stroke=nil end
        setMsg(u,'course.finish');return
      end
      local path=guided and course.trace(st.nodes,mode) or st.path
      local smooth,join=settings.get(store,'drawSmooth'),settings.get(store,'drawJoin')
      local guard=settings.get(store,'drawStayOnTrack') and settings.get(store,'edgeMargin') or 0
      local snap=u.magnet~=false
      local version=ws.version
      local function run() return {course.draw(line,side,st.iA,b,path,smooth,join,guard,mode,snap)} end
      local function finishDraw(r)
        if ws.version~=version or ws.readOnly or u.stroke then setMsg(u,'course.changed');return end
        if r and r[1] then
          commitFast(ws,side==0 and 'editor.cmd.draw' or 'course.editEdge',r[1])
          setMsg(u,nil)
        else setMsg(u,r and r[2] or 'course.badStroke') end
      end
      u.stroke=nil
      if #path>500 or line.n>8000 then
        local job=jobs.start('courseDraw',run)
        u.courseJob=job
        job.onDone=function(j)
          if u.courseJob~=j then return end
          u.courseJob=nil
          finishDraw(j.ok and j.result)
        end
        app.run(job)
      else finishDraw(run()) end
    end
    if guided and st and ui.keyboardButtonPressed(ui.KeyIndex.Escape,false) then u.stroke=nil;setMsg(u,nil);return end
    if guided and st and mapTools.drag(u.view,st,ptr,mode,line,side,pick) then return end
    if guided and st and st.apply then
      st.apply=nil
      local last=st.nodes[#st.nodes]
      if not last.i then setMsg(u,'course.finish');return end
      finish(last.i)
    elseif ptr.pressed and ptr.wx then
      local i=pick(ptr.x,ptr.y)
      if not st and not i then setMsg(u,'course.start');return end
      local q={x=ptr.wx,y=ptr.height,z=ptr.wz,i=i}
      if i then q.x,q.y,q.z=course.pos(line,i,side) end
      if guided and st then
        if #st.nodes<256 then st.nodes[#st.nodes+1]=q end
        st.path=course.trace(st.nodes,mode)
        setMsg(u,nil)
      else
        u.stroke={kind='draw',version=ws.version,iA=i,path={q},nodes={q}}
        setMsg(u,nil)
      end
    elseif st and not guided and ptr.down and ptr.x then
      local last=st.path[#st.path]
      local spacing=math.max(0.12,math.min(1,1.5/u.view.k))
      if (ptr.wx-last.x)^2+(ptr.wz-last.z)^2>=spacing^2 and #st.path<8192 then
        local q
        if side~=0 and u.magnet~=false then
          q=require('src/core/plan_edges').point(line,ptr.wx,ptr.wz,side>0 and 1 or -1,line.measured,1.5)
        end
        st.path[#st.path+1]=(q and q.source and q) or {x=ptr.wx,z=ptr.wz}
      end
    elseif st and not guided and ptr.released then finish(pick(ptr.x,ptr.y)) end
  elseif tool=='smooth' then
    if ptr.wheel~=0 then
      settings.set(store,'brushSize',settings.get(store,'brushSize')+ptr.wheel*M.BRUSH_STEP)
    end
    if ptr.pressed then
      local locked={}
      if settings.get(store,'brushKeepApex') then
        for _,tr in ipairs(d.turns) do locked[tr.apex]=true end
      end
      st={kind='smooth',version=ws.version,doc=spline.clone(line.doc),locked=locked}
      u.stroke=st
      setMsg(u,nil)
    end
    if st and ptr.released then
      if st.touched then
        if side==0 then edit.refresh(st.doc,true,0,line.n-1) end
        commitFast(ws,side==0 and 'editor.cmd.smooth' or 'course.editEdge',st.doc)
      end
      u.stroke=nil
    elseif st and ptr.x and (ptr.pressed or ptr.down) then
      local size=settings.get(store,'brushSize')
      local i=course.pick(d,side,ptr.wx,ptr.wz,u.view.k,math.max(10,size*0.5*u.view.k))
      if i and i~=st.lastBrush then
        local sl=st.renderLine or line
        local changed=course.brush(st.doc,sl,side,i,size,settings.get(store,'brushStrength'),st.locked)
        st.renderDoc,st.renderLine=nil,nil
        st.lastBrush,st.touched=i,st.touched or changed
      end
    end
  elseif tool == 'brake' then
    brakeEditor.pointer(ws,d,u,ptr,store)
  elseif tool == 'speed' or tool == 'width' then
    if ptr.pressed then
      local s = sOnLine(u.view, line, ptr.x, ptr.y)
      if s then
        u.stroke = { kind = tool, s1 = s, s2 = s }
      end
    elseif st and st.kind == tool and ptr.down and ptr.x then
      local s = sOnLine(u.view, line, ptr.x, ptr.y)
      if s then
        st.s2 = s
      end
    elseif st and ptr.released then
      u.stroke = nil
      local a, b, fwd = line:selection(st.s1, st.s2)
      if tool == 'speed' then
        if fwd < settings.get(store, 'paintMinLen') then
          setMsg(u, 'editor.paint.tooShort', { len = settings.get(store, 'paintMinLen') })
          return
        end
        local hd, why = speedHints.paint(
          ws.bundle.hints,
          line,
          a,
          b,
          settings.get(store, 'paintValue'),
          settings.get(store, 'paintTransition')
        )
        if hd then
          commitHints(ws, 'editor.cmd.paint', hd, { value = settings.get(store, 'paintValue') })
          setMsg(u, nil)
        else
          setMsg(u, why)
        end
      else
        local doc = spline.clone(line.doc)
        local idx = line:indicesBetween(a, b)
        redraw.setMargins(
          doc,
          line,
          idx,
          settings.get(store, 'marginA'),
          settings.get(store, 'marginB'),
          edges,
          settings.get(store, 'marginGuard'),
          ws.origin.fast
        )
        if side~=0 then
          local keep=side==1 and F.sideRight or F.sideLeft
          for _,i in ipairs(idx) do doc.extra[i].v[keep]=line.doc.extra[i].v[keep] end
        end
        commitFast(ws, 'editor.cmd.margins', doc, { len = fwd })
      end
    end
  end
end

---Applique un déplacement de point de freinage (et la consigne liée si l'option est active).
function M.applyBrake(app, ws, d, turnIndex, doc, dist)
  local store = app.state().settings
  local tr = d.turns[turnIndex]
  local b = ws.bundle
  local hd = b.hints
  if settings.get(store, 'brakeLinkedHint') and dist < 0 and not ws.loaded.hintsError then
    -- Freinage avancé : la zone de freinage reçoit une consigne de vitesse prudente (même règle que F07).
    local nl = geometry.line(doc, true)
    local bs = corner.brakeStart(nl, tr)
    if bs then
      local nh = speedHints.paint(hd, nl, bs, tr.sApex, speedHints.LINKED_VALUE, 0)
      hd = nh or hd
    end
  end
  return workspace.commit(
    ws,
    { key = 'editor.cmd.brake', params = { turn = tr.name, d = dist } },
    { fast = doc, pit = b.pit, hints = hd }
  )
end

local function lapText(sec)
  if not sec or sec ~= sec then
    return '—'
  end
  local m = math.floor(sec / 60)
  return ('%d:%05.2f'):format(m, sec - m * 60)
end

local function center(app, ws, d, x, y, w, h)
  local u = ui_(app)
  local ph = u.profileH or M.PROFILE_H
  local mapH = h - ph
  local v = u.view
  if d.line.measured~=physics(d.ctx) then d.sides=nil;d.line.overlaySide=nil end
  d.line.measured,d.line.saved=physics(d.ctx),ws.origin.fast
  local strip=bar.draw(app,ws,d,u,x+10,y+6,w-20)
  mapTools.frame(v,d.line,x+10,y+10+strip,w-20,mapH-20-strip,'race')
  local function fit()
    local b = view2d.bounds(d.line)
    b = view2d.bounds(d.pit, b)
    if b then
      v:fit(b, 24)
    end
  end
  if not u.fitted or u.fittedWs ~= ws then
    fit()
    u.fitted, u.fittedWs = true, ws
  end
  u.fit = fit
  local st = u.stroke
  if st and st.doc and st.renderDoc~=st.doc then
    st.renderDoc,st.renderLine=st.doc,geometry.line(st.doc,d.line.closed)
  end
  local showLine = st and st.doc and st.renderLine or d.line
  if showLine~=d.line then
    showLine.measured,showLine.saved,showLine.editBase=d.line.measured,d.line.saved,d.line
  end
  local editingB=u.tool=='brake' and u.panel~='drs' and u.panel~='limits'
  local photo=layerPhoto(app,ws,d,u)
  local L = {
    fast = (u.layers.line or u.layers.edges or u.layers.brake or u.layers.drs or editingB) and showLine or nil,
    hideFast = not (u.layers.line or editingB),
    pit = u.layers.pit and d.pit or nil,
    speed = true,
    cleanSpeed = showLine == d.line and d.cleanSpeed or nil,
    edges = u.layers.edges,
    activeSide=bar.side(u),
    drs = u.layers.drs and d.ctx.drs or nil,
    realEdges = u.layers.real and realPieces(d.ctx) or nil,
    roadGuide = u.layers.surface and (d.origin or d.line) or nil,
    surfaces = u.layers.surface and physics(d.ctx) or nil,
    photo = photo,
    trees = u.layers.trees == true,
    markers = {},
    ranges = {},
    polylines = {},
    dots = {},
    rings = {},
  }
  if u.layers.ghost and d.origin and d.origin ~= d.line then
    L.ghost = d.origin
    L.ghostColor = alpha(c.text2b, 0.6)
  end
  addBraking(app,d,u,L)
  if math.abs(bar.side(u))==2 and u.layers.real then
    for _,piece in ipairs(course.overlay(showLine,bar.side(u))) do
      L.polylines[#L.polylines+1]={pts=piece,color=c.accentTop,width=3,stable=true}
    end
  end
  -- Lignes blanches tracées (éditeur des stands).
  local wl = d.ctx.game and d.ctx.game.whiteLines
  if u.layers.pit and wl then
    for _, k in ipairs({ 'entry', 'exit' }) do
      if wl[k] then
        L.polylines[#L.polylines + 1] = { pts = wl[k], color = c.text, width = 2 }
      end
    end
  end
  local sx,_,sz=showLine:pos(0)
  L.dots[#L.dots+1]={x=sx,z=sz,r=4,color=c.text}
  -- Plaques des virages et repères B.
  for i, tr in ipairs(d.turns) do
    local x0, _, z0 = d.line:pos(tr.apex)
    L.markers[#L.markers + 1] = {
      x = x0,
      z = z0,
      num = tr.name,
      color = i == u.sel and c.accent or rgbm(1,1,1,1),
      selected = i == u.sel,
      id = i,
    }
  end
  if editingB or u.layers.marks then brakeEditor.paint(d,u,L,editingB) end
  for _, i in ipairs(u.points) do
    if i < showLine.n then
      local px, _, pz = course.pos(showLine,i,bar.side(u))
      L.dots[#L.dots + 1] = { x = px, z = pz, color = c.accentTop, r = 4 }
    end
  end
  if st and st.kind == 'draw' and #st.path > 1 then
    L.polylines[#L.polylines + 1] = { pts = st.path, color = c.accentTop, width = 2.5 }
  end
  if st and (st.kind == 'speed' or st.kind == 'width') then
    local a, b = d.line:selection(st.s1, st.s2)
    L.ranges[#L.ranges + 1] = {
      sFrom = a,
      sTo = b,
      color = alpha(st.kind == 'speed' and c.warn or c.fast, 0.6),
      width = 9,
    }
  end
  local mx, my = draw.mouse()
  if u.panel~='drs' and u.panel~='limits' and u.tool == 'smooth' and mx and v:contains(mx, my) then
    local wx, wz = v:toWorld(mx, my)
    L.rings[#L.rings + 1] =
      { x = wx, z = wz, radius = settings.get(app.state().settings, 'brushSize') / 2, color = alpha(c.accentTop, 0.8) }
  end
  if u.panel=='drs' and u.drsCreate and (u.drsCreate.version~=ws.version or ws.readOnly) then u.drsCreate=nil end
  if u.panel == 'drs' and u.layers.drs then
    L.fast=showLine
    local create=u.drsCreate
    if create and create.start then
      local x0,_,z0=d.line:pointAt(create.start*d.line.total)
      L.dots[#L.dots+1]={x=x0,z=z0,r=9,color=c.ok}
      if mx and v:contains(mx,my) then
        local s=sOnLine(v,d.line,mx,my)
        if s then
          local b=drsCore.fraction(d.line,s)
          local x1,_,z1=d.line:pointAt(s)
          local valid=drsCore.addZone(d.ctx.drs,create.start,b,d.line.total,d.line.closed)
          L.ranges[#L.ranges+1]={sFrom=create.start*d.line.total,sTo=s,exact=true,
            color=alpha(valid and c.ok or c.brake,0.65),width=8}
          L.dots[#L.dots+1]={x=x1,z=z1,r=8,color=valid and c.ok or c.brake}
        end
      end
    end
    local zones=u.drsDraft or d.ctx.drs
    L.drs=zones
    for i,z in ipairs(zones) do
      for _,k in ipairs(z.detection and {'detection','start','finish'} or {'start','finish'}) do
        local x0,_,z0=d.line:pointAt(z[k]*d.line.total)
        L.dots[#L.dots+1]={x=x0,z=z0,r=i==u.drsSel and 8 or 5,color=k=='detection'
          and c.drs or k=='start' and c.ok or c.brake}
      end
    end
  end
  if u.panel=='limits' and u.limitScan and u.limitVersion==ws.version then
    for _,piece in ipairs(u.limitScan.borders or {}) do
      L.polylines[#L.polylines+1]={pts=piece,color=c.ok,width=2,stable=true}
    end
    for _,piece in ipairs(u.limitScan.estimatedBorders or {}) do
      L.polylines[#L.polylines+1]={pts=piece,color=c.warn,width=2,stable=true}
    end
    for j=1,#u.limitScan.points,math.max(1,math.ceil(#u.limitScan.points/2500)) do
      local q=u.limitScan.points[j]
      local px,_,pz=d.line:pos(q.i)
      L.dots[#L.dots+1]={x=px,z=pz,r=3,color=q.kind=='outside' and c.brake or c.warn}
    end
  end
  if u.hoverFraction then
    local px,_,pz=d.line:pointAt(u.hoverFraction*d.line.total)
    L.dots[#L.dots+1]={x=px,z=pz,r=6,color=c.text}
  end
  local tracing = u.tool=='draw' and u.drawMode~='free' and u.panel~='drs' and u.panel~='limits'
  if tracing and st then mapTools.preview(v,L,st.nodes,st.moving) end
  map2d.draw(v, L)
  local ptr = map2d.pointer('##edmap', v, fit, { drawing=tracing, brakeMode=editingB,
    wheelZoom = u.panel=='drs' or u.panel=='limits' or u.tool ~= 'smooth' })
  if u.panel=='drs' then
    if not ws.readOnly and not ws.loaded.drsError and not d.ctx.drsIssue and u.layers.drs
      and not (u.majJob and not u.majJob.done) then
      if u.drsCreate then
        if ptr.pressed and ptr.x then
          local s=sOnLine(v,d.line,ptr.x,ptr.y)
          if s then
            local f=drsCore.fraction(d.line,s)
            if u.drsCreate.start==nil then
              u.drsCreate.start=f
              u.majMsg=nil
            else
              local zones,err=drsCore.addZone(d.ctx.drs,u.drsCreate.start,f,d.line.total,d.line.closed)
              local doc
              if zones then doc,err=drsCore.update(ws.bundle.drs,zones,d.line.closed) end
              if doc then
                local b=ws.bundle
                workspace.commit(ws,{key='maj.drsCommand'},{fast=b.fast,pit=b.pit,hints=b.hints,drs=doc})
                u.drsSel=#zones
                u.drsCreate,u.majMsg=nil,nil
              else u.majMsg=err or 'maj.drsInvalid' end
            end
          else u.majMsg='maj.drsClickLine' end
        end
      elseif ptr.pressed and ptr.x then
        local best,dist=nil,M.PICK_R^2
        for i,z in ipairs(d.ctx.drs) do
          for _,k in ipairs(z.detection and {'detection','start','finish'} or {'start','finish'}) do
            local x0,_,z0=d.line:pointAt(z[k]*d.line.total)
            local px,sy=v:toScreen(x0,z0)
            local dd=(px-ptr.x)^2+(sy-ptr.y)^2
            if dd<=dist then best={i=i,key=k}; dist=dd end
          end
        end
        if best then u.drsSel=best.i; u.drsDrag=best; u.drsDraft=drsCore.copy(d.ctx.drs); u.drsVersion=ws.version end
      end
      if u.drsDrag and u.drsVersion==ws.version then
        if ptr.down and ptr.dragging and ptr.x then
          u.drsDrag.moved=true
          local pr=d.line:project(ptr.wx,ptr.wz)
          if pr then u.drsDraft[u.drsDrag.i][u.drsDrag.key]=drsCore.fraction(d.line,pr.s) end
        end
        if ptr.released and not u.drsDrag.moved then
          u.drsDraft,u.drsDrag=nil,nil
        elseif ptr.released then
          local doc,err=drsCore.update(ws.bundle.drs,u.drsDraft,d.line.closed)
          if doc then
            u.majMsg=nil
            local b=ws.bundle
            workspace.commit(ws,{key='maj.drsCommand'},{fast=b.fast,pit=b.pit,hints=b.hints,drs=doc})
          else
            u.majMsg=err
          end
          u.drsDraft,u.drsDrag=nil,nil
        end
      elseif u.drsDrag then u.drsDraft,u.drsDrag=nil,nil end
    end
  elseif u.panel~='limits' then
    if map2d.hoveredMarker and not map2d.hoveredMarker.brake and ptr.pressed
      and u.tool=='select' and bar.side(u)==0 then
      u.sel=map2d.hoveredMarker.id
    end
    tools(app,ws,d,ptr)
  end
  if u.panel=='drs' and u.drsCreate then
    draw.rect(v.x+10,v.y+58,v.w-20,25,c.bgWindow)
    draw.textBox(t(u.drsCreate.start and 'maj.drsClickEnd' or 'maj.drsClickStart'),'body',12,
      v.x+15,v.y+58,v.w-30,25,'center','center',false,c.text)
  end
  -- Bandeau de l'outil et temps estimé.
  draw.rect(v.x + 10, v.y + 10, math.max(72,v.w-234), 24, alpha(c.bgWindow, 0.85))
  draw.textBox(
    upper(t('editor.tool.' .. u.tool)),
    'cond',
    13,
    v.x + 18,
    v.y + 10,
    math.max(60,v.w-244),
    24,
    'start',
    'center',
    false,
    c.accentText
  )
  local bw = 200
  draw.rect(v.x + v.w - bw - 10, v.y + 10, bw, 52, alpha(c.bgWindow, 0.85))
  widgets.caption(t('editor.lapEstimate'), v.x + v.w - bw, v.y + 16, c.text3, 10)
  local lap = d.prof and d.prof.lap
  draw.textBox(lapText(lap), 'display', 20, v.x + v.w - bw, v.y + 30, bw * 0.55, 26, 'start', 'center', false, c.text)
  if d.origProf and d.prof and d.origProf ~= d.prof then
    local dd = d.prof.lap - d.origProf.lap
    local txt = (dd > 0 and '+' or '') .. i18n.format(dd, 's')
    draw.textBox(
      txt,
      'bodySemi',
      14,
      v.x + v.w - bw * 0.45 - 10,
      v.y + 30,
      bw * 0.45,
      26,
      'end',
      'center',
      false,
      dd <= 0 and c.ok or c.brake
    )
  end
  map2d.speedLegend(v.x + 12, v.y + v.h - 30, 160)
  local extra = {}
  if L.surfaces then
    for _, e in ipairs(surfaceMap.legend(t)) do
      extra[#extra + 1] = e
    end
  end
  if L.brakeLabel then
    extra[#extra + 1] = { L.brakeColor,t(L.brakeLabel),8 }
  end
  if u.layers.pit and wl and (wl.entry or wl.exit) then
    extra[#extra + 1] = { c.text, t('map.legend.white'), 2 }
  end
  map2d.lineLegend(L, v.x + 6, v.y + v.h - 36, v.w - 12, extra)
  -- Profil.
  local py = y + mapH
  draw.rect(x, py, w, ph, c.bgPanel)
  draw.rect(x, py, w, 1, c.line)
  if w>655 then
  draw.textBox(upper(t('editor.profile')), 'label', 11, x + 14, py + 8, 160, 24, 'start', 'center', false, c.text)
  draw.textBox(i18n.format(d.line.total, 'm'), 'mono', 11, x + 120, py + 8, 120, 24, 'start', 'center', false, c.text3)
  end
  local cx = x + w - 14
  for k = 4, 1, -1 do
    local mode = ({ 'speed', 'pedals', 'delta', 'width' })[k]
    local label = upper(t('editor.chart.' .. mode))
    local cw2 = math.min((w-42)/4,widgets.buttonWidth(label,11,28))
    cx = cx - cw2
    local on = u.chart == mode
    local clicked = draw.hit('##chart' .. mode, cx, py + 6, cw2, 28)
    if on then
      draw.vgradient(cx, py + 8, cw2, 24, c.accentTop, c.accentBottom)
    else
      draw.rect(cx, py + 8, cw2, 24, c.bgButton)
    end
    draw.textBox(label, 'cond', 11, cx, py + 8, cw2, 24, 'center', 'center', false, on and c.onAccent or c.textButton)
    if clicked then
      u.chart = mode
    end
    cx = cx - 4
  end
  if d.prof then
    local picked,hover = profile.draw(
      '##prof',
      x + 14,
      py + 38,
      w - 28,
      ph - 48,
      u.chart,
      d.prof,
      d.origProf ~= d.prof and d.origProf or nil,
      d.turns,
      u.sel,{drs=L.drs}
    )
    u.hoverFraction=hover
    if picked then
      u.sel = picked
    end
  end
end

local function advancedPanel(app,ws,d,u,x,y,w)
  local function btn(id,label,disabled)
    local yes=widgets.button('##maj'..id, t(label),x,y,w,30,'dark',disabled,12)
    y=y+36
    return yes
  end
  local function note(label,params,hh)
    hh=hh or 42
    draw.textBox(t(label,params),'body',12,x,y,w,hh,'start','start',true,c.text2)
    y=y+hh+6
  end
  local function commit(zones)
    if ws.readOnly or ws.loaded.drsError then return end
    local nd,why=drsCore.update(ws.bundle.drs,zones,d.line.closed)
    if nd then
      local b=ws.bundle
      workspace.commit(ws,{key='maj.drsCommand'},{fast=b.fast,pit=b.pit,hints=b.hints,drs=nd})
      u.majMsg=nil
    else u.majMsg=why end
  end
  local busy=(u.majJob and not u.majJob.done) or (u.courseJob and not u.courseJob.done)
  if u.panel=='drs' then
    local ro=ws.readOnly or ws.loaded.drsError~=nil or d.ctx.drsIssue~=nil or busy
    local zones=d.ctx.drs
    u.drsSel=math.max(1,math.min(#zones,u.drsSel or 1))
    u.layers.drs=true
    note('maj.drsHelp',nil,64)
    local z=zones[u.drsSel]
    if z then
      note('maj.drsSelected',{n=u.drsSel,total=#zones,a=('%.1f'):format(z.start*100),
        b=('%.1f'):format(z.finish*100)},36)
      local half=(w-6)/2
      if widgets.button('##drsPrev','‹',x,y,half,28,'dark',false,15) then u.drsSel=(u.drsSel-2)%#zones+1 end
      if widgets.button('##drsNext','›',x+half+6,y,half,28,'dark',false,15) then u.drsSel=u.drsSel%#zones+1 end
      y=y+34
    end
    if z and btn('detect','maj.drsDetect',ro or u.drsCreate~=nil) then
      local new=drsCore.copy(zones)
      new[u.drsSel].detection=drsCore.beforeStart(d.line,z.start)
      commit(new)
    end
    if btn('add',u.drsCreate and 'common.cancel' or 'maj.drsAdd',ro) then
      if u.drsCreate then u.drsCreate=nil else u.drsCreate={version=ws.version} end
      u.drsDraft,u.drsDrag,u.majMsg=nil,nil,nil
    end
    if btn('delete','maj.drsDelete',ro or not z or u.drsCreate~=nil) then
      local new=drsCore.copy(zones)
      table.remove(new,u.drsSel)
      commit(new)
    end
    u.gasMin=u.gasMin or 80
    u.straightMin=u.straightMin or 60
    u.straightRadius=u.straightRadius or 350
    draw.textBox(t('maj.drsThrottle'),'body',11,x,y,w-40,24,'start','center',false,c.text2)
    if widgets.toggle('##drsThrottle',u.drsThrottle==true,x+w-34,y+2,ro) then u.drsThrottle=not u.drsThrottle end
    y=y+28
    local sliders={{'straightMin',20,500,10,' m'},{'straightRadius',150,700,25,' m'}}
    if u.drsThrottle then sliders[#sliders+1]={'gasMin',50,100,5,' %'} end
    for _,v in ipairs(sliders) do
      local key=v[1]
      draw.textBox(t('maj.'..key)..'  '..u[key]..v[5],'body',11,x,y,w*0.55,24,'start','center',false,c.text2)
      u[key]=widgets.slider('##'..key,u[key],v[2],v[3],v[4],x+w*0.56,y,w*0.44,24,ro)
      y=y+28
    end
    if btn('auto','maj.drsAuto',ro or u.drsCreate~=nil) then
      local version=ws.version
      app.dialog({title=t('maj.drsAuto'),body=t(u.drsThrottle and 'maj.drsConfirmStrict'
        or 'maj.drsConfirm',{gas=u.gasMin,len=u.straightMin}),buttons={
        {label=t('common.cancel'),style='dark'},
        {label=t('common.ok'),style='gold',action=function()
          if app.state().ws~=ws or ws.version~=version then return end
          local opts={throttle=u.gasMin/100,minLength=u.straightMin,maxCurvature=1/u.straightRadius,
            requireThrottle=u.drsThrottle==true}
          local job=jobs.start('generateDRS',function() return drsCore.generate(d.line,opts) end)
          u.majJob=job
          job.onDone=function(j)
            if app.state().ws~=ws or ws.version~=version or ws.readOnly then return end
            if j.ok and #j.result>0 then commit(j.result); u.drsSel=1 else u.majMsg='maj.drsNoStraight' end
          end
          app.run(job)
        end}}})
    end
    if d.ctx.drsIssue then note('diag.D18.format') elseif ws.loaded.drsError then note('maj.drsUnreadable') end
  else
    widgets.caption(t('course.analyse'),x,y,c.accentText,11);y=y+20
    local rs=d.ctx.realEdges
    local available=rs and rs.state=='ready' and limitsCore.available(rs.result)
    local function run(correct)
      if busy or d.version~=ws.version or ws.bundle.fast~=d.line.doc then return end
      -- Explicit scans always use the physical model. Only corrections may
      -- reuse a scan of the very same geometry.
      local previous=correct and u.limitScan or nil
      local version=ws.version
      local job=jobs.start('trackLimits',function()
        local result,err,doc
        if correct=='autoEdges' or correct=='fill' then
          local re=rs and rs.state=='ready' and rs.result or nil
          local info
          doc,info=require('src/core/rebuild').autoEdges(ws.bundle,ws.origin.fast,re,10,correct=='fill')
          local view=require('src/core/geometry').line(doc,true)
          if available then result=limitsCore.analyse(view,re,false,previous) end
          if not result or result.measured==0 then result=limitsCore.file(view) end
          return {result=result,doc=info.changed>0 and doc or nil,auto=info}
        elseif available then result,err,doc=limitsCore.analyse(d.line,rs.result,correct,previous) end
        if not correct and (not result or result.measured==0) then
          result=limitsCore.file(d.line)
          if d.origin and d.origin~=d.line then
            local ref=limitsCore.file(d.origin)
            if ref.estimated>result.estimated then result=ref;result.fromOriginal=true end
          end
          err=nil
        end
        return {result=result,err=err,doc=doc}
      end)
      u.majJob=job
      job.onDone=function(j)
        if app.state().ws~=ws or ws.version~=version or u.majJob~=j then return end
        if not j.ok then u.majMsg='maj.limitsUnavailable'; return end
        local r=j.result
        u.majMsg=r.err
        if r.result then
          if r.doc and ws.readOnly then return end
          if r.doc then
            local changed=commitFast(ws,'maj.limitsCommand',r.doc)
            u.majMsg=changed and 'maj.limitsApplied' or 'maj.limitsUnchanged'
          elseif correct and not r.err then
            u.majMsg=r.result.unknown>0 and 'maj.limitUnsafe' or 'maj.limitsUnchanged'
          end
          if r.auto then
            u.layers.edges=true
            u.edgeInfo=r.auto
            u.majMsg=r.auto.changed>0 and 'maj.limitsApplied' or 'maj.limitsUnchanged'
          else u.edgeInfo=nil end
          u.limitScan,u.limitVersion=r.result,ws.version
          u.group=nil
        end
      end
      app.run(job)
    end
    if widgets.button('##majscan',t('maj.limitsScan'),x,y,w,30,'gold',busy,12) then run(false) end
    y=y+36
    local q=u.limitVersion==ws.version and u.limitScan or nil
    if widgets.button('##majautoEdges',t('rebuild.autoEdges'),x,y,w,30,'gold',busy or ws.readOnly,12) then
      run('autoEdges')
    end
    y=y+35
    if q and u.edgeInfo then
      local a=u.edgeInfo
      note('rebuild.sources',{m=a.physical,f=a.retained,e=a.estimated},38)
    end
    if q and q.fileOnly or not available then
      if busy then note('maj.working');return end
      if u.majMsg then note(u.majMsg,nil,34) end
      note('rebuild.autoHelp',nil,44)
      if widgets.button('##majfill',t('maj.limitsFill'),x,y,w,28,'dark',ws.readOnly,12) then run('fill') end
      y=y+33
      if not q then return end
      note(q.fromOriginal and 'rebuild.imported' or 'rebuild.file',{n=q.estimated,m=q.unknown},52)
      u.layers.edges=true
      if btn('rebuild','rebuild.title',false) then u.mode='build' end
      return
    end

    if busy then note('maj.working')
    elseif u.majMsg then note(u.majMsg,nil,40) end
    if not q then note('maj.limitsHelp',nil,48) end
    widgets.caption(t('course.widths'),x,y,c.accentText,11);y=y+20
    local function action(id,key,desc,count,kind)
      local label=t(key)..(count and ('  ·  '..count) or '')
      if widgets.button('##maj'..id,label,x,y,w,28,count and count>0 and 'amber' or 'dark',
          busy or ws.readOnly or count==0,12) then run(kind) end
      y=y+31
      note(desc,nil,32)
    end
    action('fill','maj.limitsFill','course.fillHelp',q and q.unknown,'fill')
    action('fix','maj.limitsFix','course.widthHelp',q and q.mismatch,true)
    widgets.caption(t('course.position'),x,y,c.accentText,11);y=y+20
    action('relocate','course.relocate','course.relocateHelp',q and q.outside,'relocate')
    if q then
      note('limits.coverage',{n=q.measured,total=d.line.n},22)
      if q.estimated>0 then note('maj.limitsEstimated',{n=q.estimated},34) end
      local n=#q.groups
      if n>0 then
        for k,step in ipairs({-1,1}) do
          local bw=(w-6)/2
          if widgets.button('##group'..k,step<0 and '‹' or '›',x+(k-1)*(bw+6),y,bw,28,'dark',busy,16) then
            u.group=((u.group or (step>0 and 0 or 1))-1+step)%n+1
            local a=q.groups[u.group]
            local px,_,pz=d.line:pos(a.i)
            u.view.cx,u.view.cz,u.view.k=px,pz,math.max(u.view.k,math.min(12,u.view.w/65))
          end
        end
        y=y+34
        note('maj.limitGroup',{i=u.group or 0,n=n},24)
      end
    end
  end
  if u.panel=='drs' and u.majMsg then note(u.majMsg,nil,64) end
end

-- Inspecteur du virage (§10.3).
local function inspector(app, ws, d, x, y, w, h)
  local u = ui_(app)
  draw.rect(x, y, w, h, c.bgPanel)
  draw.rect(x, y, 1, h, c.line)
  local px0, cw = x + 18, w - 36
  local cy = y + 12
  -- Onglets de l'inspecteur : virage sélectionné, ou zones de consignes (ai_hints.ini).
  local half = cw / 4
  for k, tab in ipairs({ 'corner', 'hints', 'drs', 'limits' }) do
    local on = (u.panel or 'corner') == tab
    local bx = px0 + (k - 1) * half
    local clicked = draw.hit('##insp' .. tab, bx, cy, half, 28)
    draw.rect(bx, cy + 24, half, 2, on and c.accent or c.line)
    draw.textBox(
      upper(t('editor.panel.' .. tab)),
      'cond',
      12,
      bx,
      cy,
      half,
      24,
      'center',
      'center',
      false,
      on and c.text or c.text2
    )
    if clicked then
      if tab~='corner' and u.tool=='brake' then u.tool='select' end
      u.panel,u.deleteB = tab,nil
      u.stroke,u.drsDraft,u.drsDrag,u.majMsg,u.drsCreate=nil,nil,nil,nil,nil
    end
  end
  cy = cy + 36
  if u.panel=='drs' or u.panel=='limits' then
    advancedPanel(app,ws,d,u,px0,cy,cw); return
  end
  if u.panel == 'hints' then
    hintsPanel.draw(app, ws, d, x, cy, w, h - (cy - y), function(key, hd, params)
      commitHints(ws, key, hd, params)
    end)
    return
  end
  if u.tool=='brake' then
    bar.autoButton(app,ws,d,u,true,px0,cy,cw,26)
    brakeEditor.panel(ws,d,u,app.state().settings,px0,cy+35,cw)
    return
  end
  local turns = d.turns
  if #turns == 0 then
    bar.autoButton(app,ws,d,u,true,px0,cy+66,cw,26)
    draw.textBox(t('editor.noTurns'), 'body', 13, px0, cy, cw, 60, 'start', 'start', true, c.text2)
    return
  end
  u.sel = math.max(1, math.min(#turns, u.sel or 1))
  local tr = turns[u.sel]
  local line = d.line
  if not d.infos then
    d.infos,d.mods,d.modCount,d.sectionNames={},{},0,{}
    local sectionAt=require('src/core/layout_audit').nameAt
    for i,tt in ipairs(turns) do
      d.infos[i]=corner.info(line,tt)
      d.sectionNames[i]=sectionAt(ws.loaded.sections,tt.sApex/line.total)
      d.mods[i]=d.origin and corner.modified(line.doc,ws.origin.fast,line,tt)
      if d.mods[i] then d.modCount=d.modCount+1 end
    end
  end
  local info=d.infos[u.sel]
  -- En-tête : virage précédent / suivant.
  if widgets.button('##prevT', '‹', px0, cy, 30, 28, 'dark', false, 16) then
    u.sel = (u.sel - 2) % #turns + 1
  end
  if widgets.button('##nextT', '›', px0 + cw - 30, cy, 30, 28, 'dark', false, 16) then
    u.sel = u.sel % #turns + 1
  end
  draw.textBox(
    upper(t('editor.corner.title', { name = tr.name })) ..
      (d.sectionNames[u.sel] and (' · '..d.sectionNames[u.sel]) or ''),
    'title',
    18,
    px0 + 36,
    cy,
    cw - 72,
    28,
    'center',
    'center',
    false,
    c.text
  )
  cy = cy + 38
  -- Vitesses.
  local bw = (cw - 8) / 3
  local vals = { { 'entry', info.vEntry }, { 'apex', info.vApex }, { 'exit', info.vExit } }
  for k, vv in ipairs(vals) do
    local bx = px0 + (k - 1) * (bw + 4)
    draw.rect(bx, cy, bw, 50, c.bgWindow)
    draw.textBox(
      upper(t('editor.corner.' .. vv[1])),
      'label',
      10,
      bx,
      cy + 4,
      bw,
      14,
      'center',
      'center',
      false,
      k == 2 and c.accentText or c.text3
    )
    draw.textBox(i18n.format(vv[2], 'kmh'), 'display', 17, bx, cy + 20, bw, 26, 'center', 'center', false, c.text)
  end
  cy = cy + 60
  local ro = ws.readOnly
  -- Point de freinage.
  draw.circle(px0 + 8, cy + 9, 8, c.brake)
  draw.textBox('B', 'cond', 11, px0, cy + 1, 16, 16, 'center', 'center', false, c.bgWindow)
  draw.textBox(upper(t('editor.corner.brake')), 'cond', 14, px0 + 22, cy, cw / 2, 18, 'start', 'center', false, c.text)
  draw.textBox(t('editor.corner.beforeApex'), 'body', 10, px0 + cw / 2, cy, cw / 2, 18, 'end', 'center', false, c.text3)
  cy = cy + 24
  local step = settings.get(app.state().settings, 'brakeStep')
  local noBrake = info.brakeDist == nil
  if widgets.button('##bminus', '−', px0, cy, 44, 40, 'dark', noBrake or ro, 18) then
    local doc = spline.clone(line.doc)
    local ok, why = corner.shiftBrake(doc, line, tr, step)
    if ok then
      M.applyBrake(app, ws, d, u.sel, doc, step)
    else
      setMsg(u, why)
    end
  end
  if widgets.button('##bplus', '+', px0 + cw - 44, cy, 44, 40, 'dark', noBrake or ro, 18) then
    local doc = spline.clone(line.doc)
    local ok, why = corner.shiftBrake(doc, line, tr, -step)
    if ok then
      M.applyBrake(app, ws, d, u.sel, doc, -step)
    else
      setMsg(u, why)
    end
  end
  draw.rect(px0 + 48, cy, cw - 96, 40, c.bgWindow)
  local btxt = noBrake and t('editor.corner.noBrakeShort') or i18n.format(info.brakeDist, 'm')
  draw.textBox(btxt, 'display', 20, px0 + 48, cy, cw - 96, 40, 'center', 'center', false, c.text)
  cy = cy + 46
  local tip
  local oinfo = d.origin and d.origin ~= line and corner.info(d.origin, tr, line) or nil
  if not oinfo or not oinfo.brakeDist or not info.brakeDist or math.abs(oinfo.brakeDist - info.brakeDist) < 0.5 then
    tip = { t('editor.corner.brakeOrigin'), c.text2b }
  elseif info.brakeDist > oinfo.brakeDist then
    tip = { t('editor.corner.brakeEarlier', { d = info.brakeDist - oinfo.brakeDist }), c.ok }
  else
    tip = { t('editor.corner.brakeLater', { d = oinfo.brakeDist - info.brakeDist }), c.warnText }
  end
  draw.textBox(tip[1], 'body', 12, px0, cy, cw, 18, 'start', 'center', false, tip[2])
  cy = cy + 28
  -- Vitesse IA sur la zone (ai_hints.ini).
  draw.textBox(t('editor.corner.hint'), 'body', 13, px0, cy, cw * 0.6, 18, 'start', 'center', false, c.textButton)
  draw.textBox('ai_hints.ini', 'mono', 10.5, px0 + cw * 0.6, cy, cw * 0.4, 18, 'end', 'center', false, c.text2b)
  cy = cy + 20
  local zFrom = info.brakeS or tr.sStart
  local cur = speedHints.valueAt(ws.bundle.hints, line, tr.sApex)
  u.hintDrag = u.hintDrag or {}
  local shown = u.hintDrag.turn == u.sel and u.hintDrag.value or cur
  local nv, dragging, released =
    widgets.slider('##hint', shown, speedHints.UI_MIN, speedHints.UI_MAX, 0.01, px0, cy, cw - 56, 22, ro)
  draw.textBox(i18n.format(nv, 'pct'), 'monoSemi', 12, px0 + cw - 52, cy, 52, 22, 'end', 'center', false, c.text)
  if dragging then
    u.hintDrag = { turn = u.sel, value = nv }
  end
  if released and u.hintDrag.turn == u.sel then
    local hd, why = speedHints.paint(ws.bundle.hints, line, zFrom, tr.sEnd, u.hintDrag.value, 0)
    if hd then
      commitHints(ws, 'editor.cmd.hint', hd, { turn = tr.name, value = u.hintDrag.value })
    else
      setMsg(u, why)
    end
    u.hintDrag = {}
  end
  cy = cy + 24
  draw.textBox(
    t('editor.corner.hintZone', { from = zFrom, to = tr.sEnd }),
    'body',
    10.5,
    px0,
    cy,
    cw,
    16,
    'start',
    'center',
    false,
    c.text3
  )
  cy = cy + 26
  -- Placement à la corde.
  local place = d.origin and corner.placement(line, d.origin, tr) or 0
  draw.textBox(t('editor.corner.placement'), 'body', 13, px0, cy, cw * 0.6, 18, 'start', 'center', false, c.textButton)
  u.placeDrag = u.placeDrag or {}
  local pshown = u.placeDrag.turn == u.sel and u.placeDrag.value or place
  local plabel = math.abs(pshown) < 0.05 and t('editor.corner.origin')
    or ((pshown > 0 and '+' or '') .. i18n.format(pshown, 'm'))
  draw.textBox(plabel, 'monoSemi', 12, px0 + cw * 0.6, cy, cw * 0.4, 18, 'end', 'center', false, c.text)
  cy = cy + 20
  local pv, pdrag, prel =
    widgets.slider('##place', pshown, -corner.PLACEMENT_MAX_M, corner.PLACEMENT_MAX_M, 0.1, px0, cy, cw, 22, ro)
  if pdrag then
    u.placeDrag = { turn = u.sel, value = pv }
  end
  if prel and u.placeDrag.turn == u.sel then
    local delta = u.placeDrag.value - place
    if math.abs(delta) >= 0.05 then
      local doc = spline.clone(line.doc)
      corner.shiftCorner(doc, line, tr, delta, d.ctx.edges)
      commitFast(ws, 'editor.cmd.placement', doc, { turn = tr.name, d = u.placeDrag.value })
    end
    u.placeDrag = {}
  end
  cy = cy + 22
  draw.textBox(t('editor.corner.wide'), 'body', 9.5, px0, cy, cw / 2, 14, 'start', 'center', false, c.text3)
  draw.textBox(t('editor.corner.kerb'), 'body', 9.5, px0 + cw / 2, cy, cw / 2, 14, 'end', 'center', false, c.text3)
  cy = cy + 22
  local hw = (cw - 6) / 2
  if widgets.button('##smoothT', upper(t('editor.corner.smooth')), px0, cy, hw, 32, 'dark', ro, 12) then
    local doc = spline.clone(line.doc)
    corner.smoothCorner(doc, line, tr, d.ctx.edges)
    commitFast(ws, 'editor.cmd.smoothCorner', doc, { turn = tr.name })
  end
  local modified=d.mods[u.sel]
  if
    widgets.button(
      '##revertT',
      upper(t('editor.corner.revert')),
      px0 + hw + 6,
      cy,
      hw,
      32,
      'amber',
      ro or not modified,
      12
    )
  then
    local doc = spline.clone(line.doc)
    local ok, why = corner.revertCorner(doc, ws.origin.fast, line, tr)
    if ok then
      commitFast(ws, 'editor.cmd.revert', doc, { turn = tr.name })
    else
      setMsg(u, why)
    end
  end
  cy = cy + 44
  -- Tous les virages.
  local mods=d.mods
  bar.autoButton(app,ws,d,u,true,px0+cw-124,cy-5,124,24)
  widgets.caption(t('editor.corner.all'),px0,cy,c.text,10.5)
  cy=cy+23
  local cols = { 40, cw - 40 - 156, 52, 52, 52 }
  local heads = { 'editor.col.n', 'editor.col.radius', 'editor.col.entry', 'editor.col.apex', 'editor.col.brake' }
  local hx = px0
  for k, hk in ipairs(heads) do
    draw.textBox(upper(t(hk)), 'label', 9.5, hx, cy, cols[k], 14, k <= 2 and 'start' or 'end', 'center', false, c.text3)
    hx = hx + cols[k]
  end
  cy = cy + 16
  local listH = y + h - cy - 8
  if listH<1 then return end
  u.listScroll = u.listScroll or 0
  local rowH = 26
  if draw.hovered(px0, cy, cw, listH) and not draw.inert then
    u.listScroll = math.max(0, math.min(math.max(0, #turns * rowH - listH), u.listScroll - ui.mouseWheel() * 30))
  end
  draw.clip(px0, cy, cw, listH)
  for i, tt in ipairs(turns) do
    local ry = cy + (i - 1) * rowH - u.listScroll
    if ry + rowH >= cy and ry <= cy + listH then
      local on = i == u.sel
      local clicked, hovered = draw.hit(
        '##trow' .. i,
        px0,
        math.max(cy, ry),
        cw,
        math.max(1, math.min(ry + rowH, cy + listH) - math.max(cy, ry))
      )
      if clicked then
        u.sel = i
      end
      draw.rect(px0, ry, cw, rowH - 2, on and c.bgSelected or (hovered and c.bgHover or c.bgPanel))
      if on then
        draw.rect(px0, ry, 3, rowH - 2, c.accent)
      end
      local inf=d.infos[i]
      local cells = {
        tt.name,
        i18n.format(tt.radius, 'm') .. (mods[i] and (' · ' .. t('editor.corner.modified')) or ''),
        i18n.format(inf.vEntry, 'kmh'),
        i18n.format(inf.vApex, 'kmh'),
        inf.brakeDist and i18n.format(inf.brakeDist, 'm') or '—',
      }
      local cx2 = px0
      for k, txt in ipairs(cells) do
        local col = (k == 1 and on) and c.accentText or ((k == 2 and mods[i]) and c.warn or c.text)
        draw.textBox(
          txt,
          k == 1 and 'cond' or 'body',
          k == 1 and 13 or 11.5,
          cx2 + (k == 1 and 8 or 0),
          ry,
          cols[k] - (k == 1 and 8 or 0),
          rowH - 2,
          k <= 2 and 'start' or 'end',
          'center',
          false,
          col
        )
        cx2 = cx2 + cols[k]
      end
    end
  end
  draw.unclip()
end

-- Raccourcis de la fenêtre active propres à l'éditeur (PDR §15.6) : mode, virage précédent / suivant, vue, outils.
-- Annuler / rétablir / enregistrer sont traités par app.lua. Les lettres d'outil exigent T-15 (capture du clavier) :
-- shortcuts.resolve les laisse désactivées tant qu'il n'est pas validé.
local function shortcuts(app)
  local u = ui_(app)
  if draw.inert or not ui.windowFocused() or ui.anyItemActive() then
    return
  end
  local scopes = { window = true, editor = u.mode ~= 'pits', pits = u.mode == 'pits' }
  local nTurns = math.max(1, #(u.cache and u.cache.turns or {}))
  for _, id in ipairs(shortcutsCore.pressed(app.shortcuts(), app.WINDOW_KEYS, scopes)) do
    if id == 'switchMode' then
      u.mode, u.stroke = (u.mode == 'pits') and 'race' or 'pits', nil
    elseif id == 'fitView' and u.fit then
      u.fit()
    elseif id == 'prevTurn' then
      u.sel = ((u.sel or 1) - 2) % nTurns + 1
    elseif id == 'nextTurn' then
      u.sel = (u.sel or 1) % nTurns + 1
    elseif TOOL_BY_SHORTCUT[id] then
      bar.choose(u,TOOL_BY_SHORTCUT[id])
    elseif PIT_TOOL_BY_SHORTCUT[id] then
      pits.selectTool(u, PIT_TOOL_BY_SHORTCUT[id])
    end
  end
end

local function footer(ws, d, x, y, w, h)
  draw.rect(x, y, w, h, c.bgHeader)
  draw.rect(x, y, w, 1, c.line)
  draw.circle(x + 20, y + h / 2, 3.5, ws.readOnly and c.warn or c.ok)
  local game = ws.game or {}
  local boxes = game.pits and #game.pits or (ws.layout.ui and ws.layout.ui.pitboxes) or 0
  local txt = t('editor.footer', {
    layout = ws.layout.name or '',
    len = d.line and d.line.total or 0,
    drs = #(d.ctx.drs or {}),
    boxes = boxes,
  })
  draw.textBox(txt, 'mono', 10.5, x + 32, y, w * 0.5, h, 'start', 'center', false, c.text2b)
  local note = ws.readOnly and t('diag.ui.readOnly') or t('editor.shortcuts')
  draw.textBox(
    note,
    'body',
    11,
    x + w * 0.45,
    y,
    w * 0.55 - 20,
    h,
    'end',
    'center',
    false,
    ws.readOnly and c.warnText or c.text3
  )
end

---Dessine l'écran.
function M.draw(app, x, y, w, h)
  local ws = diagnosticScreen.workspace(app)
  if not ws then
    draw.textBox(t('diag.ui.noImport'), 'body', 14, x + 24, y + 24, w - 48, 60, 'start', 'start', true, c.text2)
    return
  end
  local u = ui_(app)
  if u.activeWs~=ws then
    u.seed=nil
    u.build=nil
    u.leftPage='tools'
    u.grid,u.courseJob,u.side=nil,nil,0
    realView.reset()
    u.brakeAt,u.deleteB=nil,nil
    local perf=app.state().perf
    if perf then perf.editorFps,perf.editorMs,perf.nextSample=nil,nil,nil end
    u.activeWs=ws
    u.photoMap=nil
    u.drsCreate=nil
    u.hoverFraction=nil
    u.pitFocus=nil
    u.points={}
    u.stroke=nil
    u.pits=nil
    u.drsDraft,u.drsDrag,u.majMsg,u.limitScan,u.majJob=nil,nil,nil,nil,nil
  end
  if app.state().ui.pendingGarage then
    u.mode,u.openGarage,app.state().ui.pendingGarage='grid',true,nil
  end
  if app.state().ui.rebuild then u.mode='build';u.leftPage='tools';app.state().ui.rebuild=nil end
  local d = data(ws, u)
  if u.stroke and u.stroke.version and u.stroke.version~=ws.version then u.stroke=nil end
  if u.selectionDoc~=ws.bundle.fast then
    u.selectionDoc=ws.bundle.fast
    u.points={}
  end
  if not d.line then
    if u.seed and u.seed.ws==ws then
      require('src/ui/route_seed').draw(app,ws,u,x,y,w,h)
      return
    end
    draw.textBox(t('maj.genHelp'), 'body', 15, x+24,y+24,w-48,84,'start','start',true,c.text2)
    local gen=require('src/core/line_generate')
    local current=app.state().session.current
    local inGame=ws.layout.circuit and require('src/core/session').isInGame(app.state().session,ws.layout)
    local busy=u.majJob and not u.majJob.done
    local absent=ws.loaded.fastError and ws.loaded.fastError.code=='E_ABSENT'
    if widgets.button('##generate',t('maj.genButton'),x+24,y+118,330,38,
      'gold',busy or ws.readOnly or not absent,14) then
      local version=ws.version
      local job=jobs.start('generateLine',function()
        local doc,err
        if ws.loaded.ideal then doc,err=gen.prepare(ws.loaded.ideal) end
        local open=ws.layout.ui and ws.layout.ui.pointToPoint
        if not doc and inGame then doc,err=require('src/game/sim').generateLine(open) end
        if not doc and not open and app.state().session.tracksDir then
          doc,err=require('src/core/mesh_line').forLayout(ws.layout,app.state().session.tracksDir)
        end
        local rs
        if doc and app.state().session.tracksDir then
          local ok,result=pcall(require('src/core/track_edges').forLayout,ws.layout,app.state().session.tracksDir,doc)
          if ok and result and result.state=='ready' then rs=result end
        end
        if doc then doc=require('src/core/rebuild').autoEdges({fast=doc},nil,rs and rs.result,10) end
        return {doc=doc,err=err,edges=rs}
      end)
      u.majJob=job
      job.onDone=function(j)
        if app.state().ws~=ws or ws.version~=version then return end
        if j.ok and j.result.doc and not ws.readOnly then
          commitFast(ws,'maj.genCommand',j.result.doc)
          if j.result.edges then ws.loaded.realEdges=j.result.edges end
          u.layers.edges=true;u.mode='build';u.leftPage='tools'
          diagnosticScreen.startRealEdges(app,current)
          u.majMsg='maj.genReview'
        else u.majMsg='maj.genUnavailable' end
      end
      app.run(job)
    end
    if widgets.button('##seedRoute',t('studio.seed'),x+24,y+284,330,38,'dark',busy or ws.readOnly or not absent,13) then
      require('src/ui/route_seed').open(app,ws,u)
    end
    if widgets.button('##recordNew',t('maj.recordNew'),x+24,y+238,330,38,'dark',busy or ws.readOnly
      or not absent or not inGame or not app.state().sim,13) then
      app.go('ontrack')
      local uiState=app.state().ui
      uiState.ontrack=uiState.ontrack or {view=view2d.new(),show3D=false}
      uiState.ontrack.mode='record'
    end
    if u.majMsg or busy or not absent or ws.readOnly then
      draw.textBox(t(u.majMsg or (busy and 'maj.working' or 'maj.genUnavailable')),'body',
        13,x+24,y+168,w-48,60,'start','start',true,c.warnText)
    end
    return
  end
  if not ws.loaded.realEdges then diagnosticScreen.startRealEdges(app,app.state().session.current) end
  d.ctx.realEdges=ws.loaded.realEdges
  local focus = app.state().ui.editorFocus
  if focus then
    -- Arrivée depuis le diagnostic (« Corriger à la main ») : virage le plus proche du problème.
    app.state().ui.editorFocus = nil
    u.mode=focus.line=='pit' and 'pits' or 'race'
    u.tool='select'
    if focus.id=='D11' then pits.selectTool(u,'X') end
    u.panel=(focus.id=='D18' and 'drs') or (focus.id=='D12' and 'hints') or 'corner'
    u.stroke,u.drsDrag,u.drsDraft,u.drsCreate=nil,nil,nil,nil
    u.pitFocus=focus.line=='pit' and focus.s or nil
    if focus.s and focus.line ~= 'pit' then
      local tt = d.line:turnAt(d.turns, focus.s)
      for i, tr in ipairs(d.turns) do
        if tr == tt then
          u.sel = i
        end
      end
      local fx, _, fz = d.line:pointAt(focus.s)
      u.view.cx, u.view.cz,u.view.k = fx, fz,math.max(3,u.view.k)
      u.fitted, u.fittedWs = true, ws
    end
  end
  if u.mode~='grid' and u.mode~='build' then
    local probe=app.state().ui.autotest
    if probe and not draw.inert and ui.windowFocused() and not ui.anyItemActive() then
      probe.seen=probe.seen or {}
      for _,key in ipairs({'V','D','S','B','T','M'}) do
        if ui.keyboardButtonPressed(ui.KeyIndex[key] or key:byte(),false) then probe.seen[key]=true end
      end
    end
    shortcuts(app)
  end
  if u.majMsg=='maj.genReview' then
    app.dialog({title=t('maj.genButton'),body=t('maj.genReview'),buttons={{label=t('common.ok'),style='dark'}}})
    u.majMsg=nil
  end
  local bodyH = h - M.FOOTER_H
  local gap=12
  local function clamp(v,lo,hi) return math.max(lo,math.min(hi,v)) end
  local store=app.state().settings
  local centerMin=math.min(400,math.max(240,w-485-2*gap))
  local sides=w-centerMin-2*gap
  local left=clamp(settings.get(store,'editorLeftW'),185,sides-300)
  local right=clamp(settings.get(store,'editorRightW'),300,sides-left)
  u.leftW,u.rightW=left,right
  u.profileH=clamp(settings.get(store,'editorProfileH'),120,bodyH-205)
  local midW=w-left-right-2*gap
  local function handle(...) require('src/ui/splitter').handle(u,store,...) end
  if u.mode=='build' then
    require('src/ui/rebuild').draw(app,ws,d,u,x,y,w,bodyH,left,right,gap)
  elseif u.mode=='grid' then
    require('src/ui/screens/start_grid').draw(app,ws,d,u,x,y,w,bodyH,left,right,gap)
  elseif u.mode=='pits' then
    pits.draw(app,ws,d,u,x,y,w,bodyH,left,right,u.profileH,gap)
  else
    leftRail(app,x,y,left,bodyH)
    center(app,ws,d,x+left+gap,y,midW,bodyH)
    inspector(app,ws,d,x+w-right,y,right,bodyH)
  end
  handle('editorLeftW',x+left,y,gap,bodyH,'x',left,185,sides-right)
  if u.mode~='pits' or d.pit then
    handle('editorRightW',x+w-right-gap,y,gap,bodyH,'x',right,300,sides-left)
    if u.mode~='grid' and u.mode~='build' then
      handle('editorProfileH',x+left+gap,y+bodyH-u.profileH-6,midW,12,'y',u.profileH,120,bodyH-205)
    end
  end
  footer(ws, d, x, y + bodyH, w, M.FOOTER_H)
end

return M
