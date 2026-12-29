-- Tâches longues découpées sur plusieurs frames (PDR §7 : scan < 2 s, par tranches, avec progression).
-- Une tâche est une fonction exécutée dans une coroutine ; elle rend la main à chaque platform.yield().
-- step() la reprend tant que le budget de temps de la frame n'est pas épuisé.
local M = {}

M.FRAME_BUDGET_S = 0.008 -- s de travail par frame (≈ moitié d'une frame à 60 i/s)

---@class jobs.Job
---@field name string
---@field co thread
---@field done boolean
---@field ok boolean?
---@field result any
---@field error string?
---@field progress number     -- 0–1, renseigné par la tâche via job.report()
---@field label table?        -- { key, params } i18n de l'étape en cours
---@field cancelled boolean?
local Job = {}
Job.__index = Job

local current -- tâche en cours d'exécution (pour report())

---Crée une tâche. fn(job) peut appeler job:report(fraction, key, params).
---@param name string
---@param fn fun(job:jobs.Job):any
---@return jobs.Job
function M.start(name, fn)
  local job = setmetatable({ name = name, done = false, progress = 0 }, Job)
  job.co = coroutine.create(function()
    return fn(job)
  end)
  return job
end

---Met à jour la progression (appelé depuis la tâche).
function Job:report(fraction, key, params)
  self.progress = math.max(0, math.min(1, fraction or self.progress))
  if key then
    self.label = { key = key, params = params }
  end
end

---Annule la tâche : elle ne sera plus reprise et son onDone n'est pas appelé.
function Job:cancel()
  if not self.done then
    self.done, self.ok, self.cancelled, self.error = true, false, true, 'annulée'
  end
end

---La coroutine en cours est-elle celle d'une tâche de ce module ?
---@return boolean
function M.inJob()
  return current ~= nil and coroutine.running() == current.co
end

---Reprend la tâche jusqu'à épuisement du budget. clock() renvoie des secondes.
---@param clock (fun():number)?
---@param budget number?
---@return boolean done
function Job:step(clock, budget)
  if self.done then
    return true
  end
  clock = clock or rawget(os,'preciseClock') or os.clock
  budget = budget or M.FRAME_BUDGET_S
  local t0 = clock()
  repeat
    local prev = current -- tâche lancée depuis une autre tâche : on rétablit la précédente ensuite
    current = self
    local ok, res = coroutine.resume(self.co)
    current = prev
    if not ok then
      self.done, self.ok, self.error = true, false, tostring(res)
      return true
    end
    if coroutine.status(self.co) == 'dead' then
      self.done, self.ok, self.result = true, true, res
      self.progress = 1
      return true
    end
  until clock() - t0 >= budget
  return false
end

---Fait avancer une liste de tâches avec un budget commun à la frame. Les tâches finies sont retirées ;
---onDone(job) est appelé pour celles qui ont abouti ou échoué (pas pour les annulées).
---@param list jobs.Job[]
---@param clock (fun():number)?
---@param budget number?
---@return jobs.Job[] remaining
function M.stepAll(list, clock, budget)
  clock = clock or rawget(os,'preciseClock') or os.clock
  local deadline = clock() + (budget or M.FRAME_BUDGET_S)
  local keep = {}
  local count=#list
  for _, job in ipairs(list) do
    local left = deadline - clock()
    local finished = job.done
    if not finished and left > 0 then
      -- Reserve part of the frame for preview and analysis while KN5 loads.
      local slice=count>1 and math.min(left,math.max(0.00025,(budget or M.FRAME_BUDGET_S)/count)) or left
      finished = job:step(clock, slice)
    end
    if finished then
      if job.onDone and not job.cancelled then
        job.onDone(job)
      end
    else
      keep[#keep + 1] = job
    end
  end
  if #keep>1 then local first=table.remove(keep,1); keep[#keep+1]=first end
  return keep
end

---Exécute la tâche jusqu'au bout (tests, outils hors jeu).
---@return boolean ok, any result
function Job:finish()
  while not self:step(os.clock, math.huge) do
  end
  return self.ok, self.ok and self.result or self.error
end

---Tâche en cours d'exécution, ou nil.
---@return jobs.Job?
function M.current()
  return current
end

return M
