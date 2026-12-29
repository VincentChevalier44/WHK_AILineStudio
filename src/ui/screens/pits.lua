local mapTools = require('src/ui/map_tools')
-- Mode Stands de l'écran Éditer (PDR §11, maquette « Stands ») : outils Sélectionner, Entrée / sortie,
-- Limiteur, Boxes, Redessiner ; vitesse IA dans la voie, freinage avant l'entrée, lignes blanches.
-- pit_lane.ai est modifié par commandes annulables ; les réglages du tracé (zone du limiteur, lignes blanches,
-- box de référence) vont dans le dossier de réglages de l'app.
local corner = require('src/core/corner_ops')
local diagnosticScreen = require('src/ui/screens/diagnostic')
local draw = require('src/ui/draw')
local geometry = require('src/core/geometry')
local i18n = require('src/i18n/init')
local map2d = require('src/ui/map2d')
local pitOps = require('src/core/pit_ops')
local profile = require('src/ui/profile')
local redraw = require('src/core/redraw')
local spline = require('src/core/spline_io')
local theme = require('src/ui/theme')
local trackPrefs = require('src/core/track_prefs')
local view2d = require('src/core/view2d')
local widgets = require('src/ui/widgets')
local workspace = require('src/core/workspace')
local upper = require('src/i18n/init').upper

local M = {}
local c = theme.c
local t = i18n.t
local KMH = 3.6

M.PICK_R = 10 -- unités logiques
M.WHITE_MIN_M = 0.5 -- m entre deux sommets d'une ligne blanche tracée
M.SELECT_RADIUS_M = 15 -- m : atténuation de l'outil Sélectionner dans la voie (voie étroite)
M.DRAW_SMOOTH = 0.5

M.TOOLS = {
  { id = 'select', key = 'V' },
  { id = 'gates', key = 'E' },
  { id = 'limiter', key = 'L' },
  { id = 'boxes', key = 'X' },
  { id = 'draw', key = 'D' },
}

local function alpha(col, a)
  return rgbm(col.r, col.g, col.b, a)
end

local function state(u)
  u.pits = u.pits or { tool = 'select', view = view2d.new() }
  return u.pits
end

local function commitPit(ws, key, doc, params)
  local b = ws.bundle
  return workspace.commit(ws, { key = key, params = params }, { fast = b.fast, pit = doc, hints = b.hints })
end

-- Données dérivées de la voie, recalculées à chaque version du document.
local function data(ws, d, p)
  local cache = p.cache
  local measured = d.ctx.realEdges and d.ctx.realEdges.result
  if cache and cache.version == ws.version and cache.ws == ws and cache.prefs == ws.prefs
      and cache.game == ws.game and cache.measured == measured then return cache end
  cache = { version = ws.version, ws = ws, prefs = ws.prefs, game = ws.game, measured = measured }
  local pit = d.pit
  cache.pit = pit
  if pit and pit.n >= 2 then
    if d.line then
      local check=require('src/core/diagnostics/d09')
      cache.entry=check.measure(pit,d.line,0)
      cache.exit=check.measure(pit,d.line,pit.n-1)
    end
    cache.prof = corner.profile(pit)
    local o = d.ctx.origin and d.ctx.origin.pit
    cache.origProf = o and o ~= pit and corner.profile(o) or nil
    cache.zone, cache.zones = pitOps.zone(pit, d.line, ws.game.pitLimiter, d.ctx.realEdges)
    cache.boxes, cache.gap = pitOps.boxes(pit, d.ctx.game.pits)
    cache.lost = d.line and pitOps.timeLost(pit, d.line) or nil
  end
  p.cache = cache
  return cache
end

-- Point de la voie le plus proche de l'écran (x, y), à moins de PICK_R.
local function pickPit(view, pit, x, y)
  local wx, wz, height = view:toWorld(x, y)
  local pr = pit:project(wx, wz, nil, height)
  if not pr or pr.dist * view.k > M.PICK_R * 2 then
    return nil
  end
  local i = pr.t < 0.5 and pr.i or math.min(pit.n - 1, pr.i + 1)
  return i, pr.s
end

local function near(view, x, y, wx, wz, r, height)
  local sx, sy = view:toScreen(wx, wz, height)
  return (sx - x) ^ 2 + (sy - y) ^ 2 <= r * r
end

local function savePrefs(app, ws)
  workspace.applyPrefs(ws, ws.prefs)
  diagnosticScreen.savePrefs(app, ws)
end

local function saveZone(app, ws, p, a, b)
  p.stroke, p.msg = nil, nil
  ws.prefs.pitLimiter = a and { sFrom = math.min(a,b), sTo = math.max(a,b) } or nil
  savePrefs(app, ws)
end

-- Deux clics créent la zone, même sans estimation. Les extrémités restent déplaçables.
local function limiter(app, ws, pd, p, ptr)
  local st, v, pit = p.stroke, p.view, pd.pit
  if ptr.pressed and not st then
    local z = pd.zone
    if z then
      for _, edge in ipairs({ 'sFrom', 'sTo' }) do
        local x, y, zz = pit:pointAt(z[edge])
        if near(v, ptr.x, ptr.y, x, zz, M.PICK_R * 1.5, y) then
          p.stroke = {kind='limiter', edge=edge, sFrom=z.sFrom, sTo=z.sTo, version=ws.version}
          return
        end
      end
    end
    local _, a = pickPit(v, pit, ptr.x, ptr.y)
    if a then
      p.stroke = {kind='limiter', sFrom=a, sTo=a, version=ws.version}
      p.msg = nil
    else p.msg = 'editor.draw.startOnLine' end
  elseif st and st.kind == 'limiter' then
    if ptr.hovered and ptr.x then
      local _, b = pickPit(v, pit, ptr.x, ptr.y)
      if b then
        st[st.edge or 'sTo'] = b
        if not st.edge and ptr.pressed and math.abs(st.sFrom-b) > 1 then
          saveZone(app, ws, p, st.sFrom, b)
        end
      end
    end
    if st.edge and ptr.released then
      if math.abs(st.sTo-st.sFrom) > 1 then saveZone(app,ws,p,st.sFrom,st.sTo) else p.stroke=nil end
    end
  end
end

local function whiteLine(app, ws, p, ptr)
  local st = p.stroke
  if ptr.pressed and ptr.wx then
    if not st then
      st = {kind='white', which=p.white, nodes={}, version=ws.version}
      p.stroke = st
    end
    st.moving = mapTools.near(p.view, st.nodes, ptr)
    if not st.moving and #st.nodes < trackPrefs.MAX_POLY then
      st.nodes[#st.nodes+1] = {x=ptr.wx,z=ptr.wz}
    end
  elseif st and ptr.dragging and ptr.hovered and ptr.wx then
    if st.moving then
      st.nodes[st.moving] = {x=ptr.wx,z=ptr.wz}
    elseif st.free or #st.nodes == 1 then
      local last = st.nodes[#st.nodes]
      if (ptr.wx-last.x)^2 + (ptr.wz-last.z)^2 >= M.WHITE_MIN_M^2 and #st.nodes < trackPrefs.MAX_POLY then
        st.nodes[#st.nodes+1] = {x=ptr.wx,z=ptr.wz}
        st.free = true
      end
    end
  end
  if st and ptr.released then st.moving = nil end
  if st and (st.apply or (st.free and ptr.released)) and #st.nodes >= 2 then
    ws.prefs.whiteLines = ws.prefs.whiteLines or {}
    ws.prefs.whiteLines[st.which] = st.nodes
    p.stroke, p.white, p.msg = nil, nil, nil
    savePrefs(app, ws)
  end
end

-- Outils sur la carte.
function M.editMap(app, ws, pd, p, ptr)
  local pit, v, st = pd.pit, p.view, p.stroke
  if st and st.version and st.version ~= ws.version then p.stroke=nil; return end
  if (p.white or p.tool == 'limiter' or p.tool == 'draw') and ui.keyboardButtonPressed(ui.KeyIndex.Escape,false) then
    p.stroke, p.white, p.msg = nil, nil, nil
    return
  end
  if p.white then return whiteLine(app,ws,p,ptr) end
  local tool = p.tool
  if tool == 'boxes' then
    if ptr.pressed then
      for _, b in ipairs(pd.boxes or {}) do
        if near(v, ptr.x, ptr.y, b.x, b.z, M.PICK_R) then
          ws.prefs.refBox = b.index
          savePrefs(app, ws)
        end
      end
    end
    return
  end
  if ws.readOnly and tool ~= 'limiter' then
    if ptr.pressed then
      p.msg = 'editor.readOnly'
    end
    return
  end
  if tool == 'select' or tool == 'gates' then
    if ptr.pressed then
      local i
      if tool == 'gates' then
        for _, k in ipairs({ 0, pit.n - 1 }) do
          local x, _, z = pit:pos(k)
          if near(v, ptr.x, ptr.y, x, z, M.PICK_R * 1.5) then
            i = k
          end
        end
      else
        i = pickPit(v, pit, ptr.x, ptr.y)
      end
      if i then
        p.stroke = { kind = 'move', i = i, wx = ptr.wx, wz = ptr.wz, version=ws.version }
      end
    elseif st and st.kind == 'move' and ptr.dragging and ptr.wx then
      local doc = spline.clone(pit.doc)
      local r = tool == 'gates' and pitOps.GATE_RADIUS_M or M.SELECT_RADIUS_M
      redraw.move(doc, pit, { st.i }, ptr.wx - st.wx, ptr.wz - st.wz, r, 'soft', nil)
      st.doc = doc
    elseif st and ptr.released then
      if st.doc then
        commitPit(ws, tool == 'gates' and 'pits.cmd.gate' or 'pits.cmd.move', st.doc)
      end
      p.stroke = nil
    end
  elseif tool == 'limiter' then
    limiter(app,ws,pd,p,ptr)
  elseif tool == 'draw' then
    local guided=p.drawMode~='free'
    if guided and st and mapTools.drag(v,st,ptr,p.drawMode,pit,0,function(x,y)
      return pickPit(v,pit,x,y)
    end) then return end
    if guided and ptr.pressed then
      local i=pickPit(v,pit,ptr.x,ptr.y)
      if not st and not i then p.msg='editor.draw.startOnLine';return end
      local q={x=ptr.wx,y=ptr.height,z=ptr.wz,i=i}
      if i then q.x,q.y,q.z=pit:pos(i) end
      if not st then st={kind='draw',iA=i,nodes={},version=ws.version};p.stroke=st end
      if #st.nodes<256 then st.nodes[#st.nodes+1]=q end
      st.path=require('src/core/course_tools').trace(st.nodes,p.drawMode)
      p.msg=nil
    elseif ptr.pressed then
      local i = pickPit(v, pit, ptr.x, ptr.y)
      if i then
        p.stroke = { kind = 'draw', iA = i, path = {}, version=ws.version }
        p.msg = nil
      else
        p.msg = 'editor.draw.startOnLine'
      end
    elseif not guided and st and st.kind == 'draw' and ptr.down and ptr.wx then
      local last = st.path[#st.path]
      if not last or (ptr.wx - last.x) ^ 2 + (ptr.wz - last.z) ^ 2 >= 1 then
        st.path[#st.path + 1] = { x = ptr.wx, z = ptr.wz }
      end
    elseif st and st.kind == 'draw' and (st.apply or (not guided and ptr.released)) then
      st.apply=nil
      local iB
      if guided then iB=st.nodes[#st.nodes].i else iB=ptr.x and pickPit(v,pit,ptr.x,ptr.y) end
      if iB or not guided then p.stroke=nil end
      if not iB then
        p.msg = 'editor.draw.endOnLine'
        return
      end
      local iA, path = st.iA, st.path
      if iB < iA then
        iA, iB = iB, iA
        local rev = {}
        for k = #path, 1, -1 do
          rev[#rev + 1] = path[k]
        end
        path = rev
      end
      local nd, why = redraw.replaceSpan(pit, iA, iB, path, { smooth = guided and 0 or M.DRAW_SMOOTH })
      if nd then
        commitPit(ws, 'pits.cmd.draw', nd)
      else
        p.msg = why
      end
    end
  end
end

local function leftRail(app, ws, p, x, y, w, h)
  draw.rect(x, y, w, h, c.bgPanel)
  draw.rect(x + w - 1, y, 1, h, c.line)
  local px0, cw = x + 14, w - 28
  local rail=require('src/ui/aux_layers')
  local cy,panelOnly=rail.header(app,p,'pits',px0,y+14,cw)
  if panelOnly then return end
  for _, tool in ipairs(M.TOOLS) do
    local on = p.tool == tool.id and not p.white
    local clicked=rail.tool(tool.id,upper(t('pits.tool.'..tool.id)),px0,cy,cw,on,tool.key)
    if clicked then
      p.tool, p.stroke, p.msg, p.white = tool.id, nil, nil, nil
    end
    cy = cy + 33
  end
  cy = cy + 6
  if p.white then
    local st = p.stroke
    local n = st and #st.nodes or 0
    if widgets.button('##whiteBack','− 1',px0,cy,45,26,'dark',n==0,11) then
      if n == 1 then p.stroke=nil else table.remove(st.nodes) end
      n = n - 1
    end
    if widgets.button('##whiteApply',t('studio.applyN',{n=n}),px0+50,cy,cw-50,26,'green',n<2,11) then
      st.apply=true
    end
    cy=cy+30
  elseif p.tool=='limiter' then
    if widgets.button('##zoneAuto',t('pits.zoneAuto'),px0,cy,cw,26,'dark',not ws.prefs.pitLimiter,11) then
      saveZone(app,ws,p)
    end
    cy=cy+30
  elseif p.tool=='draw' then
    p.drawMode=p.drawMode or 'curve'
    for i,k in ipairs({'curve','straight','free'}) do
      if widgets.button('##pitStyle'..k,t('course.'..k),px0+(i-1)*cw/3,cy,cw/3-2,
        24,p.drawMode==k and 'gold' or 'dark',false,10) then
        if k=='free' or p.drawMode=='free' then p.stroke=nil end
        p.drawMode=k
        if p.stroke and p.stroke.nodes then p.stroke.path=require('src/core/course_tools').trace(p.stroke.nodes,k) end
      end
    end
    cy=cy+28
    if p.drawMode~='free' then cy=require('src/ui/course_bar').actions(p,px0,cy,cw,'pit') end
  end
  local hint = p.msg and t(p.msg) or (p.white and t('pits.hint.white') or p.tool=='draw'
    and p.drawMode~='free' and t('course.curveHelp') or t('pits.hint.' .. p.tool))
  if p.stroke and p.stroke.kind=='limiter' and not p.stroke.edge then hint=t('pits.limitEnd') end
  draw.textBox(hint, 'body', 11.5, px0, cy, cw, 60, 'start', 'start', true, p.msg and c.warnText or c.text2)
  cy = cy + 68
  if cy-y+110>h then return end
  widgets.caption(t('pits.marks'), px0, cy, c.text3, 10)
  cy = cy + 18
  for _, m in ipairs({ { 'line', c.pit }, { 'zone', c.warn }, { 'white', c.text }, { 'box', c.accent } }) do
    draw.rect(px0, cy + 9, 12, 4, m[2])
    draw.textBox(t('pits.mark.' .. m[1]), 'body', 12, px0 + 18, cy, cw - 18, 22, 'start', 'center', false, c.text2)
    cy = cy + 22
  end
  local _ = ws
end

local function center(app, ws, d, pd, p, x, y, w, h, profileH)
  local mapH = h - profileH
  local v = p.view
  mapTools.frame(v,pd.pit,x+10,y+10,w-20,mapH-20,'pits')
  local pit = pd.pit
  local function fit()
    local b = view2d.bounds(pit)
    if b then
      v:fit(b, 40)
    end
  end
  if not p.fitted or p.fittedWs ~= ws then
    fit()
    p.fitted, p.fittedWs = true, ws
  end
  if p.focus then
    local x0,_,z0=pit:pointAt(p.focus)
    v.cx,v.cz,v.k=x0,z0,math.max(v.k,math.min(10,v.w/110))
    p.focus=nil
  end
  local st = p.stroke
  local showPit = st and st.doc and geometry.line(st.doc, false) or pit
  local L = { fast = d.line, pit = showPit, ranges = {}, polylines = {}, dots = {}, markers = {} }
  require('src/ui/aux_layers').apply(app,ws,d,p,'pits',L)
  local z = pd.zone
  if st and st.kind == 'limiter' then
    z = { sFrom = math.min(st.sFrom, st.sTo), sTo = math.max(st.sFrom, st.sTo) }
  end
  local visibleZones = z and {z} or pd.zones or {}
  local zoneLength = 0
  for _, zone in ipairs(visibleZones) do
    zoneLength = zoneLength + zone.sTo-zone.sFrom
    if L.pit then
      L.ranges[#L.ranges+1] = {sFrom=zone.sFrom,sTo=zone.sTo,line='pit',color=alpha(c.warn,0.55),width=8}
      if z then
        for _, s in ipairs({ zone.sFrom, zone.sTo }) do
          local bx, by, bz = showPit:pointAt(s)
          L.dots[#L.dots+1] = {x=bx,y=by,z=bz,color=c.warn,r=5}
        end
      end
    end
  end
  local wl = L.pit and ws.prefs and ws.prefs.whiteLines or {}
  for _, k in ipairs({ 'entry', 'exit' }) do
    if wl[k] then
      L.polylines[#L.polylines + 1] = { pts = wl[k], color = c.text, width = 2 }
    end
  end
  if st and st.kind == 'white' then
    L.polylines[#L.polylines + 1] = { pts = st.nodes, color = c.accentTop, width = 2.5 }
    mapTools.preview(v,L,st.nodes,st.moving or st.free)
  end
  if st and st.kind == 'draw' and #st.path > 1 then
    L.polylines[#L.polylines + 1] = { pts = st.path, color = c.accentTop, width = 2.5 }
  end
  for _, b in ipairs(pd.boxes or {}) do
    local mine = ws.prefs and ws.prefs.refBox == b.index
    L.dots[#L.dots + 1] = { x = b.x, z = b.z, color = mine and c.accent or c.marker, r = mine and 6 or 4 }
  end
  if L.pit then
  for k, idx in ipairs({ 0, showPit.n - 1 }) do
    local gx, _, gz = showPit:pos(idx)
    L.markers[#L.markers + 1] =
      { x = gx, z = gz, num = t(k == 1 and 'pits.gate.entry' or 'pits.gate.exit'), color = c.pit, id = k }
  end
  end
  local tracing=p.tool=='draw' and p.drawMode~='free' and not p.white
  if tracing and st then mapTools.preview(v,L,st.nodes,st.moving) end
  map2d.draw(v, L)
  if not L.pit then p.stroke=nil end
  local ptr = map2d.pointer('##pitmap', v, fit, {drawing=tracing or p.white or p.tool=='limiter'})
  if L.pit then M.editMap(app, ws, pd, p, ptr) end
  -- Résumé.
  local summary = t('pits.summary', {
    len = pit.total,
    zone = zoneLength,
  })
  if pd.lost then
    summary = summary .. ' · ' .. t('pits.lost', { s = pd.lost })
  end
  if #visibleZones > 1 then
    summary = summary .. ' · ' .. t('pits.zoneCount', {n=#visibleZones})
  elseif z and z.estimated then
    summary = summary .. ' · ' .. t(z.source=='surface' and 'pits.zoneSurface' or 'pits.zoneEstimated')
  end
  local extra = {}
  if #visibleZones > 0 then
    extra[#extra + 1] = { alpha(c.warn, 0.55), t('map.legend.limiter'), 6 }
  end
  if wl.entry or wl.exit then
    extra[#extra + 1] = { c.text, t('map.legend.white'), 2 }
  end
  if pd.boxes and #pd.boxes > 0 then
    extra[#extra + 1] = { c.marker, t('map.legend.boxes'), 6 }
  end
  map2d.lineLegend(L, v.x + 10, v.y + v.h - 38, v.w - 20, extra)
  draw.rect(v.x + 10, v.y + v.h - 34, v.w - 20, 24, alpha(c.bgWindow, 0.85))
  draw.textBox(summary, 'mono', 11, v.x + 18, v.y + v.h - 34, v.w - 36, 24, 'start', 'center', false, c.text2)
  -- Profil de vitesse de la voie.
  local py = y + mapH
  draw.rect(x, py, w, profileH, c.bgPanel)
  draw.rect(x, py, w, 1, c.line)
  draw.textBox(upper(t('pits.profile')), 'label', 11, x + 14, py + 8, math.min(160,
    w*0.32-16), 24, 'start', 'center', false, c.text)
  if pd.entry then
    local a,b=pd.entry,pd.exit
    local function join(pr) return ('%.2f m · %.1f°'):format(pr.dist,pr.angle) end
    local label=t('maj.pitJoin',{a=join(a),b=join(b)})
    draw.textBox(label,'mono',10,x+math.min(180,w*0.32),py+8,w-math.min(180,w*0.32)-12,24,'end',
      'center',false,(a.issue or b.issue) and c.warn or c.ok)
  end
  if pd.prof then
    local lim = pitOps.limit(d.ctx.game)
    local band = z and pit.total > 0 and { z.sFrom / pit.total, z.sTo / pit.total } or nil
    profile.draw('##pitprof', x + 14, py + 38, w - 28, profileH - 48, 'speed', pd.prof, pd.origProf, {}, nil, {
      limit = lim / KMH,
      band = band,
    })
  end
end

local function rightPanel(app, ws, d, pd, p, x, y, w, h)
  draw.rect(x, y, w, h, c.bgPanel)
  draw.rect(x, y, 1, h, c.line)
  local px0, cw = x + 18, w - 36
  local cy = y + 16
  local pit = pd.pit
  draw.textBox(upper(t('pits.title')), 'title', 18, px0, cy, cw, 26, 'start', 'center', false, c.text)
  cy = cy + 26
  draw.textBox(t('pits.file', { n = pit.n }), 'mono', 11, px0, cy, cw, 18, 'start', 'center', false, c.text3)
  cy = cy + 30
  local ro = ws.readOnly
  local prefs = ws.prefs
  -- Ajout automatique des boxes : réutilise la création sécurisée d'une copie.
  local rs=d.ctx.realEdges
  local cap=rs and rs.result and rs.result.capacity
  local title=t('pits.boxes')
  if cap and cap.measured then
    local n=require('src/core/garage_capacity').count(cap,#(d.ctx.game.starts or {}),ws.bundle.objects)
    title=title..'   '..#cap.row..'   + '..n
  end
  widgets.caption(title, px0, cy, c.text, 10.5)
  cy = cy + 18
  if widgets.button('##pitsAutoBoxes', upper(t('garage.title')), px0, cy, cw, 34, 'green',
      ro or not app.state().screens.verify,11) then
    app.state().ui.editor.mode='grid'
    app.state().ui.editor.openGarage=true
  end
  cy = cy + 42
  local lim, known = pitOps.limit(d.ctx.game)
  local def, lo, hi = pitOps.targetRange(lim)
  local target = math.max(lo, math.min(hi, prefs.pitTarget or def))
  draw.textBox(t('pits.target'), 'body', 13, px0, cy, cw, 18, 'start', 'center', false, c.textButton)
  cy = cy + 22
  if widgets.button('##tminus', '−', px0, cy, 44, 40, 'dark', target <= lo, 18) then
    prefs.pitTarget = math.max(lo, target - 1)
    diagnosticScreen.savePrefs(app, ws)
  end
  if widgets.button('##tplus', '+', px0 + cw - 44, cy, 44, 40, 'dark', target >= hi, 18) then
    prefs.pitTarget = math.min(hi, target + 1)
    diagnosticScreen.savePrefs(app, ws)
  end
  draw.rect(px0 + 48, cy, cw - 96, 40, c.bgWindow)
  draw.textBox(
    i18n.format(target / KMH, 'kmh'),
    'display',
    20,
    px0 + 48,
    cy,
    cw - 96,
    40,
    'center',
    'center',
    false,
    c.text
  )
  cy = cy + 46
  local limTxt = known and t('pits.limitKnown', { v = lim / KMH }) or t('pits.limitDefault', { v = lim / KMH })
  if not known or ws.game.localPitLimit then
    draw.textBox(t(ws.game.localPitLimit and 'pits.local' or 'audit.default')..'  '..lim..' km/h',
      'body',11,px0,cy,cw-115,30,'start','center',true,c.warnText)
    for k,step in ipairs({-1,0,1}) do
      if widgets.button('##limit'..k,({'−','Auto','+'})[k],px0+cw-114+(k-1)*39,cy,36,28,'dark',false,11) then
        if step==0 then prefs.localPitLimit=nil else prefs.localPitLimit=math.max(40,math.min(150,lim+step)) end
        prefs.pitTarget=nil
        savePrefs(app,ws)
      end
    end
  else
    draw.textBox(limTxt,'body',11,px0,cy,cw,32,'start','start',true,c.text2)
  end
  cy = cy + 38
  -- Freinage avant l'entrée.
  draw.textBox(t('pits.entryBrake'), 'body', 13, px0, cy, cw * 0.6, 18, 'start', 'center', false, c.textButton)
  draw.textBox(
    i18n.format(prefs.pitEntryBrake, 'm'),
    'monoSemi',
    12,
    px0 + cw * 0.6,
    cy,
    cw * 0.4,
    18,
    'end',
    'center',
    false,
    c.text
  )
  cy = cy + 20
  local nb, _, rel = widgets.slider(
    '##pbrake',
    prefs.pitEntryBrake,
    trackPrefs.PIT_BRAKE_MIN_M,
    trackPrefs.PIT_BRAKE_MAX_M,
    5,
    px0,
    cy,
    cw,
    22
  )
  if nb ~= prefs.pitEntryBrake then
    prefs.pitEntryBrake = nb
  end
  if rel then
    diagnosticScreen.savePrefs(app, ws)
  end
  cy = cy + 30
  -- Règles.
  local rules = {
    { 'white', prefs.respectWhite ~= false, false },
    { 'fastFree', false, true },
  }
  for _, r in ipairs(rules) do
    draw.textBox(
      t('pits.rule.' .. r[1]),
      'body',
      12.5,
      px0,
      cy,
      cw - 44,
      18,
      'start',
      'center',
      false,
      r[3] and c.text3 or c.text
    )
    draw.textBox(
      t('pits.rule.' .. r[1] .. '.hint'),
      'body',
      10.5,
      px0,
      cy + 18,
      cw - 44,
      16,
      'start',
      'center',
      false,
      c.text3
    )
    if widgets.toggle('##rule' .. r[1], r[2], px0 + cw - 34, cy + 6, r[3]) and r[1] == 'white' then
      prefs.respectWhite = not r[2]
      savePrefs(app, ws)
    end
    cy = cy + 40
  end
  -- Lignes blanches.
  local hw = (cw - 6) / 2
  for k, which in ipairs({ 'entry', 'exit' }) do
    local has = prefs.whiteLines and prefs.whiteLines[which]
    local label = t(has and ('pits.white.redraw.' .. which) or ('pits.white.draw.' .. which))
    if
      widgets.button(
        '##white' .. which,
        upper(label),
        px0 + (k - 1) * (hw + 6),
        cy,
        hw,
        30,
        p.white == which and 'gold' or 'dark',
        false,
        11
      )
    then
      p.white = p.white ~= which and which or nil
      p.stroke, p.msg = nil, nil
    end
  end
  cy = cy + 36
  if
    prefs.whiteLines
    and widgets.button('##whiteClear', upper(t('pits.white.clear')), px0, cy, cw, 28, 'dark', false, 11)
  then
    prefs.whiteLines = nil
    p.stroke, p.white = nil, nil
    savePrefs(app, ws)
  end
  cy = cy + 34
  -- Boxes.
  widgets.caption(t('pits.boxes'), px0, cy, c.text, 10.5)
  cy = cy + 18
  local nBoxes = #(pd.boxes or {})
  local declared = ws.game.pitboxesDeclared
  local rows = {
    { t('pits.boxes.count'), nBoxes > 0 and tostring(nBoxes) or (declared and tostring(declared) or '—') },
    { t('pits.boxes.gap'), pd.gap and i18n.format(pd.gap, 'm') or '—' },
    { t('pits.boxes.mine'), prefs.refBox and tostring(prefs.refBox) or '—' },
  }
  for _, r in ipairs(rows) do
    draw.textBox(r[1], 'body', 12, px0, cy, cw * 0.6, 20, 'start', 'center', false, c.text2)
    draw.textBox(r[2], 'monoSemi', 12, px0 + cw * 0.6, cy, cw * 0.4, 20, 'end', 'center', false, c.text)
    cy = cy + 22
  end
  -- Actions.
  local by = y + h - 18 - 38
  local origin = ws.origin.pit
  local changed = origin and ws.bundle.pit ~= origin
  if widgets.button('##pitReset', upper(t('pits.reset')), px0, by, hw, 38, 'dark', ro or not changed, 12) then
    commitPit(ws, 'pits.cmd.reset', origin)
  end
  if widgets.button('##pitApply', upper(t('pits.apply')), px0 + hw + 6, by, hw, 38, 'gold', ro or not pd.zone, 12) then
    local doc = spline.clone(pit.doc)
    local n = pitOps.applySpeed(doc, pit, pd.zone, target, prefs.pitEntryBrake)
    if n > 0 then
      commitPit(ws, 'pits.cmd.speed', doc, { v = target / KMH })
    end
  end
  if not pd.zone then
    local why = pd.zones and #pd.zones>1 and 'pits.zoneChoose' or 'pits.noZone'
    draw.textBox(t(why), 'body', 10.5, px0, by - 34, cw, 30, 'start', 'end', true, c.warnText)
  end
  local _ = d
end

---Dessine le mode Stands. d : données de l'éditeur (lignes, contexte).
function M.draw(app, ws, d, u, x, y, w, h, leftW, rightW, profileH, gap)
  local p = state(u)
  require('src/ui/garage_plan').ensure(app,d,ws)
  if not d.pit or d.pit.n < 2 then
    draw.rect(x, y, leftW, h, c.bgPanel)

    local layers=require('src/ui/aux_layers')
    layers.header(app,p,'pits',x+14,y+14,leftW-28)
    local v=p.view
    v:frame(x+leftW+12,y+88,w-leftW-24,h-98)
    local function fit() v:fit(view2d.bounds(d.line),24) end
    if not p.emptyFit then fit();p.emptyFit=true end
    local L={}
    layers.apply(app,ws,d,p,'pits',L)
    map2d.draw(v,L)
    map2d.pointer('##emptyPitMap',v,fit,{})
    p.fitted=false
    draw.textBox(
      t('pits.noPit'),
      'body',
      14,
      x + leftW + 24,
      y + 24,
      w - leftW - 48,
      60,
      'start',
      'start',
      true,
      c.text2
    )
    return
  end
  if not ws.prefs then
    workspace.applyPrefs(ws, trackPrefs.validate(nil))
  end
  if u.pitFocus then p.focus,u.pitFocus=u.pitFocus,nil end
  local pd = data(ws, d, p)
  leftRail(app, ws, p, x, y, leftW, h)
  gap=gap or 0
  local midW = w - leftW - rightW - 2*gap
  center(app, ws, d, pd, p, x + leftW+gap, y, midW, h, profileH)
  rightPanel(app, ws, d, pd, p, x + w - rightW, y, rightW, h)
end

---Raccourcis propres au mode (lettres d'outil, sous T-15).
function M.selectTool(u, key)
  local p = state(u)
  for _, tool in ipairs(M.TOOLS) do
    if tool.key == key then
      p.tool, p.stroke, p.white = tool.id, nil, nil
    end
  end
end

return M
