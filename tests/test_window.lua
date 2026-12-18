-- Fenêtres de l'app (essai en jeu du 18/12/2026) : la fenêtre de l'écran Setup n'est jamais fermée par l'app et
-- se rouvre au démarrage ; le bouton de fermeture ne ferme que la fenêtre en jeu.
local t = require('tests/lib')

return function(test)
  test('fermeture : fenêtre en jeu seulement ; fenêtre Setup rouverte au démarrage', function()
    local calls = {}
    local saved = rawget(_G, 'ac')
    rawset(_G, 'ac', {
      setWindowOpen = function(id, open)
        calls[#calls + 1] = id .. '=' .. tostring(open)
      end,
    })
    package.loaded['src/game/window'] = nil
    local window = require('src/game/window')
    local ok, err = pcall(function()
      t.eq(window.close('main'), false)
      t.eq(window.close('game'), true)
      window.ensureSetupOpen()
      t.eq(table.concat(calls, ','), 'game=false,main=true')
    end)
    rawset(_G, 'ac', saved)
    package.loaded['src/game/window'] = nil
    assert(ok, err)
  end)
end
