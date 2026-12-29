-- Passage en LECTURE SEULE sur une installation réelle (jamais d'écriture) :
--   luajit tests/install_readonly.lua "D:\...\assettocorsa\content\tracks"
-- Pour chaque .ai : lecture, puis vérification que write(read(f)) == f en mémoire.
-- Pour chaque ai_hints.ini / drs_zones.ini : même vérification avec ini_io / hints_io.
package.path = './?.lua;' .. package.path
local spline = require('src/core/spline_io')
local hints = require('src/core/hints_io')
local ini = require('src/core/ini_io')

local root = assert(arg[1], 'usage : luajit tests/install_readonly.lua <content/tracks>')

assert(not root:find('["%%!^&|<>\r\n]'), 'chemin à vérifier')
local function list(pattern)
  local out = {}
  local p = assert(io.popen(('dir /s /b /a-d "%s\\%s" 2>nul'):format(root, pattern)))
  for line in p:lines() do
    out[#out + 1] = line
  end
  p:close()
  return out
end

local function read(path)
  local f = io.open(path, 'rb')
  if not f then
    return nil
  end
  local d = f:read('*a')
  f:close()
  return d
end

local stats = { ai = 0, aiOk = 0, aiErr = {}, aiMismatch = 0, ini = 0, iniMismatch = 0, unreadable = 0 }
local codes = {}
local legacy, grids, suspects = 0, 0, 0
local grid = require('src/core/grid')
local t0 = os.clock()
for _, path in ipairs(list('*.ai')) do
  local data = read(path)
  if not data then
    stats.unreadable = stats.unreadable + 1
  else
    stats.ai = stats.ai + 1
    local doc, e = spline.read(data)
    if not doc and e.code == 'E_VERSION' and path:lower():match('ideal_line[^\\]*%.ai$') then
      local src = spline.readIdeal(data)
      if src and src.legacy then
        local draft = assert(require('src/core/line_generate').prepare(src))
        assert(spline.read(assert(spline.write(draft))))
        legacy = legacy + 1
        e = nil
      end
    end
    if doc then
      stats.aiOk = stats.aiOk + 1
      if doc.grid and doc.grid.variant == 'nested' then
        grids = grids+1
        local reason = grid.issue(doc)
        if reason then
          suspects = suspects+1
          print('REVIEW',path:sub(#root+2),reason)
        end
      end
      if spline.write(doc) ~= data then
        stats.aiMismatch = stats.aiMismatch + 1
        io.write('DIFFÉRENCE ', path, '\n')
      end
    elseif e then
      codes[e.code] = (codes[e.code] or 0) + 1
      stats.aiErr[#stats.aiErr + 1] = path:sub(#root + 2) .. ' : ' .. e.code
    end
  end
end
local tAi = os.clock() - t0
for _, pat in ipairs({ 'ai_hints.ini', 'drs_zones.ini' }) do
  for _, path in ipairs(list(pat)) do
    local data = read(path)
    if not data then stats.unreadable = stats.unreadable + 1 end
    if data then
      stats.ini = stats.ini + 1
      local same = (pat == 'ai_hints.ini') and hints.write(hints.read(data)) or ini.serialize(ini.parse(data))
      if same ~= data then
        stats.iniMismatch = stats.iniMismatch + 1
        io.write('DIFFÉRENCE ', path, '\n')
      end
    end
  end
end
io.write(
  ('.ai : %d lus, %d valides, %d réécrits différents, %d illisibles (%.1f s)\n'):format(
    stats.ai,
    stats.aiOk,
    stats.aiMismatch,
    stats.unreadable,
    tAi
  )
)
print('grilles imbriquées',grids,'signalées',suspects)
print('lignes idéales anciennes, géométrie lue et brouillon testé en mémoire', legacy)
for code, n in pairs(codes) do
  io.write(('  refus %s : %d\n'):format(code, n))
end
for _, s in ipairs(stats.aiErr) do
  io.write('  ', s, '\n')
end
io.write(('INI : %d lus, %d réécrits différents\n'):format(stats.ini, stats.iniMismatch))
os.exit((stats.ai > 0 and stats.unreadable == 0 and stats.aiMismatch == 0 and stats.iniMismatch == 0) and 0 or 1)
