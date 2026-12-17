-- Lanceur des tests hors jeu : luajit tests/run.lua [filtre]
-- À lancer depuis le dossier de l'app (les modules sont requis par 'src/...').
package.path = './?.lua;' .. package.path

-- Suites découvertes automatiquement : tests/test_*.lua, dans l'ordre alphabétique.
local SUITES = {}
do
  local h = assert(io.popen('dir /b /on "tests\\test_*.lua" 2>nul'))
  for line in h:lines() do
    local name = line:match('^(test_[%w_]+)%.lua$')
    if name then
      SUITES[#SUITES + 1] = 'tests/' .. name
    end
  end
  h:close()
  assert(#SUITES > 0, "aucune suite trouvée : lancer depuis le dossier de l'app")
end

local filter = arg and arg[1]
local t = require('tests/lib')
local clock = os.clock()

for _, name in ipairs(SUITES) do
  if not filter or name:find(filter, 1, true) then
    t.suite(name, require(name))
  end
end

local ok = t.report()
io.write(('durée : %.2f s\n'):format(os.clock() - clock))
os.exit(ok and 0 or 1)
