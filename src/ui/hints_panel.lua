-- Éditeur des zones ai_hints.ini (PDR §15.3b, maquette « Outils » : « Consignes de vitesse ») : liste des zones
-- (début, fin, virage, %), frise sur le tour, ajout, suppression, bornes et valeur. Aucun chevauchement possible :
-- chaque modification passe par hints_edit.replace (la valeur choisie remplace ce qui se trouve sur l'intervalle),
-- et seules les clés changées du fichier sont réécrites. Les zones neutralisées (START = END = 0) sont gardées.
local draw = require('src/ui/draw')
local hedit = require('src/core/fixes/hints_edit')
local i18n = require('src/i18n/init')
local settings = require('src/core/settings')
local speedHints = require('src/core/speed_hints')
local theme = require('src/ui/theme')
local widgets = require('src/ui/widgets')
local upper = require('src/i18n/init').upper

local M = {}
local c = theme.c
local t = i18n.t

M.ROW_H = 26 -- px logiques
M.FRIEZE_H = 22 -- px logiques
M.EDGE_STEP_M = 5 -- m : déplacement d'une borne par clic
M.NEW_ZONE_M = 60 -- m : longueur d'une zone ajoutée hors virage

-- Couleur d'une consigne : plus prudente = plus rouge, au-dessus de 100 % = bleu.
local function valueColor(v)
  if v < 1 then
    return theme.speedColor(60 + (v - speedHints.UI_MIN) / (1 - speedHints.UI_MIN) * 160)
  end
  return c.fast
end

-- Zones actives triées par début, avec leurs bornes en mètres.
local function zones(hd, line)
  local ed = hedit.load(hd)
  local list = {}
  for _, e in ipairs(hedit.active(ed)) do
    list[#list + 1] = { entry = e, sFrom = e.start * line.total, sTo = e.finish * line.total, value = e.value }
  end
  table.sort(list, function(a, b)
    return a.sFrom < b.sFrom
  end)
  local neutral = 0
  for _, e in ipairs(ed.entries) do
    if e.neutral and not e.removed then
      neutral = neutral + 1
    end
  end
  return list, neutral
end

-- Virage le plus proche du milieu d'une zone.
local function turnName(turns, s)
  local best, bd = nil, math.huge
  for _, tr in ipairs(turns) do
    local d = math.abs(tr.sApex - s)
    if d < bd then
      best, bd = tr, d
    end
  end
  return best and best.name or '—'
end

-- Applique une modification [a, b] (fractions) de valeur v (nil = effacer) ; renvoie le nouveau document.
local function apply(hd, line, sFrom, sTo, v)
  local ed = hedit.load(hd)
  local minLen = hedit.MIN_PIECE_M / line.total
  for _, fr in ipairs(hedit.fractions(line, sFrom, sTo)) do
    hedit.replace(ed, fr[1], fr[2], v and hedit.roundValue(v) or nil, minLen)
  end
  return (hedit.commit(ed))
end

---Dessine le panneau. commit(key, hd, params) enregistre le nouveau document dans une commande annulable.
---@return nil
function M.draw(app, ws, d, x, y, w, h, commit)
  local st = app.state()
  st.ui.hintsPanel = st.ui.hintsPanel or {}
  local u = st.ui.hintsPanel
  local line, hd = d.line, ws.bundle.hints
  local px0, cw = x + 18, w - 36
  local cy = y
  if not hd or not speedHints.usable(hd) then
    draw.textBox(t('editor.paint.badHints'), 'body', 12.5, px0, cy, cw, 60, 'start', 'start', true, c.warnText)
    return
  end
  local list, neutral = zones(hd, line)
  local ro = ws.readOnly
  draw.textBox(t('hints.count', { n = #list }), 'bodySemi', 12.5, px0, cy, cw, 18, 'start', 'center', false, c.text)
  cy = cy + 20
  if neutral > 0 then
    draw.textBox(t('hints.neutral', { n = neutral }), 'body', 11, px0, cy, cw, 16, 'start', 'center', false, c.text3)
    cy = cy + 18
  end
  -- Frise du tour : zones et virage sélectionné.
  draw.rect(px0, cy, cw, M.FRIEZE_H, c.bgWindow)
  for i, z in ipairs(list) do
    local zx = px0 + z.sFrom / line.total * cw
    local zw = math.max(2, (z.sTo - z.sFrom) / line.total * cw)
    draw.rect(zx, cy + 3, zw, M.FRIEZE_H - 6, valueColor(z.value))
    if u.sel == i then
      draw.frame(zx - 1, cy + 1, zw + 2, M.FRIEZE_H - 2, c.accentTop, 1.5)
    end
  end
  cy = cy + M.FRIEZE_H + 10
  -- Ajouter une zone : sur le virage sélectionné dans l'inspecteur (freinage → corde), sinon au départ.
  local turns = d.turns or {}
  local tr = turns[(st.ui.editor or {}).sel or 1]
  local addL = upper(t('hints.add'))
  if widgets.button('##hzAdd', addL, px0, cy, cw, 30, 'gold', ro, 12) then
    local a, b
    if tr then
      local info = require('src/core/corner_ops').info(line, tr)
      a, b = info.brakeS or (tr.sApex - M.NEW_ZONE_M), tr.sApex
    else
      a, b = 0, M.NEW_ZONE_M
    end
    local value = settings.get(st.settings, 'paintValue')
    local nd = apply(hd, line, a, b, value)
    commit('hints.cmd.add', nd, { name = tr and tr.name or '—' })
    u.sel = nil
  end
  cy = cy + 40
  -- Tableau.
  local cols = { 0.22, 0.2, 0.2, 0.18, 0.2 }
  local heads = { 'zone', 'from', 'to', 'corner', 'value' }
  local hx = px0
  for k, key in ipairs(heads) do
    draw.textBox(
      upper(t('hints.col.' .. key)),
      'label',
      9.5,
      hx,
      cy,
      cw * cols[k],
      14,
      'start',
      'center',
      false,
      c.text3
    )
    hx = hx + cw * cols[k]
  end
  cy = cy + 18
  local maxRows = math.max(1, math.floor((y + h - cy - 190) / M.ROW_H))
  u.scroll = math.max(0, math.min(u.scroll or 0, #list - maxRows))
  for i = u.scroll + 1, math.min(#list, u.scroll + maxRows) do
    local z = list[i]
    local on = u.sel == i
    local clicked, hov = draw.hit('##hz' .. i, px0, cy, cw, M.ROW_H - 2)
    draw.rect(px0, cy, cw, M.ROW_H - 2, on and c.bgSelected or (hov and c.bgHover or c.bgField))
    local cells = {
      'HINT ' .. i,
      i18n.format(z.sFrom, 'm'),
      i18n.format(z.sTo, 'm'),
      turnName(turns, (z.sFrom + z.sTo) / 2),
      i18n.format(z.value, 'pct'),
    }
    local cx2 = px0
    for k, txt in ipairs(cells) do
      local col = k == 5 and valueColor(z.value) or (k == 1 and c.accentText or c.text)
      draw.textBox(txt, 'mono', 10.5, cx2 + 4, cy, cw * cols[k] - 4, M.ROW_H - 2, 'start', 'center', false, col)
      cx2 = cx2 + cw * cols[k]
    end
    if clicked then
      -- Deuxième clic sur la ligne choisie : désélection (« on and nil or i » rendait toujours i).
      if on then u.sel = nil else u.sel = i end
      u.drag = nil
    end
    cy = cy + M.ROW_H
  end
  if #list > maxRows then
    if widgets.button('##hzUp', '▲', px0 + cw - 64, cy, 30, 28, 'dark', u.scroll == 0, 10) then
      u.scroll = u.scroll - 1
    end
    if widgets.button('##hzDn', '▼', px0 + cw - 30, cy, 30, 28, 'dark', u.scroll >= #list - maxRows, 10) then
      u.scroll = u.scroll + 1
    end
    cy = cy + 34
  end
  -- Zone sélectionnée : valeur, bornes, suppression.
  local z = u.sel and list[u.sel]
  if not z then
    u.sel = nil
    draw.textBox(t('hints.pick'), 'body', 11.5, px0, cy + 6, cw, 34, 'start', 'start', true, c.text3)
    return
  end
  cy = cy + 8
  u.drag = u.drag or z.value
  draw.textBox(t('hints.value'), 'bodySemi', 12, px0, cy, cw * 0.6, 18, 'start', 'center', false, c.textButton)
  draw.textBox(
    i18n.format(u.drag, 'pct'),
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
  local v, _, released =
    widgets.slider('##hzVal', u.drag, speedHints.UI_MIN, speedHints.UI_MAX, 0.01, px0, cy + 20, cw, 22, ro)
  u.drag = v
  if released and math.abs(v - z.value) > 1e-9 then
    commit('hints.cmd.value', apply(hd, line, z.sFrom, z.sTo, v), { n = u.sel })
    u.drag = nil
  end
  cy = cy + 52
  -- Bornes ± (le pas de l'outil Freinage).
  local step = M.EDGE_STEP_M
  local bw = (cw - 18) / 4
  local edges = {
    { '##hzF-', t('hints.from') .. ' −', z.sFrom - step, z.sTo, 'grow' },
    { '##hzF+', t('hints.from') .. ' +', z.sFrom + step, z.sTo, 'shrinkFrom' },
    { '##hzT-', t('hints.to') .. ' −', z.sFrom, z.sTo - step, 'shrinkTo' },
    { '##hzT+', t('hints.to') .. ' +', z.sFrom, z.sTo + step, 'grow' },
  }
  for k, e in ipairs(edges) do
    local bx = px0 + (k - 1) * (bw + 6)
    if widgets.button(e[1], e[2], bx, cy, bw, 28, 'dark', ro or e[4] - e[3] < hedit.MIN_PIECE_M, 11) then
      local nd
      if e[5] == 'shrinkFrom' then
        nd = apply(hd, line, z.sFrom, z.sFrom + step, nil)
      elseif e[5] == 'shrinkTo' then
        nd = apply(hd, line, z.sTo - step, z.sTo, nil)
      else
        nd = apply(hd, line, e[3], e[4], z.value)
      end
      commit('hints.cmd.edge', nd, { n = u.sel })
    end
  end
  cy = cy + 38
  if widgets.button('##hzDel', upper(t('hints.delete')), px0, cy, cw, 30, 'red', ro, 11.5) then
    commit('hints.cmd.delete', apply(hd, line, z.sFrom, z.sTo, nil), { n = u.sel })
    u.sel, u.drag = nil, nil
  end
end

return M
