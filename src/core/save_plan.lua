-- Préparation de l'enregistrement (PDR §14 étape 1 et contenu de l'étape 3) : octets à écrire pour chaque
-- fichier modifié, fonctions de validation de la relecture (R6), contrôles bloquants et vérifications en jeu
-- requises (§22-8). Pur, sauf la reconstruction de la grille qui cède la main (à lancer dans une tâche).
-- L'écriture elle-même (archivage R5 puis écriture atomique R6) est faite par versions.save.
local diagnostics = require('src/core/diagnostics')
local grid = require('src/core/grid')
local hints = require('src/core/hints_io')
local spline = require('src/core/spline_io')

local M = {}

-- Vérifications en jeu requises (selftest) : T-01 pour toute écriture sous content/tracks ; T-02 pour écrire
-- une ligne sans grille quand sa grille ne peut pas être reconstruite exactement.
M.T_WRITE = 'T-01'
M.T_NO_GRID = 'T-02'

---@class save_plan.Plan
---@field contents table<string, string>     -- clé backup -> octets
---@field validate table<string, function>   -- clé -> validation de la relecture
---@field files string[]                     -- clés, dans l'ordre de backup.FILES
---@field blockers table[]                   -- problèmes bloquants (D01, D05, D08, D14) non ignorés
---@field gates string[]                     -- vérifications en jeu requises et non validées
---@field notes {key:string, params:table?}[] -- informations à montrer (grille reconstruite, retirée…)
---@field error {key:string, params:table?}?  -- enregistrement impossible

-- Relecture : le fichier relu doit être identique aux octets voulus et se relire sans erreur.
local function aiValidator(want)
  return function(back)
    if back ~= want then
      return false, 'contenu relu différent'
    end
    local doc, e = spline.read(back)
    if not doc then
      return false, 'relecture : ' .. tostring(e and e.message)
    end
    return true
  end
end

local function iniValidator(want)
  return function(back)
    if back ~= want then
      return false, 'contenu relu différent'
    end
    return true
  end
end

-- Octets d'une ligne IA. Grille périmée : reconstruite dans la variante imbriquée (PDR §5.1 : règle exacte,
-- celle des circuits Kunos), quelle que soit la variante d'origine ; la variante plate n'existe que dans
-- 4 fichiers d'un outil tiers (fn_donington, V-02) et bloquait l'enregistrement (essai en jeu). Échec de la
-- reconstruction : grille retirée (hasGrid = 0), ce qui exige T-02.
local function aiBytes(doc, notes, gates, passed, label)
  local data, e = spline.write(doc)
  if data then
    return data
  end
  if not (e and e.code == 'E_GRID_STALE') then
    return nil, { key = 'save.err.write', params = { file = label, message = tostring(e and e.message) } }
  end
  local variant = doc.grid and doc.grid.variant
  if variant == 'nested' or variant == 'flat' then
    local raw, ge = grid.build(doc)
    if raw then
      local c = spline.clone(doc)
      spline.setGrid(c, raw)
      notes[#notes + 1] = { key = 'save.note.gridRebuilt', params = { file = label } }
      return (assert(spline.write(c)))
    end
    notes[#notes + 1] =
      { key = 'save.note.gridFailed', params = { file = label, message = tostring(ge and ge.message) } }
  end
  if not passed(M.T_NO_GRID) then
    gates[#gates + 1] = M.T_NO_GRID
  end
  local c = spline.clone(doc)
  c.hasGrid, c.grid, c.gridSrc, c.gridOffset, c.gridRaw = 0, nil, nil, nil, nil
  notes[#notes + 1] = { key = 'save.note.gridRemoved', params = { file = label } }
  return (assert(spline.write(c)))
end

---Prépare l'enregistrement du document de travail.
---@param ws workspace.State
---@param opts {ideal:boolean?, passed:fun(id:string):boolean}
---@return save_plan.Plan
function M.plan(ws, opts)
  local passed = opts.passed
  local plan = { contents = {}, validate = {}, files = {}, blockers = {}, gates = {}, notes = {} }
  if ws.readOnly then
    plan.error = { key = 'save.err.readOnly' }
    return plan
  end
  local b, o = ws.bundle, ws.origin
  local fastData
  if b.fast and b.fast ~= o.fast then
    local data, e = aiBytes(b.fast, plan.notes, plan.gates, passed, 'fast_lane.ai')
    if not data then
      plan.error = e
      return plan
    end
    plan.contents.fast_lane, fastData = data, data
  end
  if b.pit and b.pit ~= o.pit then
    local data, e = aiBytes(b.pit, plan.notes, plan.gates, passed, 'pit_lane.ai')
    if not data then
      plan.error = e
      return plan
    end
    plan.contents.pit_lane = data
  end
  if b.hints and b.hints ~= o.hints then
    plan.contents.ai_hints = hints.write(b.hints)
  end
  -- ideal_line.ai : copie de la ligne de course, seulement si l'option est cochée (§14).
  if opts.ideal then
    fastData = fastData or (b.fast and spline.write(b.fast))
    if fastData then
      plan.contents.ideal_line = fastData
    end
  end
  for _, k in ipairs({ 'fast_lane', 'pit_lane', 'ideal_line', 'ai_hints' }) do
    local data = plan.contents[k]
    if data then
      plan.files[#plan.files + 1] = k
      plan.validate[k] = k == 'ai_hints' and iniValidator(data) or aiValidator(data)
    end
  end
  if #plan.files == 0 then
    plan.error = { key = 'save.err.nothing' }
    return plan
  end
  if not passed(M.T_WRITE) then
    table.insert(plan.gates, 1, M.T_WRITE)
  end
  if ws.result then
    plan.blockers = diagnostics.blocking(ws.result)
  end
  return plan
end

---L'enregistrement peut-il partir ? (contrôles bloquants : seulement avec confirmation « quand même »)
---@param plan save_plan.Plan
---@param anyway boolean
---@return boolean
function M.ready(plan, anyway)
  return plan.error == nil and #plan.gates == 0 and (#plan.blockers == 0 or anyway == true)
end

return M
