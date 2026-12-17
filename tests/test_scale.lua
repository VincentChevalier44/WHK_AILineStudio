-- Échelle de l'interface (PDR §15.1) et plancher de lisibilité des polices (essais en jeu, 17/12/2026).
local t = require('tests/lib')
local scale = require('src/ui/scale')

return function(test)
  test('k borné à [0,70 ; 1,60], ratio conservé', function()
    t.eq(scale.compute(1440, 900), 1)
    t.eq(scale.compute(1008, 630), 0.7)
    t.eq(scale.compute(500, 300), scale.MIN)
    t.eq(scale.compute(5000, 3000), scale.MAX)
    t.eq(scale.compute(2880, 900), 1, 'le plus petit des deux rapports')
  end)

  test('police : × k, jamais sous min(taille logique, FONT_MIN_PX)', function()
    local k0 = scale.k
    scale.set(1008, 630) -- k = 0,70
    t.eq(scale.font(11), scale.FONT_MIN_PX)
    t.eq(scale.font(9.5), scale.FONT_MIN_PX, '9,5 arrondi à 10, pas plus que le plancher')
    t.eq(scale.font(8), 8, 'petite taille logique : pas agrandie au-delà de sa taille')
    t.eq(scale.font(38), 27, 'grand titre : réduit normalement')
    scale.set(1440, 900)
    t.eq(scale.font(12.5), 13)
    scale.set(2304, 1440) -- k = 1,60
    t.eq(scale.font(11), 18)
    scale.k = k0
  end)
end
