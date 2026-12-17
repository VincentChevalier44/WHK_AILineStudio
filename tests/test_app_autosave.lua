-- Sauvegarde automatique branchée dans l'app (§16) : rien n'est écrit avant la décision de reprendre, cadence de
-- 30 s, proposition de reprise au document suivant, « Reprendre » rend les modifications, effacement après un
-- enregistrement, dernière sauvegarde à la fermeture, journal vidé.
local t = require('tests/lib')
local fakecsp = require('tests/fakecsp')
local mockfs = require('tests/mockfs')
local synth = require('tests/synth')
local spline = require('src/core/spline_io')
local hints = require('src/core/hints_io')
local workspace = require('src/core/workspace')

local SET = 'D:\\Documents\\Assetto Corsa\\cfg\\apps\\whk_ailinestudio'
local SESSION = require('src/core/autosave').dirFor(SET, 'ks_piste', 'gp') .. '\\session.json'
local TRACKS = 'D:\\AC\\content\\tracks'
local FAST = synth.ai({ n = 120, grid = 'nested' })

local function newWs()
  local f = assert(spline.read(FAST))
  local ws = workspace.new({
    layout = { circuit = 'ks_piste', layout = 'gp' },
    loaded = { fast = f, hints = hints.read(''), game = {} },
  })
  ws.readOnly = false
  return ws
end

local function edit(ws)
  local d = spline.clone(ws.bundle.fast)
  d.points[3].x = d.points[3].x + 1
  workspace.commit(ws, { key = 'editor.cmd.move', params = { n = 1 } }, { fast = d, hints = ws.bundle.hints })
end

local function freshModules()
  for name in pairs(package.loaded) do
    if name:match('^src/ui/') then
      package.loaded[name] = nil
    end
  end
end

local function tick(app, n)
  for _ = 1, n or 20 do
    app.update(0.016)
  end
end

return function(test)
  test('session : attente de décision, cadence, reprise, effacement, fermeture', function()
    fakecsp.install()
    freshModules()
    local fs = mockfs.new():install()
    fs:put(SET .. '\\settings.ini', '[SETTINGS]\n')
    fs:put(TRACKS .. '\\.keep', '')
    local ok, err = pcall(function()
      local app = require('src/ui/app')
      local st = app.init({ tracksDir = TRACKS, settingsDir = SET, env = 'test' })
      st.ws = newWs()
      tick(app)
      t.eq(st.autosave.phase, 'active', 'aucune session : sauvegardes actives')
      t.eq(fs:get(SESSION), nil, 'rien écrit tant que rien n’a changé')
      edit(st.ws)
      tick(app)
      t.eq(fs:get(SESSION), nil, 'pas avant 30 s')
      fs.clock = fs.clock + 31
      tick(app)
      t.ok(fs:get(SESSION) ~= nil, 'session écrite après 30 s')
      -- Nouveau document du même tracé (relance) : proposition de reprise, aucune écriture avant la réponse.
      local before = fs:get(SESSION)
      st.ws = newWs()
      tick(app)
      t.eq(st.autosave.phase, 'offer')
      t.ok(st.dialog ~= nil, 'dialogue de reprise')
      fs.clock = fs.clock + 100
      tick(app)
      t.eq(fs:get(SESSION), before, 'session en attente intacte')
      st.dialog.buttons[2].action()
      st.dialog = nil
      tick(app)
      t.eq(st.autosave.phase, 'active', 'reprise faite')
      t.ok(workspace.dirty(st.ws), 'modifications rendues')
      t.eq(#st.ws.stack.undoList, 1, 'pile d’annulation rendue')
      -- Fermeture : dernière sauvegarde si le document a changé depuis.
      edit(st.ws)
      app.release()
      t.ok(fs:get(SESSION) ~= before, 'sauvegarde à la fermeture')
      t.ok(fs:get(SET .. '\\app.log'), 'journal vidé à la fermeture')
      -- Enregistrement dans les fichiers du jeu : session retirée, plus de sauvegarde pour ce document.
      app.autosaveClear()
      t.eq(fs:get(SESSION), nil, 'session effacée après enregistrement')
      edit(st.ws)
      fs.clock = fs.clock + 31
      tick(app)
      t.eq(fs:get(SESSION), nil, 'plus de sauvegarde après enregistrement')
      -- Document en lecture seule : rien.
      local ro = newWs()
      ro.readOnly = true
      st.ws = ro
      tick(app)
      t.eq(st.autosave.phase, 'off')
      -- J9 C10 : session illisible : jamais écrasée, pas de sauvegarde pour ce document.
      fs:put(SESSION, '{"pas une session')
      local ws2 = newWs()
      st.ws = ws2
      tick(app)
      t.eq(st.autosave.phase, 'off', 'session illisible : sauvegardes coupées')
      edit(ws2)
      fs.clock = fs.clock + 31
      tick(app)
      t.eq(fs:get(SESSION), '{"pas une session', 'session illisible intacte')
    end)
    mockfs.uninstall()
    fakecsp.uninstall()
    require('src/core/log').reset()
    if not ok then
      error(err, 0)
    end
  end)
end
