-- Lecture d'informations du jeu (CSP), toujours protégée : une API absente ou en échec donne « inconnu » (nil),
-- jamais une valeur inventée. Les éléments dépendant de V-05/V-08 ne servent qu'une fois validés par l'Auto-test.
local M = {}

-- Appel protégé, sans contrôle de type : CSP expose certaines API en tables appelables (__call), comme
-- ac.getCar (voir src/game/sim.lua) ; pcall couvre un objet non appelable.
local function try(f, ...)
  if f == nil then
    return nil
  end
  local ok, a = pcall(f, ...)
  if ok then
    return a
  end
  return nil
end

---Dossier connu de CSP, toujours en chemin absolu. Le SDK annonce un chemin complet ; si un chemin relatif
---revenait (relatif à la racine d'AC, comme io.*), il est complété par la racine : le noyau refuse les chemins
---relatifs (paths.normalize), ce qui viderait l'inventaire des circuits sans autre signe.
---@param id any
---@return string?
function M.folder(id)
  local d = try(ac.getFolder, id)
  if type(d) ~= 'string' or d == '' then
    return nil
  end
  if d:match('^%a:[\\/]') then
    return d
  end
  local root = try(ac.getFolder, ac.FolderID.Root)
  if type(root) ~= 'string' or not root:match('^%a:[\\/]') then
    return nil
  end
  return root:gsub('[\\/]+$', '') .. '\\' .. d:gsub('^[\\/%.]+', '')
end

---Dossier content/tracks.
---@return string?
function M.tracksDir()
  return M.folder(ac.FolderID.ContentTracks)
end

---Dossier des réglages de l'app : Documents/Assetto Corsa/cfg/apps/whk_ailinestudio.
---@return string?
function M.settingsDir()
  local d = M.folder(ac.FolderID.Cfg)
  if type(d) ~= 'string' or d == '' then
    return nil
  end
  return d .. '\\apps\\whk_ailinestudio'
end

---Dossier Documents/Assetto Corsa (parent de cfg) : marqueurs de la suite (src/core/spotter_markers.lua).
---@return string?
function M.documentsDir()
  if ac.FolderID.ACDocuments ~= nil then
    local docs = M.folder(ac.FolderID.ACDocuments)
    if type(docs) == 'string' and docs ~= '' then
      return (docs:gsub('[\\/]+$', ''))
    end
  end
  local d = M.folder(ac.FolderID.Cfg)
  if type(d) ~= 'string' or not d:lower():match('[\\/]cfg[\\/]?$') then
    return nil
  end
  return (d:gsub('[\\/]cfg[\\/]?$', ''))
end

---Fichier des commandes d'Assetto Corsa (Documents/Assetto Corsa/cfg/controls.ini), lu pour les conflits de
---raccourcis (§15.6).
---@return string?
function M.controlsPath()
  local d = M.folder(ac.FolderID.Cfg)
  if type(d) ~= 'string' or d == '' then
    return nil
  end
  return d .. '\\controls.ini'
end

---Dossier apps/lua de l'installation (détection des autres apps WHK Racing, raccourcis déclarés).
---@return string?
function M.appsDir()
  local d = M.folder(ac.FolderID.Root)
  if type(d) ~= 'string' or d == '' then
    return nil
  end
  return d .. '\\apps\\lua'
end

---Environnement des auto-tests : version de CSP (les résultats sont à refaire après une mise à jour).
---@return string
function M.env()
  local code = try(ac.getPatchVersionCode) or try(ac.getPatchVersion)
  return 'csp-' .. tostring(code or 'inconnu')
end

local function offlineConfirmed()
  return require('src/game/sim').offline(ac.getSim())
end

---Session en ligne ou inconnue, lecture seule.
---@return boolean
function M.online()
  return try(offlineConfirmed)~=true
end

---Circuit et tracé chargés dans le jeu.
---@return {circuit:string, layout:string}?
function M.inGame()
  local id = try(ac.getTrackID)
  if type(id) ~= 'string' or id == '' then
    return nil
  end
  local layout = try(ac.getTrackLayout)
  return { circuit = id, layout = type(layout) == 'string' and layout or '' }
end

---Positions des nœuds dont le nom suit le motif (ex. 'AC_PIT_?'), ou nil si inconnu (V-05).
---@param pattern string
---@return table[]?
function M.nodes(pattern)
  -- ac.findNodes, :size(), :at(), :getWorldTransformationRaw() existent dans le SDK installé ; leur comportement
  -- sur les nœuds AC_* reste à confirmer en jeu (V-05) : tout le corps est protégé.
  local ok, out = pcall(function()
    local refs = ac.findNodes(pattern)
    local n = refs and refs:size() or 0
    local list = {}
    for i = 1, n do
      -- Position monde : ligne « position » de la matrice de transformation monde du nœud.
      local m = refs:at(i):getWorldTransformationRaw()
      local p = m and m.position
      if p then
        list[#list + 1] = { x = p.x, y = p.y, z = p.z }
      end
    end
    return list
  end)
  if ok and type(out) == 'table' and #out > 0 then
    return out
  end
  return nil
end

---Éléments du jeu pour le tracé chargé (track_scan.load) : nœuds des stands et de la grille (V-05), limite de
---vitesse des stands (V-08, lue dans la simulation ; sinon la valeur par défaut, affichée comme telle).
---@return table
function M.game()
  local limit,forced = require('src/game/sim').pitsSpeedLimit()
  return {
    pits = M.nodes('AC_PIT_?'),
    starts = M.nodes('AC_START_?'),
    -- V-08 : ac.getSim().pitsSpeedLimit (km/h ; 80 par défaut, modifiable par le serveur).
    pitSpeedKmh = limit,
    pitSpeedKnown = limit ~= nil,
    pitLimiterForced = forced,
  }
end

return M
