-- Faux « io » de CSP au-dessus du vrai disque (Windows), pour les tests de bout en bout de platform_csp :
-- attributs en structure FFI (cdata) et valeurs de retour booléennes, comme CSP 0.3.2-preview2 (essais en jeu
-- du 17/12/2026). N'écrit que dans le dossier que le test lui donne (tests/tmp).
local ffi = require('ffi')
pcall(
  ffi.cdef,
  [[typedef struct { bool exists; bool isDirectory; int64_t fileSize; int64_t lastWriteTime;
  bool isReparsePoint; bool isReadOnly; } whk_fake_attrs;]]
)

local M = {}

local realIo, realOs = io, os
local function q(p)
  assert(not p:find('["%%!^&|<>]'), p)
  return '"' .. p .. '"'
end
local function sh(cmd)
  local h = realIo.popen(cmd .. ' 2>nul')
  local out = h:read('*a')
  h:close()
  return out
end
local function isDir(p)
  return sh('if exist ' .. q(p .. '\\*') .. ' (echo 1) else (echo 0)'):match('1') ~= nil
end
local function readAll(p)
  local f = realIo.open(p, 'rb')
  if not f then
    return nil
  end
  local d = f:read('*a')
  f:close()
  return d
end
local function isFile(p)
  return not isDir(p) and readAll(p) ~= nil
end
M.calls = {}
local function count(n)
  M.calls[n] = (M.calls[n] or 0) + 1
end

M.io = setmetatable({
  dirExists = function(p)
    count('dirExists')
    return isDir(p)
  end,
  fileExists = function(p)
    count('fileExists')
    return isFile(p)
  end,
  exists = function(p)
    return isDir(p) or isFile(p)
  end,
  load = function(p)
    count('load')
    return readAll(p)
  end,
  save = function(p, data)
    count('save')
    local f = realIo.open(p, 'wb')
    if not f then
      return false
    end
    f:write(data or '')
    f:close()
    return true
  end,
  createDir = function(p)
    count('createDir')
    sh('mkdir ' .. q(p))
    return isDir(p)
  end,
  copyFile = function(a, b, failIfExists)
    count('copyFile')
    if failIfExists ~= false and (isFile(b) or isDir(b)) then
      return false
    end
    local d = readAll(a)
    if not d then
      return false
    end
    local f = realIo.open(b, 'wb')
    f:write(d)
    f:close()
    return true
  end,
  move = function(a, b, replace)
    count('move')
    if isFile(b) then
      if not replace then
        return false
      end
      realOs.remove(b)
    end
    return realOs.rename(a, b) == true
  end,
  deleteFile = function(p)
    count('deleteFile')
    return realOs.remove(p) == true
  end,
  deleteDir = function(p)
    count('deleteDir')
    sh('rmdir ' .. q(p))
    return not isDir(p)
  end,
  scanDir = function(p, _, cb)
    count('scanDir')
    local names = {}
    for line in sh('dir /b /a ' .. q(p)):gmatch('[^\r\n]+') do
      names[#names + 1] = line
    end
    if type(cb) ~= 'function' then
      return names
    end
    for _, n in ipairs(names) do
      local r = cb(n, nil)
      if r ~= nil then
        return r
      end
    end
  end,
  getAttributes = function(p)
    count('getAttributes')
    local a = ffi.new('whk_fake_attrs')
    if isDir(p) then
      a.exists, a.isDirectory = true, true
    else
      local d = readAll(p)
      if d then
        a.exists, a.fileSize, a.lastWriteTime = true, #d, realOs.time()
      else
        -- Pire cas observé en jeu (17/12/2026) : un chemin absent n'est pas signalé par exists = false.
        a.exists, a.fileSize = true, 0
      end
    end
    return a
  end,
  fileSize = function(p)
    local d = readAll(p)
    return d and #d or -1
  end,
}, { __index = realIo })
M.readAll, M.isDir, M.sh, M.q = readAll, isDir, sh, q

return M
