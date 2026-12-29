-- Lecteur des tests Windows. Les chemins ne passent pas par cmd.exe, même
-- quand un mod contient des espaces ou des métacaractères dans son nom.
local platform = require('src/core/platform')
local ffi = require('ffi')
local bit = require('bit')
local M = {}

if not pcall(ffi.typeof, 'whk_test_find') then
  ffi.cdef[[
    typedef struct {
      uint32_t attrs, times[6], high, low, reserved[2];
      char name[260], alternate[14];
    } whk_test_find;
    uint32_t __stdcall GetCurrentDirectoryA(uint32_t n, char *out);
    uint32_t __stdcall GetFileAttributesA(const char *path);
    void* __stdcall FindFirstFileA(const char *path, whk_test_find *data);
    int __stdcall FindNextFileA(void *handle, whk_test_find *data);
    int __stdcall FindClose(void *handle);
  ]]
end
local win = ffi.load('kernel32')
local INVALID = ffi.cast('void *', -1)

function M.cwd()
  local out = ffi.new('char[32768]')
  local n = win.GetCurrentDirectoryA(32768, out)
  assert(n > 0 and n < 32768, 'dossier courant introuvable')
  return ffi.string(out, n)
end

function M.attrs(path)
  assert(not path:find('%z'), 'chemin invalide')
  local a = win.GetFileAttributesA(path)
  if a == 0xffffffff then return nil end
  return a
end

function M.isDir(path)
  return bit.band(M.attrs(path) or 0, 0x10) ~= 0
end

function M.isLink(path)
  return bit.band(M.attrs(path) or 0, 0x400) ~= 0
end

function M.isFile(path)
  local a = M.attrs(path)
  return a ~= nil and bit.band(a, 0x10) == 0
end

function M.list(path)
  assert(not path:find('%z'), 'chemin invalide')
  local names, data = {}, ffi.new('whk_test_find')
  local handle = win.FindFirstFileA(path .. '\\*', data)
  if handle == INVALID then return names end
  repeat
    local name = ffi.string(data.name)
    if name ~= '.' and name ~= '..' then names[#names + 1] = name end
  until win.FindNextFileA(handle, data) == 0
  win.FindClose(handle)
  return names
end

function M.install()
  platform.set({ dirExists = M.isDir, exists = M.isFile, isLink = M.isLink, listDir = M.list })
end

return M
