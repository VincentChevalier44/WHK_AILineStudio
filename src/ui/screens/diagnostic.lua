-- Écran 02 Diagnostic (PDR §8, maquette « Diagnostic ») : note, voitures de référence, liste des problèmes,
-- carte, avant / après, détail et correction. Rien n'est écrit sur disque : les corrections modifient le document
-- de travail (annulable) ; l'enregistrement est l'étape 04.
local diagnostics = require('src/core/diagnostics')
local draw = require('src/ui/draw')
local fixes = require('src/core/fixes/init')
local i18n = require('src/i18n/init')
local jobs = require('src/core/jobs')
local map2d = require('src/ui/map2d')
local settings = require('src/core/settings')
local theme = require('src/ui/theme')
local log = require('src/core/log')
local trackEdges = require('src/core/track_edges')
local trackPrefs = require('src/core/track_prefs')
local view2d = require('src/core/view2d')
local widgets = require('src/ui/widgets')
local workspace = require('src/core/workspace')
local upper = require('src/i18n/init').upper

local M = {}
local c = theme.c
local t = i18n.t

M.LEFT_W = 380 -- px logiques (maquette)
M.RIGHT_W = 380
M.TITLE_LINES = 3 -- lignes au plus pour le titre du problème (panneau de droite)
M.DETAIL_LINES = 7 -- « Ce qui ne va pas »
M.FIX_LINES = 6 -- « Correction proposée »
M.ACTIONS_H = 18 + 38 + 6 + 34 + 8 + 42 + 30 -- hauteur réservée aux boutons en bas du panneau
M.BEFORE_AFTER_H = 330
M.FOOTER_H = 28
M.ROW_H = 58
M.ROW_GAP = 2
M.WHEEL_STEP = 40
M.PREVIEW_MARGIN_M = 60 -- m autour du passage dans l'avant / après
M.SAFE_MAX_PASSES = 64 -- garde-fou : nombre maximal de corrections sûres enchaînées

local SEV_COLOR = {
  block = c.error,
  grave = c.error,
  review = c.warn,
  advice = c.fast,
  info = c.fast,
}
local FILTERS = { 'all', 'grave', 'review', 'advice' }
local FILTER_OF = { block = 'grave', grave = 'grave', review = 'review', advice = 'advice', info = 'advice' }
local CATS = { 'f1', 'gt3', 'touring' }

M.NOTE_MIN_W = 40 -- unités : largeur minimale de la note du pied de page

-- Mesures affichées dans le tableau Valeur / Avant / Après, par contrôle (au plus 4), avec leur format
-- (paramètres typés, voir i18n.format). Libellés : diag.metric.<nom>.
M.METRICS = {
  D01 = { { 'gap', 'm' } },
  D02 = { { 'mean', 'm' }, { 'max', 'm' }, { 'shift', 'm' }, { 'length', 'm' } },
  D03 = { { 'count', 'int' }, { 'minSeg', 'm' }, { 'maxSeg', 'm' }, { 'length', 'm' } },
  D04 = { { 'angle', 'deg' }, { 'deviation', 'deg' }, { 'count', 'int' } },
  D05 = { { 'beyond', 'm' }, { 'count', 'int' } },
  D06 = { { 'accel', 'mps2' }, { 'limit', 'mps2' }, { 'vFrom', 'kmh' }, { 'vTo', 'kmh' } },
  D07 = { { 'decel', 'mps2' }, { 'limit', 'mps2' }, { 'vFrom', 'kmh' }, { 'vTo', 'kmh' } },
  D08 = { { 'crossings', 'int' } },
  D09 = { { 'gap', 'm' }, {'angle','deg'}, {'height','m'}, {'tolerance','m'} },
  D18 = {{'count','int'}}, D19={{'count','int'}}, D20={{'gap','m'},{'count','int'}},
  D10 = { { 'share', 'pct' }, { 'tightLen', 'm' }, { 'zoneLen', 'm' } },
  D11 = { { 'boxes', 'int' }, { 'starts', 'int' } },
  D12 = { { 'start', 'pct' }, { 'finish', 'pct' }, { 'value', 'pct' } },
  D13 = { { 'vMax', 'kmh' }, { 'limit', 'kmh' } },
  D14 = {},
  D15 = { { 'length', 'm' }, { 'maxWidth', 'm' }, { 'medianWidth', 'm' } },
  D16 = { { 'speed', 'kmh' } },
  D17 = { { 'fileWidth', 'm' }, { 'realWidth', 'm' }, { 'edgeGap', 'm' } },
  D21 = { { 'length', 'm' }, { 'excess', 'm' } },
}

local function ui_(app)
  local st = app.state()
  st.ui.diagnostic = st.ui.diagnostic or { filter = 'all', scroll = 0, view = view2d.new() }
  return st.ui.diagnostic
end

---Document de travail du tracé importé (créé au premier affichage après un import).
---@return workspace.State?
---Enregistre les réglages du tracé courant (dossier de réglages de l'app uniquement). Un échec est journalisé
---et affiché dans le pied de page : il ne touche jamais aux fichiers du circuit.
---@return boolean ok
function M.savePrefs(app, ws)
  local st = app.state()
  local lay = ws.layout or {}
  if not ws.prefs or not st.settings.dir then
    return false
  end
  local ok, err = trackPrefs.save(st.settings.dir, lay.circuit or '', lay.layout or '', ws.prefs)
  ws.prefsError = not ok and tostring(err) or nil
  return ok
end

---Mesure des bords réels sur le modèle physique (PDR §7.1), une fois par tracé chargé, en tâche de fond. Le
---résultat est rangé dans loaded.realEdges, que le contexte du diagnostic transmet à F15 et au calque de l'éditeur.
---@param app table
---@param cur table   -- session.current
function M.startRealEdges(app, cur)
  local loaded, lay = cur.loaded, cur.layout
  local tracksDir = app.state().session.tracksDir
  local initial = app.state().ws
  local fast = loaded.fast or (initial and initial.loaded == loaded and initial.bundle.fast)
  if loaded.realEdges or not fast or not lay or not tracksDir then
    return
  end
  -- Une seule table, complétée sur place à la fin de la mesure : les contextes déjà construits (diagnostic,
  -- éditeur) la voient passer de « en cours » à « prête » sans être refaits.
  local rs = { state = 'loading' }
  loaded.realEdges = rs
  local job = jobs.start('realEdges', function(j)
    local state = trackEdges.forLayout(lay, tracksDir, fast, j)
    if loaded.pit and state.state == 'ready' then
      local pit = require('src/core/geometry').line(loaded.pit, false)
      require('src/core/diagnostics/d13').surfaces(pit, state)
    end
    return state
  end)
  job.onDone = function(j)
    local res = (j.ok and type(j.result) == 'table') and j.result
      or { state = 'error', err = { key = 'diag.common.error', params = { message = tostring(j.error) } } }
    rs.state, rs.result, rs.err = res.state, res.result, res.err
    -- Le diagnostic est refait : l'aperçu de F15 dépend de la mesure.
    local ws = app.state().ws
    if ws and ws.loaded == loaded then
      local re=rs.result
      if re and re.anchors and not re.partial then
        loaded.game=loaded.game or {}
        local game={}
        for k,v in pairs(ws.game) do game[k]=v end
        for key,prefix in pairs({pits='AC_PIT_',starts='AC_START_'}) do
          if not game[key] then
            local points,ids={},{}
            for name in pairs(re.anchors) do
              local id=name:match('^'..prefix..'(%d+)$')
              if id then ids[#ids+1]={n=tonumber(id),name=name} end
            end
            table.sort(ids,function(a,b) return a.n<b.n end)
            for _,id in ipairs(ids) do points[#points+1]=re.anchors[id.name] end
            if #points>0 then
              game[key],loaded.game[key]=points,points
            end
          end
        end
        local row=require('src/core/garage_capacity').row(re.anchors)
        if #row>0 then game.pits=row;loaded.game.pits=row end
        ws.game=game
      end
      ws.resultVersion = -1
    end
    if rs.state == 'ready' then
      log.info('edges.ready', { median = rs.result.median, share = rs.result.share, usable = rs.result.usable })
    else
      local detail = rs.err and rs.err.params and rs.err.params.message
      log.warn('edges.failed', {key=rs.err and rs.err.key,detail=detail})
    end
  end
  app.run(job)
end

function M.workspace(app)
  local st = app.state()
  local cur = st.session.current
  if not cur or not cur.loaded then
    return nil
  end
  if not st.ws or st.ws.layout ~= cur.layout or st.ws.loaded ~= cur.loaded then
    if st.ws then
      local old=ui_(app)
      for _,k in ipairs({'previewJob','job','safeJob'}) do
        if old[k] and not old[k].done then old[k]:cancel() end
      end
      st.ui.editor=nil
      st.ui.verify=nil
      require('src/ui/surface_map').reset()
      require('src/ui/real_view').reset()
    end
    st.ws = workspace.new(cur, settings.cats(st.settings))
    M.startRealEdges(app, cur)
    local lay = cur.layout or {}
    workspace.applyPrefs(st.ws, trackPrefs.load(st.settings.dir, lay.circuit or '', lay.layout or ''))
    local u = ui_(app)
    u.fitted, u.sel, u.preview = false, nil, nil
    u.lastAuto,u.listResult,u.listFixed,u.safeJob,u.job=nil,nil,nil,nil,nil
  end
  return st.ws
end

-- Lance le diagnostic en tâche de fond si le document a changé.
local function ensureAnalysis(app, ws)
  local u = ui_(app)
  if workspace.fresh(ws) or (u.job and not u.job.done) then
    return
  end
  local job = jobs.start('diagnostic', function(j)
    j:report(0.1, 'diag.ui.running')
    return workspace.analyse(ws)
  end)
  job.onDone = function(j)
    if not j.ok then
      u.error = tostring(j.error)
    else
      u.error = nil
    end
  end
  u.job = job
  app.run(job)
end

-- Ligne et position (x, z) d'un problème sur la carte.
local function locate(ctx, p)
  local line = p.where.line == 'pit' and ctx.pit or ctx.fast
  if not line or not p.where.sFrom then
    return nil
  end
  local a, b = p.where.sFrom, p.where.sTo or p.where.sFrom
  local mid = a
  if b >= a then
    mid = (a + b) / 2
  elseif line.closed then
    mid = line:wrapS(a + line:forward(a, b) / 2)
  end
  local x, _, z = line:pointAt(mid)
  return line, x, z
end

local function whereText(p)
  local w = p.where
  if w.sFrom == nil or (w.sFrom == 0 and (w.sTo or 0) == 0) then
    return t('diag.file.' .. p.file)
  end
  if w.line == 'pit' then
    return t('diag.ui.wherePit', { s = w.sFrom })
  end
  if w.turn then
    return t('diag.ui.where', { turn = w.turn, s = w.sFrom })
  end
  return t('diag.ui.whereS', { s = w.sFrom })
end

local function textOf(m)
  if type(m) == 'table' and m.key then
    return t(m.key, m.params)
  end
  return tostring(m or '')
end

-- Problèmes affichés : ouverts (filtrés), puis corrigés et ignorés, numérotés dans l'ordre.
local function entries(ws, filter)
  local out = {}
  local r = ws.result
  if not r then
    return out
  end
  for _, p in ipairs(r.problems) do
    if filter == 'all' or FILTER_OF[p.severity] == filter then
      out[#out + 1] = { p = p, status = 'open' }
    end
  end
  for _, p in ipairs(ws.fixed) do
    if filter == 'all' or FILTER_OF[p.severity] == filter then
      out[#out + 1] = { p = p, status = 'fixed' }
    end
  end
  for _, p in ipairs(r.ignored) do
    if filter == 'all' or FILTER_OF[p.severity] == filter then
      out[#out + 1] = { p = p, status = 'ignored' }
    end
  end
  for i, e in ipairs(out) do
    e.num = i
  end
  return out
end

local function selected(u, list)
  for _, e in ipairs(list) do
    if e.p.uid == u.sel then
      return e
    end
  end
  return list[1]
end

-- Aperçu de la correction du problème sélectionné : bundle corrigé et problème « après » (même contrôle,
-- même passage), mis en cache par version du document.
-- Le problème « après » recouvre-t-il le passage d'origine ? (abscisses dans le sens de marche ; un passage
-- avec sFrom > sTo traverse la ligne de départ)
local function overlaps(p, q, total)
  local function span(w)
    local a, b = w.sFrom or 0, w.sTo or w.sFrom or 0
    if b < a and total then
      b = b + total
    end
    return a, b
  end
  local a1, b1 = span(p.where)
  local a2, b2 = span(q.where)
  for _, shift in ipairs({ 0, total or 0, -(total or 0) }) do
    if a2 + shift <= b1 + 1 and b2 + shift >= a1 - 1 then
      return true
    end
  end
  return false
end

-- Calcul de l'aperçu (dans une tâche) : bundle corrigé et problème « après » (même contrôle, même passage).
local function computePreview(ws, p)
  local pv = {}
  -- Contexte de la dernière analyse seulement s'il est à jour : sinon (correction appliquée, analyse pas encore
  -- refaite) il décrit l'ancien document, et ses bords défairaient la correction précédente.
  local ctx = workspace.fresh(ws) and ws.result.ctx or workspace.context(ws)
  local nb, diff = fixes.apply(p, ws.bundle, ctx, 1)
  if not nb then
    pv.error = diff
    return pv
  end
  pv.bundle, pv.diff = nb, diff
  local actx = diagnostics.context(nb,ws.loaded,{origin=ws.origin,originLines=ws.originLines,
    cats=ws.cats,game=ws.game,calib=ws.prefs and ws.prefs.calib})
  pv.ctx = actx
  local after = diagnostics.run(nb, actx, nil, { p.id })
  pv.after = false
  local line = p.where.line == 'pit' and actx.pit or actx.fast
  for _, q in ipairs(after.problems) do
    if q.uid == p.uid or (q.file == p.file and overlaps(p, q, line and line.total)) then
      pv.after = q
      break
    end
  end
  return pv
end

-- Aperçu de la correction du problème sélectionné, calculé en tâche de fond et mis en cache par version du
-- document (aucune correction n'est exécutée pendant le dessin).
local function preview(app, ws, u, e)
  local p = e.p
  local key = p.uid .. '#' .. ws.version
  if u.preview and u.preview.key == key and u.preview.result==ws.result then
    return u.preview
  end
  local pv = { key = key, result=ws.result }
  u.preview = pv
  if not workspace.fresh(ws) or e.status ~= 'open' or not p.fixId or not fixes.available(p) then
    return pv
  end
  pv.pending = true
  if u.previewJob and not u.previewJob.done then
    u.previewJob:cancel()
  end
  local version = ws.version
  local job = jobs.start('preview', function()
    return computePreview(ws, p)
  end)
  job.onDone = function(j)
    if u.preview ~= pv or ws.version ~= version then
      return
    end
    if j.ok then
      for k, v in pairs(j.result) do
        pv[k] = v
      end
    else
      pv.error = { key = 'diag.common.error', params = { message = tostring(j.error) } }
    end
    pv.pending = false
  end
  u.previewJob = job
  app.run(job)
  return pv
end

---Applique la correction d'un problème au document de travail (commande annulable).
function M.applyFix(app, ws, p, pv)
  local nb, diff
  if ws.readOnly or app.state().ws~=ws or not workspace.fresh(ws) then return false end
  if pv and pv.bundle and pv.result==ws.result and pv.key == p.uid .. '#' .. ws.version then
    nb, diff = pv.bundle, pv.diff
  else
    local ctx = workspace.fresh(ws) and ws.result.ctx or workspace.context(ws)
    nb, diff = fixes.apply(p, ws.bundle, ctx, 1)
  end
  if not nb then
    app.dialog({
      title = t('diag.ui.applyFailed'),
      body = textOf(diff),
      color = c.error,
      buttons = { { label = t('common.ok') } },
    })
    return false
  end
  local title = t(p.title.key, p.title.params)
  if workspace.commit(ws, { key = 'diag.ui.cmdFix', params = { title = title } }, nb) then
    workspace.markFixed(ws, p)
  end
  return true
end

---Applique toutes les corrections sûres disponibles, en une seule commande annulable (tâche de fond).
function M.applySafe(app, ws)
  local u = ui_(app)
  if ws.readOnly or not workspace.fresh(ws) or (ws.result.failed and #ws.result.failed>0)
    or (u.safeJob and not u.safeJob.done) then
    return
  end
  local start,revision,version=ws.bundle,ws.analysisRevision,ws.version
  local job = jobs.start('safeFixes', function(j)
    local tried, done, bundle = {}, {}, start
    for pass = 1, M.SAFE_MAX_PASSES do
      j:report(math.min(0.95, pass / 12), 'diag.ui.safeRunning', { n = #done })
      if ws.version~=version or ws.analysisRevision~=revision or app.state().ws~=ws then break end
      local current=pass==1 and workspace.fresh(ws) and ws.result
      local ctx=current and current.ctx or diagnostics.context(bundle,ws.loaded,
        {origin=ws.origin,originLines=ws.originLines,cats=ws.cats,game=ws.game,calib=ws.prefs and ws.prefs.calib})
      local r=current or diagnostics.run(bundle,ctx,ws.ignored)
      if r.failed and #r.failed>0 then error(t('studio.incomplete')..' · '..table.concat(r.failed,', '),0) end
      local nextP
      for _,p in ipairs(r.problems) do
        if p.safe and not tried[p.uid] and fixes.available(p) then nextP=p;break end
      end
      if not nextP then break end
      if nextP.fixId=='F06' then
        local group={}
        for _,p in ipairs(r.problems) do
          if p.safe and p.fixId=='F06' and not tried[p.uid] then
            group[#group+1]=p;tried[p.uid]=true
          end
        end
        local nb,_,changed=fixes.get('F06').batch(bundle,group,ctx,1)
        if nb then
          bundle=nb
          for _,p in ipairs(changed) do done[#done+1]=p end
        end
      else
        tried[nextP.uid]=true
        local nb=fixes.apply(nextP,bundle,ctx,1)
        if nb then bundle=nb;done[#done+1]=nextP end
      end
    end
    return { bundle = bundle, done = done }
  end)
  job.onDone = function(j)
    if not j.ok then
      app.dialog({
        title = t('diag.ui.applyFailed'),
        body = tostring(j.error),
        color = c.error,
        buttons = { { label = t('common.ok') } },
      })
      return
    end
    -- Le document n'a pas changé pendant la tâche : sinon on n'écrase rien.
    if ws.bundle ~= start or ws.version~=version or ws.analysisRevision~=revision
      or app.state().ws~=ws or ws.readOnly then
      return
    end
    local res = j.result
    u.lastAuto=ws.version
    if #res.done > 0 and workspace.commit(ws, { key = 'diag.ui.cmdSafe', params = { n = #res.done } }, res.bundle) then
      u.lastAuto=ws.version
      for _, p in ipairs(res.done) do
        workspace.markFixed(ws, p)
      end
    end
  end
  u.safeJob = job
  app.run(job)
end

-- Anneau de la note.
local function scoreRing(x, y, size, score, color)
  local r = size / 2
  local cx, cy = x + r, y + r
  draw.circle(cx, cy, r, c.line2)
  if score and score > 0 then
    draw.arc(cx, cy, r - 3, -math.pi / 2, -math.pi / 2 + 2 * math.pi * score / 100, color, 6)
  end
  draw.circle(cx, cy, r - 6, c.bgField)
  draw.textBox(score and tostring(score) or '—', 'display', 20, x, y, size, size, 'center', 'center', false, c.text)
end

local function left(app, ws, list, x, y, w, h)
  local u = ui_(app)
  draw.rect(x, y, w, h, c.bgPanel)
  draw.rect(x + w - 1, y, 1, h, c.line)
  local px0, cw = x + 20, w - 40
  local r = ws.result
  local cy = y + 18
  local open = r and #r.problems or 0
  local score = r and r.score or 0
  local col = score >= 90 and c.ok or (score >= 70 and c.warn or c.error)
  local complete = r and (not r.failed or #r.failed==0)
  scoreRing(px0, cy, 58, complete and score, complete and col or c.line2)
  local tx = px0 + 74
  draw.textBox(upper(t('diag.ui.quality'))..(r and ('  %d/%d'):format(r.checked or 0,#diagnostics.IDS)
    or ''), 'label', 10, tx, cy + 2, cw - 74, 14, 'start', 'center', false, c.text3)
  local title, hint
  if not r then
    title, hint = t('diag.ui.analysing'), t('diag.ui.analysingHint')
  elseif r.failed and #r.failed>0 then
    title,hint=t('studio.incomplete'),table.concat(r.failed,', ')
  elseif open == 0 then
    title, hint = t('diag.ui.healthy'), t('diag.ui.healthyHint')
  else
    title = open == 1 and t('diag.ui.problems1') or t('diag.ui.problems', { n = open })
    hint = t('diag.ui.problemsHint')
  end
  draw.textBox(upper(title), 'cond', 16, tx, cy + 18, cw - 74, 18, 'start', 'center', false, r and col or c.text2)
  draw.textBox(hint, 'body', 12, tx, cy + 38, cw - 74, 18, 'start', 'center', false, c.text2)
  cy = cy + 78
  -- Voitures de référence.
  widgets.caption(t('diag.ui.refCars'), px0, cy, c.text3, 10)
  cy = cy + 18
  local bw = (cw - 6) / 3
  for i, cat in ipairs(CATS) do
    local bx = px0 + (i - 1) * (bw + 3)
    local on = ws.cats[cat] == true
    local clicked, hovered = draw.hit('##cat' .. cat, bx, cy, bw, 30)
    draw.rect(bx, cy, bw, 30, on and c.bgSelected or (hovered and c.bgHover or c.bgWindow))
    draw.frame(bx, cy, bw, 30, on and c.accent or c.line2)
    draw.textBox(
      upper(t('diag.cat.' .. cat)),
      'cond',
      11.5,
      bx,
      cy,
      bw,
      30,
      'center',
      'center',
      false,
      on and c.accentText or c.text2b
    )
    if clicked then
      workspace.setCat(ws, cat, not on)
      settings.setCats(app.state().settings, ws.cats)
    end
  end
  cy = cy + 40
  -- Filtres par gravité.
  local fw = (cw - 9) / 4
  for i, f in ipairs(FILTERS) do
    local bx = px0 + (i - 1) * (fw + 3)
    local on = u.filter == f
    local clicked, hovered = draw.hit('##flt' .. f, bx, cy, fw, 28)
    if on then
      draw.vgradient(bx, cy, fw, 28, c.accentTop, c.accentBottom)
    else
      draw.rect(bx, cy, fw, 28, hovered and c.line2 or c.bgButton)
    end
    draw.textBox(
      upper(t('diag.ui.filter.' .. f)),
      'cond',
      11,
      bx,
      cy,
      fw,
      28,
      'center',
      'center',
      false,
      on and c.onAccent or c.textButton
    )
    if clicked then
      u.filter, u.scroll = f, 0
    end
  end
  cy = cy + 38
  -- Liste.
  local bottomH = 104
  local listH = y + h - bottomH - cy - 28
  local step = M.ROW_H + M.ROW_GAP
  local total = #list * step
  if draw.hovered(px0, cy, cw, listH) and not draw.inert then
    u.scroll = u.scroll - ui.mouseWheel() * M.WHEEL_STEP
  end
  u.scroll = math.max(0, math.min(math.max(0, total - listH), u.scroll))
  if r and #list == 0 then
    draw.textBox(t('diag.ui.empty'), 'body', 13, px0, cy, cw, 40, 'start', 'start', true, c.text2)
  end
  draw.clip(px0, cy, cw, listH)
  local first = math.floor(u.scroll / step) + 1
  local last = math.min(#list, first + math.ceil(listH / step) + 1)
  local cur = selected(u, list)
  for i = first, last do
    local e = list[i]
    local p = e.p
    local ry = cy + (i - 1) * step - u.scroll
    local top, bot = math.max(cy, ry), math.min(ry + M.ROW_H, cy + listH)
    local clicked, hovered = draw.hit('##p' .. p.uid, px0, top, cw, math.max(1, bot - top))
    if clicked then
      u.sel = p.uid
    end
    local on = cur == e
    draw.rect(px0, ry, cw, M.ROW_H, on and c.bgSelected or (hovered and c.bgHover or c.bgWindow))
    if on then
      draw.rect(px0, ry, 3, M.ROW_H, c.accent)
    end
    local dot = e.status == 'fixed' and c.ok or (e.status == 'ignored' and c.line2 or SEV_COLOR[p.severity])
    draw.circle(px0 + 24, ry + M.ROW_H / 2, 12, dot)
    local mark = e.status == 'fixed' and '✓' or tostring(e.num)
    draw.textBox(mark, 'cond', 13, px0 + 12, ry, 24, M.ROW_H, 'center', 'center', false, c.bgWindow)
    local fg = e.status == 'open' and c.text or c.text2b
    local textW = cw - 46 - 78
    draw.textBox(textOf(p.title), 'bodySemi', 13.5, px0 + 46, ry + 11, textW, 18, 'start', 'center', false, fg)
    draw.textBox(whereText(p), 'body', 11.5, px0 + 46, ry + 31, textW, 16, 'start', 'center', false, c.text2b)
    local stText, stCol
    if e.status == 'fixed' then
      stText, stCol = t('diag.ui.st.fixed'), c.ok
    elseif e.status == 'ignored' then
      stText, stCol = t('diag.ui.st.ignored'), c.text3
    elseif p.severity == 'info' or p.severity == 'block' or not p.fixId then
      stText, stCol = t('diag.sev.' .. p.severity), c.text2
    elseif p.safe then
      stText, stCol = t('diag.ui.st.safe'), c.text2
    else
      stText, stCol = t('diag.ui.st.validate'), c.warnText
    end
    draw.textBox(upper(stText), 'label', 10, px0 + cw - 84, ry, 74, M.ROW_H, 'end', 'center', false, stCol)
  end
  draw.unclip()
  -- Contrôles non évalués (donnée manquante, contrôle en erreur) : jamais passés sous silence.
  local by = y + h - bottomH + 12
  if r and #r.skipped > 0 then
    local n = #r.skipped
    local txt = n == 1 and t('diag.ui.skipped1') or t('diag.ui.skipped', { n = n })
    local clicked, hovered = draw.hit('##skipped', px0, by - 30, cw, 28)
    draw.textBox(txt, 'body', 11.5, px0, by - 26, cw, 20, 'start', 'center', false, hovered and c.text or c.text2b)
    if clicked then
      local lines = {}
      for _, sk in ipairs(r.skipped) do
        lines[#lines + 1] = sk.id .. ' — ' .. textOf(sk.reason)
      end
      app.dialog({
        title = t('diag.ui.skippedTitle'),
        body = table.concat(lines, '\n'),
        buttons = { { label = t('common.ok') } },
      })
    end
  end
  local busy = u.safeJob and not u.safeJob.done
  local auto = complete and u.safeCount>0 and not ws.readOnly and u.lastAuto~=ws.version
  local review = not auto and complete and not ws.readOnly and workspace.dirty(ws)
  local label = busy and t('diag.ui.safeRunning',{n=u.safeJob.label and u.safeJob.label.params
    and u.safeJob.label.params.n or 0})
    or auto and t('diag.ui.applySafe',{n=u.safeCount})
    or t(review and 'diag.ui.review' or 'diag.ui.manual')
  if widgets.button('##safe',upper(label),px0,by,cw,42,'gold',busy or not workspace.fresh(ws),13) then
    if auto then M.applySafe(app,ws) else app.go(review and 'verify' or 'editor') end
  end
  local note = auto and 'diag.ui.safeNote' or review and 'diag.ui.reviewNote' or 'diag.ui.safeNone'
  draw.textBox(t(note),'body',11.5,px0,by+48,cw,36,'start','start',true,c.text2b)
  return cur
end

-- Fenêtre monde d'un passage (pour l'avant / après).
local function passageBounds(line, p)
  if not line or not p.where.sFrom then
    return nil
  end
  local a, b = p.where.sFrom, p.where.sTo or p.where.sFrom
  local m = M.PREVIEW_MARGIN_M
  local idx
  if line.closed then
    idx = line:indicesBetween(line:wrapS(a - m), line:wrapS(b + m))
  else
    idx = line:indicesBetween(math.max(0, a - m), math.min(line.total, b + m))
  end
  if #idx < 2 then
    return nil
  end
  local pts = line.doc.points
  local bx = { math.huge, math.huge, -math.huge, -math.huge }
  for _, i in ipairs(idx) do
    local q = pts[i]
    bx[1], bx[2] = math.min(bx[1], q.x), math.min(bx[2], q.z)
    bx[3], bx[4] = math.max(bx[3], q.x), math.max(bx[4], q.z)
  end
  -- Au moins 40 m de côté : un passage très court reste lisible.
  local cx, cz = (bx[1] + bx[3]) / 2, (bx[2] + bx[4]) / 2
  local half = math.max(20, (bx[3] - bx[1]) / 2, (bx[4] - bx[2]) / 2)
  return { cx - half, cz - half, cx + half, cz + half }
end

-- Écart minimal entre deux sommets dessinés dans les petites vues avant/après (unités logiques) : deux fois moins
-- de sommets que la carte principale, sans différence visible à cette taille.
M.PREVIEW_DECIMATE = 3

local function beforeAfter(app, ws, e, pv, x, y, w, h)
  local u = ui_(app)
  draw.rect(x, y, w, h, c.bgPanel)
  draw.rect(x, y, w, 1, c.line)
  local px0 = x + 16
  draw.textBox(upper(t('diag.ui.beforeAfter')), 'label', 11, px0, y + 10, w / 2, 18, 'start', 'center', false, c.text)
  if not e then
    return
  end
  draw.textBox(whereText(e.p), 'label', 11, x + w / 2, y + 10, w / 2 - 16, 18, 'end', 'center', false, c.text3)
  local ctx = ws.result and ws.result.ctx
  local key = e.p.where.line == 'pit' and 'pit' or 'fast'
  local line = ctx and ctx[key]
  local bounds = passageBounds(line, e.p)
  local gap = 10
  local pw = (w - 32 - gap) / 2
  local ph = h - 40 - 34
  local py = y + 36
  if not bounds then
    draw.textBox(t('diag.ui.noSketch'), 'body', 12.5, px0, py, w - 32, ph, 'center', 'center', true, c.text2)
    return
  end
  u.vBefore = u.vBefore or view2d.new()
  u.vAfter = u.vAfter or view2d.new()
  u.vBefore.decimate, u.vAfter.decimate = M.PREVIEW_DECIMATE, M.PREVIEW_DECIMATE
  local after = pv.bundle and pv.ctx and pv.ctx[key] or nil
  -- Vues zoomables et déplaçables (molette, glisser, double-clic : recadrer), liées l'une à l'autre ; recadrées sur
  -- le passage quand il change ou que le panneau change de taille.
  local fitKey = ('%s|%s|%.0f|%.0f|%.3f|%.3f|%.3f|%.3f'):format(
    tostring(e.p),
    key,
    pw,
    ph,
    bounds[1],
    bounds[2],
    bounds[3],
    bounds[4]
  )
  local function fitBoth()
    u.vBefore:fit(bounds, 10)
    u.vAfter:fit(bounds, 10)
  end
  for side = 1, 2 do
    local v = side == 1 and u.vBefore or u.vAfter
    v:frame(px0 + (side - 1) * (pw + gap), py, pw, ph)
  end
  if u.baKey ~= fitKey then
    u.baKey = fitKey
    fitBoth()
  end
  local snap = { u.vBefore.cx, u.vBefore.cz, u.vBefore.k }
  map2d.interact('##baBefore', u.vBefore, fitBoth)
  map2d.interact('##baAfter', u.vAfter, fitBoth)
  local vb, va = u.vBefore, u.vAfter
  if vb.cx ~= snap[1] or vb.cz ~= snap[2] or vb.k ~= snap[3] then
    va.cx, va.cz, va.k = vb.cx, vb.cz, vb.k
  else
    vb.cx, vb.cz, vb.k = va.cx, va.cz, va.k
  end
  for side = 1, 2 do
    local v = side == 1 and u.vBefore or u.vAfter
    local vx = px0 + (side - 1) * (pw + gap)
    local L = { edges = key == 'fast' and ctx.edges ~= nil }
    if settings.get(app.state().settings,'diagnosticSurface') and ctx.realEdges and ctx.realEdges.state=='ready'
        and (side==1 or after) then L.cachedSurface=ctx.realEdges.result end
    if key == 'fast' then
      L.fast = side == 1 and line or (after or nil)
      L.edges = L.edges and L.fast ~= nil
    else
      L.pit = side == 1 and line or after
      L.fast = ctx.fast
    end
    if side == 2 and after then
      L.ghost = line
    end
    map2d.draw(v, L)
    if side == 2 and not after then
      local msg = pv.error and textOf(pv.error)
        or (e.status ~= 'open' and t('diag.ui.noPreviewDone') or t('diag.ui.noFixNeeded'))
      if e.p.fixId and not pv.error and e.status == 'open' then
        msg = t('diag.ui.fixUnavailable')
      end
      if pv.pending then
        msg = t('diag.ui.previewRunning')
      end
      draw.rect(vx, py, pw, ph, c.shade)
      draw.textBox(msg, 'body', 12.5, vx + 16, py, pw - 32, ph, 'center', 'center', true, c.text2)
    end
    local cap = side == 1 and t('diag.ui.before') or t('diag.ui.after')
    draw.textBox(
      upper(cap),
      'label',
      10.5,
      vx,
      py + ph + 8,
      pw,
      18,
      'start',
      'center',
      false,
      side == 1 and c.errorText or c.accentText
    )
  end
end

-- Lignes du tableau Valeur / Avant / Après. after : problème encore présent après la correction (valeurs),
-- false : problème résolu (« — »), nil : pas d'aperçu.
local function metricRows(p, after)
  local rows = {}
  for _, m in ipairs(M.METRICS[p.id] or {}) do
    local name, fmt = m[1], m[2]
    local v = p.metrics and p.metrics[name]
    if type(v) == 'number' then
      local b
      if after == false then
        b = '—'
      elseif after then
        local w = after.metrics and after.metrics[name]
        b = type(w) == 'number' and i18n.format(w, fmt) or '—'
      end
      rows[#rows + 1] = { t('diag.metric.' .. name), i18n.format(v, fmt), b }
    end
  end
  return rows
end

local function right(app, ws, e, pv, x, y, w, h)
  local u = ui_(app)
  draw.rect(x, y, w, h, c.bgPanel)
  draw.rect(x, y, 1, h, c.line)
  local px0, cw = x + 20, w - 40
  local cy = y + 18
  if not e then
    draw.textBox(t('diag.ui.nothingSelected'), 'body', 13, px0, cy, cw, 60, 'start', 'start', true, c.text2)
  else
    local p = e.p
    local dot = e.status == 'fixed' and c.ok or SEV_COLOR[p.severity]
    draw.circle(px0 + 15, cy + 15, 15, dot)
    draw.textBox(
      e.status == 'fixed' and '✓' or tostring(e.num),
      'cond',
      16,
      px0,
      cy,
      30,
      30,
      'center',
      'center',
      false,
      c.bgWindow
    )
    draw.textBox(
      upper(t('diag.sev.' .. p.severity)),
      'label',
      11,
      px0 + 40,
      cy,
      cw / 2,
      30,
      'start',
      'center',
      false,
      dot
    )
    draw.textBox(whereText(p), 'label', 10.5, px0 + cw / 2, cy, cw / 2, 30, 'end', 'center', false, c.text3)
    cy = cy + 42
    -- Hauteurs mesurées : titre, détail et correction ne sont plus rognés (essais en jeu).
    local title = upper(textOf(p.title))
    local th = draw.wrapHeight(title, 'title', 21, cw, M.TITLE_LINES)
    draw.textBox(title, 'title', 21, px0, cy, cw, th, 'start', 'start', true, c.text)
    cy = cy + th + 8
    widgets.caption(t('diag.ui.what'), px0, cy, c.text3, 10)
    cy = cy + 16
    local detail = p.detail and textOf(p.detail) or ''
    local dh = draw.wrapHeight(detail, 'body', 13.5, cw, M.DETAIL_LINES)
    draw.textBox(detail, 'body', 13.5, px0, cy, cw, dh, 'start', 'start', true, c.text)
    cy = cy + dh + 10
    widgets.caption(t('diag.ui.fix'), px0, cy, c.accentText, 10)
    cy = cy + 16
    local fixText
    if not p.fixId then
      -- Contrôle sans correction : raison propre au contrôle quand elle existe (D11 : boxes du modèle 3D).
      local own = 'diag.' .. p.id .. '.noFix'
      fixText = t(own)
      if fixText == own then
        fixText = t('diag.ui.noFixNeeded')
      end
    elseif fixes.available(p) then
      fixText = t('fix.' .. p.fixId .. '.desc')
    else
      fixText = t('diag.ui.fixUnavailable')
    end
    local fh = draw.wrapHeight(fixText, 'body', 13.5, cw, M.FIX_LINES)
    draw.textBox(fixText, 'body', 13.5, px0, cy, cw, fh, 'start', 'start', true, c.text)
    cy = cy + fh + 10
    -- Tableau des valeurs (problème corrigé : « — » ; sans aperçu : vide).
    -- « a and false or b » rend toujours b : problème corrigé ou résolu par l'aperçu = false (« — »).
    local after
    if e.status == 'fixed' then
      after = false
    elseif pv.bundle then
      after = pv.after
    end
    local rows = metricRows(p, after)
    local tableBottom = y + h - M.ACTIONS_H - 8
    local fitRows = math.max(0, math.floor((tableBottom - cy - 18) / 32))
    if #rows > 0 and fitRows > 0 then
      draw.textBox(
        upper(t('diag.ui.value')),
        'label',
        9.5,
        px0 + 10,
        cy,
        cw - 170,
        14,
        'start',
        'center',
        false,
        c.text3
      )
      draw.textBox(
        upper(t('diag.ui.before')),
        'label',
        9.5,
        px0 + cw - 160,
        cy,
        72,
        14,
        'end',
        'center',
        false,
        c.text3
      )
      draw.textBox(
        upper(t('diag.ui.afterShort')),
        'label',
        9.5,
        px0 + cw - 82,
        cy,
        72,
        14,
        'end',
        'center',
        false,
        c.accentText
      )
      cy = cy + 18
      for i = 1, math.min(#rows, 4, fitRows) do
        local r = rows[i]
        draw.rect(px0, cy, cw, 30, c.bgWindow)
        draw.textBox(r[1], 'body', 12.5, px0 + 10, cy, cw - 180, 30, 'start', 'center', false, c.textButton)
        draw.textBox(r[2], 'monoSemi', 12.5, px0 + cw - 160, cy, 72, 30, 'end', 'center', false, c.errorText)
        draw.textBox(r[3] or '', 'monoSemi', 12.5, px0 + cw - 82, cy, 72, 30, 'end', 'center', false, c.text)
        cy = cy + 32
      end
    end
  end
  -- Actions (bas de colonne).
  local by = y + h - M.ACTIONS_H
  if e then
    local p = e.p
    local files = pv.diff and pv.diff.files
    widgets.caption(t('diag.ui.fileChanged'), px0, by, c.text3, 10)
    local ftxt = files and #files > 0 and table.concat(files, ' · ') or t('diag.ui.noFile')
    draw.textBox(ftxt, 'mono', 11.5, px0 + cw / 3, by - 2, cw * 2 / 3, 16, 'end', 'center', false, c.text)
    local ay = by + 22
    local canApply = e.status == 'open' and pv.bundle ~= nil and not ws.readOnly
    local label = e.status == 'fixed' and t('diag.ui.st.fixed')
      or (not p.fixId and t('diag.ui.noAutoFix'))
      or (p.id == 'D06' and t('fix.F06.auto') or t('diag.ui.apply'))
    if p.id == 'D11' then
      local st = app.state()
      if widgets.button('##fixMissingPits', upper(t('diag.D11.autoFix')), px0, ay, cw, 42, 'green',
          not st.screens.verify or ws.readOnly or e.status~='open',12) then
        st.screens.verify.prepareBoxes(app)
      end
    elseif widgets.button('##apply', upper(label), px0, ay, cw, 42, 'green', not canApply, 14) then
      M.applyFix(app, ws, p, pv)
    end
    local hw = (cw - 6) / 2
    local ry = ay + 42 + 8
    local hasEditor = app.state().screens.editor ~= nil
    if widgets.button('##hand', upper(t('diag.ui.byHand')), px0, ry, hw, 34, 'dark', not hasEditor, 12) then
      app.state().ui.editorFocus = { line = p.where.line, s = p.where.sFrom, id=p.id }
      app.go('editor')
    end
    local ign = e.status == 'ignored'
    local ilabel = ign and t('diag.ui.unignore') or t('diag.ui.ignore')
    if widgets.button('##ign', upper(ilabel), px0 + hw + 6, ry, hw, 34, 'amber', e.status == 'fixed', 12) then
      workspace.ignore(ws, p.uid, not ign)
      M.savePrefs(app, ws)
      u.sel = p.uid
    end
  end
  local gy = y + h - 18 - 38
  local hasEditor = app.state().screens.editor ~= nil
  if widgets.button('##edit', upper(t('diag.ui.goEdit')), px0, gy, cw, 38, 'gold', not hasEditor, 13) then
    app.go('editor')
  end
end

local function center(app, ws, list, cur, pv, x, y, w, h)
  local u = ui_(app)
  local store=app.state().settings
  local surface=settings.get(store,'diagnosticSurface')
  local hasSurface=ws.loaded.realEdges and ws.loaded.realEdges.state=='ready'
  draw.rect(x,y,w,31,c.bgPanel)
  if widgets.toggle('##diagSurface',surface,x+10,y+6,false) then
    surface=not surface
    settings.set(store,'diagnosticSurface',surface)
  end
  local label=t('editor.layer.surface')
  if surface and not hasSurface then
    label=label..' · '..t(ws.loaded.realEdges and ws.loaded.realEdges.state=='error'
      and 'editor.layer.surfaceNone' or 'editor.layer.surfaceLoading')
  end
  draw.textBox(label,'body',12,x+52,y+3,w-60,24,'start','center',false,surface and c.text or c.text3)
  local mapH=h-u.previewH-12
  local mapY=y+31
  local v = u.view
  v:frame(x+8,mapY+6,w-16,mapH-43)
  local r = ws.result
  local ctx = r and r.ctx
  local function fit()
    local b = view2d.bounds(ctx and ctx.fast)
    b = view2d.bounds(ctx and ctx.pit, b)
    if b then
      v:fit(b, 24)
    end
  end
  if ctx and (not u.fitted or u.fitW~=v.w or u.fitH~=v.h) then
    u.fitW,u.fitH=v.w,v.h
    fit()
    u.fitted = true
  end
  if not ctx then
    draw.rect(v.x, v.y, v.w, v.h, c.bgField)
    local msg = u.error and t('common.crash', { message = u.error }) or t('diag.ui.analysing')
    draw.textBox(msg, 'body', 13, v.x, v.y, v.w, v.h, 'center', 'center', true, u.error and c.errorText or c.text2)
  else
    local markers = {}
    for _, e in ipairs(list) do
      local _, mx, mz = locate(ctx, e.p)
      if mx then
        local col = e.status == 'fixed' and c.ok or (e.status == 'ignored' and c.marker or SEV_COLOR[e.p.severity])
        markers[#markers + 1] = {
          x = mx,
          z = mz,
          num = e.status == 'fixed' and '✓' or e.num,
          color = col,
          selected = e == cur,
          id = e.p.uid,
          tip = textOf(e.p.title),
        }
      end
    end
    -- Le repère choisi est dessiné en dernier (au-dessus des autres).
    table.sort(markers, function(a, b)
      return (a.selected and 1 or 0) < (b.selected and 1 or 0)
    end)
    local hl = cur
      and cur.p.where.sFrom
      and { sFrom = cur.p.where.sFrom, sTo = cur.p.where.sTo or cur.p.where.sFrom, line = cur.p.where.line }
    local L = {
      fast = ctx.fast,
      pit = ctx.pit,
      speed = true,
      edges = false,
      drs = ctx.drs,
      surfaces=surface and ctx.realEdges and ctx.realEdges.state=='ready' and ctx.realEdges.result or nil,
      highlight = hl,
      markers = markers,
    }
    map2d.draw(v, L)
    local m = map2d.interact('##map', v, fit)
    if m then
      u.sel = m.id
    end
    -- Légende.
    local lx, ly = v.x + 12, v.y + v.h - 26
    local items = {
      { c.error, t('diag.sev.grave') },
      { c.warn, t('diag.sev.review') },
      { c.fast, t('diag.sev.advice') },
      { c.ok, t('diag.ui.st.fixed') },
    }
    for _, it in ipairs(items) do
      if lx+draw.measure(it[2],'body',11)+22>v.x+v.w-(v.w>490 and 178 or 8) then break end
      draw.circle(lx + 5, ly + 7, 5, it[1])
      draw.text(it[2], 'body', 11, lx + 14, ly, c.text2)
      lx = lx + 24 + draw.measure(it[2], 'body', 11)
    end
    if v.w>490 then map2d.speedLegend(v.x+v.w-172,v.y+v.h-30,160) end
    map2d.lineLegend(L, v.x + 6, v.y + v.h - 32, v.w - 12)
  end
  beforeAfter(app,ws,cur,pv,x,y+mapH+12,w,u.previewH)
  require('src/ui/splitter').handle(u,store,'diagnosticPreviewH',x,y+mapH,w,12,'y',u.previewH,150,h-240)
end

local function footer(app, ws, x, y, w, h)
  draw.rect(x, y, w, h, c.bgHeader)
  draw.rect(x, y, w, 1, c.line)
  local ctx = ws.result and ws.result.ctx
  draw.circle(x + 20, y + h / 2, 3.5, ctx and c.ok or c.warn)
  local game = ws.game or {}
  local boxes = game.pits and #game.pits or (ws.layout.ui and ws.layout.ui.pitboxes) or 0
  local txt = t('diag.ui.footer', {
    points = ctx and ctx.fast and ctx.fast.n or 0,
    drs = #(ctx and ctx.drs or ws.loaded.drs or {}),
    boxes = boxes,
    layout = ws.layout.name or '',
  })
  draw.textBox(txt, 'mono', 10.5, x + 32, y, w * 0.6, h, 'start', 'center', false, c.text2b)
  if widgets.button('##rebuild',t('rebuild.title'),x+w-346,y+2,152,h-4,'gold',false,11) then
    app.state().ui.rebuild=true;app.go('editor')
  end
  if widgets.button('##cfg',t('audit.config'),x+w-188,y+2,178,h-4,'dark',not ws.layout.dir,11) then
    local job=jobs.start('layoutAudit',function()
      return require('src/core/layout_audit').inventory(ws.layout,ws.loaded)
    end)
    job.onDone=function(j)
      if app.state().ws~=ws then return end
      local rows=j.ok and j.result or {}
      local function page(offset)
        local body={t('audit.legend')}
        for k=offset,math.min(offset+11,#rows),2 do
          body[#body+1]=rows[k]..'      '..(rows[k+1] or '')
        end
        body[#body+1]=t('audit.speed')..'  '..tostring(game.pitSpeedKmh or ws.loaded.pitSpeedKmh
          or 80)..' km/h · '..((game.pitSpeedKnown or ws.loaded.pitSpeedKnown) and (game.localPitLimit
            and t('pits.local') or 'CSP') or t('audit.default'))
        if game.pitLimiterForced~=nil then
          body[#body+1]=t(game.pitLimiterForced and 'audit.forced' or 'audit.free')
        end
        body[#body+1]=t('audit.boxes')..'  '..(game.pits and #game.pits
          or '—')..' / '..(game.starts and #game.starts or '—')
        local buttons={{label=t('common.ok')}}
        if offset>1 then buttons[#buttons+1]={label='‹',action=function() page(offset-12) end} end
        if offset+12<=#rows then buttons[#buttons+1]={label='›',style='gold',action=function() page(offset+12) end} end
        app.dialog({width=690,title=t('audit.config')..('  %d/%d'):format(math.ceil(offset/12),
          math.max(1,math.ceil(#rows/12))),
          body=j.ok and table.concat(body,'\n') or tostring(j.error),buttons=buttons})
      end
      page(1)
    end
    app.run(job)
  end
  local note = ws.readOnly and t('diag.ui.readOnly') or t('diag.ui.footer2')
  -- Entre le texte de gauche et le bouton « Reconstruction » (x + w − 346), sans les chevaucher.
  -- Place trop étroite (fenêtre minimale, long nom de tracé) : note omise plutôt que dessinée par-dessus.
  local noteX = x + 32 + math.min(w * 0.6, (draw.measure(txt, 'mono', 10.5))) + 16
  local noteW = x + w - 354 - noteX
  if noteW >= M.NOTE_MIN_W then
    draw.textBox(note, 'body', 11, noteX, y, noteW, h, 'end', 'center', false,
      ws.readOnly and c.warnText or c.text3)
  end
end

---Dessine l'écran.
function M.draw(app, x, y, w, h)
  local ws = M.workspace(app)
  if not ws then
    draw.textBox(t('diag.ui.noImport'), 'body', 14, x + 24, y + 24, w - 48, 60, 'start', 'start', true, c.text2)
    return
  end
  ensureAnalysis(app, ws)
  local u = ui_(app)
  local bodyH = h - M.FOOTER_H
  if u.listResult~=ws.result or u.listFilter~=u.filter or u.listFixed~=ws.fixed or u.fixedN~=#ws.fixed then
    u.listResult,u.listFilter,u.listFixed,u.fixedN=ws.result,u.filter,ws.fixed,#ws.fixed
    u.entries,u.safeCount=entries(ws,u.filter),0
    if ws.result then
      for _,p in ipairs(ws.result.problems) do
        if p.safe and fixes.available(p) then u.safeCount=u.safeCount+1 end
      end
    end
  end
  local list=u.entries
  local cur = selected(u, list)
  if cur then
    u.sel = cur.p.uid
  end
  local pv = cur and ws.result and preview(app, ws, u, cur) or {}
  local store=app.state().settings
  local gap=12
  local sides=w-2*gap-math.min(400,math.max(230,w-2*gap-610))
  local lw=math.max(300,math.min(settings.get(store,'diagnosticLeftW'),sides-310))
  local rw=math.max(310,math.min(settings.get(store,'diagnosticRightW'),sides-lw))
  u.previewH=math.max(150,math.min(settings.get(store,'diagnosticPreviewH'),bodyH-240))
  local midW=w-lw-rw-2*gap
  left(app,ws,list,x,y,lw,bodyH)
  right(app,ws,cur,pv,x+w-rw,y,rw,bodyH)
  local handle=require('src/ui/splitter').handle
  handle(u,store,'diagnosticLeftW',x+lw,y,gap,bodyH,'x',lw,300,sides-rw)
  handle(u,store,'diagnosticRightW',x+w-rw-gap,y,gap,bodyH,'x',rw,310,sides-lw)
  footer(app, ws, x, y + bodyH, w, M.FOOTER_H)
  -- Cartes en dernier : sur un long circuit (Nordschleife, 21 700 points), la carte et l'avant/après dézoomés
  -- dépassent la limite de sommets ImGui de la fenêtre ; tout ce qui était dessiné après (boutons du panneau
  -- de droite, pied de page) disparaissait. Dessinés avant, les boutons ne sont plus touchés.
  center(app,ws,list,cur,pv,x+lw+gap,y,midW,bodyH)
end

M.ensureAnalysis = ensureAnalysis

return M
