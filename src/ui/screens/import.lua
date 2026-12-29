-- Écran 01 « Importer » (maquette Accueil, PDR §2.1, §7, §15.3) : présentation, bibliothèque des circuits,
-- détection du tracé choisi, sauvegarde de l'origine. Colonnes logiques : 300 | souple | 420.
local app_info = require('src/core/app_info')
local backup = require('src/core/backup')
local draw = require('src/ui/draw')
local hints = require('src/core/hints_io')
local i18n = require('src/i18n/init')
local jobs = require('src/core/jobs')
local scale = require('src/ui/scale')
local scan = require('src/core/track_scan')
local selftest = require('src/core/selftest')
local session = require('src/core/session')
local theme = require('src/ui/theme')
local widgets = require('src/ui/widgets')
local upper = require('src/i18n/init').upper

local M = {}
local c = theme.c
local t = i18n.t

M.LEFT_W = 300 -- px logiques
M.RIGHT_W = 420
M.ROW_H = 54
M.ROW_GAP = 3
M.WHEEL_STEP = 57 -- px logiques par cran de molette
M.BADGE_W = 64 -- px logiques : badge « en jeu »
M.LENGTH_SAME_M = 50 -- m : tracés d'un circuit tenus pour de même longueur

M.ORIGIN_RECHECK_S = 2 -- s : présence d'une origine sur le disque relue au plus à ce rythme, pas à chaque image

M.LENGTH_W = 84 -- px logiques : colonne longueur, élargie quand le texte ne tient pas (écart « 2.64–5.14 km »)

local FILTERS = { 'all', 'warn', 'ok', 'none' }

-- Nombre de zones accordé (1 zone, 2 zones), « aucune » à zéro.
local function zonesText(n)
  if n == 0 then
    return t('common.none')
  end
  return n == 1 and t('common.zone') or t('common.zones', { n = n })
end

-- Origine laissée par une session précédente : après un redémarrage, le tracé n'est pas encore importé mais sa
-- sauvegarde existe déjà (essai en jeu du 29/12/2026 : l'écran annonçait encore « sera sauvegardée »).
local originSeen = {}
local function originOnDisk(dir)
  if type(dir) ~= 'string' then
    return false
  end
  local now, seen = os.clock(), originSeen[dir]
  if not seen or now - seen.at >= M.ORIGIN_RECHECK_S then
    seen = { at = now, yes = backup.exists(dir) }
    originSeen[dir] = seen
  end
  return seen.yes
end

local function ui_(app)
  local st = app.state()
  st.ui.import = st.ui.import or { filter = 'all', search = '', scroll = 0, layoutIndex = 1 }
  return st.ui.import, st
end

local STATUS_COLOR = {
  ok = c.ok,
  warn = c.warn,
  offset = c.warn,
  none = c.error,
  unreadable = c.error,
  unknown = c.text2b,
}

local function statusText(status)
  if status.kind == 'warn' then
    return status.problems == 1 and t('import.status.warn1') or t('import.status.warn', { n = status.problems })
  end
  return t('import.status.' .. status.kind)
end

-- Statut d'un circuit : le pire de ses tracés (sans ligne < illisible < décalé < problèmes < inconnu < sain).
local RANK = { none = 1, unreadable = 2, offset = 3, warn = 4, unknown = 5, ok = 6 }
local function circuitStatus(sess, g)
  local worst
  for _, l in ipairs(g.layouts) do
    local s = session.statusOf(sess, l)
    if not worst or RANK[s.kind] < RANK[worst.kind] then
      worst = s
    end
  end
  return worst or { kind = 'none' }
end

local function filterKind(kind)
  if kind == 'ok' then
    return 'ok'
  elseif kind == 'none' then
    return 'none'
  elseif kind == 'unknown' then
    return 'unknown'
  end
  return 'warn'
end

-- maxMeters : longueur du plus long tracé du circuit ; affichée en écart si elle diffère de plus de LENGTH_SAME_M.
local function lengthText(app, meters, maxMeters)
  if not meters then
    return t('common.dash')
  end
  local imperial = require('src/core/settings').get(app.state().settings, 'units') == 'imperial'
  local unit = imperial and 1609.344 or 1000
  local value = ('%.2f'):format(meters / unit)
  if maxMeters and maxMeters - meters > M.LENGTH_SAME_M then
    value = value .. '–' .. ('%.2f'):format(maxMeters / unit)
  end
  return t(imperial and 'common.mi' or 'common.km', { value = value })
end

-- Aperçu du tracé choisi : lecture en tâche de fond (aucune écriture), longueur calculée.
local function preview(app, layout)
  local u = ui_(app)
  if u.previewFor == layout then
    return u.preview
  end
  if u.previewJob then
    u.previewJob:cancel() -- un seul aperçu à la fois : l'ancien est abandonné
  end
  u.previewFor, u.preview = layout, nil
  local job = jobs.start('preview', function()
    local loaded = scan.load(layout, nil, true)
    local info = { loaded = loaded }
    if loaded.fast then
      info.lengthM = loaded.fast.length or (layout.ui and layout.ui.length)
    end
    return info
  end)
  job.onDone = function(j)
    if u.previewFor == layout then
      u.preview=j.ok and j.result or {failed=true}
    end
  end
  u.previewJob = job
  app.run(job)
  return nil
end

local function left(app, x, y, w, h)
  draw.rect(x, y, w, h, c.bgPanel)
  draw.rect(x + w - 1, y, 1, h, c.line)
  local px0 = x + 24
  local cy = y + 28
  draw.image(theme.ASSETS.emblem, px0, cy, 104, 104)
  cy = cy + 104 + 20
  draw.text('WHK AI', 'title', 38, px0, cy, c.text)
  draw.text('LINESTUDIO', 'title', 38, px0, cy + 36, c.accentText)
  cy = cy + 80
  draw.text(upper(t('app.tagline')), 'label', 12, px0, cy, c.text2)
  cy = cy + 30
  local lw = w - 48
  local _, lh = draw.measure(t('import.lead'), 'body', 14, lw)
  draw.textBox(t('import.lead'), 'body', 14, px0, cy, lw, lh + 4, 'start', 'start', true, c.text)
  cy = cy + lh + 20
  for i = 1, 4 do
    widgets.plate(('%02d'):format(i), px0, cy, i == 1)
    draw.text(upper(t('import.s' .. i .. '.title')), 'cond', 14, px0 + 46, cy, c.text)
    local text = t('import.s' .. i .. '.text')
    local _, th = draw.measure(text, 'body', 12.5, lw - 46)
    draw.textBox(text, 'body', 12.5, px0 + 46, cy + 18, lw - 46, th + 2, 'start', 'start', true, c.text2)
    cy = cy + 18 + th + 12
  end
  -- Bas de colonne : origine, soutien, version.
  local by = y + h - 22
  draw.text(app_info.label(t) .. '  ·  Assetto Corsa  ·  CSP', 'mono', 11, px0, by - 14, c.text2b)
  by = by - 14 - 12 - 46
  local clicked, hovered = draw.hit('##support', px0, by, lw, 46)
  draw.rect(px0, by, lw, 46, hovered and c.bgHover or c.bgField)
  draw.frame(px0, by, lw, 46, c.line)
  widgets.plate('?',px0+10,by+10,false,28,26)
  draw.textBox(t('import.support'), 'body', 12.5, px0 + 50, by, lw - 60, 46, 'start', 'center', true, c.text)
  if clicked and app.state().screens.settings then
    app.state().screens.settings.open(app, 'about')
  end
  local note = t('import.origin.title') .. ' ' .. t('import.origin.text')
  local _, nh = draw.measure(note, 'body', 12.5, lw - 24)
  by = by - 12 - nh - 24
  draw.rect(px0, by, lw, nh + 24, c.bgField)
  draw.rect(px0, by, 3, nh + 24, c.ok)
  draw.textBox(note, 'body', 12.5, px0 + 12, by + 12, lw - 24, nh + 2, 'start', 'start', true, c.textButton)
end

local function visibleCircuits(app)
  local u, st = ui_(app)
  local lib = st.session.library or {}
  local q = (u.search or ''):lower()
  local rev=st.session.statusRevision
  local cache=u.filtered
  if cache and cache.lib==lib and cache.q==q and cache.filter==u.filter and cache.rev==rev then return cache.out end
  local out = {}
  for _, g in ipairs(lib) do
    local status = circuitStatus(st.session, g)
    local kind = filterKind(status.kind)
    local passFilter = u.filter == 'all' or u.filter == kind
    local passSearch = q == '' or g.name:lower():find(q, 1, true) or g.circuit:lower():find(q, 1, true)
    if passFilter and not passSearch then
      for _,l in ipairs(g.layouts) do
        local m=l.ui or {}
        if table.concat({l.name or '',l.layout or '',m.country or '',m.city or '',
          m.author or ''},' '):lower():find(q,1,true) then
          passSearch=true; break
        end
      end
    end
    if passFilter and passSearch then
      out[#out + 1] = { g = g, status = status }
    end
  end
  u.filtered={lib=lib,q=q,filter=u.filter,rev=rev,out=out}
  return out
end

local function middle(app, x, y, w, h)
  local u, st = ui_(app)
  local sess = st.session
  draw.rect(x + w - 1, y, 1, h, c.line)
  local px0, cw = x + 24, w - 48
  local cy = y + 22
  widgets.caption(t('import.title'), px0, cy, c.text)
  local count = sess.library and #sess.library or 0
  local ct = upper(t('import.count', { n = count }))
  local ctw = draw.measure(ct, 'label', 11)
  widgets.caption(ct, px0 + cw - ctw, cy)
  cy = cy + 26
  local bw = widgets.buttonWidth(t('import.otherFolder'), 12)
  local text = widgets.input('search', u.search, t('import.search'), px0, cy, cw - bw - 6, 36)
  if text ~= u.search then
    u.search, u.scroll = text, 0
  end
  if widgets.button('##other', upper(t('import.otherFolder')), px0 + cw - bw, cy, bw, 36, 'dark') then
    M.pickFolder(app)
  end
  cy = cy + 36 + 14
  local fx = px0
  for _, f in ipairs(FILTERS) do
    local clicked, fw = widgets.chip('##f' .. f, upper(t('import.filter.' .. f)), fx, cy, 28, u.filter == f)
    if clicked then
      u.filter, u.scroll = f, 0
    end
    fx = fx + fw + 3
  end
  cy = cy + 28 + 14
  -- Liste.
  local listH = y + h - cy - 8
  local job = sess.libraryJob
  if not sess.library then
    draw.textBox(t('import.scanning'), 'body', 13, px0, cy, cw, 24, 'start', 'center', false, c.text2)
    widgets.progress(px0, cy + 30, cw, 3, job and job.progress or 0)
    return
  end
  local items = visibleCircuits(app)
  -- À l'ouverture, le circuit chargé dans le jeu est sélectionné, sur son tracé (essai en jeu : Snetterton 300
  -- lancé, 200 présélectionné), et amené dans la liste.
  if not u.autoSelected and sess.inGameLayout then
    u.autoSelected = true
    if not u.circuit or u.circuit == sess.inGameLayout.circuit then
      local l = sess.inGameLayout
      u.circuit = l.circuit
      for _, g in ipairs(sess.library) do
        if g.circuit == l.circuit then
          u.layoutIndex = M.inGameIndex(sess, g) or u.layoutIndex
        end
      end
      for i, it in ipairs(items) do
        if it.g.circuit == l.circuit then
          u.scroll = math.max(0, (i - 1) * (M.ROW_H + M.ROW_GAP) - listH / 3)
        end
      end
    end
  end
  if #items == 0 then
    draw.textBox(t('import.empty'), 'body', 13, px0, cy, cw, 24, 'start', 'center', false, c.text2)
    return
  end
  local total = #items * (M.ROW_H + M.ROW_GAP)
  if draw.hovered(px0, cy, cw, listH) and not draw.inert then
    u.scroll = u.scroll - ui.mouseWheel() * M.WHEEL_STEP
  end
  u.scroll = math.max(0, math.min(math.max(0, total - listH), u.scroll))
  draw.clip(px0, cy, cw, listH)
  local first = math.floor(u.scroll / (M.ROW_H + M.ROW_GAP)) + 1
  local last = math.min(#items, first + math.ceil(listH / (M.ROW_H + M.ROW_GAP)) + 1)
  for i = first, last do
    local it = items[i]
    local g = it.g
    local ry = cy + (i - 1) * (M.ROW_H + M.ROW_GAP) - u.scroll
    local sel = u.circuit == g.circuit
    local clicked, hovered = draw.hit(
      '##c' .. g.circuit,
      px0,
      math.max(cy, ry),
      cw,
      math.max(1, math.min(ry + M.ROW_H, cy + listH) - math.max(cy, ry))
    )
    if clicked and u.circuit ~= g.circuit then
      u.circuit, u.layoutIndex = g.circuit, M.inGameIndex(sess, g) or 1
    end
    draw.rect(px0, ry, cw, M.ROW_H, sel and c.bgSelected or (hovered and c.bgHover or c.bgPanel))
    if sel then
      draw.rect(px0, ry, 3, M.ROW_H, c.accent)
    end
    -- Longueur jamais tronquée : la colonne s'élargit, le nom cède la place (essai en jeu du 29/12/2026).
    local lenText = lengthText(app, g.lengthM, g.lengthMaxM)
    local lenW = math.max(M.LENGTH_W, math.ceil((draw.measure(lenText, 'cond', 15))) + 4)
    local nameW = cw - 14 - lenW - 150 - 24
    local inGame = M.inGameIndex(sess, g) ~= nil
    -- Badge « en jeu » à une place fixe, avant la longueur : jamais par-dessus le nom (essai en jeu).
    local badgeW = M.BADGE_W
    if inGame then
      nameW = nameW - badgeW - 8
      local bx = px0 + 14 + nameW + 8
      draw.rect(bx, ry + 10, badgeW, 17, rgbm(c.ok.r, c.ok.g, c.ok.b, 0.12))
      draw.textBox(upper(t('import.inGame')), 'label', 9.5, bx, ry + 10, badgeW, 17, 'center', 'center', false, c.ok)
    end
    draw.textBox(upper(g.name), 'cond', 16, px0 + 14, ry + 10, nameW, 18, 'start', 'center', false, c.text)
    local n = #g.layouts
    local meta = g.circuit .. ' · ' .. (n == 1 and t('import.layouts1') or t('import.layouts', { n = n }))
    draw.textBox(meta, 'mono', 10.5, px0 + 14, ry + 32, nameW, 14, 'start', 'center', false, c.text2b)
    draw.textBox(
      lenText,
      'cond',
      15,
      px0 + cw - 150 - 12 - lenW,
      ry,
      lenW,
      M.ROW_H,
      'end',
      'center',
      false,
      c.text
    )
    widgets.status(px0 + cw - 150 - 14, ry, 150, M.ROW_H, STATUS_COLOR[it.status.kind], statusText(it.status))
  end
  draw.unclip()
end

---Rang, dans le circuit g, du tracé chargé dans le jeu (nil : aucun).
---@return integer?
function M.inGameIndex(sess, g)
  for i, l in ipairs(g.layouts) do
    if session.isInGame(sess, l) then
      return i
    end
  end
  return nil
end

local function currentCircuit(app)
  local u, st = ui_(app)
  if u.external then
    return u.external
  end
  for _, g in ipairs(st.session.library or {}) do
    if g.circuit == u.circuit then
      return g
    end
  end
  return nil
end

local function elementRows(app, layout, info)
  local rows = {}
  local function add(label, color, value, alert)
    rows[#rows + 1] = { label, color, value, alert }
  end
  local loading = t('import.el.loading')
  local function splineValue(file, doc, err)
    if not layout.files[file].exists then
      return t('common.missing'), true
    end
    if info and info.failed then return t('common.unreadable'),true end
    if not info then
      return loading
    end
    if doc then
      return t('common.points', { n = doc.n })
    end
    if err and err.code == 'E_VERSION' then
      return t('import.el.otherFormat')
    end
    return t('common.unreadable'), true
  end
  local L = info and info.loaded
  local v, a = splineValue('fast_lane', L and L.fast, L and L.fastError)
  add(t('import.el.fast'), layout.hasLine and c.accent or c.error, v, a)
  if layout.hasLine then
    local n = L and #hints.zonesOf(L.hints, 'HINT') or nil
    add(
      t('import.el.hints'),
      c.accent,
      not L and loading or zonesText(n)
    )
  end
  v, a = splineValue('pit_lane', L and L.pit, L and L.pitError)
  add(t('import.el.pit'), layout.files.pit_lane.exists and c.pit or c.error, v, a)
  if layout.files.ideal_line.exists then
    v = splineValue('ideal_line', L and L.ideal, L and L.idealError)
    add(t('import.el.ideal'), c.text, v)
  end
  if layout.hasLine then
    local nd = L and #L.drs or nil
    add(t('import.el.drs'), c.drs, not L and loading or zonesText(nd))
    add(t('import.el.length'), c.text, info and lengthText(app, info.lengthM) or loading)
    add(t('import.el.edges'), c.text, L and L.fast and t('import.el.edgesValue') or (L and t('common.dash') or loading))
  end
  local boxes = layout.ui and layout.ui.pitboxes
  add(t('import.el.boxes'), c.pit, boxes and tostring(boxes) or t('common.dash'))
  return rows
end

local function eventsText(events)
  local parts = {}
  for _, e in ipairs(events or {}) do
    local key = 'import.ev.' .. e.kind
    parts[#parts + 1] = t(key, { file = e.file or e.key or '' })
  end
  return table.concat(parts, ' ')
end

local function right(app, x, y, w, h)
  local u, st = ui_(app)
  local sess = st.session
  draw.rect(x, y, w, h, c.bgField)
  local g = currentCircuit(app)
  if not g then
    return
  end
  local px0, cw = x + 22, w - 44
  local cy = y + 22
  u.layoutIndex = math.max(1, math.min(#g.layouts, u.layoutIndex or 1))
  local layout = g.layouts[u.layoutIndex]
  draw.textBox(upper(g.name), 'title', 24, px0, cy, cw, 26, 'start', 'center', false, c.text)
  local folder = 'content/tracks/' .. layout.circuit .. '/' .. (layout.layout ~= '' and (layout.layout .. '/') or '')
  draw.textBox(folder, 'mono', 11, px0, cy + 32, cw, 14, 'start', 'center', false, c.text2b)
  cy = cy + 58
  widgets.caption(t('import.layout'), px0, cy + 7)
  local lx = px0 + draw.measure(upper(t('import.layout')), 'label', 11) + 10
  for i, l in ipairs(g.layouts) do
    local label = upper(session.layoutLabel(l))
    local lw = widgets.buttonWidth(label, 11.5, 24)
    if lx + lw > px0 + cw then
      lx = px0
      cy = cy + 30
    end
    local clicked = widgets.chip('##l' .. i, label, lx, cy, 26, i == u.layoutIndex)
    if session.isInGame(sess, l) then
      -- Tracé chargé dans le jeu : repère vert sur sa puce.
      draw.rect(lx + lw - 9, cy + 4, 5, 5, c.ok)
    end
    if clicked then
      u.layoutIndex = i
    end
    lx = lx + lw + 3
  end
  cy = cy + 26 + 18
  widgets.caption(t('import.detected'), px0, cy)
  cy = cy + 20
  local info = preview(app, layout)
  local rows = elementRows(app, layout, info)
  for _, r in ipairs(rows) do
    draw.rect(px0, cy, cw, 30, c.bgPanel)
    draw.rect(px0 + 10, cy + 11, 8, 8, r[2])
    draw.textBox(r[1], 'body', 12.5, px0 + 28, cy, cw - 150, 30, 'start', 'center', false, c.text)
    draw.textBox(
      r[3],
      'body',
      12.5,
      px0 + cw - 140,
      cy,
      130,
      30,
      'end',
      'center',
      false,
      r[4] and (r[3] == t('common.missing') and c.errorText or c.warnText) or c.text2
    )
    cy = cy + 33
  end
  cy = cy + 10
  -- Sauvegarde de l'origine, puis action.
  local imported = sess.current and sess.current.layout == layout and sess.current or nil
  local title, path, note, color
  if not layout.hasLine then
    title, path, note, color = t('import.backup.none'), t('import.backup.noLine'), t('import.backup.noteNone'), c.error
  elseif imported and imported.backup then
    title, color = t('import.backup.done'), c.ok
    path = t('import.backup.path', { folder = layout.layout ~= '' and layout.layout or layout.circuit })
    note = eventsText(imported.events)
    note = note ~= '' and note or t('import.backup.note')
  elseif imported and imported.backupError then
    title, color = t('import.backup.blocked'), c.error
    path, note = imported.backupError.code, t('backup.err.' .. imported.backupError.code)
  elseif not imported and originOnDisk(layout.dir) then
    title, color = t('import.backup.done'), c.ok
    path = t('import.backup.path', { folder = layout.layout ~= '' and layout.layout or layout.circuit })
    note = t('import.backup.note')
  else
    title, color = t('import.backup.todo'), c.accent
    path = t('import.backup.path', { folder = layout.layout ~= '' and layout.layout or layout.circuit })
    note = t('import.backup.note') .. ' ' .. t('import.firstImportNote')
  end
  if sess.online then
    note = t('common.online')
  elseif layout.hasLine and not sess.canWrite() and not imported then
    title, color, note = t('import.selftest.title'), c.warn, t('import.selftest.note')
  elseif imported and imported.readOnlyReason == 'selftest' then
    title, color, note = t('import.result.readOnly'), c.warn, t('import.selftest.failed')
  elseif imported and imported.readOnlyReason == 'hints' then
    title, color = t('import.backup.blocked'), c.error
    path, note = 'ai_hints.ini', t('backup.err.E_HINTS', { code = tostring(imported.loaded.hintsError) })
  end
  local _, nh = draw.measure(note, 'body', 12, cw - 24)
  local boxH = 24 + 18 + 16 + nh + 8
  local goY = y + h - 22 - 44
  local boxY = math.min(cy, goY - 14 - boxH)
  draw.rect(px0, boxY, cw, boxH, c.bgPanel)
  draw.rect(px0, boxY, 3, boxH, color)
  draw.textBox(title, 'cond', 14, px0 + 14, boxY + 10, cw - 24, 18, 'start', 'center', false, color)
  draw.textBox(path, 'mono', 10.5, px0 + 14, boxY + 32, cw - 24, 14, 'start', 'center', false, c.text2)
  draw.textBox(note, 'body', 12, px0 + 14, boxY + 50, cw - 24, nh + 4, 'start', 'start', true, c.textButton)
  -- Bouton principal.
  local job = (u.selftestJob and not u.selftestJob.done) and u.selftestJob or sess.importJob
  local busy = job ~= nil and not job.done
  if busy then
    draw.textBox(i18n.msg(job.label), 'body', 13, px0, goY, cw, 20, 'start', 'center', false, c.text2)
    widgets.progress(px0, goY + 28, cw, 4, job.progress)
  elseif layout.hasLine then
    local needTest = not sess.online and not sess.canWrite()
    local label = needTest and t('import.goSelftest') or t('import.go')
    if widgets.button('##go', upper(label), px0, goY, cw, 44, 'gold', false, 14) then
      if needTest then
        M.startSelftest(app, layout)
      else
        M.startImport(app, layout)
      end
    end
  else
    if widgets.button('##create', upper(t('maj.genImport')), px0, goY, cw, 44, 'gold', false, 14) then
      if not sess.online and not sess.canWrite() then M.startSelftest(app, layout)
      else M.startImport(app, layout) end
    end
  end
end

---Lance l'import du tracé (sauvegarde de l'origine puis lecture).
function M.startImport(app, layout)
  local st = app.state()
  local game = session.isInGame(st.session, layout) and st.game and st.game() or nil
  local job = session.import(st.session, layout, game)
  job.onDone = function(j)
    if not j.ok then
      app.dialog({
        title = t('common.error', { message = '' }),
        body = tostring(j.error),
        color = c.error,
        buttons = { { label = t('common.ok'), style = 'dark' } },
      })
      return
    end
    local loaded=j.result.loaded
    local u=ui_(app)
    u.previewFor,u.preview,u.filtered=nil,nil,nil
    if not loaded.fast and loaded.fastError and loaded.fastError.code=='E_ABSENT' then
      app.go('editor')
    else app.go('diagnostic') end
  end
  app.run(job)
end

---Lance T-01 (écriture dans <tracé>/ai/WHK_AILineStudio/selftest/), puis l'import : avec sauvegarde si T-01
---réussit, en lecture seule sinon (PDR §22-8).
function M.startSelftest(app, layout)
  local st = app.state()
  local job = jobs.start('selftest', function(j)
    j:report(0.05, 'import.selftest.running')
    local ok, steps = selftest.t01(layout.dir, not layout.hasLine)
    local failed
    for _, s in ipairs(steps) do
      if not s.ok then
        failed = s
        break
      end
    end
    local detail = failed and (failed.name .. (failed.detail and (' : ' .. failed.detail) or '')) or nil
    selftest.record(st.selftest, 'T-01', ok, st.env, detail)
    return { ok = ok, failed = failed }
  end)
  ui_(app).selftestJob = job
  job.onDone = function(j)
    local res = j.ok and j.result or { ok = false, failed = { name = 'crash', detail = tostring(j.error) } }
    if not res.ok then
      local f = res.failed or { name = 'crash' }
      local stepText = t('selftest.step.' .. f.name) .. ((f.detail and f.detail ~= '') and (' — ' .. f.detail) or '')
      app.dialog({
        title = t('import.selftest.failTitle'),
        body = t('import.selftest.failBody', { step = stepText }),
        color = c.error,
        buttons = { { label = t('common.ok') } },
      })
    end
    M.startImport(app, layout)
  end
  app.run(job)
end

---« Autre dossier… » : choix d'un dossier, validé comme tracé d'AC (§17), puis confirmation.
function M.pickFolder(app)
  local st = app.state()
  local function fail(body)
    app.dialog({
      title = t('import.otherFolder'),
      body = body,
      color = c.error,
      buttons = { { label = t('common.ok') } },
    })
  end
  local function onPicked(err, file)
    if err then
      fail(t('import.dialog.error', { message = tostring(err) }))
      return
    end
    if type(file) ~= 'string' or file == '' then
      return -- choix annulé
    end
    local dir = scan.folderFromFile(file)
    if not dir then
      fail(t('import.folder.notFound'))
      return
    end
    local layout, reason = scan.validateFolder(dir)
    if not layout then
      fail(t('import.folder.' .. tostring(reason or 'notFound')))
      return
    end
    local u = ui_(app)
    app.dialog({
      title = t('import.otherFolder'),
      body = t('import.folder.confirm', { folder = layout.dir }),
      buttons = {
        { label = t('common.cancel') },
        {
          label = t('common.confirm'),
          style = 'gold',
          action = function()
            local g = session.group({ layout })[1]
            u.external, u.circuit, u.layoutIndex = g, g.circuit, 1
          end,
        },
      },
    })
  end
  -- Sélecteur de fichier classique (celui qu'utilisent les autres apps) : on choisit un fichier du tracé et
  -- le dossier du tracé en est déduit. Toute erreur est affichée.
  local ok, e = pcall(os.openFileDialog, {
    title = t('import.otherFolder.title'),
    defaultFolder = st.session.tracksDir,
    fileTypes = {
      { name = t('import.dialog.types'), mask = '*.ai;ui_track.json;*.ini' },
    },
    addAllFilesFileType = true,
    flags = bit.bor(os.DialogFlags.PathMustExist, os.DialogFlags.FileMustExist),
  }, function(err, file)
    local okCb, eCb = pcall(onPicked, err, file)
    if not okCb then
      fail(t('import.dialog.error', { message = tostring(eCb) }))
    end
  end)
  if not ok then
    fail(t('import.dialog.error', { message = tostring(e) }))
  end
end

---Dessine l'écran.
function M.draw(app, x, y, w, h)
  local footer = 28
  local bodyH = h - footer
  left(app, x, y, M.LEFT_W, bodyH)
  local midW = w - M.LEFT_W - M.RIGHT_W
  middle(app, x + M.LEFT_W, y, midW, bodyH)
  right(app, x + M.LEFT_W + midW, y, M.RIGHT_W, bodyH)
  -- Pied de page.
  local fy = y + bodyH
  draw.rect(x, fy, w, footer, c.bgHeader)
  draw.rect(x, fy, w, 1, c.line)
  draw.circle(x + 20, fy + footer / 2, 3.5, c.ok)
  draw.textBox(t('import.footer'), 'mono', 10.5, x + 32, fy, w / 2, footer, 'start', 'center', false, c.text2b)
  draw.textBox(t('import.footer2'), 'body', 11, x + w / 2, fy, w / 2 - 20, footer, 'end', 'center', false, c.text3)
  if scale.compact() then
    return
  end
end

return M
