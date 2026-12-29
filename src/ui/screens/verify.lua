-- Écran 04 Tester, valider, enregistrer (PDR §13–§14, maquette « Verifier »). Contrôles automatiques, comparaison
-- origine / modifiée, test en piste, enregistrement. L'écriture passe par versions.save : archivage de l'état
-- actuel (R5), puis écriture atomique avec relecture (R6) ; l'origine n'est jamais touchée (R2).
local log = require('src/core/log')
local corner = require('src/core/corner_ops')
local d06 = require('src/core/diagnostics/d06')
local diagnosticScreen = require('src/ui/screens/diagnostic')
local diagnostics = require('src/core/diagnostics')
local draw = require('src/ui/draw')
local i18n = require('src/i18n/init')
local jobs = require('src/core/jobs')
local layoutCopy = require('src/core/layout_copy')
local savePlan = require('src/core/save_plan')
local selftest = require('src/core/selftest')
local spline = require('src/core/spline_io')
local theme = require('src/ui/theme')
local versions = require('src/core/versions')
local circuitCopy = require('src/core/circuit_copy')
local widgets = require('src/ui/widgets')
local workspace = require('src/core/workspace')
local upper = require('src/i18n/init').upper

local M = {}
local c = theme.c
local t = i18n.t
local F = spline.F

M.LEFT_W = 380 -- px logiques
M.RIGHT_W = 380
M.FOOTER_H = 28
M.NAME_MAX = 40 -- caractères du nom de version (versions.NAME_MAX octets dans le dossier)

local function guided(u,ws)
  local mode=(ws.layout.layout or '')=='' and 'newCircuit' or 'newLayout'
  if u.mode~=mode or u.owner~=ws.layout or u.naming=='full' then u.name='' end
  u.mode,u.owner,u.expanded,u.naming,u.copyCheck=mode,ws.layout,false,'suffix',nil
  u.opts={ideal=false,reload=false,resetSource=false}
end

local function ui_(app)
  local st = app.state()
  st.ui.verify = st.ui.verify
    or {
      mode = 'newLayout',
      name = '',
      opts = { ideal = false, reload = false, resetSource = false },
      stamp = 0,
    }
  local u=st.ui.verify
  if st.ws and not u.saveJob and (u.owner~=st.ws.layout or u.reopen) then
    guided(u,st.ws)
    u.reopen=nil
  end
  return u
end

-- Inspect the measured positions before including them in a copy.
function M.prepareBoxes(app)
  if ui_(app).saveJob then return end
  app.state().ui.pendingGarage=true
  app.go('editor')
end

local function lapText(sec)
  if not sec or sec ~= sec then
    return '—'
  end
  local m = math.floor(sec / 60)
  return ('%d:%05.2f'):format(m, sec - m * 60)
end

-- Temps du tour avec les vitesses nettoyées des trous d'enregistrement sur un circuit fermé, comme le profil de
-- l'éditeur (corner.profile) : le « tour estimé » de l'étape 04 est le même que celui de l'étape 03.
local function lapTime(line)
  local cleaned = line.closed and (d06.cleanSpeeds(line)) or nil
  return corner.lapTime(line, cleaned)
end

-- Comparaison origine / modifiée, recalculée à chaque version du document.
local function compare(ws, u)
  local cache = u.cmp
  if cache and cache.version == ws.version and cache.ws == ws then
    return cache
  end
  cache = { version = ws.version, ws = ws }
  local ctx = workspace.context(ws)
  local cur, orig = ctx.fast, ctx.origin.fast
  if cur and orig then
    local lapC, cumC = lapTime(cur)
    local lapO, cumO = lapTime(orig)
    cache.lapC, cache.lapO = lapC, lapO
    local function vmax(line)
      local v = 0
      for i = 0, line.n - 1 do
        v = math.max(v, line.doc.extra[i].v[F.speed])
      end
      return v
    end
    cache.vmaxC, cache.vmaxO = vmax(cur), vmax(orig)
    local turns = cur:turns()
    cache.nTurns = #turns
    cache.rows = {}
    for _, tr in ipairs(turns) do
      if corner.modified(cur.doc, orig.doc, cur, tr) then
        cache.rows[#cache.rows+1] = corner.compareTurn(cur,orig,tr,lapC,cumC,lapO,cumO)
      end
    end
    if cur.n == orig.n then
      local moved = 0
      for i = 0, cur.n - 1 do
        local p, q = cur.doc.points[i], orig.doc.points[i]
        if p.x ~= q.x or p.y ~= q.y or p.z ~= q.z then
          moved = moved + 1
        end
      end
      cache.moved = moved
    end
    cache.nC, cache.nO = cur.n, orig.n
  end
  u.cmp = cache
  return cache
end

-- État de chaque contrôle d'après le dernier diagnostic.
local function checkRows(ws)
  local r = ws.result
  local rows = {}
  if not r then
    return rows
  end
  local by, skipped, ignored = {}, {}, {}
  for _, p in ipairs(r.problems) do
    by[p.id] = by[p.id] or {}
    table.insert(by[p.id], p)
  end
  for _, s in ipairs(r.skipped or {}) do
    skipped[s.id] = s
  end
  for _, p in ipairs(r.ignored or {}) do
    ignored[p.id] = (ignored[p.id] or 0) + 1
  end
  local order = diagnostics.SEVERITY_ORDER or { grave = 1, review = 2, advice = 3 }
  for _, id in ipairs(diagnostics.IDS) do
    local list = by[id]
    local row = { id = id }
    if skipped[id] then
      row.status = 'skipped'
    elseif list then
      local worst
      for _, p in ipairs(list) do
        if not worst or (order[p.severity] or 9) < (order[worst] or 9) then
          worst = p.severity
        end
      end
      row.status, row.n, row.severity, row.first = 'problem', #list, worst, list[1]
    else
      row.status = 'ok'
    end
    row.ignored = ignored[id]
    rows[#rows + 1] = row
  end
  return rows
end

local SEV_COLOR = { block = c.error, grave = c.error, review = c.warn, advice = c.fast, info = c.fast }

local function leftColumn(app, ws, u, x, y, w, h)
  draw.rect(x, y, w, h, c.bgPanel)
  draw.rect(x + w - 1, y, 1, h, c.line)
  local px0, cw = x + 18, w - 36
  local cy = y + 16
  draw.textBox(upper(t('verify.title')), 'title', 18, px0, cy, cw, 26, 'start', 'center', false, c.text)
  cy = cy + 28
  local rows = checkRows(ws)
  local ok = 0
  for _, r in ipairs(rows) do
    if r.status == 'ok' then
      ok = ok + 1
    end
  end
  local analysing = not workspace.fresh(ws)
  local sumKey = analysing and 'verify.analysing' or (ok == #rows and 'verify.allOk' or 'verify.toReview')
  draw.textBox(
    t('verify.checks', { ok = ok, n = #rows }),
    'body',
    12,
    px0,
    cy,
    cw,
    18,
    'start',
    'center',
    false,
    c.text2
  )
  cy = cy + 20
  local col = (ok == #rows and not analysing) and c.ok or c.warnText
  draw.textBox(t(sumKey, { n = #rows - ok }), 'bodySemi', 14, px0, cy, cw, 22, 'start', 'center', false, col)
  cy = cy + 30
  local listH = y + h - cy - 64
  draw.clip(px0, cy, cw, listH)
  u.scroll = math.min(u.scroll or 0, math.max(0,#rows*44-listH))
  if draw.hovered(px0, cy, cw, listH) and not draw.inert then
    u.scroll = math.max(0, math.min(math.max(0, #rows * 44 - listH), u.scroll - ui.mouseWheel() * 30))
  end
  for k, r in ipairs(rows) do
    local ry = cy + (k - 1) * 44 - u.scroll
    if ry + 44 >= cy and ry <= cy + listH then
      local dot = r.status == 'ok' and c.ok or (r.status == 'skipped' and c.text3 or SEV_COLOR[r.severity] or c.warn)
      draw.circle(px0 + 10, ry + 14, 9, dot)
      draw.textBox(
        r.status == 'ok' and '✓' or (r.status == 'skipped' and '–' or (r.severity == 'info' and 'i' or '!')),
        'cond',
        12,
        px0,
        ry + 5,
        20,
        18,
        'center',
        'center',
        false,
        c.bgWindow
      )
      draw.textBox(
        r.id .. ' · ' .. t('verify.check.' .. r.id),
        'bodySemi',
        12.5,
        px0 + 28,
        ry,
        cw - 110,
        20,
        'start',
        'center',
        false,
        c.text
      )
      local detail
      if r.status == 'ok' then
        detail = r.ignored and t('verify.okIgnored', { n = r.ignored }) or t('verify.ok')
      elseif r.status == 'skipped' then
        detail = t('verify.skipped')
      else
        detail = t('verify.problems', { n = r.n }) .. ' · ' .. t('diag.sev.' .. r.severity)
      end
      draw.textBox(detail, 'body', 11, px0 + 28, ry + 20, cw - 110, 18, 'start', 'center', false, c.text3)
      if
        r.status == 'problem'
        and widgets.button(
          '##vfix' .. r.id,
          upper(t(r.first.fixId and 'verify.fix' or 'verify.see')),
          px0 + cw - 76,
          ry + 6,
          76,
          28,
          'dark',
          false,
          11
        )
      then
        local du = app.state().ui.diagnostic
        if du then
          du.sel = r.first.uid
        end
        app.go('diagnostic')
      end
    end
  end
  draw.unclip()
  local by = y + h - 18 - 38
  local safeN = 0
  for _, p in ipairs(ws.result and ws.result.problems or {}) do
    if p.safe then
      safeN = safeN + 1
    end
  end
  if
    widgets.button(
      '##vsafe',
      upper(t('verify.fixAll', { n = safeN })),
      px0,
      by,
      cw,
      38,
      'gold',
      ws.readOnly or safeN == 0 or analysing,
      12
    )
  then
    diagnosticScreen.applySafe(app, ws)
  end
end

local function centre(app, ws, u, x, y, w, h)
  local px0, cw = x + 20, w - 40
  local cy = y + 16
  local cmp = compare(ws, u)
  widgets.caption(t('verify.compare'), px0, cy, c.text, 11)
  draw.textBox(t('verify.compareHint'), 'body', 11, px0 + cw / 2, cy - 2, cw / 2, 16, 'end', 'center', false, c.text3)
  cy = cy + 22
  local tiles = 4
  local tw = (cw - (tiles - 1) * 8) / tiles
  local delta = cmp.lapC and (cmp.lapC - cmp.lapO) or 0
  local items = {
    {
      t('verify.lap'),
      lapText(cmp.lapC),
      cmp.lapC and ((delta > 0 and '+' or '') .. i18n.format(delta, 's')) or '',
      delta <= 0 and c.ok or c.brake,
    },
    {
      t('verify.vmax'),
      cmp.vmaxC and i18n.format(cmp.vmaxC, 'kmh') or '—',
      cmp.vmaxC and math.abs(cmp.vmaxC - cmp.vmaxO) < 0.3 and t('verify.unchanged')
        or (cmp.vmaxO and t('verify.was', { v = cmp.vmaxO }) or ''),
      c.text3,
    },
    { t('verify.corners'), tostring(#(cmp.rows or {})), t('verify.of', { n = cmp.nTurns or 0 }), c.text3 },
    {
      t('verify.points'),
      cmp.moved and tostring(cmp.moved) or (cmp.nC and (cmp.nO .. ' → ' .. cmp.nC) or '—'),
      cmp.moved and t('verify.of', { n = cmp.nC }) or '',
      c.text3,
    },
  }
  for k, it in ipairs(items) do
    local tx = px0 + (k - 1) * (tw + 8)
    draw.rect(tx, cy, tw, 74, c.bgPanel)
    draw.frame(tx, cy, tw, 74, c.line)
    draw.textBox(upper(it[1]), 'label', 10, tx + 12, cy + 8, tw - 24, 14, 'start', 'center', false, c.text3)
    draw.textBox(it[2], 'display', 22, tx + 12, cy + 24, tw - 24, 28, 'start', 'center', false, c.text)
    draw.textBox(it[3], 'body', 11, tx + 12, cy + 52, tw - 24, 16, 'start', 'center', false, it[4])
  end
  cy = cy + 86
  -- Virages modifiés.
  local cols = { 0.16, 0.30, 0.30, 0.24 }
  local heads = { 'verify.col.corner', 'verify.col.brake', 'verify.col.apex', 'verify.col.gain' }
  local hx = px0
  for k, hk in ipairs(heads) do
    draw.textBox(
      upper(t(hk)),
      'label',
      10,
      hx,
      cy,
      cw * cols[k],
      16,
      k == 1 and 'start' or 'end',
      'center',
      false,
      c.text3
    )
    hx = hx + cw * cols[k]
  end
  cy = cy + 20
  local rows = cmp.rows or {}
  local tableH = math.max(60, h * 0.42 - 130)
  if #rows == 0 then
    draw.textBox(t('verify.noCorner'), 'body', 12, px0, cy, cw, 24, 'start', 'center', false, c.text3)
  end
  local visible = math.max(1,math.floor(tableH/26))
  local overflow = math.max(0,#rows-visible)
  if overflow>0 and draw.hovered(px0,cy,cw,tableH) and not draw.inert then
    cmp.scroll = (cmp.scroll or 0) - ui.mouseWheel()*2
  end
  cmp.scroll = math.min(overflow,math.max(0,cmp.scroll or 0))
  local first = math.floor(cmp.scroll)+1
  draw.clip(px0, cy, cw, tableH)
  for k=first,math.min(#rows,first+visible-1) do
    local r=rows[k]
    local ry = cy + (k - first) * 26
    draw.rect(px0, ry, cw, 24, k % 2 == 0 and c.bgPanel or c.bgWindow)
    local function pair(a, b, fmt)
      if not a and not b then
        return '—'
      end
      local fa, fb = a and i18n.format(a, fmt) or '—', b and i18n.format(b, fmt) or '—'
      return fa == fb and fb or (fa .. ' → ' .. fb)
    end
    local cells = {
      r.name,
      pair(r.brakeO, r.brakeC, 'm'),
      pair(r.apexO, r.apexC, 'kmh'),
      math.abs(r.gain) < 0.005 and '—' or ((r.gain > 0 and '+' or '') .. i18n.format(r.gain, 's')),
    }
    local cx = px0
    for j, txt in ipairs(cells) do
      local col = j == 4 and r.gain < -0.005 and c.ok or (j == 4 and r.gain > 0.005 and c.brake or c.text)
      draw.textBox(
        txt,
        j == 1 and 'cond' or 'mono',
        j == 1 and 13 or 11.5,
        cx + (j == 1 and 8 or 0),
        ry,
        cw * cols[j] - (j == 1 and 8 or 0) - (j > 1 and 6 or 0),
        24,
        j == 1 and 'start' or 'end',
        'center',
        false,
        col
      )
      cx = cx + cw * cols[j]
    end
  end
  draw.unclip()
  if overflow>0 then
    local thumb=math.max(14,tableH*visible/#rows)
    draw.rect(px0+cw-3,cy,3,tableH,c.line)
    draw.rect(px0+cw-3,cy+(tableH-thumb)*(first-1)/overflow,3,thumb,c.accentText)
  end
  cy = cy + tableH + 14
  -- Test en piste (§13).
  local st = app.state()
  local trackTest = st.screens.ontrack and st.screens.ontrack.testPanel
  local th = y + h - cy - 14
  draw.rect(px0, cy, cw, th, c.bgPanel)
  draw.frame(px0, cy, cw, th, c.line)
  draw.textBox(upper(t('verify.test')), 'cond', 15, px0 + 16, cy + 10, cw - 32, 20, 'start', 'center', false, c.text)
  if trackTest then
    trackTest(app, ws, px0 + 16, cy + 36, cw - 32, th - 46)
  else
    draw.textBox(
      t('verify.testUnavailable'),
      'body',
      12,
      px0 + 16,
      cy + 36,
      cw - 32,
      th - 46,
      'start',
      'start',
      true,
      c.text2
    )
  end
end

-- Nom choisi pour le nouveau tracé (défaut « WHK »).
local function copyName(u)
  return u.name ~= '' and u.name or t('verify.newLayout.default')
end

-- Cible du nouveau tracé (ou du nouveau circuit) et son état, recalculés seulement quand le nom ou le mode
-- change (accès disque).
local function copyCheck(cur, u, tracksDir)
  local name = copyName(u)
  local naming=u.naming or 'suffix'
  local chk = u.copyCheck
  if chk and chk.name == name and chk.layout == cur.layout and chk.mode == u.mode and chk.naming==naming then
    return chk
  end
  local isCircuit = u.mode == 'newCircuit'
  local target, err
  if isCircuit then
    target, err = circuitCopy.target(cur.layout, tracksDir, name,naming)
  else
    target, err = layoutCopy.target(cur.layout, name,naming)
  end
  chk = { naming=naming,name = name, layout = cur.layout, mode = u.mode, target = target, err = err }
  if target then
    chk.state = isCircuit and circuitCopy.state(target, cur.layout) or layoutCopy.state(target, cur.layout)
    if chk.state == 'foreign' then
      chk.err = { key = 'save.copy.err.exists', params = { id = target.id } }
    end
  end
  u.copyCheck = chk
  return chk
end

-- Ce qui est en jeu dans le tracé courant (origine, version de l'app, autre), relu après chaque écriture.
local function srcState(cur, u)
  local b = cur and cur.backup
  if not b then
    return nil
  end
  local sc = u.srcCache
  if sc and sc.b == b and sc.stamp == u.stamp then
    return sc.d
  end
  local d = versions.describe(b)
  u.srcCache = { b = b, stamp = u.stamp, d = d }
  return d
end

-- Remise à l'origine du tracé source demandée et utile (le source n'est pas déjà à l'origine).
local function wantsReset(cur, u)
  local sd = srcState(cur, u)
  return u.opts.resetSource == true and sd ~= nil and sd.kind ~= 'origin'
end

---Enregistrement en nouveau tracé (PDR §14.1), dans une tâche. Le tracé d'origine n'est pas modifié : le
---document de travail reste celui du tracé courant.
---@param app table
---@param cur table
---@param u table
---@param plan save_plan.Plan
local function revision(app,cur,ws)
  local version=ws.version
  local session=app.state().autosave
  local result=ws.result
  return function()
    local st=app.state()
    return st.ws==ws and ws.version==version and st.session.current==cur
      and st.autosave==session and not ws.readOnly and ws.result==result
      and not st.session.online and selftest.passed(st.selftest,'T-01',st.env)
  end
end
local function previous(app)
  app.dialog({title=t('verify.saved'),body=t('studio.previous'),color=c.warn,
    buttons={{label=t('common.ok'),style='dark'}}})
end
function M.startCopy(app, cur, u, plan, removeExtra, confirmedState)
  local name = copyName(u)
  local resetSource = not (plan.starts or plan.objects) and wantsReset(cur, u) and cur.backup or nil
  local layoutName = (cur.layout and cur.layout.name) or ''
  local isCircuit = u.mode == 'newCircuit'
  local tracksDir = app.state().session.tracksDir
  local edgeState=cur.loaded.realEdges
  local expected=confirmedState or (u.copyCheck and u.copyCheck.state)
  local existing=expected=='ours'
  local physical=edgeState and edgeState.result
  local ws=app.state().ws
  local bundle=ws.bundle
  local active=revision(app,cur,ws)
  local pref=require('src/core/track_prefs')
  local raw={schema=pref.SCHEMA}
  for k,v in pairs(ws.prefs or {}) do if k~='ignored' then raw[k]=v end end
  local game=ws.result and ws.result.ctx and ws.result.ctx.game or ws.game
  if game and game.pitSpeedKnown then raw.localPitLimit=game.pitSpeedKmh end
  local cfg=pref.validate(raw)
  local settingsDir=app.state().settings.dir
  local naming=u.naming or 'suffix'
  local job = jobs.start('saveCopy', function(j)
    j:report(0.05, 'verify.saving')
    if not active() then return {ok=false,error={key='course.changed'}} end
    local o={naming=naming,name=name,validate=plan.validate,resetSource=resetSource,
      active=active,bundle=bundle,removeExtra=removeExtra,expectedState=expected}
    if plan.starts or plan.objects then
      local target,err
      if isCircuit then target,err=circuitCopy.target(cur.layout,tracksDir,name,naming)
      else target,err=layoutCopy.target(cur.layout,name,naming) end
      if not target then return {ok=false,error=err} end
      o.grid,err=require('src/core/start_grid').prepare(cur.layout,target.id,plan.starts,physical,plan.objects)
      if not o.grid then return {ok=false,error=err} end
      o.resetSource=nil
    end
    local data=plan.contents
    if existing and next(data) then
      data=savePlan.copyLines(plan,bundle)
    end
    if not data then return {ok=false,error={key='garage.mismatch'}} end
    local res
    if isCircuit then
      o.addPits = false
      o.progress = function(done, total)
        j:report(0.05 + 0.85 * (total > 0 and done / total or 1), 'verify.newCircuit.copying')
      end
      res=circuitCopy.save(cur.layout,tracksDir,name,data,o)
    else
      res=layoutCopy.save(cur.layout,name,data,o)
    end
    if res.ok then
      local tg=res.target
      local worked,written=pcall(pref.save,settingsDir,isCircuit and tg.id or cur.layout.circuit,
        isCircuit and cur.layout.layout or tg.id,cfg)
      res.prefWarning=not worked or not written
    end
    return res
  end)
  u.saveJob = job
  job.onDone = function(j)
    u.saveJob = nil
    u.copyCheck = nil
    u.stamp = (u.stamp or 0) + 1
    local res = j.ok and j.result
      or { ok = false, error = { key = 'common.error', params = { message = tostring(j.error) } } }
    local tg = res.target
    if res.extra and active() then
      app.dialog({title=t('verify.saveAnyway'),body=t(res.error.key,res.error.params),color=c.warn,
        buttons={{label=t('common.cancel'),style='dark'},
          {label=t('studio.archiveRemove'),style='amber',action=function()
            local sameMode=u.mode==(isCircuit and 'newCircuit' or 'newLayout')
            if active() and sameMode and not u.saveJob and u.plan==plan and copyName(u)==name
                and (u.naming or 'suffix')==naming then
              M.startCopy(app,cur,u,plan,res.extra,expected)
            end
          end}}})
      return
    end
    if res.ok and not active() then previous(app);return end
    if res.ok then
      log.info('save.copy', { id = tg.id, created = res.created, files = table.concat(res.written or {}, ',') })
      local pfx = isCircuit and 'verify.newCircuit.' or 'verify.newLayout.'
      local body = t(pfx .. (resetSource and 'savedBodyReset' or 'savedBody'), {
        name = tg.displayName or tg.name,
        id = tg.id,
        layout = layoutName,
      })
      local rs = res.reset
      if rs then
        if rs.ok then
          log.info('save.copy.reset', { files = table.concat(rs.written or {}, ',') })
          -- Le tracé source a changé sur le disque : la session sauvegardée est retirée (ses modifications
          -- sont dans la copie) et le tracé est relu.
          if app.autosaveClear then
            app.autosaveClear()
          end
          local import = app.state().screens.import
          if import and import.startImport then
            import.startImport(app, cur.layout)
          end
        else
          local msg = rs.newOrigin and table.concat(rs.newOrigin, ', ') or tostring(rs.error)
          log.error('save.copy.reset.failed', { message = msg })
          body = t(pfx .. 'savedBody', { name = tg.displayName or tg.name, id = tg.id, layout = layoutName })
            .. '\n'
            .. t('verify.newLayout.resetFailed', { layout = layoutName, message = msg })
        end
      end
      if res.prefWarning then body=body..'\n'..t('garage.prefWarning') end
      for _,n in ipairs(plan.notes or {}) do
        if n.key=='garage.remaining' or n.key=='gate.deleted' then body=body..'\n'..t(n.key,n.params) end
      end
      local pr = res.pits
      if pr and pr.err then
        body = body .. '\n' .. t('verify.pits.failed', { message = t(pr.err.key, pr.err.params) })
      elseif pr and pr.added > 0 then
        log.info('save.pits', { before = pr.before, after = pr.after, starts = pr.starts })
        body = body .. '\n' .. t('verify.pits.added', pr)
      elseif pr and pr.after < pr.starts then
        body = body .. '\n' .. t('verify.pits.none', pr)
      end
      app.dialog({
        title = t(pfx .. (res.created and 'saved' or 'updated')),
        body = body .. (res.warn and ('\n' .. res.warn) or ''),
        color = c.ok,
        buttons = { { label = t('common.ok'), style = 'gold' } },
      })
    else
      local e = res.error or { key = 'common.error', params = { message = '?' } }
      log.error('save.copy.failed', { key = e.key, message = e.params and e.params.message })
      app.dialog({
        title = t('verify.failed'),
        body = t(e.key, e.params),
        color = c.error,
        buttons = { { label = t('common.ok'), style = 'dark' } },
      })
    end
  end
  app.run(job)
end

-- Lance l'enregistrement dans une tâche (la grille d'une ligne modifiée est reconstruite, ce qui peut prendre
-- un moment sur un long circuit).
local function planKey(ws,u)
  return table.concat({ws.version,tostring(u.opts.ideal),tostring(ws.resultVersion),
    tostring(ws.analysisRevision),tostring(ws.readOnly)},'|')
end
local function startSave(app, ws, u)
  local st = app.state()
  local cur = st.session.current
  if not cur or not cur.backup or u.saveJob then
    return
  end
  local plan = u.plan
  -- Le plan doit porter sur la version affichée du document (jamais sur un état antérieur).
  if not plan or #plan.gates > 0 or st.session.online or not selftest.passed(st.selftest, 'T-01', st.env)
      or u.planWs~=ws or st.ws~=ws or ws.readOnly or u.planKey~=planKey(ws,u)
      or not workspace.fresh(ws) or u.planResult~=ws.result or cur.layout~=ws.layout then
    return
  end
  if u.mode == 'newLayout' or u.mode == 'newCircuit' then
    M.startCopy(app, cur, u, plan)
    return
  end
  local name = u.name ~= '' and u.name or t('verify.defaultName')
  local active=revision(app,cur,ws)
  local mode=u.mode=='overwrite' and 'overwrite' or 'version'
  local reload=u.opts.reload
  local job = jobs.start('save', function(j)
    j:report(0.1, 'verify.saving')
    local update,why
    if plan.starts or plan.objects then
      local rs=ws.loaded.realEdges
      update,why=require('src/core/layout_versions').prepare(cur.backup,plan,rs and rs.result)
      if not update then return {ok=false,error=why} end
    end
    if not active() then return {ok=false,error=t('course.changed')} end
    return versions.save(cur.backup,plan.contents,
      {mode=mode,name=name,validate=plan.validate,layoutUpdate=update,active=active})
  end)
  u.saveJob = job
  job.onDone = function(j)
    u.saveJob = nil
    local res = j.ok and j.result or { ok = false, error = tostring(j.error) }
    if res.ok and not active() then previous(app);return end
    if res.ok then
      u.saved = { files = res.written, warn = res.error }
      log.info('save', { mode = u.mode, files = table.concat(res.written, ',') })
      -- Les modifications sont dans les fichiers du jeu : la session sauvegardée automatiquement est retirée.
      if app.autosaveClear then
        app.autosaveClear()
      end
      -- Relance de session demandée (T-11 validé, hors ligne).
      local restart = st.actions and st.actions.restartSession
      if reload and restart and selftest.passed(st.selftest, 'T-11', st.env) and not st.session.online then
        restart()
      end
      -- Relecture des fichiers écrits : le document de travail repart de l'état enregistré.
      local import = st.screens.import
      if import and import.startImport then
        import.startImport(app, cur.layout)
      end
      app.dialog({
        title = t('verify.saved'),
        body = t('verify.savedBody', {
          files = table.concat(res.written, ', '),
          layout = (cur.layout and cur.layout.name) or '',
        }) .. (res.error and ('\n' .. res.error) or ''),
        color = c.ok,
        buttons = { { label = t('common.ok'), style = 'gold' } },
      })
    elseif res.newOrigin then
      -- R4 pendant l'édition (§17) : le mod a changé ; sa nouvelle ligne est gardée comme origine, rien n'est écrit.
      log.warn('save.newOrigin', { files = table.concat(res.newOrigin, ',') })
      app.dialog({
        title = t('verify.newOrigin'),
        body = t('verify.newOriginBody', { files = table.concat(res.newOrigin, ', ') }),
        color = c.warn,
        buttons = { { label = t('common.ok'), style = 'gold' } },
      })
    else
      log.error('save.failed', { error = tostring(res.error) })
      local body = t('verify.failedBody', { message = tostring(res.error) })
      if res.notRestored and #res.notRestored > 0 then
        body = body .. '\n' .. t('verify.notRestored', { files = table.concat(res.notRestored, ', ') })
      end
      app.dialog({
        title = t('verify.failed'),
        body = body,
        color = c.error,
        buttons = { { label = t('common.ok'), style = 'dark' } },
      })
    end
  end
  app.run(job)
end

-- Plan d'enregistrement, préparé en tâche (grille), refait à chaque version ou changement d'option.
local function ensurePlan(app, ws, u)
  local st = app.state()
  local tests=st.selftest.results
  if u.prev01~=tests['T-01'] or u.prev02~=tests['T-02'] then
    u.prev01,u.prev02,u.planKey=tests['T-01'],tests['T-02'],nil
  end
  local key=planKey(ws,u)
  local result=ws.result
  if u.planWs==ws and u.planKey==key and u.planResult==result then return end
  local cachedPlan=u.planWs==ws and u.planResult==result and u.plan or nil
  u.plan,u.planKey=nil,nil
  if not workspace.fresh(ws) or (u.planJob and not u.planJob.done) then return end
  local ideal=u.opts.ideal
  local passed = function(id)
    return selftest.passed(st.selftest, id, st.env)
  end
  local job = jobs.start('savePlan', function()
    return savePlan.plan(ws, { ideal = ideal, passed = passed, previous = cachedPlan })
  end)
  u.planJob = job
  job.onDone = function(j)
    if u.planJob~=j then return end
    u.planJob=nil
    if st.ws~=ws or key~=planKey(ws,u) or ws.result~=result then return end
    u.planWs,u.planResult=ws,result
    if j.ok then
      u.plan, u.planKey = j.result, key
    else
      u.plan = {
        error = { key = 'common.error', params = { message = tostring(j.error) } },
        gates = {},
        blockers = {},
        notes = {},
        files = {},
      }
      u.planKey = key
    end
  end
  app.run(job)
end

local function rightColumn(app, ws, u, x, y, w, h)
  draw.rect(x, y, w, h, c.bgPanel)
  draw.rect(x, y, 1, h, c.line)
  local px0, cw = x + 18, w - 36
  local cy = y + 16
  draw.textBox(upper(t('verify.save')),'title',17,px0,cy,cw-145,26,'start','center',false,c.text)
  if widgets.button('##saveOptions',t(u.expanded and 'verify.guided' or 'verify.advanced'),
      px0+cw-144,cy,144,26,'dark',u.saveJob~=nil,11.5) then
    if u.expanded then guided(u,ws) else u.expanded=true end
  end
  cy=cy+36
  local root=(ws.layout.layout or '')==''
  local modes=root and {'newCircuit'} or {'newLayout','newCircuit'}
  if u.expanded then
    modes[#modes+1]='version'
    modes[#modes+1]='overwrite'
  end
  for i,m in ipairs(modes) do
    local bw=#modes==1 and cw or (cw-6)/2
    local bx=px0+((i-1)%2)*(bw+6)
    local by=cy+math.floor((i-1)/2)*33
    if widgets.button('##vmode'..m,t('verify.mode.'..m),bx,by,bw,28,
        u.mode==m and 'gold' or 'dark',u.saveJob~=nil,11.5) and m~=u.mode then
      u.mode,u.name,u.copyCheck=m,'',nil
      u.opts.resetSource=false
    end
  end
  cy=cy+math.ceil(#modes/2)*33
  local replacing=u.mode=='version' or u.mode=='overwrite'
  draw.textBox(t('verify.mode.'..u.mode..'.desc'),'body',11.5,px0,cy,cw,34,'start','center',true,
    replacing and c.warnText or c.text2)
  cy=cy+38
  local copy
  local st = app.state()
  local cur = st.session.current
  ensurePlan(app,ws,u)
  local plan=u.plan
  local nothing=plan and plan.error and plan.error.key=='save.err.nothing'
  if u.mode == 'version' or u.mode == 'newLayout' or u.mode == 'newCircuit' then
    local isCopy = u.mode == 'newLayout' or u.mode == 'newCircuit'
    local pfx = u.mode == 'newCircuit' and 'verify.newCircuit.' or 'verify.newLayout.'
    if isCopy then
      for i,k in ipairs({'suffix','full'}) do
        if widgets.button('##copyName'..k,t('studio.'..k),px0+(i-1)*cw/2,cy,cw/2-3,23,
            (u.naming or 'suffix')==k and 'gold' or 'dark',u.saveJob~=nil,11) then
          u.naming=k;u.copyCheck=nil
        end
      end
      cy=cy+27
    else
      draw.textBox(t('verify.name'),'body',12,px0,cy,cw,18,'start','center',false,c.text2)
      cy=cy+20
    end
    local hint = t(isCopy and 'verify.newLayout.default' or 'verify.defaultName')
    local nv = widgets.input('##vname', u.name, hint, px0, cy, cw, 30)
    if nv and nv ~= u.name then
      u.name = layoutCopy.cut(nv, M.NAME_MAX)
    end
    cy = cy + 40
    if isCopy and cur then
      copy = copyCheck(cur, u, app.state().session.tracksDir)
      local reset = not (ws.bundle.starts or ws.bundle.objects) and wantsReset(cur, u)
      local tg = copy.target
      local p = { name = tg and (tg.displayName or tg.name), id = tg and tg.id }
      p.layout = (cur.layout and cur.layout.name) or ''
      local msg, col
      if copy.err then
        msg, col = t(copy.err.key, copy.err.params), c.errorText
      elseif copy.state == 'ours' then
        msg, col = t(pfx .. 'update', p), c.text2
      else
        msg, col = t(pfx .. (reset and 'previewReset' or 'preview'), p), c.text2
        if nothing then
          msg = msg .. ' ' .. t('verify.newLayout.fromCurrent')
        end
      end
      local mh = draw.wrapHeight(msg, 'body', 11, cw, 4)
      draw.textBox(msg, 'body', 11, px0, cy - 4, cw, mh, 'start', 'start', true, col)
      cy = cy + mh + 6
      local adds=ws.bundle.objects and ws.bundle.objects.add or 0
      local manual=ws.bundle.objects and ws.bundle.objects.manual
      if widgets.button('##vaddpits',manual and t('move.total',{n=#manual}) or t('garage.review',
        {n=adds}),px0,cy,cw,30,'dark',u.saveJob~=nil,12) then
        M.prepareBoxes(app)
      end
      cy=cy+36
      -- Remise à l'origine du tracé source, proposée seulement s'il n'y est pas déjà.
      local sd = srcState(cur, u)
      if u.expanded and not (ws.bundle.starts or ws.bundle.objects) and sd and sd.kind ~= 'origin' then
        draw.textBox(t('verify.opt.resetSource', p), 'body', 12, px0, cy, cw - 48, 34, 'start', 'center', true, c.text)
        if widgets.toggle('##vresetsrc', u.opts.resetSource, px0 + cw - 34, cy + 8, false) then
          u.opts.resetSource = not u.opts.resetSource
        end
        cy = cy + 38
      end
    end
  end
  if u.expanded then
  local reloadOk = selftest.passed(st.selftest, 'T-11', st.env) and st.actions and st.actions.restartSession ~= nil
  local opts = {
    { 'ideal', u.opts.ideal, false },
    { 'reload', u.opts.reload and reloadOk, not reloadOk },
  }
  for _, o in ipairs(opts) do
    draw.textBox(
      t('verify.opt.' .. o[1]),
      'body',
      12,
      px0,
      cy,
      cw - 48,
      34,
      'start',
      'center',
      true,
      o[3] and c.text3 or c.text
    )
    if widgets.toggle('##vopt' .. o[1], o[2], px0 + cw - 34, cy + 8, o[3]) then
      u.opts[o[1]] = not o[2]
    end
    cy = cy + 38
  end
  if not reloadOk then
    draw.textBox(t('verify.reloadGate'), 'body', 10.5, px0, cy - 6, cw, 28, 'start', 'start', true, c.text3)
    cy = cy + 24
  end
  end
  if cy+110<y+h-118 then
    draw.textBox(t('verify.cacheNote'),'body',11,px0,cy,cw,40,'start','start',true,c.text3)
    cy=cy+44
    if not u.expanded then
      widgets.note(px0,cy,cw,60,c.ok,t('verify.originKept'),t('verify.originKeptBody'))
      cy=cy+66
    end
  end
  -- État du plan.
  if plan and u.planKey~=planKey(ws,u) then plan,nothing=nil,false end
  local msgs = {}
  if plan then
    if plan.error and not ((u.mode == 'newLayout' or u.mode == 'newCircuit') and nothing) then
      msgs[#msgs + 1] = { t(plan.error.key, plan.error.params), c.warnText }
    end
    for _, g in ipairs(plan.gates or {}) do
      msgs[#msgs + 1] = { t('verify.gate', { id = g }) .. ' ' .. t('verify.gate.' .. g), c.warnText }
    end
    for _, n in ipairs(plan.notes or {}) do
      msgs[#msgs + 1] = { t(n.key, n.params), c.text2 }
    end
    if #(plan.blockers or {}) > 0 then
      msgs[#msgs + 1] = { t('verify.blockers', { n = #plan.blockers }), c.errorText }
    end
  end
  local needNew = (u.mode=='newLayout' or u.mode=='newCircuit') and (ws.bundle.starts or ws.bundle.objects)
    and (not copy or copy.state~='new')
  if needNew then msgs[#msgs+1]={t('grid.newName'),c.warnText} end
  local by = y + h - 18 - 38
  -- Messages empilés au-dessus des boutons Retour / Abandonner (ils les chevauchaient), hauteur mesurée.
  local my = by - 44 - 8
  for k = #msgs, 1, -1 do
    local m = msgs[k]
    local mh = draw.wrapHeight(m[1], 'body', 11, cw, 4)
    if my - mh < cy then
      break
    end
    my = my - mh
    draw.textBox(m[1], 'body', 11, px0, my, cw, mh, 'start', 'start', true, m[2])
    my = my - 6
  end
  local hw = (cw - 6) / 2
  if widgets.button('##vback', upper(t('verify.back')), px0, by - 44, hw, 34, 'dark', false, 11) then
    app.go('editor')
  end
  local dirty = workspace.dirty(ws)
  if widgets.button('##vdrop', upper(t('verify.drop')), px0 + hw + 6, by - 44, hw, 34, 'dark', not dirty, 11) then
    app.dialog({
      title = t('verify.drop'),
      body = t('verify.dropBody'),
      color = c.warn,
      buttons = {
        { label = t('common.cancel'), style = 'dark' },
        {
          label = t('verify.drop'),
          style = 'amber',
          action = function()
            while workspace.undo(ws) do
            end
          end,
        },
      },
    })
  end
  local busy = u.saveJob ~= nil or u.planJob ~= nil or not plan or not workspace.fresh(ws)
  local blockers = plan and #(plan.blockers or {}) > 0
  -- Nouveau tracé sans modification en cours : la copie reprend les fichiers actuels (création seulement).
  -- Nouveau circuit : aussi sur une copie existante (le tracé source y est envoyé tel qu'en jeu).
  local fromCurrent = nothing
    and copy
    and #plan.gates == 0
    and ((u.mode == 'newLayout' and copy.state == 'new') or (u.mode == 'newCircuit' and copy.state ~= 'foreign'))
  local canSave = plan and (savePlan.ready(plan, true) or fromCurrent) and not busy and not (copy and copy.err)
  if needNew or ws.readOnly or not cur or not cur.backup or st.session.online then canSave=false end
  local label = busy and t('verify.preparing') or (blockers and t('verify.saveAnyway') or t('verify.saveBtn'))
  if widgets.button('##vsave', upper(label), px0, by, cw, 38, blockers and 'amber' or 'gold', not canSave, 13) then
    if blockers then
      app.dialog({
        title = t('verify.saveAnyway'),
        body = t('verify.saveAnywayBody', { n = #plan.blockers }),
        color = c.warn,
        buttons = {
          { label = t('common.cancel'), style = 'dark' },
          {
            label = t('verify.saveAnyway'),
            style = 'amber',
            action = function()
              startSave(app, ws, u)
            end,
          },
        },
      })
    else
      startSave(app, ws, u)
    end
  end
end

local function footer(ws, x, y, w, h)
  draw.rect(x, y, w, h, c.bgHeader)
  draw.rect(x, y, w, 1, c.line)
  draw.circle(x + 20, y + h / 2, 3.5, ws.readOnly and c.warn or c.ok)
  draw.textBox(
    ws.readOnly and t('diag.ui.readOnly') or t('verify.footer'),
    'mono',
    10.5,
    x + 32,
    y,
    w * 0.6,
    h,
    'start',
    'center',
    false,
    c.text2b
  )
  draw.textBox(t('verify.shortcuts'), 'body', 11, x + w * 0.5, y, w * 0.5 - 20, h, 'end', 'center', false, c.text3)
end

---Dessine l'écran.
function M.draw(app, x, y, w, h)
  local ws = diagnosticScreen.workspace(app)
  if not ws then
    draw.textBox(t('diag.ui.noImport'), 'body', 14, x + 24, y + 24, w - 48, 60, 'start', 'start', true, c.text2)
    return
  end
  diagnosticScreen.ensureAnalysis(app, ws)
  local u = ui_(app)
  local bodyH = h - M.FOOTER_H
  leftColumn(app, ws, u, x, y, M.LEFT_W, bodyH)
  local midW = w - M.LEFT_W - M.RIGHT_W
  centre(app, ws, u, x + M.LEFT_W, y, midW, bodyH)
  rightColumn(app, ws, u, x + M.LEFT_W + midW, y, M.RIGHT_W, bodyH)
  footer(ws, x, y + bodyH, w, M.FOOTER_H)
end

return M
