-- Test en piste (PDR §13) : la ligne du document de travail est écrite dans une copie de test
-- (<tracé>/ai/WHK_AILineStudio/test/), chargée pour chaque IA de la session (physics.setAISpline, V-10), puis
-- mesurée sur 3 tours : sorties, contacts, coupes, dépassements, arrêts au stand, meilleur tour, accélération et
-- décélération maximales observées. Les fichiers en jeu ne sont pas touchés. L'accès au jeu est injecté (sim) :
-- le module se teste hors jeu.
local atomic = require('src/core/atomic')
local backup = require('src/core/backup')
local grid = require('src/core/grid')
local hints = require('src/core/hints_io')
local paths = require('src/core/paths')
local platform = require('src/core/platform')
local spline = require('src/core/spline_io')

local M = {}

M.DIR = 'test' -- sous <tracé>/ai/WHK_AILineStudio/
M.LAPS = 3 -- tours mesurés (PDR §13)
M.TIMEOUT_S = 1800 -- s : au-delà, le test s'arrête (IA bloquées)
M.ACCEL_WINDOW_S = 0.2 -- s : fenêtre de mesure d'une accélération (une frame seule est trop bruitée)
M.ACCEL_MAX_DT = 0.25 -- s : une frame plus longue (pause, chargement) annule la fenêtre en cours
M.HIST_BIN = 0.25 -- m/s² : pas de l'histogramme des accélérations
M.HIST_MAX = 80 -- m/s² : au-delà, valeur rangée dans la dernière case (choc)
M.CALIB_PCT = 0.98 -- centile retenu pour ajuster le modèle (§9.6) : écarte les pointes isolées

---Dossier et chemins de la copie de test d'un tracé.
---@param layoutDir string
---@return string dir, string fast, string hintsPath
function M.paths(layoutDir)
  local dir = paths.join(paths.join(paths.join(layoutDir, 'ai'), backup.DIR), M.DIR)
  return dir, paths.join(dir, 'fast_lane.ai'), paths.join(dir, 'ai_hints.ini')
end

-- Octets de la ligne à tester (grille reconstruite si besoin ; sinon sans grille, ce qui exige T-02).
local function lineBytes(doc, passed)
  local data, e = spline.write(doc)
  if data then
    return data
  end
  if not (e and e.code == 'E_GRID_STALE') then
    return nil, { key = 'ontrack.test.err', params = { message = tostring(e and e.message) } }
  end
  if doc.grid and doc.grid.variant == 'nested' then
    local raw = grid.build(doc)
    if raw then
      local c = spline.clone(doc)
      spline.setGrid(c, raw)
      return (assert(spline.write(c)))
    end
  end
  if not passed('T-02') then
    return nil, { key = 'ontrack.test.needT02' }
  end
  local c = spline.clone(doc)
  c.hasGrid, c.grid, c.gridSrc, c.gridOffset, c.gridRaw = 0, nil, nil, nil, nil
  return (assert(spline.write(c)))
end

---Écrit la copie de test (dans une tâche : la grille peut prendre un moment). Écriture atomique, relue.
---@param layoutDir string
---@param bundle table
---@param passed fun(id:string):boolean
---@return {fast:string, hints:string}? files, table? err
function M.writeCopy(layoutDir, bundle, passed)
  local dir, fastPath, hintsPath = M.paths(layoutDir)
  paths.assertInside(layoutDir, dir)
  local data, e = lineBytes(bundle.fast, passed)
  if not data then
    return nil, e
  end
  local hdata = hints.write(bundle.hints)
  local parent = paths.join(paths.join(layoutDir, 'ai'), backup.DIR)
  for _, d in ipairs({ parent, dir }) do
    if not platform.dirExists(d) then
      local ok, ce = platform.createDir(d)
      if not ok then
        return nil, { key = 'ontrack.test.err', params = { message = tostring(ce) } }
      end
    end
  end
  for _, w in ipairs({ { fastPath, data }, { hintsPath, hdata } }) do
    local ok, we = atomic.write(layoutDir, w[1], w[2], function(back)
      return back == w[2], 'contenu relu différent'
    end)
    if not ok then
      return nil, { key = 'ontrack.test.err', params = { message = tostring(we) } }
    end
  end
  return { fast = fastPath, hints = hintsPath }
end

---@class track_test.Run
---@field cars table<integer, table>
---@field elapsed number
---@field done boolean
---@field files {fast:string, hints:string}

---Charge la copie pour chaque IA et commence les mesures.
---@param sim table      -- src/game/sim.lua (ou une imitation en test)
---@param files {fast:string, hints:string}
---@return track_test.Run? run, table? err
function M.start(sim, files)
  local run = { cars = {}, elapsed = 0, done = false, files = files }
  local n = sim.carsCount()
  for i = 0, n - 1 do
    local st = sim.carStats(i)
    if st and st.ai then
      if not sim.setAISpline(i, files.fast, files.hints) then
        M.stop(sim, run)
        return nil, { key = 'ontrack.test.loadFailed', params = { car = i } }
      end
      run.cars[i] = {
        lastLap = st.lap,
        crossed = false,
        laps = 0,
        offs = 0,
        contacts = 0,
        cuts = 0,
        overtakes = 0,
        pitStops = 0,
        bestMs = 0,
        maxAccel = 0,
        maxDecel = 0,
        prev = st,
        lapStartMs = nil,
      }
    end
  end
  if next(run.cars) == nil then
    return nil, { key = 'ontrack.test.noAI' }
  end
  return run
end

---Une mesure (à chaque frame).
---@param sim table
---@param run track_test.Run
---@param dt number
function M.tick(sim, run, dt)
  if run.done then
    return
  end
  run.elapsed = run.elapsed + dt
  local all = true
  for i, c in pairs(run.cars) do
    local st = sim.carStats(i)
    if st then
      local p = c.prev
      if st.outside >= 4 and p.outside < 4 then
        c.offs = c.offs + 1
      end
      if st.collidedWith > 0 and p.collidedWith <= 0 then
        c.contacts = c.contacts + 1
      end
      if st.cuts > p.cuts then
        c.cuts = c.cuts + (st.cuts - p.cuts)
      end
      if st.position > 0 and p.position > 0 and st.position < p.position then
        c.overtakes = c.overtakes + (p.position - st.position)
      end
      if st.inPit and not p.inPit then
        c.pitStops = c.pitStops + 1
      end
      M.measure(run, c, st, dt)
      if st.lap ~= c.lastLap then
        -- Le premier passage de ligne termine un tour commencé avant le test : il n'est pas compté.
        if c.crossed then
          c.laps = c.laps + 1
          local ms = p.lapMs or 0
          if ms > 0 then
            c.bestMs = c.bestMs > 0 and math.min(c.bestMs, ms) or ms
          end
        end
        c.crossed = true
        c.lastLap = st.lap
      end
      c.prev = st
      if c.laps < M.LAPS then
        all = false
      end
    end
  end
  if all or run.elapsed >= M.TIMEOUT_S then
    run.done = true
    run.timedOut = not all
    M.stop(sim, run)
  end
end

local function addHist(h, v)
  local k = math.min(math.floor(v / M.HIST_BIN), math.floor(M.HIST_MAX / M.HIST_BIN))
  h[k] = (h[k] or 0) + 1
  h.n = (h.n or 0) + 1
end

---Accélération sur une fenêtre glissante de ACCEL_WINDOW_S ; une fenêtre avec contact, sortie, passage au stand
---ou frame trop longue n'est pas retenue.
---@param run track_test.Run
---@param c table
---@param st table
---@param dt number
function M.measure(run, c, st, dt)
  local w = c.win
  if not w or dt > M.ACCEL_MAX_DT then
    c.win = { t = 0, v0 = st.speed, dirty = false }
    return
  end
  w.t = w.t + dt
  if st.collidedWith > 0 or st.outside >= 4 or st.inPitlane then
    w.dirty = true
  end
  if w.t >= M.ACCEL_WINDOW_S then
    if not w.dirty then
      local a = (st.speed - w.v0) / w.t
      run.hist = run.hist or { acc = {}, dec = {} }
      if a >= 0 then
        c.maxAccel = math.max(c.maxAccel, a)
        addHist(run.hist.acc, a)
      else
        c.maxDecel = math.max(c.maxDecel, -a)
        addHist(run.hist.dec, -a)
      end
    end
    c.win = { t = 0, v0 = st.speed, dirty = false }
  end
end

-- Centile d'un histogramme (borne haute de la case), nil si vide.
local function percentile(h, q)
  if not h or not h.n or h.n == 0 then
    return nil
  end
  local want, acc = q * h.n, 0
  for k = 0, math.floor(M.HIST_MAX / M.HIST_BIN) do
    acc = acc + (h[k] or 0)
    if acc >= want then
      return (k + 1) * M.HIST_BIN
    end
  end
  return M.HIST_MAX
end

---Remet la ligne du circuit à chaque IA (fin ou abandon du test).
---@param sim table
---@param run track_test.Run
function M.stop(sim, run)
  for i in pairs(run.cars) do
    sim.setAISpline(i, nil, nil)
  end
  run.stopped = true
end

---Synthèse sur toutes les IA.
---@param run track_test.Run
---@return table
function M.summary(run)
  local s = { cars = 0, offs = 0, contacts = 0, cuts = 0, overtakes = 0, pitStops = 0, maxAccel = 0, maxDecel = 0 }
  for _, c in pairs(run.cars) do
    s.cars = s.cars + 1
    s.offs, s.contacts, s.cuts = s.offs + c.offs, s.contacts + c.contacts, s.cuts + c.cuts
    s.overtakes, s.pitStops = s.overtakes + c.overtakes, s.pitStops + c.pitStops
    s.maxAccel, s.maxDecel = math.max(s.maxAccel, c.maxAccel), math.max(s.maxDecel, c.maxDecel)
    if c.bestMs > 0 then
      s.bestMs = s.bestMs and math.min(s.bestMs, c.bestMs) or c.bestMs
    end
    s.minLaps = s.minLaps and math.min(s.minLaps, c.laps) or c.laps
  end
  s.elapsed, s.timedOut = run.elapsed, run.timedOut
  local h = run.hist or {}
  s.calibAccel, s.calibDecel = percentile(h.acc, M.CALIB_PCT), percentile(h.dec, M.CALIB_PCT)
  return s
end

return M
