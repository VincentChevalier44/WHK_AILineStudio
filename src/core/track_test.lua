-- Test en piste (PDR §13) : la ligne du document de travail est écrite dans une copie de test
-- (<tracé>/ai/WHK_AILineStudio/test/), chargée pour chaque IA de la session (physics.setAISpline, V-10), puis
-- mesurée sur 3 tours : sorties, contacts, coupes, gains de places, arrêts au stand, meilleur tour, accélération et
-- décélération maximales observées. Les fichiers en jeu ne sont pas touchés. L'accès au jeu est injecté (sim) :
-- le module se teste hors jeu.
local testFiles = require('src/core/test_files')
local savePlan = require('src/core/save_plan')
local hints = require('src/core/hints_io')
local linesKey = require('src/core/lines_key')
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

-- Avant CSP 0.3, aucun troisième argument. Un fichier vidé explicitement
-- doit toujours être transmis pour remplacer les anciennes consignes.
function M.needsHints(bundle)
  local hd=bundle.hints
  return hd~=nil and (hd.existed==true or #hd.zones>0)
end

---Écrit la copie de test (dans une tâche : la grille peut prendre un moment). Écriture atomique, relue.
---@param layoutDir string
---@param bundle table
---@param passed fun(id:string):boolean
---@param previous table?  -- plan d'export de la version courante
---@param circuitDoc table? -- fast_lane du circuit : écart de la copie annoncé à AdvancedIA (src/core/lines_key.lua)
---@return {fast:string, hints:string?, layoutDir:string?, dev:{max:number, mean:number}?}? files, table? err
function M.writeCopy(layoutDir, bundle, passed, previous, circuitDoc)
  local data, e = savePlan.testBytes(bundle.fast,passed,previous)
  if not data then
    return nil, e
  end
  local hdata = M.needsHints(bundle) and hints.write(bundle.hints) or nil
  local files, fe = testFiles.write(layoutDir, M.DIR, data, hdata)
  if files and circuitDoc then
    local ok, doc = pcall(spline.read, data)
    local most, mean = linesKey.deviation(ok and doc or nil, circuitDoc)
    if most then files.dev = { max = most, mean = mean } end
  end
  return files, fe
end

---@class track_test.Run
---@field cars table<integer, table>
---@field elapsed number
---@field done boolean
---@field files {fast:string, hints:string?, layoutDir:string?}

-- Nom d'un pilote sans le niveau qu'y portent AdvancedIA et son modèle de séance (« Kadokawa (100%) »,
-- « Kadokawa (100%, 40%) », même règle que son snapshot.lua) : ce niveau change pendant la séance (essai du
-- 29/12/2026 sur Vallelunga : 100 % puis 101 %) sans que le pilote change.
local function baseName(name)
  if type(name) ~= 'string' then
    return name
  end
  return name:match('^(.-)%s+%(%d+%%,%s*%d+%%%)$') or name:match('^(.-)%s+%(%d+%%%)$') or name
end

---Même pilote, niveau affiché mis à part (nil = siège sans pilote d'IA).
---@param a string?
---@param b string?
---@return boolean
function M.sameDriver(a, b)
  return a == b or (a ~= nil and b ~= nil and baseName(a) == baseName(b))
end

-- IA qui recevront la copie (voiture de sécurité exclue).
local function driverOf(sim, i, st)
  return st.driver or (sim.driver and sim.driver(i))
end

local function eligible(sim, safetyIndex)
  local list = {}
  for i = 1, sim.carsCount() - 1 do
    if i ~= safetyIndex then
      local st = sim.carStats(i)
      if st and st.ai then
        list[#list + 1] = { index = i, driver = driverOf(sim, i, st), stats = st }
      end
    end
  end
  return list
end

local function abortLoad(sim, run, err)
  run.done, run.interrupted, run.error = true, true, err
  M.stop(sim, run)
  return nil, err
end

-- Le plateau doit encore être celui annoncé. Tout vérifier avant la première IA.
local function loadCopy(sim, run)
  local roster = run.roster
  run.roster = nil
  if run.claim then
    if not linesKey.owns(sim, run.claim) then
      return abortLoad(sim, run, { key = 'ontrack.test.claimFailed' })
    end
    local current = eligible(sim, run.safetyIndex)
    if #current ~= #roster then
      return abortLoad(sim, run, { key = 'autotest.changed' })
    end
    for j, car in ipairs(current) do
      if car.index ~= roster[j].index or not M.sameDriver(car.driver, roster[j].driver) then
        return abortLoad(sim, run, { key = 'autotest.changed' })
      end
    end
    roster = current
  end
  local files = run.files
  for _, car in ipairs(roster) do
    local i, st = car.index, car.stats
    local ok, loaded = pcall(sim.setAISpline, i, files.fast, files.hints, files.layoutDir)
    if not ok or not loaded then
      return abortLoad(sim, run, { key = 'ontrack.test.loadFailed', params = { car = i } })
    end
    run.cars[i] = {
      driver = car.driver, lastLap = st.lap,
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
    }
  end
  if run.suite then require('src/core/suite').lineGiven(run.suite, sim, run.ids) end
  return run
end

---Charge la copie pour chaque IA et commence les mesures. Avec ids (identifiants du circuit en jeu) et un jeu qui
---accepte la clé partagée : active=1 annoncé d'abord, copie chargée M.CLAIM_WAIT_S plus tard (dans M.tick), le temps
---qu'AdvancedIA rende la ligne d'origine à ses IA.
---@param sim table      -- src/game/sim.lua (ou une imitation en test)
---@param files {fast:string, hints:string?, layoutDir:string?, dev:table?}
---@param safetyIndex integer?
---@param ids {track:string?, layout:string?}?
---@return track_test.Run? run, table? err, track_test.Run? pending
function M.start(sim, files, safetyIndex, ids, suite)
  local run = {cars={},elapsed=0,done=false,files=files,safetyIndex=safetyIndex,suite=suite,ids=ids}
  local list = eligible(sim, safetyIndex)
  if #list == 0 then
    return nil, { key = 'ontrack.test.noAI' }
  end
  local claim, err = linesKey.claim(sim, ids, #list, files.dev)
  if err then return nil, err end
  run.claim, run.roster = claim, list
  if run.claim then
    run.loadIn = linesKey.CLAIM_WAIT_S
    return run
  end
  local ok, e = loadCopy(sim, run)
  if not ok then return nil, e, not run.stopped and run or nil end
  return run
end

local counters = {'offs', 'contacts', 'cuts', 'overtakes', 'pitStops', 'maxAccel', 'maxDecel'}

local function startLap(c)
  c.start = c.start or {}
  for _, key in ipairs(counters) do c.start[key] = c[key] end
  c.crossed, c.hist, c.win = true, nil, nil
end

local function discardLap(c)
  if c.crossed then
    for _, key in ipairs(counters) do c[key] = c.start[key] end
  end
  c.crossed, c.gap, c.hist, c.win = false, nil, nil, nil
end

local function finishLap(run, c, st, prev)
  c.laps = c.laps + 1
  local ms = st.previousLapMs or prev.lapMs or 0
  if st.lastLapValid == false then return end
  if ms > 0 and ms < math.huge then
    c.bestMs = c.bestMs > 0 and math.min(c.bestMs, ms) or ms
  end
  if not c.hist then return end
  run.hist = run.hist or { acc = {}, dec = {} }
  for side, histogram in pairs(c.hist) do
    local dst = run.hist[side]
    for k, n in pairs(histogram) do dst[k] = (dst[k] or 0) + n end
  end
end

-- collidedWith vaut -1 au repos, 0 pour la piste, index + 1 pour une voiture.
-- Un contact continu entre deux IA suivies ne représente qu'un événement.
local function contact(run, i, c, other)
  if other <= 0 or other == i+1 then return end
  local j = other - 1
  local key = math.min(i,j) * 65536 + math.max(i,j)
  local seen = run.contacts
  local last = seen[key]
  seen[key] = run.frame
  if c.crossed and (not last or last < run.frame-1) then c.contacts = c.contacts + 1 end
end

local function sample(run, i, c, st, dt)
  local prev = c.prev
  if c.gap then
    -- Une coupure invalide ce tour, y compris les statistiques déjà accumulées.
    discardLap(c)
    c.lastLap = st.lap
  end
  local crossed = st.lap ~= c.lastLap
  contact(run, i, c, st.collidedWith)
  if c.crossed then
    if st.outside >= 4 and prev.outside < 4 then c.offs = c.offs + 1 end
    local cuts = crossed and (st.lastCuts or prev.cuts) or st.cuts
    c.cuts = c.cuts + math.max(0, cuts - prev.cuts)
    if st.position > 0 and prev.position > st.position then
      c.overtakes = c.overtakes + prev.position - st.position
    end
    if st.inPit and not prev.inPit then c.pitStops = c.pitStops + 1 end
    M.measure(c, c, st, dt)
    if crossed then finishLap(run, c, st, prev) end
  end
  -- Le premier passage termine un tour commencé avant l'essai. Ne pas compter
  -- non plus les événements du quatrième tour en attendant les IA plus lentes.
  if crossed and c.laps < M.LAPS then
    startLap(c)
    c.cuts = c.cuts + st.cuts
    M.measure(c, c, st, dt)
  end
  c.lastLap = st.lap
  if prev ~= st then c.spare = prev else c.spare = nil end
  c.prev = st
end

---Une mesure (à chaque frame).
---@param sim table
---@param run track_test.Run
---@param dt number
function M.tick(sim, run, dt)
  if run.done or run.stopped or type(dt) ~= 'number' or not (dt > 0 and dt < math.huge) then return end
  if run.loadIn then
    -- Temps de jeu hors pause : la relecture d'AdvancedIA s'arrête avec la partie (réponse d'AdvancedIA, 22/12/2026).
    if not (sim.paused and sim.paused()) then run.loadIn = run.loadIn - dt end
    if run.loadIn > 0 then return end
    run.loadIn = nil
    if not loadCopy(sim, run) then return end
  end
  run.elapsed = run.elapsed + dt
  run.frame, run.contacts = (run.frame or 0) + 1, run.contacts or {}
  local all = next(run.cars) ~= nil
  for i, c in pairs(run.cars) do
    if c.laps < M.LAPS then
      local st = sim.carStats(i, c.spare)
      if not st or not st.ai or type(st.lap) ~= 'number' or st.lap % 1 ~= 0 then
        c.gap = (c.gap or 0) + dt
        if c.gap > 3 then run.interrupted = true end
      elseif (c.driver and not M.sameDriver(driverOf(sim, i, st), c.driver)) or type(c.lastLap) ~= 'number'
          or (st.lap ~= c.lastLap and st.lap ~= c.lastLap + 1) then
        run.interrupted = true
      else
        sample(run, i, c, st, dt)
      end
      if c.laps < M.LAPS then all = false end
    end
  end
  if all or run.interrupted or run.elapsed >= M.TIMEOUT_S then
    run.done = true
    run.timedOut = not all and not run.interrupted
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
  if not (dt>0 and dt<=M.ACCEL_MAX_DT and type(st.speed)=='number' and math.abs(st.speed)<math.huge)
      or st.collidedWith>=0 or st.outside>=4 or st.inPitlane or st.inPit then
    c.win=nil
    return
  end
  if not w then
    c.win = {t=0,v0=st.speed}
    return
  end
  w.t = w.t + dt
  if w.t >= M.ACCEL_WINDOW_S then
    local a = (st.speed - w.v0) / w.t
    if math.abs(a)<M.HIST_MAX then
      run.hist = run.hist or { acc = {}, dec = {} }
      if a >= 0 then
        c.maxAccel = math.max(c.maxAccel, a)
        addHist(run.hist.acc, a)
      else
        c.maxDecel = math.max(c.maxDecel, -a)
        addHist(run.hist.dec, -a)
      end
    end
    w.t,w.v0=0,st.speed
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
  local pending=0
  for i,c in pairs(run.cars) do
    if not c.restored then
      local name=sim.driver and sim.driver(i)
      if c.driver and name and not M.sameDriver(name,c.driver) then
        -- Le siège a été réattribué. Ne jamais modifier le remplaçant.
        c.restored,run.interrupted,run.detached=true,true,true
      elseif not c.driver or M.sameDriver(name,c.driver) then
        local ok,reset=pcall(sim.setAISpline,i,nil,nil,run.files and run.files.layoutDir)
        c.restored=ok and reset==true
      end
      if not c.restored then pending=pending+1 end
    end
  end
  run.stopped,run.pending=pending==0,pending
  run.retryIn=1
  run.loadIn,run.roster=nil,nil -- arrêt pendant l'attente : la copie ne sera jamais chargée
  if run.stopped then linesKey.release(sim, run.claim) end
  return run.stopped
end

---Rend la clé partagée sans attendre les IA (session quittée, app fermée).
---@param sim table
---@param run track_test.Run
function M.release(sim, run)
  linesKey.release(sim, run.claim)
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
