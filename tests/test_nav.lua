-- Navigation au clavier (PDR §15.5) : Tab / Maj+Tab, Entrée sur le focus, ← / → sur un curseur, Échap.
local t = require('tests/lib')
local fakecsp = require('tests/fakecsp')

return function(test)
  test('Tab, Maj+Tab, Entrée, flèches, Échap', function()
    fakecsp.install()
    local draw = require('src/ui/draw')
    local widgets = require('src/ui/widgets')
    local ui = rawget(_G, 'ui')
    local keys, held = {}, {}
    rawset(ui, 'windowFocused', function()
      return true
    end)
    rawset(ui, 'anyItemActive', function()
      return false
    end)
    rawset(ui, 'keyboardButtonPressed', function(k)
      return keys[k] == true
    end)
    rawset(ui, 'keyboardButtonDown', function(k)
      return held[k] == true
    end)
    local value = 0.5
    local function frame(pressed)
      keys = pressed or {}
      draw.beginFrame()
      local a = draw.hit('##a', 0, 0, 10, 10)
      local b = draw.hit('##b', 0, 20, 10, 10)
      local v, _, released = widgets.slider('##s', value, 0, 1, 0.1, 0, 40, 100, 20)
      if released then
        value = v
      end
      return a, b
    end
    frame()
    t.eq(draw.nav.index, nil, 'pas de focus au départ')
    frame({ [9] = true })
    t.eq(draw.nav.index, 1, 'Tab : première zone')
    t.ok(draw.nav.consumed, 'Tab consommé')
    local _, b = frame({ [9] = true })
    t.eq(draw.nav.index, 2)
    t.ok(not b, 'Tab seul ne clique pas')
    _, b = frame({ [13] = true })
    t.ok(b, 'Entrée actionne la zone qui a le focus')
    frame({ [9] = true })
    t.eq(draw.nav.index, 3, 'curseur')
    frame({ [39] = true })
    t.ok(math.abs(value - 0.6) < 1e-9, 'flèche droite : un pas')
    held[16] = true
    frame({ [9] = true })
    t.eq(draw.nav.index, 2, 'Maj+Tab : en arrière')
    held[16] = nil
    held[17] = true
    frame({ [9] = true })
    t.eq(draw.nav.index, 2, 'Ctrl+Tab : raccourci, pas navigation')
    held[17] = nil
    frame({ [27] = true })
    t.eq(draw.nav.index, nil, 'Échap retire le focus')
    draw.navLocked = true
    frame({ [9] = true })
    t.eq(draw.nav.index, nil, 'saisie de raccourci : pas de navigation')
    draw.navLocked = false
    fakecsp.uninstall()
  end)

  test('bandeau des étapes : hors étape (réglages, en piste), 01 reste cliquable', function()
    fakecsp.install()
    local draw = require('src/ui/draw')
    local widgets = require('src/ui/widgets')
    local ui = rawget(_G, 'ui')
    local keys = {}
    rawset(ui, 'windowFocused', function() return true end)
    rawset(ui, 'anyItemActive', function() return false end)
    rawset(ui, 'keyboardButtonPressed', function(k) return keys[k] == true end)
    rawset(ui, 'keyboardButtonDown', function() return false end)
    local steps = { { label = 'a', enabled = true }, { label = 'b', enabled = true } }
    local function frame(current, pressed)
      keys = pressed or {}
      draw.beginFrame()
      return (widgets.steps(steps, current, 0, 0, 44))
    end
    -- Tab donne le focus à l'étape 01, Entrée la clique.
    frame(nil)
    frame(nil, { [9] = true })
    t.eq(frame(nil, { [13] = true }), 1, 'aucune étape allumée : 01 cliquable')
    frame(1, { [27] = true })
    frame(1, { [9] = true })
    t.eq(frame(1, { [13] = true }), nil, 'étape 01 déjà affichée : pas de clic')
    fakecsp.uninstall()
  end)
end
