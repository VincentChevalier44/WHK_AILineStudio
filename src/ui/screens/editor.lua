-- Écran 03 Éditer (PDR §10, maquette « Main ») : outils V D S B T M, calques, carte, profil du tour,
-- inspecteur du virage. Toute modification passe par une commande annulable du document de travail ;
-- rien n'est écrit sur disque avant l'étape 04.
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
        photo = true,
        trees = false,
        surface = true,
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
  if cache and cache.version == ws.version and cache.ws == ws then
    return cache
  end
  cache = { version = ws.version, ws = ws }
  local ctx = workspace.context(ws)
  cache.ctx = ctx
  cache.line = ctx.fast
  cache.origin = ctx.origin.fast
  cache.pit = ctx.pit
  cache.turns = cache.line and cache.line:turns() or {}
  if cache.line then
    cache.prof = corner.profile(cache.line)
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
  local hw = w / 2
  for k, mode in ipairs({ 'race', 'pits' }) do
    local on = (u.mode or 'race') == mode
    local bx = x + (k - 1) * hw
    local clicked = draw.hit('##mode' .. mode, bx, y, hw, 28)
    if on then
      draw.vgradient(bx, y, hw, 28, mode == 'pits' and c.pit or c.accentTop, mode == 'pits' and c.pit or c.accentBottom)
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
    if clicked then
      u.mode, u.stroke = mode, nil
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

-- Libellé du calque du fond de carte, avec son état.
-- Libellé du calque de la vue réelle, avec son état.
local function photoLayerLabel(rs)
  local base = t('editor.layer.photo')
  if not realView.available() or (rs and rs.state == 'error') then
    return base .. ' · ' .. t('editor.layer.surfaceNone')
  end
  local map = rs and rs.state == 'ready' and surfaceMap.map(rs.result) or nil
  local st = map and realView.state(map) or 'loading'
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
    return base .. ' · ' .. t('editor.layer.surfaceNone')
  elseif st ~= 'ready' then
    return base .. ' · ' .. t('editor.layer.surfaceLoading')
  end
  return base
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

local function leftRail(app, x, y, w, h)
  local u = ui_(app)
  local st = app.state()
  draw.rect(x, y, w, h, c.bgPanel)
  draw.rect(x + w - 1, y, 1, h, c.line)
  local px0, cw = x + 14, w - 28
  local cy = M.modeSwitch(app, px0, y + 14, cw) + 12
  widgets.caption(t('editor.tools'), px0, cy, c.text3, 10)
  cy = cy + 18
  for _, tool in ipairs(M.TOOLS) do
    local on = u.tool == tool.id
    local clicked, hovered = draw.hit('##tool' .. tool.id, x, cy, w - 1, 34)
    draw.rect(x, cy, w - 1, 34, on and c.bgSelected or (hovered and c.bgHover or c.bgPanel))
    if on then
      draw.rect(x, cy, 3, 34, c.accent)
    end
    local label = t('editor.tool.' .. tool.id)
    draw.textBox(
      upper(label),
      'cond',
      14,
      px0 + 6,
      cy,
      cw - 30,
      34,
      'start',
      'center',
      false,
      on and c.accentText or c.textButton
    )
    draw.frame(px0 + cw - 20, cy + 9, 20, 16, c.line2, 1, 2)
    draw.textBox(tool.key, 'mono', 10, px0 + cw - 20, cy + 9, 20, 16, 'center', 'center', false, c.text2b)
    if clicked then
      u.tool, u.stroke, u.msg = tool.id, nil, nil
    end
    cy = cy + 35
  end
  -- Astuce et options de l'outil actif.
  cy = cy + 6
  -- Niveau d'aide « Expert » : l'astuce de l'outil n'est plus affichée (les messages restent).
  local guided = settings.get(st.settings, 'helpLevel') == 'guided'
  local hint = u.msg and t(u.msg.key, u.msg.params) or (guided and t('editor.hint.' .. u.tool) or '')
  draw.textBox(hint, 'body', 11.5, px0, cy, cw, 48, 'start', 'start', true, u.msg and c.warnText or c.text2)
  cy = cy + 52
  for _, opt in ipairs(M.OPTIONS[u.tool] or {}) do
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
  -- Calques.
  cy = cy + 6
  widgets.caption(t('editor.layers'), px0, cy, c.text3, 10)
  cy = cy + 18
  local realState = st.ws and st.ws.loaded and st.ws.loaded.realEdges
  for _, l in ipairs(M.LAYERS) do
    local on = u.layers[l.id]
    draw.rect(px0, cy + 9, 10, 4, l.color)
    draw.textBox(
      l.id == 'real' and realLayerLabel(realState)
        or l.id == 'surface' and surfaceLayerLabel(realState)
        or l.id == 'photo' and photoLayerLabel(realState)
        or t('editor.layer.' .. l.id),
      'body',
      12,
      px0 + 16,
      cy,
      cw - 56,
      22,
      'start',
      'center',
      false,
      on and c.text or c.text3
    )
    if widgets.toggle('##lay' .. l.id, on, px0 + cw - 34, cy + 2) then
      u.layers[l.id] = not on
    end
    cy = cy + M.LAYER_ROW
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

-- Repères B : début du freinage de chaque virage.
local function brakeMarks(d)
  local out = {}
  for i, tr in ipairs(d.turns) do
    local b = corner.brakeStart(d.line, tr)
    if b then
      local x, _, z = d.line:pointAt(b)
      out[#out + 1] = { x = x, z = z, s = b, turn = i }
    end
  end
  return out
end

-- Zones de freinage (frein > seuil) : passages contigus.
local function brakeRanges(line)
  local out = {}
  local e = line.doc.extra
  local start
  for i = 0, line.n - 1 do
    local on = e[i].v[F.brake] > corner.BRAKE_ON
    if on and not start then
      start = i
    elseif not on and start then
      out[#out + 1] = { sFrom = line.s[start], sTo = line.s[i - 1], color = alpha(c.brake, 0.45), width = 7 }
      start = nil
    end
  end
  if start then
    out[#out + 1] = { sFrom = line.s[start], sTo = line.s[line.n - 1], color = alpha(c.brake, 0.45), width = 7 }
  end
  return out
end

local function slice(list, a, b)
  local out = {}
  for k = a, b do
    out[#out + 1] = list[k]
  end
  return out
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
  local tool = u.tool
  local st = u.stroke
  if ws.readOnly then
    if ptr.pressed then
      setMsg(u, 'editor.readOnly')
    end
    return
  end
  local function pick(x, y)
    local fast = map2d.lastFast
    if not fast then
      return nil
    end
    return view2d.pick(fast[1], fast[2], fast[3], x, y, M.PICK_R)
  end
  if tool == 'select' then
    if ptr.pressed then
      local i = pick(ptr.x, ptr.y)
      if i then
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
        u.stroke = { kind = 'move', wx = ptr.wx, wz = ptr.wz }
      else
        u.points = {}
      end
    elseif st and st.kind == 'move' and ptr.dragging then
      local doc = spline.clone(line.doc)
      local r = settings.get(store, 'selectRadius')
      local i0, i1 =
        redraw.move(doc, line, u.points, ptr.wx - st.wx, ptr.wz - st.wz, r, settings.get(store, 'selectFalloff'), edges)
      local snap = settings.get(store, 'selectSnap')
      if i0 and snap > 0 and edges and edges.ref then
        redraw.keepInside(doc, line.closed, i0, i1, edges, snap)
      end
      st.doc = doc
    elseif st and ptr.released then
      if st.doc then
        commitFast(ws, 'editor.cmd.move', st.doc, { n = #u.points })
      end
      u.stroke = nil
    end
  elseif tool == 'draw' then
    if ptr.pressed then
      local i = pick(ptr.x, ptr.y)
      if i then
        u.stroke = { kind = 'draw', iA = i, path = {} }
        setMsg(u, nil)
      else
        setMsg(u, 'editor.draw.startOnLine')
      end
    elseif st and st.kind == 'draw' and ptr.down then
      local last = st.path[#st.path]
      if not last or (ptr.wx - last.x) ^ 2 + (ptr.wz - last.z) ^ 2 >= M.DRAW_MIN_M ^ 2 then
        st.path[#st.path + 1] = { x = ptr.wx, z = ptr.wz }
      end
    elseif st and ptr.released then
      u.stroke = nil
      local iB = ptr.x and pick(ptr.x, ptr.y)
      if not iB then
        setMsg(u, 'editor.draw.endOnLine')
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
      local nd, why = redraw.replaceSpan(line, iA, iB, path, {
        smooth = settings.get(store, 'drawSmooth'),
        join = settings.get(store, 'drawJoin'),
        edges = edges,
        guard = settings.get(store, 'drawStayOnTrack') and settings.get(store, 'edgeMargin') or nil,
      })
      if nd then
        commitFast(ws, 'editor.cmd.draw', nd)
      else
        setMsg(u, why)
      end
    end
  elseif tool == 'smooth' then
    if ptr.wheel ~= 0 then
      settings.set(store, 'brushSize', settings.get(store, 'brushSize') + ptr.wheel * M.BRUSH_STEP)
    end
    if ptr.pressed then
      u.stroke = { kind = 'smooth', doc = spline.clone(line.doc) }
    elseif st and st.kind == 'smooth' and ptr.down and ptr.wx then
      local sl = geometry.line(st.doc, line.closed)
      local pr = sl:project(ptr.wx, ptr.wz)
      local brush = settings.get(store, 'brushSize')
      if pr and pr.dist <= brush then
        local idx = edit.window(sl, pr.s, pr.s, brush / 2)
        local parts = { idx }
        if settings.get(store, 'brushKeepApex') then
          -- Une corde dans le pinceau reste fixe : le lissage se fait de part et d'autre.
          for _, tr in ipairs(d.turns) do
            for k, i in ipairs(idx) do
              if i == tr.apex and k > 1 and k < #idx then
                parts = { slice(idx, 1, k), slice(idx, k, #idx) }
              end
            end
          end
        end
        for _, part in ipairs(parts) do
          edit.smooth(st.doc, line.closed, part, settings.get(store, 'brushStrength'), nil, M.BRUSH_ITERS, edges)
        end
        st.touched = true
      end
    elseif st and ptr.released then
      if st.touched then
        commitFast(ws, 'editor.cmd.smooth', st.doc)
      end
      u.stroke = nil
    end
  elseif tool == 'brake' then
    if ptr.pressed then
      local best, bd
      for _, m in ipairs(brakeMarks(d)) do
        local sx, sy = u.view:toScreen(m.x, m.z)
        local dd = (sx - ptr.x) ^ 2 + (sy - ptr.y) ^ 2
        if dd <= (M.PICK_R * 1.5) ^ 2 and (not bd or dd < bd) then
          best, bd = m, dd
        end
      end
      if best then
        u.sel = best.turn
        u.stroke = { kind = 'brake', turn = best.turn, s0 = best.s }
      end
    elseif st and st.kind == 'brake' and ptr.dragging then
      local s = sOnLine(u.view, line, ptr.x, ptr.y)
      if s then
        local fwd = line:forward(st.s0, s)
        local dd = fwd <= line.total / 2 and fwd or fwd - line.total
        local step = settings.get(store, 'brakeStep')
        dd = math.floor(dd / step + 0.5) * step
        local doc = spline.clone(line.doc)
        local ok, why = corner.shiftBrake(doc, line, d.turns[st.turn], dd)
        if ok then
          st.doc, st.d = doc, dd
          setMsg(u, nil)
        else
          setMsg(u, why)
        end
      end
    elseif st and ptr.released then
      if st.doc and st.d ~= 0 then
        M.applyBrake(app, ws, d, st.turn, st.doc, st.d)
      end
      u.stroke = nil
    end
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
      local a, b = st.s1, st.s2
      local fwd = line:forward(a, b)
      if fwd > line.total / 2 then
        a, b = b, a
        fwd = line.total - fwd
      end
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
  if settings.get(store, 'brakeLinkedHint') and dist < 0 then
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
  local mapH = h - M.PROFILE_H
  local v = u.view
  v:frame(x + 10, y + 10, w - 20, mapH - 20)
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
  local showLine = st and st.doc and geometry.line(st.doc, d.line.closed) or d.line
  local L = {
    fast = (u.layers.line or u.layers.edges) and showLine or nil,
    hideFast = not u.layers.line,
    pit = u.layers.pit and d.pit or nil,
    speed = true,
    edges = u.layers.edges,
    drs = u.layers.drs and d.ctx.drs or nil,
    realEdges = u.layers.real and realPieces(d.ctx) or nil,
    surfaces = u.layers.surface and physics(d.ctx) or nil,
    photo = u.layers.photo and surfaceMap.map(physics(d.ctx)) or nil,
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
  if u.layers.brake and u.layers.line then
    for _, r in ipairs(brakeRanges(showLine)) do
      L.ranges[#L.ranges + 1] = r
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
  -- Plaques des virages et repères B.
  for i, tr in ipairs(d.turns) do
    local x0, _, z0 = d.line:pos(tr.apex)
    L.markers[#L.markers + 1] = {
      x = x0,
      z = z0,
      num = tr.name,
      color = i == u.sel and c.accent or c.line2,
      selected = i == u.sel,
      id = i,
    }
  end
  if u.layers.marks then
    for _, m in ipairs(brakeMarks(d)) do
      L.dots[#L.dots + 1] = { x = m.x, z = m.z, color = c.brake, r = 6 }
    end
  end
  for _, i in ipairs(u.points) do
    if i < showLine.n then
      local px, _, pz = showLine:pos(i)
      L.dots[#L.dots + 1] = { x = px, z = pz, color = c.accentTop, r = 4 }
    end
  end
  if st and st.kind == 'draw' and #st.path > 1 then
    L.polylines[#L.polylines + 1] = { pts = st.path, color = c.accentTop, width = 2.5 }
  end
  if st and (st.kind == 'speed' or st.kind == 'width') then
    L.ranges[#L.ranges + 1] = {
      sFrom = math.min(st.s1, st.s2),
      sTo = math.max(st.s1, st.s2),
      color = alpha(st.kind == 'speed' and c.warn or c.fast, 0.6),
      width = 9,
    }
  end
  local mx, my = draw.mouse()
  if u.tool == 'smooth' and mx and v:contains(mx, my) then
    local wx, wz = v:toWorld(mx, my)
    L.rings[#L.rings + 1] =
      { x = wx, z = wz, radius = settings.get(app.state().settings, 'brushSize') / 2, color = alpha(c.accentTop, 0.8) }
  end
  map2d.draw(v, L)
  local ptr = map2d.pointer('##edmap', v, fit, { wheelZoom = u.tool ~= 'smooth' })
  if map2d.hoveredMarker and ptr.pressed and u.tool ~= 'brake' then
    u.sel = map2d.hoveredMarker.id
  else
    tools(app, ws, d, ptr)
  end
  -- Bandeau de l'outil et temps estimé.
  draw.rect(v.x + 10, v.y + 10, 260, 24, alpha(c.bgWindow, 0.85))
  draw.textBox(
    upper(t('editor.tool.' .. u.tool)),
    'cond',
    13,
    v.x + 18,
    v.y + 10,
    250,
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
  if u.layers.brake and u.layers.line then
    extra[#extra + 1] = { alpha(c.brake, 0.45), t('map.legend.brake'), 6 }
  end
  if u.layers.pit and wl and (wl.entry or wl.exit) then
    extra[#extra + 1] = { c.text, t('map.legend.white'), 2 }
  end
  map2d.lineLegend(L, v.x + 6, v.y + v.h - 36, v.w - 12, extra)
  -- Profil.
  local py = y + mapH
  draw.rect(x, py, w, M.PROFILE_H, c.bgPanel)
  draw.rect(x, py, w, 1, c.line)
  draw.textBox(upper(t('editor.profile')), 'label', 11, x + 14, py + 8, 160, 24, 'start', 'center', false, c.text)
  draw.textBox(i18n.format(d.line.total, 'm'), 'mono', 11, x + 120, py + 8, 120, 24, 'start', 'center', false, c.text3)
  local cx = x + w - 14
  for k = 3, 1, -1 do
    local mode = ({ 'speed', 'pedals', 'delta' })[k]
    local label = upper(t('editor.chart.' .. mode))
    local cw2 = widgets.buttonWidth(label, 11, 28)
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
    local picked = profile.draw(
      '##prof',
      x + 14,
      py + 38,
      w - 28,
      M.PROFILE_H - 48,
      u.chart,
      d.prof,
      d.origProf ~= d.prof and d.origProf or nil,
      d.turns,
      u.sel
    )
    if picked then
      u.sel = picked
    end
  end
end

-- Inspecteur du virage (§10.3).
local function inspector(app, ws, d, x, y, w, h)
  local u = ui_(app)
  draw.rect(x, y, w, h, c.bgPanel)
  draw.rect(x, y, 1, h, c.line)
  local px0, cw = x + 18, w - 36
  local cy = y + 12
  -- Onglets de l'inspecteur : virage sélectionné, ou zones de consignes (ai_hints.ini).
  local half = cw / 2
  for k, tab in ipairs({ 'corner', 'hints' }) do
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
      u.panel = tab
    end
  end
  cy = cy + 36
  if u.panel == 'hints' then
    hintsPanel.draw(app, ws, d, x, cy, w, h - (cy - y), function(key, hd, params)
      commitHints(ws, key, hd, params)
    end)
    return
  end
  local turns = d.turns
  if #turns == 0 then
    draw.textBox(t('editor.noTurns'), 'body', 13, px0, cy, cw, 60, 'start', 'start', true, c.text2)
    return
  end
  u.sel = math.max(1, math.min(#turns, u.sel or 1))
  local tr = turns[u.sel]
  local line = d.line
  local info = corner.info(line, tr)
  -- En-tête : virage précédent / suivant.
  if widgets.button('##prevT', '‹', px0, cy, 30, 28, 'dark', false, 16) then
    u.sel = (u.sel - 2) % #turns + 1
  end
  if widgets.button('##nextT', '›', px0 + cw - 30, cy, 30, 28, 'dark', false, 16) then
    u.sel = u.sel % #turns + 1
  end
  draw.textBox(
    upper(t('editor.corner.title', { name = tr.name })),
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
  local oinfo = d.origin and d.origin ~= line and corner.info(d.origin, tr) or nil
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
  local modified = d.origin and corner.modified(line.doc, ws.origin.fast, line, tr)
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
  local nMod = 0
  local mods = {}
  for i, tt in ipairs(turns) do
    mods[i] = d.origin and corner.modified(line.doc, ws.origin.fast, line, tt)
    if mods[i] then
      nMod = nMod + 1
    end
  end
  widgets.caption(t('editor.corner.all'), px0, cy, c.text, 10.5)
  draw.textBox(
    t('editor.corner.modCount', { n = nMod }),
    'body',
    10,
    px0 + cw / 2,
    cy - 2,
    cw / 2,
    14,
    'end',
    'center',
    false,
    c.text3
  )
  cy = cy + 18
  local cols = { 40, cw - 40 - 156, 52, 52, 52 }
  local heads = { 'editor.col.n', 'editor.col.radius', 'editor.col.entry', 'editor.col.apex', 'editor.col.brake' }
  local hx = px0
  for k, hk in ipairs(heads) do
    draw.textBox(upper(t(hk)), 'label', 9.5, hx, cy, cols[k], 14, k <= 2 and 'start' or 'end', 'center', false, c.text3)
    hx = hx + cols[k]
  end
  cy = cy + 16
  local listH = y + h - cy - 8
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
      local inf = corner.info(line, tt)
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
      u.tool, u.stroke = TOOL_BY_SHORTCUT[id], nil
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
    drs = #(ws.loaded.drs or {}),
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
  local d = data(ws, u)
  if not d.line then
    draw.textBox(t('editor.noLine'), 'body', 14, x + 24, y + 24, w - 48, 60, 'start', 'start', true, c.text2)
    return
  end
  local focus = app.state().ui.editorFocus
  if focus then
    -- Arrivée depuis le diagnostic (« Corriger à la main ») : virage le plus proche du problème.
    app.state().ui.editorFocus = nil
    if focus.s and focus.line ~= 'pit' then
      local tt = d.line:turnAt(d.turns, focus.s)
      for i, tr in ipairs(d.turns) do
        if tr == tt then
          u.sel = i
        end
      end
      local fx, _, fz = d.line:pointAt(focus.s)
      u.view.cx, u.view.cz = fx, fz
      u.fitted, u.fittedWs = true, ws
    end
  end
  shortcuts(app)
  local bodyH = h - M.FOOTER_H
  if u.mode == 'pits' then
    pits.draw(app, ws, d, u, x, y, w, bodyH, M.LEFT_W, M.RIGHT_W, M.PROFILE_H)
    footer(ws, d, x, y + bodyH, w, M.FOOTER_H)
    return
  end
  leftRail(app, x, y, M.LEFT_W, bodyH)
  local midW = w - M.LEFT_W - M.RIGHT_W
  center(app, ws, d, x + M.LEFT_W, y, midW, bodyH)
  inspector(app, ws, d, x + M.LEFT_W + midW, y, M.RIGHT_W, bodyH)
  footer(ws, d, x, y + bodyH, w, M.FOOTER_H)
end

return M
