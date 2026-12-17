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
    u.turns = u.line and u.line:turns() or {}
  end
  return u.line
end

---Garde le tour enregistré entier (commande annulable du document de travail).
---@return boolean
function M.keepLap(app)
  local st = app.state()
  local u = st.ui.ontrack
  local ws = st.ws
  local rec = u and u.rec
  if not (rec and rec.result and rec.result.valid and ws and not ws.readOnly) then
    return false
  end
  local line = currentLine(ws, u)
  if not line then
    return false
  end
  local doc = lapRecord.toDoc(rec.result.samples, line, workspace.context(ws).edges)
  local b = ws.bundle
  workspace.commit(ws, { key = 'ontrack.cmd.keep' }, { fast = doc, pit = b.pit, hints = b.hints })
  u.rec = nil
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
      u.rec = nil
    else
      u.rec = lapRecord.new(settings.get(st.settings, 'pointStep'))
    end
  elseif id == 'keepLap' then
    M.keepLap(app)
  elseif id == 'dropLap' and u.rec and u.rec.phase == 'done' then
    u.rec = nil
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
  if u.rec and u.rec.phase ~= 'done' then
    local f = sim.frame(0, dt)
    if f then
      lapRecord.feed(u.rec, f)
    end
  end
  if u.run and not u.run.done then
    trackTest.tick(sim, u.run, dt)
  end
end

---Rendu 3D (fonction de rendu transparent de CSP).
function M.draw3D(app)
  local st = app.state()
  local u = st.ui.ontrack
  if not st.sim or not u or not u.show3D or not st.ws then
    return
  end
  local line = currentLine(st.ws, u)
  if not line then
    return
  end
  local f = st.sim.carStats(0)
  if not f then
    return
  end
  local store = st.settings
  st.sim.drawLine(line, {
    s0 = f.spline * line.total,
    ahead = settings.get(store, 'lineDistance'),
    width = settings.get(store, 'lineWidth'),
    opacity = settings.get(store, 'lineOpacity'),
    mode = settings.get(store, 'lineColor'),
  })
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
  if not rec then
    draw.textBox(t('ontrack.recordHint'), 'body', 12, px0, cy, cw, 54, 'start', 'start', true, c.text2)
    cy = cy + 60
    if widgets.button('##recStart', upper(t('ontrack.start')), px0, cy, cw, 38, 'gold', not st.sim, 13) then
      u.rec = lapRecord.new(settings.get(st.settings, 'pointStep'))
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
      u.rec = nil
    end
    return cy + 42
  end
  local ro = ws.readOnly
  if rec.result.valid and line then
    if widgets.button('##recKeep', upper(t('ontrack.keep')), px0, cy, cw, 38, 'gold', ro, 13) then
      M.keepLap(app)
    end
    cy = cy + 46
    -- Garder V… à V… seulement.
    local turns = u.turns or {}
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
        local a, b2 = turns[u.mergeA], turns[u.mergeB]
        local lapDoc = lapRecord.toDoc(rec.result.samples, line, nil)
        local nd, why = lapRecord.mergeSpan(line, lapDoc, a.sStart, b2.sEnd, M.JOIN_M, workspace.context(ws).edges)
        if nd then
          local b = ws.bundle
          workspace.commit(ws, { key = 'ontrack.cmd.keepSpan', params = { from = a.name, to = b2.name } }, {
            fast = nd,
            pit = b.pit,
            hints = b.hints,
          })
          u.rec, u.msg = nil, nil
        else
          u.msg = why
        end
      end
      cy = cy + 38
    end
  end
  if widgets.button('##recDrop', upper(t('ontrack.drop')), px0, cy, cw, 34, 'dark', false, 12) then
    u.rec = nil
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
  if not st.sim then
    missing[#missing + 1] = t('ontrack.test.notInGame')
  end
  if st.session.online then
    missing[#missing + 1] = t('ontrack.test.online')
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
      local grid = t('ontrack.test.grid', { n = st.sim.aiCount() })
      draw.textBox(grid, 'bodySemi', 12, x, my, w, 18, 'start', 'center', false, c.text)
      my = my + 22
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
      local bundle = ws.bundle
      local layoutDir = cur.layout.dir
      u.testError = nil
      local job = jobs.start('trackTest', function()
        return { trackTest.writeCopy(layoutDir, bundle, function(id)
          return passed(app, id)
        end) }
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
        local r, se = trackTest.start(st.sim, files)
        u.run, u.testError = r, se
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
  local title = run.done and (run.timedOut and t('ontrack.test.timeout') or t('ontrack.test.done'))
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
  if run.done and not run.timedOut and s.calibAccel and s.calibDecel and ws.prefs then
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
  local hw = cw / 2
  for k, m in ipairs({ 'show', 'record' }) do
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
      12,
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
    local car = st.sim and st.sim.carStats(0)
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
