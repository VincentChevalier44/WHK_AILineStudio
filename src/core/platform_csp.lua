-- Implémentation de la plateforme dans le jeu (Custom Shaders Patch). Seul fichier de src/core/ qui appelle CSP.
-- Chaque primitive renvoie (ok, message) comme la plateforme par défaut ; une API absente de la version de CSP
-- donne une erreur « non disponible » au lieu d'une exception.
local jobs = require('src/core/jobs')

local M = {}

local function has(t, k)
  return type(t) == 'table' and type(t[k]) == 'function'
end

local function call(name, f, ...)
  local ok, a, b = pcall(f, ...)
  if not ok then
    return nil, name .. ' : ' .. tostring(a)
  end
  return a, b
end

-- Débit du SHA-256 natif inconnu (à mesurer, J8) : repli sur l'implémentation Lua si absent.
local function sha256(data)
  if has(ac, 'checksumSHA256') then
    local ok, h = pcall(ac.checksumSHA256, data)
    if ok and type(h) == 'string' and #h == 64 then
      return h:lower()
    end
  end
  return require('src/core/sha256').hex(data)
end

-- Réseau (PDR §15.8, §18) : HTTPS seulement, en-têtes fournis par le noyau (jamais d'identifiant). web.get de CSP
-- (lua-sdk ac_apps/lib.lua l. 8018) : rappel (err, response{status, headers, body}) ; deux requêtes au plus en même
-- temps, le noyau les enchaîne. Le rappel de l'appelant est appelé exactement une fois, protégé par pcall.
local function httpGet(url, headers, cb)
  local done = false
  local function finish(err, status, body)
    if done then
      return
    end
    done = true
    if type(cb) == 'function' then
      pcall(cb, err, status, body)
    end
  end
  if type(url) ~= 'string' or url:sub(1, 8) ~= 'https://' then
    finish('adresse refusée (HTTPS seulement)')
    return false, 'adresse refusée'
  end
  if not has(web, 'get') then
    finish('web.get : non disponible')
    return false, 'non disponible'
  end
  local ok, e = pcall(web.get, url, headers or {}, function(err, response)
    if err ~= nil and err ~= '' then
      finish(tostring(err))
    elseif type(response) ~= 'table' then
      finish('réponse vide')
    else
      local body = response.body
      finish(nil, tonumber(response.status), type(body) == 'string' and body or nil)
    end
  end)
  if not ok then
    finish('web.get : ' .. tostring(e))
    return false, tostring(e)
  end
  return true
end

-- Zip en mémoire : io.scanZip (l. 4454) et io.loadFromZip (l. 4436) acceptent les données du zip au lieu d'un nom
-- de fichier (usage de SpotterEngineer, src/remote.lua). io.extractFromZipAsync n'est pas utilisé : chaque entrée
-- est lue puis écrite par le noyau, qui vérifie chaque chemin (paths.assertInside).
local function zipList(data)
  if not has(io, 'scanZip') then
    return nil, 'io.scanZip : non disponible'
  end
  local list, e = call('io.scanZip', io.scanZip, data)
  if type(list) ~= 'table' then
    return nil, e or 'zip illisible'
  end
  local out = {}
  for _, name in ipairs(list) do
    if type(name) == 'string' then
      out[#out + 1] = name
    end
  end
  return out
end

local function zipRead(data, entry)
  if not has(io, 'loadFromZip') then
    return nil, 'io.loadFromZip : non disponible'
  end
  local text, e = call('io.loadFromZip', io.loadFromZip, data, entry)
  if type(text) ~= 'string' then
    return nil, e or ('entrée illisible : ' .. tostring(entry))
  end
  return text
end

-- Attributs d'un fichier (io.getAttributes) : table ou structure FFI selon la version de CSP ; champ lu sous pcall.
local function attrsOf(p)
  if not has(io, 'getAttributes') then
    return nil
  end
  local a = call('io.getAttributes', io.getAttributes, p)
  local t = type(a)
  if t ~= 'table' and t ~= 'cdata' and t ~= 'userdata' then
    return nil
  end
  return a
end
local function field(a, k)
  local ok, v = pcall(function()
    return a[k]
  end)
  return ok and v or nil
end
M.attrsOf, M.field = attrsOf, field

-- Liste d'un dossier : forme à rappel d'io.scanDir d'abord (celle des autres apps installées), forme « liste »
-- ensuite. Premier essai en jeu (17/12/2026) : inventaire vide, d'où les deux formes.
local function scanNames(p)
  local out = {}
  local okCb = has(io, 'scanDir')
    and pcall(io.scanDir, p, '*', function(name)
      if type(name) == 'string' and name ~= '.' and name ~= '..' then
        out[#out + 1] = name
      end
      return nil
    end)
  if okCb and #out > 0 then
    return out, 'rappel'
  end
  local list = has(io, 'scanDir') and call('io.scanDir', io.scanDir, p, '*')
  if type(list) == 'table' then
    local r = {}
    for _, n in ipairs(list) do
      if type(n) == 'string' and n ~= '.' and n ~= '..' then
        r[#r + 1] = n
      end
    end
    return r, 'liste'
  end
  if okCb then
    return out, 'rappel'
  end
  return nil, 'lecture du dossier impossible'
end

-- Existence : io.fileExists / io.dirExists, qui répondent par un booléen. Essai en jeu (17/12/2026) : les
-- attributs d'un fichier absent ne portaient pas exists = false ; un ideal_line.ai absent passait pour présent et
-- illisible, ce qui bloquait la sauvegarde de l'origine (R8). Les attributs ne servent plus qu'à la taille, la
-- date et les drapeaux d'un chemin dont l'existence est établie.
local function fileThere(p)
  return has(io, 'fileExists') and io.fileExists(p) == true
end
local function dirThere(p)
  return has(io, 'dirExists') and io.dirExists(p) == true
end

local function sizeOf(p)
  if not fileThere(p) then
    return nil
  end
  local a = attrsOf(p)
  if a then
    local s = tonumber(field(a, 'fileSize'))
    if s and s >= 0 then
      return s
    end
  end
  -- Repli : io.fileSize (−1 en cas d'erreur).
  if has(io, 'fileSize') then
    local s = tonumber((call('io.fileSize', io.fileSize, p)))
    if s and s >= 0 then
      return s
    end
  end
  return nil
end

---Relevé des primitives d'E/S de CSP sur un dossier (journal du démarrage : diagnostic du premier essai en jeu).
---@param dir string?
---@return table
function M.selfCheck(dir)
  local r = {
    patch = (has(ac, 'getPatchVersion') and tostring((call('ac.getPatchVersion', ac.getPatchVersion)))) or 'absent',
    getAttributes = has(io, 'getAttributes'),
    fileSize = has(io, 'fileSize'),
    scanDir = has(io, 'scanDir'),
  }
  if type(dir) == 'string' then
    r.dirExists = io.dirExists(dir) == true
    local names, how = scanNames(dir)
    r.entries, r.scan = names and #names or -1, how
    local a = has(io, 'getAttributes') and call('io.getAttributes', io.getAttributes, dir)
    r.attrType = type(a)
    r.attrIsDir = a ~= nil and tostring(field(a, 'isDirectory')) or 'nil'
    -- Attributs d'un chemin absent : ce que CSP renvoie (exists, taille).
    local m = has(io, 'getAttributes') and call('io.getAttributes', io.getAttributes, dir .. '\\whk-absent.none')
    r.missingType = type(m)
    r.missingExists = m ~= nil and tostring(field(m, 'exists')) or 'nil'
    r.missingSize = m ~= nil and tostring(field(m, 'fileSize')) or 'nil'
  end
  return r
end

-- Fonction de CSP protégée : absente -> « non disponible », erreur -> message ; jamais d'exception.
local function guarded(lib, name, ...)
  local t = lib == 'ac' and ac or lib == 'os' and os or nil
  if not has(t, name) then
    return false, lib .. '.' .. name .. ' : non disponible'
  end
  local ok, e = pcall(t[name], ...)
  if not ok then
    return false, lib .. '.' .. name .. ' : ' .. tostring(e)
  end
  return true
end

---Table d'implémentation pour platform.set().
---@return table
function M.impl()
  return {
    readFile = function(p)
      if not io.fileExists(p) then
        return nil, 'fichier absent'
      end
      local data = io.load(p)
      if data == nil then
        return nil, 'lecture impossible'
      end
      return data
    end,
    writeFile = function(p, data)
      local ok = call('io.save', io.save, p, data, false)
      if not ok then
        return false, 'écriture impossible'
      end
      return true
    end,
    exists = function(p)
      return io.exists(p) == true
    end,
    dirExists = function(p)
      return io.dirExists(p) == true
    end,
    createDir = function(p)
      if io.dirExists(p) then
        return true
      end
      local ok = call('io.createDir', io.createDir, p)
      return ok == true or io.dirExists(p), 'création du dossier impossible'
    end,
    copyFile = function(src, dst, failIfExists)
      local ok = call('io.copyFile', io.copyFile, src, dst, failIfExists ~= false)
      return ok == true, ok and nil or 'copie impossible'
    end,
    replaceFile = function()
      -- Jamais utilisé : io.replaceFile laisse un .bak qui peut appartenir à un autre outil (revue J2).
      return false, 'non utilisé'
    end,
    moveFile = function(src, dst, replace)
      local ok = call('io.move', io.move, src, dst, replace == true)
      return ok == true, ok and nil or 'renommage impossible (fichier verrouillé ou en lecture seule ?)'
    end,
    deleteFile = function(p)
      local ok = call('io.deleteFile', io.deleteFile, p)
      return ok == true, ok and nil or 'suppression impossible'
    end,
    deleteDir = function(p)
      if not has(io, 'deleteDir') then
        return false, 'non disponible'
      end
      local ok = call('io.deleteDir', io.deleteDir, p)
      return ok == true, ok and nil or 'dossier non vide ou verrouillé'
    end,
    listDir = function(p)
      if not io.dirExists(p) then
        return nil, 'dossier absent'
      end
      local names, e = scanNames(p)
      if not names then
        return nil, e
      end
      return names
    end,
    -- Chemin absent : nil (existence par io.fileExists / io.dirExists, voir fileThere).
    attributes = function(p)
      local isDir = dirThere(p)
      if not isDir and not fileThere(p) then
        return nil
      end
      local a = attrsOf(p)
      return {
        size = isDir and 0 or (sizeOf(p) or 0),
        mtime = a and tonumber(field(a, 'lastWriteTime')) or 0,
        isDirectory = isDir,
        isLink = a ~= nil and field(a, 'isReparsePoint') == true,
        readOnly = a ~= nil and field(a, 'isReadOnly') == true,
      }
    end,
    -- Point d'analyse : lien symbolique ou jonction. Les fichiers OneDrive « à la demande » portent aussi cet
    -- attribut : la garde ne l'applique qu'aux dossiers des tracés (paths.checkInside), pas aux réglages.
    isLink = function(p)
      if not dirThere(p) and not fileThere(p) then
        return false
      end
      local a = attrsOf(p)
      return a ~= nil and field(a, 'isReparsePoint') == true
    end,
    fileSize = sizeOf,
    now = function()
      return os.time()
    end,
    sha256 = sha256,
    -- Ne rend la main que depuis une tâche de src/core/jobs : jamais une coroutine de CSP ou d'un autre module.
    yield = function()
      if jobs.inJob() then
        coroutine.yield()
      end
    end,
    httpGet = httpGet,
    zipList = zipList,
    zipRead = zipRead,
    -- ac.pauseFilesWatching (l. 15578) : CSP recharge l'app quand ses fichiers changent ; la copie d'une mise à
    -- jour la suspend (rétablie seule par CSP au bout de quelques secondes, ou par pauseWatching(false)).
    pauseWatching = function(paused)
      return guarded('ac', 'pauseFilesWatching', paused == true)
    end,
    -- ac.restartApp (l. 16244) : rechargement de l'app à l'image suivante, sur action de l'utilisateur seulement.
    restartApp = function()
      return guarded('ac', 'restartApp')
    end,
    -- os.openURL (l. 4669) : navigateur du système, HTTPS seulement.
    openURL = function(url)
      if type(url) ~= 'string' or url:sub(1, 8) ~= 'https://' then
        return false, 'adresse refusée (HTTPS seulement)'
      end
      return guarded('os', 'openURL', url)
    end,
    -- os.showInExplorer (l. 4641) : ouvre le dossier du fichier et le sélectionne (journal, §15.8).
    showInExplorer = function(path)
      if type(path) ~= 'string' or path == '' then
        return false, 'chemin attendu'
      end
      return guarded('os', 'showInExplorer', path)
    end,
    -- ac.setClipboardText (l. 4027 ; ui.setClipboardText, l. 14611, est déclaré obsolète par le SDK).
    setClipboard = function(text)
      if type(text) ~= 'string' then
        return false, 'texte attendu'
      end
      if not has(ac, 'setClipboardText') then
        return false, 'ac.setClipboardText : non disponible'
      end
      local ok, r = pcall(ac.setClipboardText, text)
      if not ok or r == false then
        return false, 'copie dans le presse-papiers impossible'
      end
      return true
    end,
  }
end

---Le stockage de l'app est-il disponible (io complet) ?
---@return boolean
function M.available()
  return has(io, 'available') and io.available() == true
end

return M
