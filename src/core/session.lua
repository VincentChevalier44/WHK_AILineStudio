-- État de session (PDR §4) : bibliothèque des circuits, tracé choisi, import (sauvegarde §6 + chargement §7),
-- document en cours. Pur : passe par platform ; les éléments du jeu sont fournis par l'appelant.
local atomic = require('src/core/atomic')
local backup = require('src/core/backup')
local jobs = require('src/core/jobs')
local json = require('src/core/json')
local paths = require('src/core/paths')
local platform = require('src/core/platform')
local scan = require('src/core/track_scan')

local M = {}

M.STATUS_FILE = 'status.json'
M.STATUS_MAX = 2000 -- tracés gardés dans le cache des statuts
M.MIN_UI_LENGTH_M = 200 -- m : en dessous, la longueur de ui_track.json n'est pas en mètres

---@class session.Circuit
---@field circuit string
---@field name string
---@field layouts scan.Layout[]
---@field lengthM number?     -- plus court tracé déclaré
---@field lengthMaxM number?  -- plus long tracé déclaré
---@field hasLine boolean

---@class session.State
---@field tracksDir string
---@field settingsDir string?
---@field online boolean
---@field canWrite fun():boolean   -- écriture permise (T-01 validé, PDR §22-8)
---@field inGame {circuit:string, layout:string}?
---@field library session.Circuit[]?
---@field inGameLayout scan.Layout?  -- tracé chargé dans le jeu, une fois l'inventaire fait
---@field libraryJob jobs.Job?
---@field importJob jobs.Job?
---@field current table?        -- tracé importé : { layout, loaded, backup, backupError, events, readOnly }
---@field status table          -- cache des statuts du diagnostic, par tracé

-- CSP can report a combined folder/layout ID. Normalize at import and matching.
local function normalizedGame(g)
  if not g or type(g.circuit)~='string' then return nil end
  local id=g.circuit:gsub('\\','/')
  local layout=type(g.layout)=='string' and g.layout or ''
  local base,variant=id:match('^([^/]+)/([^/]+)$')
  if base then
    if layout~='' and layout:lower()~=variant:lower() then return nil end
    id,layout=base,variant
  end
  return {circuit=id,layout=layout}
end

---@param opts {tracksDir:string, settingsDir:string?, online:boolean?, inGame:table?, canWrite:(fun():boolean)?}
---@return session.State
function M.new(opts)
  local s = {
    tracksDir = opts.tracksDir,
    settingsDir = opts.settingsDir and paths.normalize(opts.settingsDir),
    online = opts.online == true,
    inGame = normalizedGame(opts.inGame),
    canWrite = opts.canWrite or function()
      return true
    end,
    status = {},
  }
  M.loadStatus(s)
  return s
end

-- Nom du circuit : nom du tracé racine, sinon partie commune avant « - » du premier tracé, sinon dossier.
local function circuitName(layouts, folder)
  for _, l in ipairs(layouts) do
    if l.layout == '' and l.ui and l.ui.name then
      return l.ui.name
    end
  end
  local first = layouts[1]
  local n = first and first.ui and first.ui.name
  if n then
    return (n:match('^(.-)%s+[-–]%s+.+$') or n)
  end
  return folder
end

---Libellé court d'un tracé dans son circuit.
---@param l scan.Layout
---@return string
function M.layoutLabel(l)
  if l.layout == '' then
    return l.ui and l.ui.name and (l.ui.name:match('^.-%s+[-–]%s+(.+)$') or l.ui.name) or l.circuit
  end
  local n = l.ui and l.ui.name
  local part = n and n:match('^.-%s+[-–]%s+(.+)$')
  return part or l.layout
end

---Regroupe les tracés par circuit (ordre alphabétique des noms affichés).
---@param layouts scan.Layout[]
---@return session.Circuit[]
function M.group(layouts)
  local by, order = {}, {}
  for _, l in ipairs(layouts) do
    local g = by[l.circuit]
    if not g then
      g = { circuit = l.circuit, layouts = {}, hasLine = false }
      by[l.circuit] = g
      order[#order + 1] = g
    end
    g.layouts[#g.layouts + 1] = l
    g.hasLine = g.hasLine or l.hasLine
    -- ui_track.json donne parfois des km ou du texte : seule une valeur plausible en mètres est retenue.
    -- Plusieurs tracés : écart du plus court au plus long (essai en jeu : 3,22 km affichés pour Snetterton,
    -- longueur du tracé 200, alors que le 300 fait 4,74 km).
    local len = l.ui and tonumber(l.ui.length)
    if len and len >= M.MIN_UI_LENGTH_M then
      g.lengthM = math.min(g.lengthM or len, len)
      g.lengthMaxM = math.max(g.lengthMaxM or len, len)
    end
  end
  for _, g in ipairs(order) do
    g.name = circuitName(g.layouts, g.circuit)
  end
  table.sort(order, function(a, b)
    return a.name:lower() < b.name:lower()
  end)
  return order
end

---Lance l'inventaire en tâche de fond.
---@param s session.State
---@return jobs.Job
function M.scanLibrary(s)
  s.libraryJob = jobs.start('library', function(job)
    job:report(0, 'import.scanning')
    local all,count,le = scan.listAll(s.tracksDir,job)
    local base, be = paths.normalize(s.tracksDir or '')
    require('src/core/log').info('library', {
      tracksDir = tostring(s.tracksDir),
      normalized = base ~= nil,
      why = be or le,
      entries = count or -1,
      layouts = #all,
    })
    -- Le tracé chargé dans le jeu est toujours proposé, même s'il n'est pas rangé comme AC l'attend.
    s.inGameLayout = nil
    if s.inGame then
      for _, l in ipairs(all) do
        if M.isInGame(s, l) then
          s.inGameLayout = l
        end
      end
      if not s.inGameLayout then
        local l = scan.layoutFor(s.tracksDir, s.inGame.circuit, s.inGame.layout)
        if l then
          all[#all + 1] = l
          s.inGameLayout = l
        end
      end
    end
    s.library = M.group(all)
    return #all
  end)
  return s.libraryJob
end

---Clé stable d'un tracé (dossier, sans la casse).
---@param l scan.Layout
---@return string
function M.key(l)
  return (l.circuit .. '/' .. l.layout):lower()
end

---Le tracé est-il celui chargé dans le jeu ?
---@return boolean
function M.isInGame(s, l)
  local g=s and normalizedGame(s.inGame)
  return g~=nil and l~=nil and type(l.circuit)=='string'
    and g.circuit:lower()==l.circuit:lower() and g.layout:lower()==(l.layout or ''):lower()
end

---Statut d'un tracé pour la bibliothèque : 'none' (pas de ligne), 'unknown' (pas encore analysé) ou le
---dernier résultat du diagnostic s'il concerne encore le même fichier (même taille).
---@return {kind:string, problems:integer?, offset:boolean?}
function M.statusOf(s, l)
  if not l.hasLine then
    return { kind = 'none' }
  end
  local st = s.status[M.key(l)]
  if st and st.size == l.files.fast_lane.size then
    if st.unreadable then
      return { kind = 'unreadable' }
    end
    if st.offset then
      return { kind = 'offset', problems = st.problems }
    end
    return { kind = (st.problems or 0) == 0 and 'ok' or 'warn', problems = st.problems }
  end
  return { kind = 'unknown' }
end

---Charge le cache des statuts (fichier absent ou illisible : cache vide).
function M.loadStatus(s)
  s.status = {}
  if not s.settingsDir then
    return
  end
  local text = platform.readFile(paths.join(s.settingsDir, M.STATUS_FILE))
  local data = text and json.decode(text)
  if type(data) == 'table' and type(data.layouts) == 'table' then
    for k, v in pairs(data.layouts) do
      if type(k) == 'string' and type(v) == 'table' and type(v.size) == 'number' then
        s.status[k] = {
          size = v.size,
          problems = tonumber(v.problems),
          offset = v.offset == true,
          unreadable = v.unreadable == true,
          date = tonumber(v.date) or 0,
        }
      end
    end
  end
end

---Enregistre le statut d'un tracé après diagnostic (non bloquant).
function M.recordStatus(s, l, status)
  s.statusRevision=(s.statusRevision or 0)+1
  status.size = l.files.fast_lane.size
  status.date = platform.now()
  s.status[M.key(l)] = status
  if not s.settingsDir then
    return
  end
  -- Cache borné : les plus anciens sont retirés.
  local keys = {}
  for k in pairs(s.status) do
    keys[#keys + 1] = k
  end
  if #keys > M.STATUS_MAX then
    table.sort(keys, function(a, b)
      return (s.status[a].date or 0) < (s.status[b].date or 0)
    end)
    for i = 1, #keys - M.STATUS_MAX do
      s.status[keys[i]] = nil
    end
  end
  if not platform.dirExists(s.settingsDir) then
    platform.createDir(s.settingsDir)
  end
  atomic.write(s.settingsDir, paths.join(s.settingsDir, M.STATUS_FILE), json.encode({ layouts = s.status }))
end

---@class session.Imported
---@field layout scan.Layout
---@field loaded scan.Loaded
---@field backup backup.State?
---@field backupError backup.Error?
---@field events backup.Event[]
---@field readOnly boolean        -- en ligne, écriture non validée (T-01) ou édition bloquée (R8)
---@field readOnlyReason string?  -- 'online' | 'selftest' | 'blocked' | 'hints'

---Import d'un tracé en tâche de fond : sauvegarde de l'origine (§6, sauf en ligne), puis chargement (§7).
---@param s session.State
---@param layout scan.Layout
---@param game table?   -- éléments du jeu (track_scan.load)
---@return jobs.Job
function M.import(s, layout, game)
  s.importJob = jobs.start('import', function(job)
    local r = { layout = layout, events = {}, readOnly = true }
    if s.online then
      r.readOnlyReason = 'online'
    elseif not s.canWrite() then
      r.readOnlyReason = 'selftest'
    else
      r.readOnly = false
      job:report(0.1, 'import.step.backup')
      local st, e = backup.open(layout.dir)
      if st then require('src/core/layout_versions').attach(st,layout) end
      r.backup, r.backupError = st, e
      r.events = st and st.events or {}
      if not st then
        r.readOnly, r.readOnlyReason = true, 'blocked'
        require('src/core/log').warn('backup', { code = e and e.code, message = e and e.message })
      end
    end
    job:report(0.5, 'import.step.load')
    r.loaded = scan.load(layout, game)
    -- Ligne d'origine sauvegardée, si le fichier en jeu en diffère (référence de D21).
    if r.backup and r.loaded.fast then
      r.loaded.pristineFast = backup.pristineFast(r.backup)
    end
    if r.loaded.hintsError and not r.readOnly then
      r.readOnly, r.readOnlyReason = true, 'hints'
    end
    job:report(1, 'import.step.done')
    s.current = r
    return r
  end)
  return s.importJob
end

---Abandonne le tracé en cours (aucune écriture).
function M.close(s)
  s.current = nil
  s.importJob = nil
end

return M
