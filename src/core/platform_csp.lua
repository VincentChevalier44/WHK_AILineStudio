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
      local list = call('io.scanDir', io.scanDir, p, '*')
      if type(list) ~= 'table' then
        return nil, 'lecture du dossier impossible'
      end
      local out = {}
      for _, n in ipairs(list) do
        if n ~= '.' and n ~= '..' then
          out[#out + 1] = n
        end
      end
      return out
    end,
    -- io.getAttributes renvoie une table avec `exists` : un fichier absent n'a pas d'attributs (revue J3).
    attributes = function(p)
      local a = has(io, 'getAttributes') and call('io.getAttributes', io.getAttributes, p)
      if type(a) ~= 'table' or a.exists == false then
        return nil
      end
      return {
        size = tonumber(a.fileSize) or 0,
        mtime = tonumber(a.lastWriteTime) or 0,
        isDirectory = a.isDirectory == true,
        isLink = a.isReparsePoint == true,
        readOnly = a.isReadOnly == true,
      }
    end,
    -- Point d'analyse : lien symbolique ou jonction. Les fichiers OneDrive « à la demande » portent aussi cet
    -- attribut : la garde ne l'applique qu'aux dossiers des tracés (paths.checkInside), pas aux réglages.
    isLink = function(p)
      local a = has(io, 'getAttributes') and call('io.getAttributes', io.getAttributes, p)
      return type(a) == 'table' and a.exists ~= false and a.isReparsePoint == true
    end,
    fileSize = function(p)
      local a = has(io, 'getAttributes') and call('io.getAttributes', io.getAttributes, p)
      if type(a) ~= 'table' or a.exists == false or a.isDirectory then
        return nil
      end
      return tonumber(a.fileSize)
    end,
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
  }
end

---Le stockage de l'app est-il disponible (io complet) ?
---@return boolean
function M.available()
  return has(io, 'available') and io.available() == true
end

return M
