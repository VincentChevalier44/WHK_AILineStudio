-- Contrôleur de la fenêtre principale : état de l'interface, en-tête (4 étapes), routeur d'écrans, dialogues,
-- tâches de fond. Aucune lecture ni écriture de fichier ici : tout passe par src/core (PDR §4).
local draw = require('src/ui/draw')
local i18n = require('src/i18n/init')
local jobs = require('src/core/jobs')
local scale = require('src/ui/scale')
local selftest = require('src/core/selftest')
local session = require('src/core/session')
local settings = require('src/core/settings')
local theme = require('src/ui/theme')
local widgets = require('src/ui/widgets')

local M = {}
local c = theme.c
local t = i18n.t

M.HEADER_H = 44 -- px logiques
M.FOOTER_H = 28

---@class app.State
---@field session session.State
---@field settings settings.Store
---@field screen string
---@field screens table<string, table>
---@field dialog table?
---@field jobs jobs.Job[]
---@field ui table           -- état propre à chaque écran
---@field closeRequested boolean
---@field selftest selftest.Store
---@field env string

local state

---Initialise l'app (une fois).
---@param opts {tracksDir:string?, settingsDir:string?, online:boolean, inGame:table?, game:function?, env:string}
---@return app.State
function M.init(opts)
  local store = settings.load(opts.settingsDir)
  i18n.setLanguage(settings.get(store, 'language'))
  if not opts.tracksDir then
    error(t('common.noTracks'), 0)
  end
  local tests = selftest.load(opts.settingsDir)
  opts.canWrite = function()
    return selftest.passed(tests, 'T-01', opts.env)
  end
  state = {
    session = session.new(opts),
    selftest = tests,
    env = opts.env,
    settings = store,
    screen = 'import',
    screens = {
      import = require('src/ui/screens/import'),
    },
    jobs = {},
    ui = {},
    game = opts.game,
  }
  M.run(session.scanLibrary(state.session))
  return state
end

---@return app.State
function M.state()
  return state
end

---Ajoute une tâche à faire avancer à chaque frame.
---@param job jobs.Job
function M.run(job)
  state.jobs[#state.jobs + 1] = job
end

---Fait avancer les tâches (appelé depuis script.update).
function M.update()
  if not state then
    return
  end
  -- Un seul budget de temps pour toutes les tâches de la frame.
  state.jobs = jobs.stepAll(state.jobs)
end

---Ouvre un dialogue modal : { title, body, buttons = { {label, style, action} } }.
function M.dialog(d)
  state.dialog = d
end

---Change d'écran.
function M.go(screen)
  if state.screens[screen] then
    state.screen = screen
  end
end

local STEP_SCREENS = { 'import', 'diagnostic', 'editor', 'verify' }

local function header(w)
  local h = M.HEADER_H
  draw.rect(0, 0, w, h, c.bgHeader)
  draw.rect(0, h - 1, w, 1, c.line)
  draw.vgradient(0, 0, w * 0.5, 2, c.accent, c.accent)
  -- Damier à gauche.
  draw.rect(0, 0, 44, h, c.bgPanel)
  for i = 0, 5 do
    for j = 0, 5 do
      if (i + j) % 2 == 0 then
        draw.rect(i * 7.3, 2 + j * 7, 7.3, 7, c.line)
      end
    end
  end
  draw.rect(44, 0, 1, h, c.line)
  draw.image(theme.ASSETS.helmet, 62, 8, 28, 28)
  draw.text('WHK', 'title', 18, 96, 12, c.text)
  local wx = draw.measure('WHK ', 'title', 18)
  draw.text('AI LINE', 'title', 18, 96 + wx, 12, c.accentText)
  local lx = 96 + wx + draw.measure('AI LINE', 'title', 18) + 8
  draw.cut(lx, 13, 62, 19, c.accent, 5, c.accentTop)
  draw.textBox('STUDIO', 'title', 12, lx, 13, 62, 19, 'center', 'center', false, c.onAccent)
  local sx = lx + 62 + 18
  draw.rect(sx, 0, 1, h, c.line)
  local cur = 1
  for i, id in ipairs(STEP_SCREENS) do
    if state.screen == id then
      cur = i
    end
  end
  local labels = { t('step.import'), t('step.diagnostic'), t('step.edit'), t('step.save') }
  local steps = {}
  for i, id in ipairs(STEP_SCREENS) do
    steps[i] = { label = labels[i], enabled = state.screens[id] ~= nil and (i == 1 or state.session.current ~= nil) }
  end
  local clicked = widgets.steps(steps, cur, sx, 0, h)
  if clicked then
    M.go(STEP_SCREENS[clicked])
  end
  -- Fermer.
  local hit = draw.hit('##close', w - 40, 8, 28, 28)
  draw.line(w - 32, 16, w - 20, 28, c.text2, 1.5)
  draw.line(w - 20, 16, w - 32, 28, c.text2, 1.5)
  if hit then
    state.closeRequested = true
  end
end

local function dialogLayer(w, h)
  local d = state.dialog
  draw.rect(0, 0, w, h, c.shade)
  local dw, dh = 520, 220
  local x, y = (w - dw) / 2, (h - dh) / 2
  draw.rect(x, y, dw, dh, c.bgPanel)
  draw.frame(x, y, dw, dh, c.line2)
  draw.rect(x, y, dw, 2, d.color or c.accent)
  draw.textBox(d.title or '', 'title', 22, x + 24, y + 18, dw - 48, 30, 'start', 'center', false, c.text)
  draw.textBox(d.body or '', 'body', 13.5, x + 24, y + 56, dw - 48, dh - 120, 'start', 'start', true, c.textButton)
  local bx = x + dw - 24
  for i = #(d.buttons or {}), 1, -1 do
    local b = d.buttons[i]
    local bw = widgets.buttonWidth(b.label, 12.5, 40)
    bx = bx - bw
    if widgets.button('##dlg' .. i, b.label:upper(), bx, y + dh - 58, bw, 36, b.style or 'dark', false, 12.5) then
      state.dialog = nil
      if b.action then
        b.action()
      end
    end
    bx = bx - 8
  end
end

---Dessine la fenêtre principale. w, h : taille en pixels.
function M.draw(wpx, hpx)
  scale.set(wpx, hpx)
  draw.beginFrame()
  local w, h = wpx / scale.k, hpx / scale.k
  draw.rect(0, 0, w, h, c.bgWindow)
  draw.inert = state.dialog ~= nil
  header(w)
  local screen = state.screens[state.screen]
  local ok, err = pcall(screen.draw, M, 0, M.HEADER_H, w, h - M.HEADER_H)
  if not ok then
    state.ui.crash = tostring(err)
    draw.textBox(
      t('common.crash', { message = state.ui.crash }),
      'body',
      13,
      24,
      M.HEADER_H + 24,
      w - 48,
      200,
      'start',
      'start',
      true,
      c.errorText
    )
  end
  draw.inert = false
  if state.dialog then
    dialogLayer(w, h)
  end
end

return M
