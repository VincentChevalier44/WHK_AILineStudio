-- Copies destinées à physics.setAISpline, utilisées aussi par les deux tests d'installation.
local atomic = require('src/core/atomic')
local backup = require('src/core/backup')
local paths = require('src/core/paths')
local platform = require('src/core/platform')

local M = {}

-- CSP conserve les trajectoires déjà chargées par chemin. Deux contenus distincts
-- ne doivent jamais réutiliser le même nom lors de deux essais dans la session.
local function testName(data, ext)
  return 'whk_' .. platform.sha256(data):sub(1, 24) .. ext
end

local function testFile(layoutDir, path, data)
  paths.assertInside(layoutDir, path)
  if platform.exists(path) then
    -- Même essai : réutiliser les octets déjà validés. Préserver une modification externe.
    if platform.fileSize(path) == #data and platform.readFile(path) == data then return true end
    return false, 'autotest.changed'
  end
  return atomic.write(layoutDir, path, data, function(back)
    return back == data, 'contenu relu différent'
  end)
end

-- Ne retirer que nos copies d'essai remplaçables et inchangées. Les copies d'origine
-- et les versions utilisateur sont conservées dans d'autres répertoires.
local function prune(layoutDir, dir, fast, config)
  for _, name in ipairs(platform.listDir(dir) or {}) do
    local id, ext = name:match('^whk_([0-9a-f]+)(%.[a-z]+)$')
    if id and #id == 24 and (ext == '.ai' or ext == '.ini') and name ~= fast and name ~= config then
      local path = paths.join(dir, name)
      local attr = paths.checkInside(layoutDir, path) and platform.attributes(path)
      if attr and not attr.isDirectory and not attr.isLink and not attr.readOnly and attr.size
          and attr.size <= require('src/core/track_scan').MAX_AI_BYTES then
        local data = platform.readFile(path)
        if data and name == testName(data, ext) and paths.checkInside(layoutDir, path) then
          platform.deleteFile(path)
        end
        platform.yield()
      end
    end
  end
end

function M.write(layoutDir, subdir, data, hdata)
  local parent = paths.join(layoutDir, 'ai', backup.DIR)
  local dir = paths.join(parent, subdir)
  paths.assertInside(layoutDir, dir)
  for _, d in ipairs({ parent, dir }) do
    if not platform.dirExists(d) then
      local ok, ce = platform.createDir(d)
      if not ok then
        return nil, { key = 'ontrack.test.err', params = { message = tostring(ce) } }
      end
    end
  end
  local fast = testName(data, '.ai')
  local config = hdata and testName(hdata, '.ini')
  local fastPath, hintsPath = paths.join(dir, fast), config and paths.join(dir, config)
  local ok, err = testFile(layoutDir, fastPath, data)
  if ok and hdata then ok, err = testFile(layoutDir, hintsPath, hdata) end
  if not ok then
    if err == 'autotest.changed' then return nil, { key = err } end
    return nil, { key = 'ontrack.test.err', params = { message = tostring(err) } }
  end
  prune(layoutDir, dir, fast, config)
  return { fast=fastPath, hints=hintsPath, layoutDir=layoutDir }
end

return M
