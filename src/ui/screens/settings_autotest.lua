-- Réglages › Auto-test (PDR §22-8) : les vérifications en jeu dont dépendent les fonctions de l'app. Chacune
-- dit ce qu'elle débloque, ce qu'il faut faire, et garde son résultat (lié à la version de CSP). T-01 est
-- exécuté par l'app ; T-10 et T-02 chargent une copie de la ligne sur l'IA n° 1 et l'utilisateur dit ce qu'il voit ;
-- T-11, T-15 et T-16 sont des observations. Mesures de performance (§3) affichées en bas.
local autotest = require('src/core/autotest')
local draw = require('src/ui/draw')
local i18n = require('src/i18n/init')
local jobs = require('src/core/jobs')
local selftest = require('src/core/selftest')
local theme = require('src/ui/theme')
local widgets = require('src/ui/widgets')
local upper = require('src/i18n/init').upper

local M = {}
local c = theme.c
local t = i18n.t

M.PAD = 28 -- px logiques
M.ROW_H = 118 -- px logiques par vérification
M.CAR = 1 -- IA de démonstration pour T-10 / T-02 (index 0 = voiture du joueur)

local function passed(st, id)
  return selftest.passed(st.selftest, id, st.env)
end

local function record(app, id, ok, detail)
  local st = app.state()
  local done, e = selftest.record(st.selftest, id, ok, st.env, detail)
  if not done then
    st.ui.autotest.msg = { key = 'autotest.err.record', params = { message = tostring(e) } }
  end
end

-- Lance T-01 sur le tracé importé (dossier de test retiré à la fin).
local function runT01(app, u)
  local st = app.state()
  local layout = st.session.current and st.session.current.layout
  if not layout then
    return
  end
  u.busy = 'T-01'
  local job = jobs.start('autotestT01', function()
    return { selftest.t01(layout.dir) }
  end)
  job.onDone = function(j)
    u.busy = nil
    local ok, steps = j.ok and j.result[1], j.ok and j.result[2] or {}
    local failed
    for _, s in ipairs(steps) do
      if not s.ok then
        failed = s
        break
      end
    end
    local detail = failed and (failed.name .. (failed.detail and (' — ' .. failed.detail) or '')) or nil
    record(app, 'T-01', ok == true, detail)
  end
  app.run(job)
end

-- Écrit la copie (T-10 : décalée, T-02 : sans grille) puis la charge sur l'IA de démonstration.
local function loadCopy(app, u, id)
  local st = app.state()
  local cur = st.session.current
  local doc = cur and cur.loaded and cur.loaded.fast
  if not (doc and st.sim) then
    return
  end
  u.busy = id
  u.msg = nil
  local layoutDir = cur.layout.dir
  local kind = id == 'T-10' and 't10' or 't02'
  local job = jobs.start('autotestCopy', function()
    return { autotest.writeCopy(layoutDir, doc, kind) }
  end)
  job.onDone = function(j)
    u.busy = nil
    local path, e =
      j.ok and j.result[1], j.ok and j.result[2] or { key = 'common.error', params = { message = tostring(j.error) } }
    if not path then
      u.msg = e
      return
    end
    if st.sim.setAISpline(M.CAR, path, nil) then
      u.loaded = id
    else
      u.msg = { key = 'autotest.err.load' }
    end
  end
  app.run(job)
end

local function resetLine(app, u)
  local st = app.state()
  if st.sim then
    st.sim.setAISpline(M.CAR, nil, nil)
  end
  u.loaded = nil
end

-- Boutons « Ça marche » / « Ça ne marche pas » d'une observation.
local function verdict(app, id, x, y)
  local okL, koL = upper(t('autotest.works')), upper(t('autotest.fails'))
  local w1, w2 = widgets.buttonWidth(okL, 11.5, 28), widgets.buttonWidth(koL, 11.5, 28)
  if widgets.button('##ok' .. id, okL, x - w1 - w2 - 8, y, w1, 30, 'green', false, 11.5) then
    record(app, id, true, nil)
    return true
  end
  if widgets.button('##ko' .. id, koL, x - w2, y, w2, 30, 'red', false, 11.5) then
    record(app, id, false, nil)
    return true
  end
  return false
end

local function statusOf(st, id)
  local r = st.selftest.results[id]
  if not r then
    return c.text3, t('autotest.status.todo')
  elseif r.env ~= st.env then
    return c.warn, t('autotest.status.otherCsp')
  elseif r.ok then
    return c.ok, t('autotest.status.ok')
  end
  return c.error, t('autotest.status.failed')
end

function M.draw(app, x, y, w, h)
  local st = app.state()
  st.ui.autotest = st.ui.autotest or {}
  local u = st.ui.autotest
  local x0, cw = x + M.PAD, w - 2 * M.PAD
  draw.textBox(upper(t('autotest.title')), 'title', 18, x0, y + 18, cw, 26, 'start', 'center', false, c.text)
  draw.textBox(
    t('autotest.intro', { env = st.env or '?' }),
    'body',
    12,
    x0,
    y + 48,
    cw,
    34,
    'start',
    'start',
    true,
    c.text2
  )
  local cur = st.session.current
  local hasTrack = cur and cur.layout and cur.loaded and cur.loaded.fast
  local cy = y + 90
  if u.msg then
    draw.textBox(t(u.msg.key, u.msg.params), 'body', 12, x0, cy, cw, 22, 'start', 'center', false, c.errorText)
    cy = cy + 26
  end
  for _, check in ipairs(autotest.CHECKS) do
    local id = check.id
    local rowH = M.ROW_H
    draw.rect(x0, cy, cw, rowH - 10, c.bgField)
    draw.rect(x0, cy, 3, rowH - 10, passed(st, id) and c.ok or c.line2)
    draw.textBox(id, 'monoSemi', 13, x0 + 14, cy + 8, 60, 20, 'start', 'center', false, c.accentText)
    draw.textBox(
      t('autotest.' .. id .. '.title'),
      'bodySemi',
      13.5,
      x0 + 74,
      cy + 8,
      cw - 300,
      20,
      'start',
      'center',
      false,
      c.text
    )
    local color, text = statusOf(st, id)
    widgets.status(x0 + cw - 220, cy + 8, 206, 20, color, text)
    draw.textBox(
      t('autotest.' .. id .. '.unlocks'),
      'body',
      11,
      x0 + 74,
      cy + 30,
      cw - 90,
      16,
      'start',
      'center',
      false,
      c.text3
    )
    draw.textBox(
      t('autotest.' .. id .. '.how'),
      'body',
      11.5,
      x0 + 74,
      cy + 48,
      cw - 470,
      50,
      'start',
      'start',
      true,
      c.text2
    )
    -- Actions.
    local bx, by = x0 + cw - 14, cy + rowH - 50
    local missing = autotest.missing(check, function(i)
      return passed(st, i)
    end)
    if #missing > 0 then
      draw.textBox(
        t('autotest.needs', { list = table.concat(missing, ', ') }),
        'body',
        11,
        bx - 380,
        by,
        380,
        30,
        'end',
        'center',
        false,
        c.warnText
      )
    elseif check.kind == 'auto' then
      local l = upper(t(u.busy == id and 'autotest.running' or 'autotest.run'))
      local bw = widgets.buttonWidth(l, 11.5, 28)
      if
        widgets.button(
          '##run' .. id,
          l,
          bx - bw,
          by,
          bw,
          30,
          'gold',
          not hasTrack or u.busy ~= nil or st.session.online,
          11.5
        )
      then
        runT01(app, u)
      end
      if not hasTrack then
        draw.textBox(t('autotest.needTrack'), 'body', 11, bx - bw - 300, by, 290, 30, 'end', 'center', false, c.text3)
      end
    elseif check.kind == 'load' then
      if u.loaded == id then
        local rl = upper(t('autotest.reset'))
        local rw = widgets.buttonWidth(rl, 11.5, 28)
        if verdict(app, id, bx - rw - 8, by) then
          resetLine(app, u)
        end
        if widgets.button('##rst' .. id, rl, bx - rw, by, rw, 30, 'amber', false, 11.5) then
          resetLine(app, u)
        end
      else
        local l = upper(t(u.busy == id and 'autotest.running' or 'autotest.load'))
        local bw = widgets.buttonWidth(l, 11.5, 28)
        local can = hasTrack and st.sim and u.busy == nil and u.loaded == nil and not st.session.online
        if widgets.button('##load' .. id, l, bx - bw, by, bw, 30, 'gold', not can, 11.5) then
          loadCopy(app, u, id)
        end
        if not st.sim or not hasTrack then
          draw.textBox(
            t(st.sim and 'autotest.needTrack' or 'autotest.needGame'),
            'body',
            11,
            bx - bw - 300,
            by,
            290,
            30,
            'end',
            'center',
            false,
            c.text3
          )
        end
      end
    elseif check.kind == 'restart' then
      local l = upper(t('autotest.restart'))
      local bw = widgets.buttonWidth(l, 11.5, 28)
      local can = st.sim ~= nil and not st.session.online
      if widgets.button('##rs' .. id, l, bx - bw, by, bw, 30, 'gold', not can, 11.5) then
        u.restarted = st.sim.restartSession()
      end
      if u.restarted then
        verdict(app, id, bx - bw - 8, by)
      end
    else
      -- T-16 : la combinaison est montrée quand l'app la voit (preuve que la lecture du clavier marche).
      if id == 'T-16' and st.sim then
        local seen = st.sim.ctrlAltPressed(87) or st.sim.ctrlAltPressed(90) -- ui.KeyIndex.W, Z
        if seen then
          u.t16Seen = true
        end
        if u.t16Seen then
          draw.textBox(t('autotest.T-16.seen'), 'body', 11, bx - 640, by, 250, 30, 'end', 'center', false, c.ok)
        end
      end
      verdict(app, id, bx, by)
    end
    cy = cy + rowH
  end
  -- Mesures de performance (§3) : moyenne glissante en jeu.
  local p = st.perf
  if p then
    local line = t('autotest.perf', {
      update = p.update or 0,
      draw = p.draw or 0,
      draw3D = p.draw3D or 0,
    })
    draw.textBox(line, 'mono', 11.5, x0, y + h - 34, cw, 20, 'start', 'center', false, c.text2)
  end
end

return M
