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

---Reprend la tâche jusqu'à épuisement du budget. clock() renvoie des secondes.
---@param clock (fun():number)?
---@param budget number?
---@return boolean done
function Job:step(clock, budget)
  if self.done then
    return true
  end
  clock = clock or os.clock
  budget = budget or M.FRAME_BUDGET_S
  local t0 = clock()
  repeat
    current = self
    local ok, res = coroutine.resume(self.co)
    current = nil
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
