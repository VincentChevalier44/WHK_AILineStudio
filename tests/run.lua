-- Lanceur des tests hors jeu : luajit tests/run.lua [filtre]
-- À lancer depuis le dossier de l'app (les modules sont requis par 'src/...').
package.path = './?.lua;' .. package.path

local SUITES = {
  'tests/test_binio',
  'tests/test_sha256',
  'tests/test_spline_io',
  'tests/test_ini_io',
  'tests/test_hints_io',
  'tests/test_paths',
  'tests/test_json',
  'tests/test_atomic',
  'tests/test_backup',
}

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
