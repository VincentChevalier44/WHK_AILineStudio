-- Écran En piste (PDR §12, maquette « EnPiste ») : ligne actuelle en 3D devant la voiture, enregistrement d'une
-- ligne en roulant (tour valide uniquement), et panneau du test en piste (§13) affiché dans l'écran Enregistrer.
-- Rien n'est écrit dans les fichiers en jeu : un tour gardé devient une commande du document de travail ; le test
-- en piste écrit une copie sous ai/WHK_AILineStudio/test/.
local diagnosticScreen = require('src/ui/screens/diagnostic')
local draw = require('src/ui/draw')
local geometry = require('src/core/geometry')
local i18n = require('src/i18n/init')
local jobs = require('src/core/jobs')
local lapRecord = require('src/core/lap_record')
local map2d = require('src/ui/map2d')
local selftest = require('src/core/selftest')
local settings = require('src/core/settings')
local theme = require('src/ui/theme')
local trackPrefs = require('src/core/track_prefs')
local trackTest = require('src/core/track_test')
local view2d = require('src/core/view2d')
local widgets = require('src/ui/widgets')
local workspace = require('src/core/workspace')
local upper = require('src/i18n/init').upper

local M = {}
local c = theme.c
local t = i18n.t

M.LEFT_W = 380 -- px logiques
M.FOOTER_H = 28
M.JOIN_M = 15 -- m : raccord lissé de « Garder V… à V… seulement » (fenêtre de F04)
M.REASONS = { 'off', 'cut', 'invalid', 'stopped', 'jolt', 'short', 'open', 'tooLong' }

local function ui_(app)
  local st = app.state()
  st.ui.ontrack = st.ui.ontrack or { mode = 'show', show3D = false, view = view2d.new() }
  return st.ui.ontrack
end

local function passed(app, id)
  local st = app.state()
  return selftest.passed(st.selftest, id, st.env)
end

-- Ligne du document de travail (vue géométrique, gardée par version).
local function currentLine(ws, u)
  if u.lineVersion ~= ws.version or u.lineWs ~= ws then
    u.line = ws.bundle.fast and geometry.line(ws.bundle.fast, true) or nil
    u.lineVersion, u.lineWs = ws.version, ws
    u.turns = nil
  end
  return u.line
end

local function sameTrack(st,ws)
  return st.session and ws and ws.layout and ws.layout.circuit
    and require('src/core/session').isInGame(st.session,ws.layout)
end
local function recordingBlock(st, ws)
  if not sameTrack(st, ws) then return 'maj.lapTrack' end
  if ws.readOnly or st.session.online then return 'diag.ui.readOnly' end
  local info = st.sim and st.sim.sim and st.sim.sim()
  if not require('src/game/sim').live(info) then return 'ontrack.liveOnly' end
  -- Le passage de ligne et la fermeture d'un tour ne sont pas définis en A vers B.
  local fast = ws.bundle.fast
  if (fast and fast.pointToPoint) or (not fast and ws.layout.ui and ws.layout.ui.pointToPoint) then
    return 'ontrack.loopOnly'
  end
end

local function cancelRecording(u)
  if u.building then u.building:cancel() end
  u.building, u.rec, u.msg, u.lapFail = nil, nil, nil, nil
end

local function startRecording(st, u)
  if u.building or recordingBlock(st, st.ws) then return end
  u.rec = lapRecord.new(settings.get(st.settings, 'pointStep'))
  u.rec.owner, u.rec.source = st.ws, st.session.current
  u.lapFail, u.msg = nil, nil
end

---Garde le tour entier ou la portion entre deux virages. Une seule commande annulable,
---publiée si le document et la session sont restés les mêmes pendant la préparation.
---@return boolean
function M.keepLap(app, firstTurn, lastTurn)
  local st = app.state()
  local u, ws = st.ui.ontrack, st.ws
  local rec = u and u.rec
  if not (rec and rec.result and rec.result.valid) or u.building or recordingBlock(st, ws)
      or rec.owner ~= ws or rec.source ~= st.session.current then return false end
  local line = currentLine(ws, u)
  if not line and (firstTurn or not ws.loaded.fastError or ws.loaded.fastError.code ~= 'E_ABSENT') then
    return false
  end
  if (firstTurn == nil) ~= (lastTurn == nil) then return false end
  local version, revision = ws.version, ws.analysisRevision
  local label = firstTurn and { key = 'ontrack.cmd.keepSpan', params = { from = firstTurn.name, to = lastTurn.name } }
    or { key = 'ontrack.cmd.keep' }
  local job = jobs.start('createFromLap', function(j)
    if not line then
      return require('src/core/line_generate').fromLap(rec.result.samples, ws.layout, st.session.tracksDir, j)
    end
    local edges = workspace.context(ws).edges
    if not firstTurn then return lapRecord.toDoc(rec.result.samples, line, edges) end
    local lap = lapRecord.toDoc(rec.result.samples, line)
    local doc, why = lapRecord.mergeSpan(line, lap, firstTurn.sStart, lastTurn.sEnd, M.JOIN_M, edges)
    j.reason = why
    return doc
  end)
  u.building, u.lapFail, u.msg = job, nil, nil
  job.onDone = function(j)
    if u.building ~= j then return end
    u.building = nil
    if st.ws ~= ws or st.ui.ontrack ~= u or u.rec ~= rec or recordingBlock(st, ws)
        or rec.source ~= st.session.current then return end
    if j.reason then u.msg = j.reason; return end
    if ws.version ~= version or ws.analysisRevision ~= revision or not j.ok or not j.result then
      u.lapFail = true
      return
    end
    local b = ws.bundle
    workspace.commit(ws, label, { fast = j.result, pit = b.pit, hints = b.hints })
    u.rec = nil
    if not line then
      app.go('editor')
      if st.ui.editor then st.ui.editor.majMsg = 'maj.genReview' end
    end
  end
  app.run(job)
  return true
end

---Raccourci global (Ctrl+Alt, résolu par app.shortcuts, actif après T-16) : ligne 3D, enregistrement, garder ou
---jeter le tour.
function M.globalShortcut(app, id)
  local u = ui_(app)
  local st = app.state()
  if id == 'toggleLine' then
    u.show3D = not u.show3D
  elseif id == 'record' and st.sim then
    if u.rec and u.rec.phase ~= 'done' then
      cancelRecording(u)
    else
      startRecording(st,u)
    end
  elseif id == 'keepLap' then
    M.keepLap(app)
  elseif id == 'dropLap' and u.rec and u.rec.phase == 'done' then
    cancelRecording(u)
  end
end

---Mise à jour à chaque frame (même fenêtre fermée) : enregistrement et test en piste.
function M.update(app, dt)
  local st = app.state()
  local sim = st.sim
  local u = st.ui.ontrack
  if not sim or not u then
    return
  end
  if u.rec and (u.rec.owner ~= st.ws or recordingBlock(st, st.ws) or u.rec.source ~= st.session.current) then
    cancelRecording(u)
  end
  if u.rec and u.rec.phase ~= 'done' then
    local f = sim.frame(0, dt)
    if f then
      lapRecord.feed(u.rec, f)
    end
  end
  local r=u.run
  if not r or r.stopped then return end
  if st.session.online or not require('src/core/session').isInGame(st.session,r.source.layout) then
    r.done,r.interrupted,r.detached,r.stopped=true,true,true,true
    trackTest.release(sim,r)
    return
  end
  if not r.done then
    local bridge=require('src/game/safety_bridge')
    -- La Safety Car peut être désignée après la préparation, avant que la
    -- première IA ne reçoive la copie. À cet instant r.cars est encore vide.
    local due = r.loadIn ~= nil and r.loadIn <= dt
    local sc = bridge.current(st, r.source, due)
    if sc.simPaused then return end
    if bridge.uncertain(sc) or r.safetyIndex ~= sc.index or (sc.index and r.cars[sc.index]) then
      r.done,r.interrupted=true,true
      trackTest.stop(sim,r)
      return
    end
  end
  if not r.done and (r.owner~=st.ws or r.source~=st.session.current or r.owner.version~=r.version) then
    r.done,r.interrupted=true,true
    trackTest.stop(sim,r)
  elseif not r.done then
    trackTest.tick(sim,r,dt)
  elseif (r.retries or 0)<3 then
    r.retryIn=(r.retryIn or 0)-dt
    if r.retryIn<=0 then
      r.retries=(r.retries or 0)+1
      trackTest.stop(sim,r)
    end
  end
end

function M.release(app)
  local st=app.state()
  local r=st.ui.ontrack and st.ui.ontrack.run
  if r and not r.stopped and st.sim and not st.session.online
      and require('src/core/session').isInGame(st.session,r.source.layout) then
    trackTest.stop(st.sim,r)
  end
  -- Clé partagée rendue même si une IA garde encore la copie (demande d'AdvancedIA, 22/12/2026).
  if r and st.sim then trackTest.release(st.sim,r) end
end

---Rendu 3D (fonction de rendu transparent de CSP).
function M.draw3D(app)
  local st = app.state()
  local u = st.ui.ontrack
  if not st.sim or not u or not (u.show3D or u.edgeL or u.edgeR) or not st.ws or not sameTrack(st,st.ws) then
    return
  end
  local line = currentLine(st.ws, u)
  if not line then
    return
  end
  local progress = st.sim.progress()
  if not progress then
    return
  end
  local store = st.settings
  local opts = u.ribbon or {}
  u.ribbon = opts
  opts.center, opts.left, opts.right = u.show3D, u.edgeL, u.edgeR
  opts.s0 = progress * line.total
  opts.ahead = settings.get(store, 'lineDistance')
  opts.width = settings.get(store, 'lineWidth')
  opts.opacity = settings.get(store, 'lineOpacity')
  opts.mode = settings.get(store, 'lineColor')
  st.sim.drawLine(line, opts)
end

local function reasonsText(reasons)
  local out = {}
  for _, k in ipairs(M.REASONS) do
    if reasons[k] then
      out[#out + 1] = t('ontrack.reason.' .. k)
    end
  end
  return table.concat(out, ' · ')
end

local function showPanel(app, u, px0, cy, cw)
  local store = app.state().settings
  draw.textBox(t('ontrack.show3D'), 'bodySemi', 13, px0, cy, cw - 48, 22, 'start', 'center', false, c.text)
  if widgets.toggle('##show3d', u.show3D, px0 + cw - 34, cy + 2) then
    u.show3D = not u.show3D
  end
  cy = cy + 30
  for j,key in ipairs({'edgeL','edgeR'}) do
    local x=px0+(j-1)*cw/2
    draw.textBox(t('rebuild.'..key),'body',11,x,cy,cw/2-36,22,'start','center',false,c.text)
    if widgets.toggle('##road'..key,u[key]==true,x+cw/2-36,cy+1) then u[key]=not u[key] end
  end
  cy=cy+26
  draw.textBox(t('ontrack.color'), 'body', 12, px0, cy, cw, 18, 'start', 'center', false, c.text2)
  cy = cy + 22
  local cx = px0
  for _, m in ipairs({ 'speed', 'gold', 'white' }) do
    local clicked, w =
      widgets.chip('##lc' .. m, t('ontrack.color.' .. m), cx, cy, 26, settings.get(store, 'lineColor') == m)
    if clicked then
      settings.set(store, 'lineColor', m)
    end
    cx = cx + w + 6
  end
  cy = cy + 36
  for _, o in ipairs({ { 'lineWidth', 'm', 0.1 }, { 'lineOpacity', 'pct', 0.05 }, { 'lineDistance', 'm', 50 } }) do
    local spec = settings.SCHEMA[o[1]]
    local v = settings.get(store, o[1])
    draw.textBox(t('ontrack.opt.' .. o[1]), 'body', 12, px0, cy, cw * 0.6, 18, 'start', 'center', false, c.text2)
    draw.textBox(i18n.format(v, o[2]), 'monoSemi', 12, px0 + cw * 0.6, cy, cw * 0.4, 18, 'end', 'center', false, c.text)
    cy = cy + 20
    local nv = widgets.slider('##sl' .. o[1], v, spec[3], spec[4], o[3], px0, cy, cw, 20)
    if nv ~= v then
      settings.set(store, o[1], nv)
    end
    cy = cy + 28
  end
  return cy
end

local function recordPanel(app, ws, u, px0, cy, cw)
  local st = app.state()
  local rec = u.rec
  local line = currentLine(ws, u)
  local block = recordingBlock(st, ws)
  if block then
    draw.textBox(t(block),'body',12,px0,cy,cw,62,'start','start',true,c.warnText)
    return cy+68
  end
  if not rec then
    draw.textBox(t('ontrack.recordHint'), 'body', 12, px0, cy, cw, 54, 'start', 'start', true, c.text2)
    cy = cy + 60
    if widgets.button('##recStart', upper(t('ontrack.start')), px0, cy, cw, 38, 'gold', not st.sim, 13) then
      startRecording(st,u)
    end
    return cy + 46
  end
  local status
  if rec.phase == 'wait' then
    status = t('ontrack.waiting')
  elseif rec.phase == 'run' then
    status = t('ontrack.recording', { d = rec.dist, n = #rec.samples })
  else
    status = rec.result.valid and t('ontrack.lapValid', { d = rec.dist }) or t('ontrack.lapInvalid')
  end
  draw.textBox(status, 'bodySemi', 13, px0, cy, cw, 22, 'start', 'center', false, c.text)
  cy = cy + 24
  if next(rec.reasons) then
    draw.textBox(reasonsText(rec.reasons), 'body', 11.5, px0, cy, cw, 36, 'start', 'start', true, c.warnText)
    cy = cy + 40
  end
  if rec.phase ~= 'done' then
    if widgets.button('##recStop', upper(t('ontrack.cancel')), px0, cy, cw, 34, 'dark', false, 12) then
      cancelRecording(u)
    end
    return cy + 42
  end
  if u.building or u.lapFail then
    draw.textBox(t(u.building and 'maj.working' or 'maj.lapFailed'),'body',
      12,px0,cy,cw,62,'start','start',true,c.warnText)
    cy=cy+68
  end
  local ro = ws.readOnly or u.building~=nil or rec.owner~=ws
  if rec.result.valid and (line or (ws.loaded.fastError and ws.loaded.fastError.code=='E_ABSENT')) then
    if widgets.button('##recKeep', upper(t('ontrack.keep')), px0, cy, cw, 38, 'gold', ro, 13) then
      M.keepLap(app)
    end
    cy = cy + 46
    -- Garder V… à V… seulement.
    u.turns = u.turns or (line and line:turns()) or {}
    local turns = u.turns
    if #turns >= 2 then
      u.mergeA = math.max(1, math.min(#turns, u.mergeA or 1))
      u.mergeB = math.max(u.mergeA, math.min(#turns, u.mergeB or math.min(#turns, u.mergeA + 1)))
      local hw = (cw - 12) / 3
      for k, key in ipairs({ 'mergeA', 'mergeB' }) do
        local bx = px0 + (k - 1) * (hw + 6)
        if widgets.button('##' .. key, turns[u[key]].name, bx, cy, hw, 30, 'dark', false, 12) then
          u[key] = u[key] % #turns + 1
        end
      end
      if widgets.button('##recMerge', upper(t('ontrack.keepSpan')), px0 + 2 * (hw + 6), cy, hw, 30, 'gold', ro, 11) then
        M.keepLap(app, turns[u.mergeA], turns[u.mergeB])
      end
      cy = cy + 38
    end
  end
  if widgets.button('##recDrop', upper(t('ontrack.drop')), px0, cy, cw, 34, 'dark', false, 12) then
    cancelRecording(u)
  end
  cy = cy + 42
  local keep = app.shortcuts().byId.keepLap
  if keep and keep.state == 'active' then
    draw.textBox(t('ontrack.keysHint'), 'mono', 11, px0, cy, cw, 18, 'start', 'center', false, c.text3)
    cy = cy + 22
  end
  if u.msg then
    draw.textBox(t(u.msg), 'body', 11.5, px0, cy, cw, 36, 'start', 'start', true, c.warnText)
    cy = cy + 40
  end
  return cy
end

---Panneau du test en piste (§13), dessiné dans l'écran Enregistrer.
function M.testPanel(app, ws, x, y, w, h)
  local st = app.state()
  local u = ui_(app)
  local missing = {}
  local bridge=require('src/game/safety_bridge')
  local safety=bridge.current(st,ws)
  if bridge.uncertain(safety) then
    missing[#missing+1]='AdvancedIA  ·  '..t('sc.link.'..safety.state)
  end
  local test=st.ui.autotest
  if test and (test.loaded or test.busy) then missing[#missing+1]=t('autotest.busy') end
  if not st.sim or not require('src/core/session').isInGame(st.session,ws.layout) then
    missing[#missing + 1] = t('ontrack.test.notInGame')
  end
  local verify=st.ui.verify
  local previous=verify and verify.planWs==ws and verify.planResult==ws.result and verify.plan or nil
  if verify and verify.planJob and not verify.planJob.done then missing[#missing+1]=t('ontrack.test.preparing') end
  if not ws.bundle.fast then
    missing[#missing+1]=t('diag.common.noFast')
  elseif ws.bundle.fast.pointToPoint then
    missing[#missing+1]=t('ontrack.loopOnly')
  elseif not ws.loaded.fast and ws.bundle.fast.hasGrid==0 and not passed(app,'T-02') then
    missing[#missing+1]=t('ontrack.test.needT02')
  end
  if st.session.online then
    missing[#missing + 1] = t('ontrack.test.online')
  end
  if st.sim and st.sim.splineSupport then
    local why=st.sim.splineSupport(trackTest.needsHints(ws.bundle),ws.loaded.fast~=nil)
    if why then missing[#missing+1]=t(why) end
  end
  for _, id in ipairs({ 'T-01', 'T-10' }) do
    if not passed(app, id) then
      missing[#missing + 1] = t('verify.gate', { id = id })
    end
  end
  local cur = st.session.current
  if not cur or not cur.layout or ws.readOnly then
    missing[#missing + 1] = t('save.err.readOnly')
  end
  local run = u.run
  if not run and not u.testJob then
    draw.textBox(t('ontrack.test.hint'), 'body', 12, x, y, w, 36, 'start', 'start', true, c.text2)
    local my = y + 40
    if st.sim then
      local count=math.max(0,st.sim.aiCount()-(safety.index and 1 or 0))
      if count==0 then missing[#missing+1]=t('ontrack.test.noAI') end
      local grid = t('ontrack.test.grid', { n = count })
      if safety.index then grid=grid..'  ·  '..t('sc.excluded',{n=safety.index}) end
      draw.textBox(grid, 'bodySemi', 12, x, my, w, 18, 'start', 'center', false, c.text)
      my = my + 22
      if safety.state=='absent' and count>0 and #missing==0 then
        draw.textBox(t('ontrack.test.noBridge'),'body',11,x,my,w,30,'start','start',true,c.warnText)
        my = my + 30
      end
    end
    for _, m in ipairs(missing) do
      draw.textBox(m, 'body', 11, x, my, w, 30, 'start', 'start', true, c.warnText)
      my = my + 30
    end
    if u.testError then
      draw.textBox(
        t(u.testError.key, u.testError.params),
        'body',
        11,
        x,
        my,
        w,
        30,
        'start',
        'start',
        true,
        c.errorText
      )
    end
    if widgets.button('##testGo', upper(t('ontrack.test.go')), x, y + h - 36, 200, 34, 'gold', #missing > 0, 12) then
      local bundle,version = ws.bundle,ws.version
      local layoutDir = cur.layout.dir
      local circuitDoc = ws.loaded.fast
      u.testError = nil
      local job = jobs.start('trackTest', function()
        return { trackTest.writeCopy(layoutDir, bundle, function(id)
          return passed(app, id)
        end,previous,circuitDoc) }
      end)
      u.testJob = job
      job.onDone = function(j)
        u.testJob = nil
        local files, e =
          j.ok and j.result[1],
          j.ok and j.result[2] or { key = 'common.error', params = { message = tostring(j.error) } }
        if not files then
          u.testError = e
          return
        end
        local other=st.ui.autotest
        if st.screen~='verify' or st.ws~=ws or ws.readOnly or ws.version~=version or ws.bundle~=bundle
            or st.session.current~=cur or st.session.online or (other and (other.busy or other.loaded))
            or not passed(app,'T-01') or not passed(app,'T-10')
          or not require('src/core/session').isInGame(st.session,cur.layout) then
          u.testError={key='autotest.changed'};return
        end
        local live=bridge.current(st,ws,true)
        if live.state~=safety.state or live.index~=safety.index or live.model~=safety.model then
          u.testError={key='autotest.changed'}
          return
        end
        local r,se,pending=trackTest.start(st.sim,files,live.index,st.sim.trackIds and st.sim.trackIds(),st.suite)
        r=r or pending
        if r then r.owner,r.source,r.version=ws,cur,version end
        u.run,u.testError=r,se
      end
      app.run(job)
    end
    return
  end
  if u.testJob then
    draw.textBox(t('ontrack.test.preparing'), 'body', 12, x, y, w, 24, 'start', 'center', false, c.text2)
    return
  end
  local s = trackTest.summary(run)
  local title = run.done and not run.stopped and t('autotest.resetFailed')
    or run.error and t(run.error.key, run.error.params)
    or run.loadIn and t('ontrack.test.preparing')
    or run.detached and t('studio.testDetached')
    or run.interrupted and t('studio.testInterrupted')
    or run.done and (run.timedOut and t('ontrack.test.timeout') or t('ontrack.test.done'))
    or t('ontrack.test.running', { laps = s.minLaps or 0, n = trackTest.LAPS })
  draw.textBox(title, 'bodySemi', 13, x, y, w, 22, 'start', 'center', false, c.text)
  local rows = {
    { 'cars', tostring(s.cars) },
    { 'offs', tostring(s.offs) },
    { 'contacts', tostring(s.contacts) },
    { 'cuts', tostring(s.cuts) },
    { 'overtakes', tostring(s.overtakes) },
    { 'pitStops', tostring(s.pitStops) },
    { 'best', s.bestMs and i18n.format(s.bestMs / 1000, 's') or '—' },
    { 'accel', i18n.format(s.maxAccel, 'mps2') },
    { 'decel', i18n.format(s.maxDecel, 'mps2') },
  }
  local colW = w / 3
  for k, r in ipairs(rows) do
    local rx = x + ((k - 1) % 3) * colW
    local ry = y + 28 + math.floor((k - 1) / 3) * 34
    draw.textBox(
      upper(t('ontrack.test.' .. r[1])),
      'label',
      9.5,
      rx,
      ry,
      colW - 8,
      14,
      'start',
      'center',
      false,
      c.text3
    )
    draw.textBox(r[2], 'monoSemi', 13, rx, ry + 14, colW - 8, 18, 'start', 'center', false, c.text)
  end
  -- Mesures réinjectées dans le modèle de vitesse (§9.6) pour ce tracé, pour la catégorie choisie.
  local cy = y + 28 + 3 * 34 + 4
  if run.done and run.stopped and not run.interrupted and not run.timedOut and run.owner==ws
    and ws.version==run.version and s.calibAccel and s.calibDecel and ws.prefs then
    local a = math.max(trackPrefs.CALIB_A_MIN, math.min(trackPrefs.CALIB_A_MAX, s.calibAccel))
    local d = math.max(trackPrefs.CALIB_D_MIN, math.min(trackPrefs.CALIB_D_MAX, s.calibDecel))
    local label = t('ontrack.test.calib', { a = a, d = d })
    draw.textBox(label, 'body', 11.5, x, cy, w, 18, 'start', 'center', false, c.text2)
    cy = cy + 22
    local cx = x
    for _, cat in ipairs({ 'f1', 'gt3', 'touring' }) do
      local had = ws.prefs.calib and ws.prefs.calib[cat]
      local clicked, bw = widgets.chip('##calib' .. cat, t('diag.cat.' .. cat), cx, cy, 26, had ~= nil)
      if clicked then
        ws.prefs.calib = ws.prefs.calib or {}
        ws.prefs.calib[cat] = not had and { aLong = a, dMax = d } or nil
        if next(ws.prefs.calib) == nil then
          ws.prefs.calib = nil
        end
        workspace.applyPrefs(ws, ws.prefs)
        diagnosticScreen.savePrefs(app, ws)
      end
      cx = cx + bw + 6
    end
  end
  if not run.done then
    if widgets.button('##testStop', upper(t('ontrack.test.stop')), x, y + h - 36, 200, 34, 'dark', false, 12) then
      trackTest.stop(st.sim, run)
      run.done, run.timedOut = true, true
    end
  elseif not run.stopped then
    if widgets.button('##testRestore',upper(t('studio.restoreAI')),x,y+h-36,200,34,'amber',st.session.online,12) then
      run.retries=0
      trackTest.stop(st.sim,run)
    end
  elseif widgets.button('##testAgain', upper(t('ontrack.test.again')), x, y + h - 36, 200, 34, 'dark', false, 12) then
    u.run = nil
  end
end

---Dessine l'écran.
function M.draw(app, x, y, w, h)
  local st = app.state()
  local u = ui_(app)
  local ws = diagnosticScreen.workspace(app)
  local bodyH = h - M.FOOTER_H
  draw.rect(x, y, M.LEFT_W, bodyH, c.bgPanel)
  draw.rect(x + M.LEFT_W - 1, y, 1, bodyH, c.line)
  local px0, cw = x + 18, M.LEFT_W - 36
  local cy = y + 16
  draw.textBox(upper(t('ontrack.title')), 'title', 18, px0, cy, cw, 26, 'start', 'center', false, c.text)
  cy = cy + 36
  local modes = { 'show', 'record', 'markers' }
  local hw = cw / #modes
  for k, m in ipairs(modes) do
    local on = u.mode == m
    local bx = px0 + (k - 1) * hw
    local clicked = draw.hit('##otmode' .. m, bx, cy, hw, 30)
    if on then
      draw.vgradient(bx, cy, hw, 30, c.accentTop, c.accentBottom)
    else
      draw.rect(bx, cy, hw, 30, c.bgButton)
    end
    draw.textBox(
      upper(t('ontrack.mode.' .. m)),
      'cond',
      11,
      bx,
      cy,
      hw,
      30,
      'center',
      'center',
      false,
      on and c.onAccent or c.textButton
    )
    if clicked then
      u.mode = m
    end
  end
  cy = cy + 44
  if not st.sim then
    draw.textBox(t('ontrack.notInGame'), 'body', 13, px0, cy, cw, 60, 'start', 'start', true, c.warnText)
    cy = cy + 64
  end
  if not ws then
    draw.textBox(t('diag.ui.noImport'), 'body', 13, px0, cy, cw, 60, 'start', 'start', true, c.text2)
  elseif u.mode == 'show' then
    showPanel(app, u, px0, cy, cw)
  elseif u.mode == 'markers' then
    require('src/ui/markers_panel').draw(app, ws, u, sameTrack(st, ws), px0, cy, cw, y + bodyH - 12)
  else
    recordPanel(app, ws, u, px0, cy, cw)
  end
  -- Carte : ligne actuelle, tour enregistré, voiture.
  local mx, mw = x + M.LEFT_W, w - M.LEFT_W
  local v = u.view
  v:frame(mx + 10, y + 10, mw - 20, bodyH - 20)
  local line = ws and currentLine(ws, u)
  if line then
    local function fit()
      local b = view2d.bounds(line)
      if b then
        v:fit(b, 24)
      end
    end
    if not u.fitted or u.fittedWs ~= ws then
      fit()
      u.fitted, u.fittedWs = true, ws
    end
    local L = { fast = line, speed = true, polylines = {}, dots = {} }
    if u.rec and #u.rec.samples > 1 then
      L.polylines[1] = { pts = u.rec.samples, color = c.accentTop, width = 2 }
    end
    if u.mode == 'markers' then
      local here = st.sim and sameTrack(st, ws)
      for _, d in ipairs(require('src/ui/markers_panel').dots(ws, u, here)) do L.dots[#L.dots + 1] = d end
    end
    local car = st.sim and sameTrack(st,ws) and st.sim.carStats(0)
    if car then
      local px, _, pz = line:pointAt(car.spline * line.total)
      L.dots[1] = { x = px, z = pz, color = c.accent, r = 6 }
    end
    map2d.draw(v, L)
    map2d.pointer('##otmap', v, fit, {})
  end
  draw.rect(x, y + bodyH, w, M.FOOTER_H, c.bgHeader)
  draw.rect(x, y + bodyH, w, 1, c.line)
  draw.textBox(
    t('ontrack.footer'),
    'body',
    11,
    x + 20,
    y + bodyH,
    w - 40,
    M.FOOTER_H,
    'start',
    'center',
    false,
    c.text3
  )
end

return M
