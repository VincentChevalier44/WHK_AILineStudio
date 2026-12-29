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
local fs = require('tests/realfs')
local isDir, isFile = fs.isDir, fs.isFile
local win = ffi.load('kernel32')
ffi.cdef[[
  int __stdcall CreateDirectoryA(const char *path, void *security);
  int __stdcall RemoveDirectoryA(const char *path);
  uint32_t __stdcall GetCurrentProcessId(void);
]]
local tmp = fs.cwd() .. '\\tests\\tmp'
local sandbox = tmp .. '\\rehearsal_laguna_' .. tostring(win.GetCurrentProcessId())

local function checked(p)
  assert((p == sandbox or p:sub(1, #sandbox + 1) == sandbox .. '\\') and not p:find('%.%.'))
  assert(not p:find('[/%%]') and not p:find(':', 3, true))
  local prefix = tmp
  assert(not fs.isLink(tmp) and not fs.isLink(fs.cwd() .. '\\tests'))
  for name in p:sub(#tmp + 2):gmatch('[^\\]+') do
    prefix = prefix .. '\\' .. name
    assert(not fs.isLink(prefix))
  end
  return p
end
local function mkdir(p)
  checked(p)
  if isDir(p) then return true end
  local parent = p:match('^(.*)\\[^\\]+$')
  if not isDir(parent) and not mkdir(parent) then return false end
  return win.CreateDirectoryA(p, nil) ~= 0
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
-- Répertoire propre au processus. Une exécution interrompue ne peut faire
-- supprimer le dossier d'une autre exécution, ni suivre une jonction.
function M.stage(src)
  checked(sandbox)
  if not isDir(tmp) then assert(win.CreateDirectoryA(tmp, nil) ~= 0) end
  assert(win.CreateDirectoryA(sandbox, nil) ~= 0, 'dossier de répétition déjà présent')
  local function copy(from, to)
    assert(not fs.isLink(from))
    if isDir(from) then
      assert(mkdir(to))
      for _, name in ipairs(fs.list(from)) do copy(from .. '\\' .. name, to .. '\\' .. name) end
    else
      local data = assert(readAll(from))
      local f = assert(realIo.open(checked(to), 'wb'))
      assert(f:write(data))
      assert(f:close())
    end
  end
  for _, name in ipairs({ 'ai', 'data', 'ui' }) do
    copy(src .. '\\' .. name, sandbox .. '\\' .. name)
  end
  return sandbox
end

function M.cleanup()
  local function clear(p)
    checked(p)
    if isDir(p) then
      for _, name in ipairs(fs.list(p)) do clear(p .. '\\' .. name) end
      assert(win.RemoveDirectoryA(p) ~= 0, 'dossier de test non vidé')
    else
      assert(realOs.remove(p))
    end
  end
  clear(sandbox)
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
    local f = realIo.open(checked(p), 'wb')
    if not f then
      return false
    end
    f:write(data or '')
    f:close()
    return true
  end,
  createDir = function(p)
    count('createDir')
    return mkdir(p)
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
    local f = realIo.open(checked(b), 'wb')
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
      realOs.remove(checked(b))
    end
    return realOs.rename(checked(a), checked(b)) == true
  end,
  deleteFile = function(p)
    count('deleteFile')
    return realOs.remove(checked(p)) == true
  end,
  deleteDir = function(p)
    count('deleteDir')
    return win.RemoveDirectoryA(checked(p)) ~= 0
  end,
  scanDir = function(p, _, cb)
    count('scanDir')
    local names = fs.list(p)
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
M.readAll, M.isDir = readAll, isDir

return M
