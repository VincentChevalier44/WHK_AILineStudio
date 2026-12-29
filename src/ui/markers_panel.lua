-- En piste › Marqueurs : marqueurs de vigilance de SpotterEngineer (src/core/spotter_markers.lua). Le pilote roule
-- jusqu'au point, choisit le genre et pose le marqueur à la position de sa voiture sur le tour (car.splinePosition :
-- la grandeur que lit SpotterEngineer). La sortie des stands est proposée d'après la fin de la ligne des stands.
-- Chaque changement : fichier écrit, puis clé et message de la suite (src/core/suite.lua). Au lancement en jeu, la
-- liste déjà posée pour le circuit chargé est publiée une fois.
local draw = require('src/ui/draw')
local geometry = require('src/core/geometry')
local i18n = require('src/i18n/init')
local linesKey = require('src/core/lines_key')
local markers = require('src/core/spotter_markers')
local suite = require('src/core/suite')
local theme = require('src/ui/theme')
local widgets = require('src/ui/widgets')
local upper = require('src/i18n/init').upper

local M = {}
local c = theme.c
local t = i18n.t

M.ROW_H = 26 -- px logiques par marqueur de la liste
M.SAME_M = 40 -- m : sortie des stands déjà posée à moins de cette distance (M.SAME de SpotterEngineer)

-- Clé du circuit en jeu (règle d'AdvancedIA, reprise par SpotterEngineer), ou nil.
local function trackKey(st)
  local ids = st.sim and st.sim.trackIds and st.sim.trackIds()
  return ids and linesKey.trackKey(ids.track, ids.layout)
end

local function failure(e)
  if e == 'changed' then return { key = 'ontrack.markers.changed' } end
  if e == 'lecture' or e == 'clé' then return { key = 'ontrack.markers.unreadable' } end
  return { key = 'ontrack.markers.err', params = { message = tostring(e) } }
end

-- Publie la liste (fichier d'abord). Renvoie ok, message.
local function publish(st, key, list)
  local ok, e = markers.save(st.documentsDir, key, list)
  if not ok then return false, failure(e) end
  if not suite.publishMarkers(st.suite, st.sim, key, list) then
    return true, { key = 'ontrack.markers.offline' }
  end
  return true, { key = 'ontrack.markers.saved', params = { n = #list } }
end

---Une fois en jeu : la liste déjà posée pour le circuit chargé est publiée (le circuit ne change pas en séance).
function M.publishOnLaunch(app)
  local st = app.state()
  if not st.suite or st.suite.launched then return end
  st.suite.launched = true
  local key = st.documentsDir and trackKey(st)
  if not key then return end
  local list = markers.load(st.documentsDir, key)
  if list and #list > 0 then suite.publishMarkers(st.suite, st.sim, key, list) end
end

-- Ligne chargée par AC (document importé du circuit en jeu), mise en cache avec la sortie des stands proposée.
local function circuitLine(ws, u)
  local fast = ws and ws.loaded and ws.loaded.fast
  if not fast then return nil end
  if u.markLineDoc ~= fast or u.markPitDoc ~= ws.loaded.pit then
    u.markPitDoc = ws.loaded.pit
    u.markLineDoc, u.markLine = fast, geometry.line(fast, true)
    u.markPit = markers.pitExit(u.markLine, ws.loaded.pit) or false
  end
  return u.markLine
end

-- Liste du circuit, lue une fois (replacée sur la ligne chargée si elle a changé depuis la pose). nil si le fichier
-- est illisible : rien n'est alors modifiable (une écriture remplacerait la liste existante).
local function listFor(st, u, key, line)
  if u.markKey == key and u.markList ~= nil and u.markRef == line then return u.markList or nil end
  u.markRef = line
  local list, e = markers.load(st.documentsDir, key)
  u.markKey, u.markList, u.markPage = key, list or false, 1
  if not list then
    u.markMsg = failure(e)
    return nil
  end
  if line and markers.reproject(line, list) > 0 then
    local _, msg = publish(st, key, list)
    u.markMsg = msg
  end
  return list
end

-- Change la liste et la publie ; en cas d'échec, elle sera relue du fichier.
local function commit(st, u, key, list)
  table.sort(list, function(a, b) return a.pos < b.pos end)
  local ok, msg = publish(st, key, list)
  u.markMsg = msg
  if not ok then u.markList = nil end
  return ok
end

---Marqueurs à montrer sur la carte, seulement pour le circuit en jeu.
function M.dots(ws, u, sameTrack)
  local line = sameTrack and circuitLine(ws, u)
  if not (line and u.markList) then return {} end
  local out = {}
  for _, m in ipairs(u.markList) do
    local x, _, z = line:pointAt(m.pos * line.total)
    out[#out + 1] = { x = x, z = z, color = c.warnText, r = 5 }
  end
  return out
end

-- Sortie des stands proposée, si aucune n'est posée à moins de M.SAME_M.
local function pitProposal(u, list, line)
  local pit = u.markPit
  if not pit then return nil end
  for _, m in ipairs(list) do
    local d = math.abs(m.pos - pit.pos)
    if line.closed then d = math.min(d, 1 - d) end
    if m.kind == 'pitexit' and d * line.total < M.SAME_M then return nil end
  end
  return pit
end

---Panneau. Renvoie l'ordonnée suivante.
function M.draw(app, ws, u, sameTrack, px0, cy, cw, bottom)
  local st = app.state()
  draw.textBox(t('ontrack.markers.hint'), 'body', 12, px0, cy, cw, 50, 'start', 'start', true, c.text2)
  cy = cy + 54
  if not (st.sim and sameTrack and st.documentsDir) then
    draw.textBox(t('ontrack.markers.needGame'), 'body', 12, px0, cy, cw, 40, 'start', 'start', true, c.warnText)
    return cy + 44
  end
  local key = trackKey(st)
  if not key then
    draw.textBox(t('ontrack.markers.noKey'), 'body', 12, px0, cy, cw, 54, 'start', 'start', true, c.warnText)
    return cy + 58
  end
  local line = circuitLine(ws, u)
  local list = listFor(st, u, key, line)
  if not list then
    local msg = u.markMsg
    draw.textBox(t(msg.key, msg.params), 'body', 12, px0, cy, cw, 48, 'start', 'start', true, c.errorText)
    if widgets.button('##mkretry', upper(t('common.retry')), px0, cy + 52, cw, 30, 'dark', false, 12) then
      u.markList, u.markMsg = nil, nil
    end
    return cy + 88
  end
  u.markKind = u.markKind or 'blind'
  local cx, rowY = px0, cy
  for _, k in ipairs(markers.KINDS) do
    local label = t('ontrack.markers.kind.' .. k)
    local w = widgets.buttonWidth(label, 11, 28)
    if cx + w > px0 + cw then cx, rowY = px0, rowY + 32 end
    if widgets.chip('##mk' .. k, label, cx, rowY, 26, u.markKind == k, 11) then u.markKind = k end
    cx = cx + w + 6
  end
  cy = rowY + 36
  u.markNote = widgets.input('##mknote', u.markNote or '', t('ontrack.markers.note'), px0, cy, cw, 30)
  cy = cy + 38
  local full = #list >= markers.FILE_MAX
  local progress = markers.pos01(st.sim.progress(), line and not line.closed)
  if widgets.button('##mkadd', upper(t('ontrack.markers.add')), px0, cy, cw, 34, 'gold',
      full or not progress, 12) then
    local m = { pos = progress, kind = u.markKind, note = markers.cleanNote(u.markNote) }
    if line then m.x, m.y, m.z = line:pointAt(progress * line.total) end
    list[#list + 1] = m
    if commit(st, u, key, list) then u.markNote = '' end
  end
  cy = cy + 42
  local pit = not full and line and pitProposal(u, list, line)
  if pit then
    local text = t('ontrack.markers.pitProposal', { d = pit.pos * line.total, off = pit.dist })
    draw.textBox(text, 'body', 11.5, px0, cy, cw - 96, 34, 'start', 'center', true, c.text)
    local label = upper(t('ontrack.markers.pitAdd'))
    if widgets.button('##mkpit', label, px0 + cw - 90, cy + 2, 90, 30, 'dark', false, 11) then
      list[#list + 1] = { pos = pit.pos, kind = 'pitexit', x = pit.x, y = pit.y, z = pit.z }
      commit(st, u, key, list)
    end
    cy = cy + 40
  end
  if u.markCountList ~= list or u.markCountN ~= #list then
    u.markCountList, u.markCountN = list, #list
    u.markInKey = select(2, markers.keyText(key, 0, list))
  end
  draw.textBox(t('ontrack.markers.count', { n = #list, k = u.markInKey }), 'bodySemi', 12, px0, cy, cw, 20, 'start',
    'center', false, c.text)
  cy = cy + 24
  if u.markMsg then
    draw.textBox(t(u.markMsg.key, u.markMsg.params), 'body', 11, px0, cy, cw, 30, 'start', 'start', true,
      u.markMsg.key == 'ontrack.markers.saved' and c.text2 or c.errorText)
    cy = cy + 32
  end
  -- Liste par pages (autant de lignes que la place le permet).
  local rows = math.max(1, math.floor((bottom - cy - 30) / M.ROW_H))
  local pages = math.max(1, math.ceil(#list / rows))
  u.markPage = math.min(math.max(1, u.markPage or 1), pages)
  local first = (u.markPage - 1) * rows + 1
  local remove
  for n = first, math.min(#list, first + rows - 1) do
    local m = list[n]
    local d = line and i18n.format(m.pos * line.total, 'm') or string.format('%.4f', m.pos)
    local text = t('ontrack.markers.kind.' .. m.kind) .. '  ·  ' .. d .. (m.note and ('  ·  ' .. m.note) or '')
    draw.textBox(text, 'body', 11.5, px0, cy, cw - 34, M.ROW_H - 4, 'start', 'center', false, c.text)
    local del = widgets.button('##mkdel' .. n, '×', px0 + cw - 28, cy + 1, 28, M.ROW_H - 6, 'dark')
    if del then remove = n end
    cy = cy + M.ROW_H
  end
  if pages > 1 then
    if widgets.button('##mkprev', '‹', px0, cy + 2, 40, 24, 'dark', u.markPage <= 1, 13) then
      u.markPage = u.markPage - 1
    end
    draw.textBox(u.markPage .. ' / ' .. pages, 'mono', 11, px0 + 46, cy + 2, cw - 92, 24, 'center', 'center', false,
      c.text2)
    if widgets.button('##mknext', '›', px0 + cw - 40, cy + 2, 40, 24, 'dark', u.markPage >= pages, 13) then
      u.markPage = u.markPage + 1
    end
    cy = cy + 30
  end
  if remove then
    table.remove(list, remove)
    commit(st, u, key, list)
  end
  return cy
end

return M
