-- Paramètres avec un format qui contient un chiffre (mps2, n1) : ils doivent être remplacés.
local t = require('tests/lib')
local i18n = require('src/i18n/init')

return function(test)
  test('format mps2 et n1 remplacés dans un texte', function()
    i18n.setLanguage('en')
    local s = i18n.t('diag.D06.title', { accel = 12.34 })
    t.ok(not s:find('{', 1, true), s)
    t.ok(s:find('12.3', 1, true), s)
  end)
end
