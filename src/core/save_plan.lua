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

local function sameLine(data,doc)
  local binio=require('src/core/binio')
  local r=binio.reader(data)
  if r:i32()~=doc.version or r:i32()~=doc.n or r:i32()~=doc.lapTime or r:i32()~=doc.sampleCount then
    return false
  end
  local size=doc.n*spline.POINT_SIZE
  return #data>=24+size+doc.n*spline.EXTRA_SIZE
    and binio.memeq(r.ptr+16,doc.points,size)
    and binio.memeq(r.ptr+20+size,doc.extra,doc.n*spline.EXTRA_SIZE)
end

-- Le plan précédent peut fournir les octets déjà calculés pour le test en piste
-- ou pour une option d'export différente. Toujours vérifier le document entier.
local function aiBytes(doc, plan, passed, label, previous)
  local notes, gates = plan.notes, plan.gates
  -- Conserver les octets intacts à la lecture. Régénérer une grille périmée
  -- pour un export demandé ou une copie d'essai, y compris si seule la vitesse a changé.
  if not grid.issue(doc) then
    local data, e = spline.write(doc)
    if data then return data end
    if not (e and e.code == 'E_GRID_STALE') then
      return nil, { key = 'save.err.write', params = { file = label, message = tostring(e and e.message) } }
    end
  end
  local variant = doc.grid and doc.grid.variant
  if variant == 'nested' or variant == 'flat' or doc.gridRaw then
    local saved=previous and previous.rebuilt and previous.rebuilt[label]
    local bytes, ge
    if saved and saved.doc==doc and sameLine(saved.bytes,doc) then
      bytes=saved.bytes
    else
      local raw
      raw,ge=grid.build(doc)
      if raw then
        local c=spline.clone(doc)
        spline.setGrid(c,raw)
        bytes=assert(spline.write(c))
      end
    end
    if bytes then
      plan.rebuilt=plan.rebuilt or {}
      plan.rebuilt[label]={doc=doc,bytes=bytes}
      notes[#notes + 1] = { key = 'save.note.gridRebuilt', params = { file = label } }
      return bytes
    end
    notes[#notes + 1] =
      { key = 'save.note.gridFailed', params = { file = label, message = tostring(ge and ge.message) } }
  end
  if not passed(M.T_NO_GRID) then
    gates[#gates + 1] = M.T_NO_GRID
  end
  local c = spline.clone(doc)
  spline.clearGrid(c)
  notes[#notes + 1] = { key = 'save.note.gridRemoved', params = { file = label } }
  return (assert(spline.write(c)))
end

-- Préparation commune aux essais et à l'export. Conserver la condition T-02
-- quand la grille requise par la ligne source ne peut être reconstruite.
function M.testBytes(doc,passed,previous)
  if not doc then return nil,{key='diag.common.noFast'} end
  local plan={notes={},gates={}}
  local data,err=aiBytes(doc,plan,passed,'fast_lane.ai',previous)
  if #plan.gates>0 then return nil,{key='ontrack.test.needT02'} end
  return data,err
end

-- A copy must reflect both splines used for the last diagnosis, including
-- an unedited spline if an older revision of the destination differs.
function M.copyLines(plan,bundle)
  local out={}
  for k,v in pairs(plan.contents) do out[k]=v end
  for key,file in pairs({fast='fast_lane',pit='pit_lane'}) do
    local doc=bundle[key]
    if doc and out[file]==nil then
      local data=spline.write(doc)
      if not data then return nil end
      out[file]=data
      plan.validate[file]=aiValidator(data)
    end
  end
  return out
end
function M.matchLines(actual,bundle)
  local binio=require('src/core/binio')
  for key,file in pairs({fast='fast_lane',pit='pit_lane'}) do
    local doc=bundle[key]
    if not doc and actual[file] then return false end
    if doc then
      local raw=actual[file]
      local back=raw and spline.read(raw)
      if not back or back.n~=doc.n or not binio.memeq(doc.points,back.points,doc.n*spline.POINT_SIZE)
         or not binio.memeq(doc.extra,back.extra,doc.n*spline.EXTRA_SIZE) then return false end
    end
  end
  return true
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
    if not o.fast and b.fast.hasGrid == 0 and not passed(M.T_NO_GRID) then plan.gates[#plan.gates + 1] = M.T_NO_GRID end
    local data, e = aiBytes(b.fast,plan,passed,'fast_lane.ai',opts.previous)
    if not data then
      plan.error = e
      return plan
    end
    plan.contents.fast_lane, fastData = data, data
  end
  if b.pit and b.pit ~= o.pit then
    local data, e = aiBytes(b.pit,plan,passed,'pit_lane.ai',opts.previous)
    if not data then
      plan.error = e
      return plan
    end
    plan.contents.pit_lane = data
  end
  if b.hints and b.hints ~= o.hints then
    plan.contents.ai_hints = hints.write(b.hints)
  end
  if b.drs and b.drs ~= o.drs then
    if ws.loaded.drsError then plan.error = { key = 'maj.drsUnreadable' }; return plan end
    local zones=require('src/core/drs_io')
    local data=hints.write(b.drs)
    local closed=not (b.fast and b.fast.pointToPoint)
    if zones.inspect(require('src/core/ini_io').parse(data)) or not zones.valid(zones.read(data),closed) then
      plan.error={key='maj.drsInvalid'}
      return plan
    end
    plan.contents.drs_zones=data
  end
  -- ideal_line.ai : copie de la ligne de course, seulement si l'option est cochée (§14).
  if opts.ideal then
    if not b.fast then plan.error={key='diag.common.noFast'};return plan end
    if not fastData then
      local err
      fastData,err=aiBytes(b.fast,plan,passed,'fast_lane.ai',opts.previous)
      if not fastData then plan.error=err;return plan end
    end
    plan.contents.ideal_line = fastData
  end
  for _, k in ipairs({ 'fast_lane', 'pit_lane', 'ideal_line', 'ai_hints', 'drs_zones' }) do
    local data = plan.contents[k]
    if data then
      plan.files[#plan.files + 1] = k
      plan.validate[k] = (k == 'ai_hints' or k == 'drs_zones') and iniValidator(data) or aiValidator(data)
    end
  end
  if b.starts or b.objects then
    plan.objects=b.objects
    plan.starts=b.starts
    if b.objects then
      for _,id in ipairs(require('src/core/start_grid').gates) do
        if b.objects[id]==false then plan.notes[#plan.notes+1]={key='gate.deleted',params={id=id}} end
      end
    end
    plan.notes[#plan.notes+1]={key='grid.copy'}
  end
  if not passed(M.T_WRITE) then
    table.insert(plan.gates, 1, M.T_WRITE)
  end
  if ws.result then
    plan.blockers=diagnostics.blocking(ws.result)
    if ws.result.failed and #ws.result.failed>0 then
      plan.error={key='studio.checkFailed',params={ids=table.concat(ws.result.failed,', ')}}
      return plan
    end
  end
  if #plan.files == 0 and not (b.starts or b.objects) then
    plan.error = { key = 'save.err.nothing' }
    return plan
  end
  if ws.loaded and ws.loaded.hasAIAux and (plan.contents.fast_lane or plan.contents.pit_lane) then
    plan.notes[#plan.notes+1]={key='save.aiAux'}
  end
  if ws.result and ws.result.ctx and (plan.contents.fast_lane or plan.contents.pit_lane) then
    -- Check serialized points again, including issues ignored on the source.
    local source=ws.result.ctx
    local ctx={game=source.game,realEdges=source.realEdges,pitLimiter=source.pitLimiter}
    local g=require('src/core/geometry')
    local back={}
    for key,file in pairs({fast='fast_lane',pit='pit_lane'}) do
      local data=plan.contents[file]
      back[key]=data and spline.read(data) or b[key]
      if data and (not back[key] or back[key]==b[key]) then
        plan.error={key='garage.mismatch'}
        return plan
      end
      if data and b[key] then back[key].pointToPoint=b[key].pointToPoint end
      ctx[key]=back[key] and g.line(back[key],key=='fast') or nil
    end
    local k=require('src/core/diagnostics/d04').check(back,ctx)
    local p=require('src/core/diagnostics/d13').check(back,ctx)
    if (k and #k>0) or (p and #p>0) then
      table.insert(plan.notes,1,{key='garage.remaining',params={a=k and #k or '—',b=p and #p or '—'}})
    end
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
