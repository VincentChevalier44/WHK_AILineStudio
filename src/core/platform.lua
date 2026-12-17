-- Accès au système (fichiers, horloge, empreintes) isolé derrière une interface unique (PDR §4).
-- Le noyau n'appelle que ces fonctions. Implémentations :
--   * par défaut : Lua/LuaJIT standard (lecture io.open), pour les tests hors jeu ;
--   * src/core/platform_csp.lua : API de Custom Shaders Patch, installée au démarrage de l'app ;
--   * tests/mockfs.lua : système de fichiers en mémoire, avec pannes simulées.
-- Toute fonction non fournie par l'implémentation active échoue proprement (nil, message), jamais en silence.
local M = {}

---@class platform.Attr
---@field size integer
---@field mtime integer       -- dernière écriture, secondes depuis l'époque
---@field isDirectory boolean
---@field isLink boolean      -- point d'analyse (lien symbolique, jonction)
---@field readOnly boolean

---@class platform.Impl
---@field readFile fun(path:string):(string?, string?)
---@field openRead fun(path:string):(platform.Reader?, string?)  -- lecture par morceaux (gros fichiers, .kn5)
---@field writeFile fun(path:string, data:string):(boolean, string?)
---@field exists fun(path:string):boolean
---@field dirExists fun(path:string):boolean
---@field createDir fun(path:string):(boolean, string?)
---@field copyFile fun(src:string, dst:string, failIfExists:boolean):(boolean, string?)
---@field replaceFile fun(dst:string, src:string):(boolean, string?)
---@field moveFile fun(src:string, dst:string, replace:boolean?):(boolean, string?)  -- renommage (même volume)
---@field deleteFile fun(path:string):(boolean, string?)
---@field deleteDir fun(path:string):(boolean, string?)        -- dossier vide seulement
---@field listDir fun(path:string):(string[]?, string?)   -- noms (fichiers et dossiers)
---@field isLink fun(path:string):boolean
---@field fileSize fun(path:string):integer?
---@field attributes fun(path:string):platform.Attr?          -- nil si absent
---@field now fun():integer                                   -- secondes depuis l'époque
---@field yield fun()                                     -- point de reprise d'une tâche longue (sans effet hors jeu)
---@field sha256 fun(data:string):string?                     -- hexadécimal minuscule, ou nil si indisponible
---@field httpGet fun(url:string, headers:table<string,string>?, cb:platform.HttpCallback):(boolean, string?)
---@field zipList fun(data:string):(string[]?, string?)          -- noms des entrées d'un zip (données en mémoire)
---@field zipRead fun(data:string, entry:string):(string?, string?) -- contenu d'une entrée d'un zip en mémoire
---@field pauseWatching fun(paused:boolean):(boolean, string?)  -- rechargement en direct des fichiers de l'app
---@field restartApp fun():(boolean, string?)
---@field openURL fun(url:string):(boolean, string?)
---@field setClipboard fun(text:string):(boolean, string?)
---@field showInExplorer fun(path:string):(boolean, string?)  -- montre un fichier dans l'Explorateur

---@class platform.Reader
---@field size integer
---@field read fun(n:integer):string?   -- au plus n octets à partir de la position courante
---@field seek fun(pos:integer)          -- position absolue, en octets depuis le début
---@field close fun()

-- Réponse d'une requête : err (nil si la requête a abouti), statut HTTP, corps. Appelé une seule fois.
---@alias platform.HttpCallback fun(err:string?, status:integer?, body:string?)

local function unavailable(name)
  return function()
    return nil, 'platform.' .. name .. ' : non disponible dans cet environnement'
  end
end

-- Requête asynchrone indisponible : le rappel reçoit l'erreur tout de suite (jamais une attente sans fin), et la
-- fonction renvoie aussi false. Contrat de httpGet : le rappel est appelé exactement une fois, éventuellement avant
-- le retour de la fonction ; l'appelant met donc son état à jour avant l'appel.
local function httpUnavailable(_, _, cb)
  local msg = 'platform.httpGet : non disponible dans cet environnement'
  if type(cb) == 'function' then
    pcall(cb, msg, nil, nil)
  end
  return false, msg
end

---Implémentation par défaut : lecture seule par io.open, rien d'autre.
---@type platform.Impl
local default = {
  readFile = function(path)
    local f, e = io.open(path, 'rb')
    if not f then
      return nil, e
    end
    local data = f:read('*a')
    f:close()
    return data
  end,
  -- io.open en lecture et seek existent aussi dans le Lua de CSP (utilisés en jeu par AdvancedIA et
  -- SpotterEngineer) : la même implémentation sert hors jeu et en jeu.
  openRead = function(path)
    local f, e = io.open(path, 'rb')
    if not f then
      return nil, e
    end
    local size = f:seek('end')
    f:seek('set', 0)
    return {
      size = size,
      read = function(n)
        return f:read(n)
      end,
      seek = function(pos)
        f:seek('set', pos)
      end,
      close = function()
        f:close()
      end,
    }
  end,
  writeFile = unavailable('writeFile'),
  exists = function(path)
    local f = io.open(path, 'rb')
    if f then
      f:close()
      return true
    end
    return false
  end,
  dirExists = function()
    return false
  end,
  createDir = unavailable('createDir'),
  copyFile = unavailable('copyFile'),
  replaceFile = unavailable('replaceFile'),
  moveFile = unavailable('moveFile'),
  deleteFile = unavailable('deleteFile'),
  deleteDir = unavailable('deleteDir'),
  listDir = unavailable('listDir'),
  isLink = function()
    return false
  end,
  fileSize = function(path)
    local f = io.open(path, 'rb')
    if not f then
      return nil
    end
    local n = f:seek('end')
    f:close()
    return n
  end,
  -- Hors jeu, la date de modification n'est pas connue : mtime = 0 force le recalcul des empreintes.
  attributes = function(path)
    local f = io.open(path, 'rb')
    if not f then
      return nil
    end
    local n = f:seek('end')
    f:close()
    return { size = n, mtime = 0, isDirectory = false, isLink = false, readOnly = false }
  end,
  now = function()
    return os.time()
  end,
  sha256 = function(data)
    return require('src/core/sha256').hex(data)
  end,
  yield = function() end,
  -- Hors jeu : ni réseau, ni zip, ni redémarrage, ni navigateur, ni presse-papiers.
  httpGet = httpUnavailable,
  zipList = unavailable('zipList'),
  zipRead = unavailable('zipRead'),
  pauseWatching = unavailable('pauseWatching'),
  restartApp = unavailable('restartApp'),
  openURL = unavailable('openURL'),
  setClipboard = unavailable('setClipboard'),
  showInExplorer = unavailable('showInExplorer'),
}

local impl = default

---Installe une implémentation (les champs absents reprennent ceux par défaut).
---@param t platform.Impl
function M.set(t)
  impl = setmetatable(t, { __index = default })
end

---Revient à l'implémentation par défaut.
function M.reset()
  impl = default
end

local NAMES = {
  'readFile',
  'openRead',
  'writeFile',
  'exists',
  'dirExists',
  'createDir',
  'copyFile',
  'replaceFile',
  'moveFile',
  'deleteFile',
  'deleteDir',
  'listDir',
  'isLink',
  'fileSize',
  'attributes',
  'now',
  'sha256',
  'yield',
  'httpGet',
  'zipList',
  'zipRead',
  'pauseWatching',
  'restartApp',
  'openURL',
  'setClipboard',
  'showInExplorer',
}
for _, name in ipairs(NAMES) do
  M[name] = function(...)
    return impl[name](...)
  end
end

return M
