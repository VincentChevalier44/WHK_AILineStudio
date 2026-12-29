-- Enregistrement « Nouveau circuit » (PDR §14.2, v1.2, décision de l'utilisateur du 18/12/2026) : copie
-- intégrale du circuit courant sous un nouveau nom, visible comme un circuit à part dans Content Manager et dans
-- le jeu, puis écriture des fichiers modifiés du tracé courant dans le tracé correspondant de la copie. Les
-- enregistrements suivants avec le même nom, depuis n'importe quel tracé du circuit d'origine, mettent à jour le
-- tracé correspondant de la copie. Le circuit d'origine n'est jamais modifié (sauf remise à l'origine demandée).
--
-- Exception à la règle d'écriture, décidée par l'utilisateur. Garde-fous :
--   * une seule cible : <tracks>\<circuit>_whk_<nom>\ (paths.checkInside sur le dossier des circuits) ;
--   * création seulement : copie avec échec si un fichier existe ; une cible existante sans le marqueur de l'app
--     (<copie>\whk_ailinestudio_circuit.json, même circuit source) fait tout refuser avant la première écriture ;
--   * échec en cours de copie : tout ce qui a été créé est retiré, dans l'ordre inverse ; marqueur écrit en dernier ;
--   * seuls les historiques privés et les fichiers temporaires sont exclus.
-- Noms affichés : le nom choisi remplace la partie commune des noms des tracés (« Donington Park 2026 GP » et
-- « Donington Park 2026 National » avec « Donington WHK » → « Donington WHK GP », « Donington WHK National »).
local paths = require('src/core/paths')
local platform = require('src/core/platform')
local json = require('src/core/json')
local backup = require('src/core/backup')
local guard = require('src/core/copy_guard')
local lc = require('src/core/layout_copy')
local pitBoxes = require('src/core/pit_boxes')
local app = require('src/core/app_info')

local M = {}

M.INFIX = '_whk_' -- entre l'identifiant du circuit d'origine et le nom choisi
M.ID_MAX = 64 -- caractères, identifiant complet du nouveau circuit
M.NAME_MAX = 40 -- caractères, nom choisi
M.MARKER = 'whk_ailinestudio_circuit.json'
M.MAX_FILES = 20000 -- fichiers copiés au plus
M.UI_NAME_MAX = 80 -- octets, nom affiché d'un tracé

---@class circuit_copy.Target
---@field id string            -- identifiant du nouveau circuit (nom du dossier)
---@field tracksDir string
---@field srcDir string        -- dossier du circuit d'origine
---@field dir string           -- <tracks>\<id>
---@field layoutDir string     -- tracé courant dans la copie
---@field name string          -- nom choisi (nettoyé)
---@field marker string

---Cible d'un nouveau circuit pour un nom choisi.
---@param layout {circuit:string, layout:string, dir:string}
---@param tracksDir string
---@param name string
---@return circuit_copy.Target? target
---@return table? err   -- { key, params }
function M.target(layout, tracksDir, name, naming)
  if not layout or not layout.circuit or not tracksDir then
    return nil, { key = 'save.circuit.err.source' }
  end
  local base = naming=='full' and '' or layout.circuit .. M.INFIX
  local room = M.ID_MAX - #base
  if room < 1 then
    return nil, { key = 'save.copy.err.long' }
  end
  local slug = lc.slug(name, math.min(room, M.NAME_MAX))
  if not slug then
    return nil, { key = 'save.copy.err.name' }
  end
  local id = base .. slug
  if id:lower()==layout.circuit:lower() then return nil,{key='save.copy.err.exists',params={id=id}} end
  if not paths.checkSegment(id) or not paths.checkSegment(layout.circuit) then
    return nil, { key = 'save.copy.err.name' }
  end
  local tracks = paths.normalize(tracksDir)
  local dir = paths.join(tracks, id)
  local layoutDir = layout.layout ~= '' and paths.join(dir, layout.layout) or dir
  if not dir or not layoutDir then
    return nil, { key = 'save.copy.err.name' }
  end
  return {
    id = id,
    tracksDir = tracks,
    srcDir = paths.join(tracks, layout.circuit),
    dir = dir,
    layoutDir = layoutDir,
    name = lc.cut((naming=='suffix' and ((layout.name or layout.circuit)..' – ') or '')..(name:gsub('[%c]', '')), 60),
    marker = paths.join(dir, M.MARKER),
  }
end

---État de la cible : 'new', 'ours' (copie de l'app de ce circuit), 'foreign' (refus).
---@param target circuit_copy.Target
---@param layout {circuit:string}
---@return 'new'|'ours'|'foreign'
function M.state(target, layout)
  if not (platform.dirExists(target.dir) or platform.exists(target.dir)) then
    return 'new'
  end
  local text = platform.readFile(target.marker)
  local m = text and json.decode(text)
  if type(m) == 'table' and m.app == app.NAME and m.source == layout.circuit and m.id == target.id then
    return 'ours'
  end
  return 'foreign'
end

-- Partie commune des noms (coupée à une fin de mot), sans espace ni tiret final.
local function commonPrefix(names)
  local p = names[1] or ''
  for k = 2, #names do
    local s = names[k]
    local i = 0
    while i < #p and i < #s and p:byte(i + 1) == s:byte(i + 1) do
      i = i + 1
    end
    p = p:sub(1, i)
  end
  if #names > 1 then
    -- Coupe au dernier séparateur si la partie commune s'arrête au milieu d'un mot.
    local whole = true
    for _, s in ipairs(names) do
      local nx = s:sub(#p + 1, #p + 1)
      if nx ~= '' and not nx:match('[%s%-–_]') and not p:match('[%s%-_]$') then
        whole = false
      end
    end
    if not whole then
      p = p:match('^(.*[%s%-_])') or ''
    end
  end
  return (p:gsub('[%s%-_]+$', ''))
end

---Noms affichés des tracés de la copie : le nom choisi remplace la partie commune des noms d'origine.
---@param names string[]   -- noms d'origine (ordre quelconque)
---@param chosen string
---@return table<string, string> map  -- nom d'origine → nouveau nom
function M.layoutNames(names, chosen)
  local out = {}
  local prefix = commonPrefix(names)
  for _, n in ipairs(names) do
    local rest
    if #names == 1 then
      rest = ''
    elseif prefix ~= '' then
      rest = n:sub(#prefix + 1):gsub('^[%s%-–_]+', '')
    else
      rest = n
    end
    local v = rest ~= '' and (chosen .. (prefix ~= '' and ' ' or ' – ') .. rest) or chosen
    out[n] = lc.cut(v, M.UI_NAME_MAX)
  end
  return out
end

-- Exclusions de la copie intégrale : versions de l'app dans chaque tracé, copies de l'app, fichiers temporaires.
local isAIAux=require('src/core/track_scan').isAIAux
local function skip(rel, name)
  local r = rel:lower()
  if isAIAux(rel,name) or name:lower():find('%.whk%.') then
    return true
  end
  return r:match('^ai\\' .. backup.DIR:lower() .. '$') ~= nil
    or r:match('\\ai\\' .. backup.DIR:lower() .. '$') ~= nil
    or name:lower() == M.MARKER
end

---Crée la copie intégrale (tout le circuit, noms affichés changés, marqueur). Rien n'est écrasé.
---@param layout {circuit:string}
---@param target circuit_copy.Target
---@param onProgress (fun(done:number, total:number))?   -- octets copiés
---@return boolean ok
---@return table? err
function M.create(layout, target, onProgress, grid, beforeMarker)
  -- Identifier les copies par leur marqueur, y compris les noms personnalisés.
  -- Un nom contenant _whk_ peut aussi appartenir à un véritable tracé.
  local excluded = {}
  for _, id in ipairs(platform.listDir(target.srcDir) or {}) do
    local folder = paths.join(target.srcDir, id)
    if folder and id:lower() ~= layout.layout:lower() and platform.dirExists(folder)
      and not platform.isLink(folder) then
      local marker = paths.join(folder, 'ai', backup.DIR, lc.MARKER)
      local raw = marker and platform.exists(marker) and platform.readFile(marker)
      local m = raw and json.decode(raw)
      if type(m) == 'table' and m.app == app.NAME and m.id == id and type(m.source) == 'string' then
        local lower = id:lower()
        excluded[lower], excluded['models_' .. lower .. '.ini'], excluded['ui\\' .. lower] = true, true, true
      end
    end
  end
  local tree, e = lc.listTree(target.srcDir, function(rel, name)
    return excluded[rel:lower()] or skip(rel, name)
  end, M.MAX_FILES)
  if not tree then
    return false, { key = 'save.copy.err.read', params = { message = tostring(e) } }
  end
  -- Noms des ui_track.json (ui\ui_track.json, ui\<tracé>\ui_track.json) : lus et renommés avant toute écriture.
  local uis, names = {}, {}
  for _, f in ipairs(tree.files) do
    local lf = f:lower()
    if lf == 'ui\\ui_track.json' or lf:match('^ui\\[^\\]+\\ui_track%.json$') then
      local text = platform.readFile(paths.join(target.srcDir, f))
      local n = text and json.trackName(text)
      if not n then
        return false, { key = 'save.copy.err.ui' }
      end
      uis[f] = { text = text, name = n }
      names[#names + 1] = n
    end
  end
  if #names == 0 then
    return false, { key = 'save.copy.err.ui' }
  end
  local map = M.layoutNames(names, target.name)
  local ops = { { mk = target.dir } }
  for _, d in ipairs(tree.dirs) do
    ops[#ops + 1] = { mk = paths.join(target.dir, d) }
  end
  local total = 0
  -- Preserve the implicit main model when changing the circuit identifier.
  if not platform.exists(paths.join(target.srcDir,'models.ini'))
      and platform.exists(paths.join(target.srcDir,layout.circuit..'.kn5'))
      and not (grid and grid.models:lower()=='models.ini') then
    ops[#ops+1]={write=paths.join(target.dir,'models.ini'),
      data='[MODEL_0]\r\nFILE='..layout.circuit..'.kn5\r\nPOSITION=0,0,0\r\nROTATION=0,0,0\r\n'}
  end
  for _, f in ipairs(tree.files) do
    local u = uis[f]
    -- The private models file is staged below, after the new model files.
    if not grid or f:lower() ~= grid.models:lower() then
      if u then
        local renamed = lc.renameUi(u.text, map[u.name])
        local selected=layout.layout~='' and 'ui\\'..layout.layout..'\\ui_track.json' or 'ui\\ui_track.json'
        if grid and f:lower()==selected:lower() then
          renamed=require('src/core/pit_boxes').withCount(renamed,grid.pitCount)
        end
        if not renamed then
          return false, { key = 'save.copy.err.ui' }
        end
        ops[#ops + 1] = { write = paths.join(target.dir, f), data = renamed }
      else
        local src = paths.join(target.srcDir, f)
        ops[#ops + 1] = { src = src, dst = paths.join(target.dir, f), size = platform.fileSize(src) or 0 }
        total = total + ops[#ops].size
      end
    end
  end
  if grid then
    for name,data in pairs(grid.files) do ops[#ops+1]={write=paths.join(target.dir,name),data=data} end
    ops[#ops+1]={write=paths.join(target.dir,grid.models),data=grid.ini}
  end
  ops[#ops + 1] = {
    write = target.marker,
    data = json.encode({
      app = app.NAME,
      appVersion = app.VERSION,
      source = layout.circuit,
      id = target.id,
      name = target.name,
      created = platform.now(),
    }),
  }
  local done = 0
  return lc.run(ops, function(p)
    if not paths.checkInside(target.tracksDir, p) then
      return false
    end
    local lp, r = p:lower(), target.dir:lower()
    return lp == r or lp:sub(1, #r + 1) == r .. '\\'
  end, function(_, op)
    if op.size and onProgress then
      done = done + op.size
      onProgress(done, total)
    end
  end,beforeMarker,target.layoutDir)
end

---@class circuit_copy.Result
---@field ok boolean
---@field created boolean?
---@field target circuit_copy.Target?
---@field written string[]?
---@field error {key:string, params:table?}?
---@field warn string?
---@field reset versions.WriteResult?
---@field pits table?          -- boxes ajoutés (pit_boxes.addToCopy), ou { err }

---@class circuit_copy.Opts
---@field name string?
---@field validate table<string,function>?
---@field resetSource backup.State?
---@field progress function?
---@field addPits boolean?

---Enregistrement en nouveau circuit : cible, copie intégrale si besoin, puis écriture des fichiers du tracé
---courant dans le tracé correspondant de la copie (versions de la copie : R1, R5, R6).
---@param layout {circuit:string, layout:string, dir:string}
---@param tracksDir string
---@param name string
---@param contents table<string, string|false>
---@param opts circuit_copy.Opts
---@return circuit_copy.Result
function M.save(layout, tracksDir, name, contents, opts)
  local target, te = M.target(layout, tracksDir, name, opts and opts.naming)
  if not target then
    return { ok = false, error = te }
  end
  opts=opts or {}
  local state = M.state(target, layout)
  if opts.expectedState and opts.expectedState~=state then
    return {ok=false,error={key='course.changed'},target=target}
  end
  if state == 'foreign' then
    return { ok = false, error = { key = 'save.copy.err.exists', params = { id = target.id } }, target = target }
  end
  if opts.grid and state~='new' then return {ok=false,error={key='grid.newName'}} end
  local res=guard.save(layout,target,true,state=='new',contents,opts,function(check)
    return M.create(layout,target,opts.progress,opts.grid,check)
  end)
  if not res.ok then return res end
  -- Boxes manquants (PDR §14.3) : seulement dans la copie, fichiers créés par l'app. Un échec n'annule pas
  -- l'enregistrement : il est signalé.
  local pits
  if opts.addPits then
    local ui = layout.layout ~= '' and paths.join(target.dir, 'ui', layout.layout, 'ui_track.json')
      or paths.join(target.dir, 'ui', 'ui_track.json')
    local pr, pe = pitBoxes.addToCopy({
      copyDir = target.dir,
      circuit = target.id,
      layout = layout.layout,
      layoutDir = target.layoutDir,
      acRoot = paths.dirname(target.tracksDir) and paths.dirname(paths.dirname(target.tracksDir)),
      uiFile = ui,
      allowed = function(p)
        local lp, r = p:lower(), target.dir:lower()
        return paths.checkInside(target.tracksDir, p) and lp:sub(1, #r + 1) == r .. '\\'
      end,
    })
    pits = pr or { err = pe }
  end
  res.pits=pits
  return res
end

return M
