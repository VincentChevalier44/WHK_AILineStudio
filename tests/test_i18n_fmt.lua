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

  test('majuscules accentuées (essai en jeu : « DéTECTé »)', function()
    t.eq(i18n.upper('Détecté sur le circuit'), 'DÉTECTÉ SUR LE CIRCUIT')
    t.eq(i18n.upper('à revoir · après · sûre · œuvre · ÿ'), 'À REVOIR · APRÈS · SÛRE · ŒUVRE · Ÿ')
    t.eq(i18n.upper('×÷'), '×÷', 'signes inchangés')
    t.eq(i18n.upper('fast_lane.ai 3,17 km'), 'FAST_LANE.AI 3,17 KM')
  end)
end
