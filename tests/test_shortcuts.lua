-- Raccourcis (PDR §15.6) : lecture de controls.ini (fixture synthétique), touches interdites, choix de
-- l'utilisateur, résolution des états, détection des appuis (modificateurs exacts), entrées malformées.
local t = require('tests/lib')
local mockfs = require('tests/mockfs')
local platform = require('src/core/platform')
local settings = require('src/core/settings')
local sc = require('src/core/shortcuts')

local FIXTURE = 'tests/fixtures/controls/controls.ini'
local CTRL = 'D:\\Docs\\Assetto Corsa\\cfg\\controls.ini'
local K = sc.KEY
local ALL_PASSED = { ['T-15'] = true, ['T-16'] = true }

-- Sources qui prennent une combinaison (texte « Ctrl+Alt+W »).
local function sourcesOf(taken, text)
  local id = sc.id(assert(sc.parse(text), text))
  local out = {}
  for _, x in ipairs(taken) do
    if sc.id(x.combo) == id then
      out[#out + 1] = x.source
    end
  end
  return out
end

-- Clavier simulé : touches enfoncées et touches appuyées cette frame.
local function keyboard(downKeys, pressedKey)
  local down = {}
  for _, k in ipairs(downKeys) do
    down[k] = true
  end
  return {
    down = function(k)
      return down[k] == true or k == pressedKey
    end,
    pressed = function(k)
      return k == pressedKey
    end,
  }
end

local function ids(list)
  return table.concat(list, ',')
end

return function(test)
  test('raccourcis globaux : une seule lecture sans Ctrl, aucune activation partielle',function()
    local reads=0
    local kb={down=function() reads=reads+1;return false end}
    t.ok(not sc.globalHeld(kb))
    t.eq(reads,1)
    t.ok(not sc.globalHeld(keyboard({K.Control})))
    t.ok(not sc.globalHeld(keyboard({K.Menu})))
    t.ok(not sc.globalHeld({down=function() error('lecture') end}))
    t.ok(sc.globalHeld(keyboard({K.Control,K.Menu})))
  end)
  test('codes de touches : valeurs de ui.KeyIndex (SDK)', function()
    t.eq(K.Control, 17)
    t.eq(K.Menu, 18)
    t.eq(K.Shift, 16)
    t.eq(K.W, 87)
    t.eq(K.Z, 90)
    t.eq(K.F6, 117)
    t.eq(K.F7, 118)
    t.eq(K.F9, 120)
    t.eq(K.D0, 48)
    t.eq(K.Return, 13)
    t.eq(K.Left, 37)
    t.eq(K.Right, 39)
    t.eq(K.NumPad7, 103)
  end)

  test('texte des combinaisons : aller-retour et refus', function()
    for name, code in pairs(K) do
      if code ~= K.Shift and code ~= K.Control and code ~= K.Menu and not name:find('Shift') then
        if not name:find('Control') and not name:find('Menu') then
          local c = sc.combo(code, true, true, true)
          t.eq(sc.id(assert(sc.parse(sc.format(c)), name)), sc.id(c), name)
        end
      end
    end
    for _, bad in ipairs({ '', '+W', 'W+', 'Ctrl++W', 'Ctrl+Ctrl+W', 'Ctrl', 'Foo+W', 'Ctrl+Shift', 'Ctrl+w' }) do
      t.eq(sc.parse(bad), nil, bad)
    end
    t.eq(sc.parse(('A+'):rep(40) .. 'W'), nil, 'trop long')
    t.eq(sc.parse(nil), nil)
  end)

  test('controls.ini synthétique : combinaisons prises', function()
    local taken, info = sc.readControls(FIXTURE, 'WHK_AILineStudio')
    t.eq(info.status, 'ok')
    t.eq(info.truncated, false)
    t.eq(info.ignored, 2, 'KEY=0xZZ et KEY_MODIFICATOR inconnu')
    t.eq(table.concat(info.modifierBound, ','), 'GEARDN', 'touche Ctrl gauche seule : signalée, pas une combinaison')
    -- Section native avec BUTTON_MODIFICATOR, sans KEY_MODIFICATOR : Ctrl+touche seulement.
    t.eq(#sourcesOf(taken, 'Ctrl+S'), 1)
    t.eq(sourcesOf(taken, 'Ctrl+S')[1].name, 'SLOWMO')
    t.eq(sourcesOf(taken, 'Ctrl+S')[1].kind, 'ac')
    t.eq(#sourcesOf(taken, 'S'), 0)
    -- Section native de conduite (sans BUTTON_MODIFICATOR) : touche seule.
    t.eq(#sourcesOf(taken, 'W'), 1)
    t.eq(#sourcesOf(taken, 'Ctrl+W'), 0)
    -- Content Manager sans KEY_MODIFICATOR : les deux.
    t.eq(sourcesOf(taken, 'D4')[1].kind, 'cm')
    t.eq(sourcesOf(taken, 'Ctrl+D4')[1].kind, 'cm')
    -- CSP avec modificateurs explicites (ordre libre).
    t.eq(sourcesOf(taken, 'Ctrl+Y')[1].name, '__EXT_TC2_UP')
    t.eq(sourcesOf(taken, 'Ctrl+Shift+S')[1].name, '__EXT_SAVE_CLIP')
    t.eq(sourcesOf(taken, 'Ctrl+Alt+F6')[1].name, '__EXT_CAMERA_SWITCH')
    t.eq(#sourcesOf(taken, 'V'), 1, 'KEY_MODIFICATOR vide = touche seule')
    t.eq(#sourcesOf(taken, 'Ctrl+V'), 0)
    -- ENABLED=0 ignoré ; touche -1 ignorée ; [KEYBOARD] (GAS=0x26, pas une clé KEY=) ignoré.
    t.eq(#sourcesOf(taken, 'Ctrl+Z'), 0)
    t.eq(#sourcesOf(taken, 'Up'), 1, 'KEY_MODIFICATOR=-1 = aucun modificateur')
    t.eq(#sourcesOf(taken, 'Ctrl+Up'), 0)
    -- Boutons ac.ControlButton des autres apps ; le nôtre est ignoré.
    t.eq(sourcesOf(taken, 'Ctrl+Alt+H')[1].kind, 'app')
    t.eq(sourcesOf(taken, 'Ctrl+Alt+H')[1].name, 'SuperHUD')
    t.eq(sourcesOf(taken, 'Ctrl+D0')[1].name, 'OtherApp')
    t.eq(#sourcesOf(taken, 'Ctrl+Alt+W'), 0)
    local all = sc.readControls(FIXTURE)
    t.eq(#sourcesOf(all, 'Ctrl+Alt+W'), 1, 'sans espace de nom propre, la section compte')
  end)

  test('résolution : conflits, portées et vérifications en jeu', function()
    local taken = sc.collectTaken(FIXTURE, 'WHK_AILineStudio')
    local st = sc.resolve(nil, nil, taken, {})
    local e = st.byId
    t.eq(e.record.state, 'conflict')
    t.eq(e.record.source.kind, 'csp')
    t.eq(e.record.msg.key, 'shortcuts.conflict.csp')
    t.eq(e.record.msg.params.name, '__EXT_CAMERA_SWITCH')
    t.eq(e.fitView.state, 'conflict')
    t.eq(e.fitView.msg.params.name, 'OtherApp')
    -- Outils : clavier capturé, les liaisons AC / CM / CSP ne comptent pas ; une autre app, si.
    t.eq(e.toolSelect.state, 'disabled')
    t.eq(e.toolSelect.needs, 'T-15')
    t.eq(e.toolSelect.msg.key, 'shortcuts.state.needsT15')
    t.eq(e.toolBrake.state, 'conflict')
    t.eq(e.toolBrake.source.name, 'OtherApp')
    t.eq(e.toolSmooth.state, 'disabled', 'S lié par AC avec Ctrl, sans effet sous capture')
    -- Globaux : T-16 exigé.
    t.eq(e.toggleApp.state, 'disabled')
    t.eq(e.toggleApp.needs, 'T-16')
    t.eq(e.toggleApp.msg.key, 'shortcuts.state.needsT16')
    -- Fenêtre : aucune vérification exigée.
    t.eq(e.undo.state, 'active')
    t.eq(e.redo.state, 'active')
    t.eq(e.save.state, 'active')
    local st2 = sc.resolve(nil, nil, taken, ALL_PASSED)
    t.eq(st2.byId.toggleApp.state, 'active')
    t.eq(st2.byId.toolSelect.state, 'active')
    t.eq(st2.byId.pitsSelect.state, 'active', 'V en course et aux stands : modes exclusifs')
    t.eq(st2.byId.record.state, 'conflict', 'le conflit reste signalé une fois T-16 validé')
  end)

  test('les raccourcis par défaut ne tombent sur aucune touche interdite', function()
    local st = sc.resolve(nil, nil, sc.collectTaken(nil), ALL_PASSED)
    for _, x in ipairs(st.entries) do
      t.eq(x.state, 'active', x.id)
    end
    t.eq(#st.active, #sc.SHORTCUTS)
  end)

  test('combinaison interdite refusée à la saisie', function()
    -- Message de refus (nil si accepté).
    local function refused(id, c)
      local ok, err = sc.validate(id, type(c) == 'string' and sc.parse(c) or c)
      t.eq(ok, err == nil, 'ok et err cohérents')
      return err
    end
    local err = refused('undo', 'Ctrl+Y')
    t.eq(err.key, 'shortcuts.conflict.csp')
    t.eq(err.params.name, '__EXT_TC2_UP')
    t.eq(refused('redo', 'Ctrl+S').key, 'shortcuts.conflict.ac')
    err = refused('record', 'Ctrl+Alt+K')
    t.eq(err.key, 'shortcuts.conflict.app')
    t.eq(err.params.name, 'SpotterEngineer')
    t.eq(refused('record', 'Ctrl+Alt+D3').params.name, 'WHK Ultime MFD')
    t.eq(refused('save', 'Ctrl+Tab'), nil, 'Ctrl+Tab permis, Tab seul réservé')
    t.eq(refused('record', 'Ctrl+F6').key, 'shortcuts.err.global', 'global sans Alt')
    t.eq(refused('record', 'F6').key, 'shortcuts.err.global')
    t.eq(refused('undo', 'Ctrl+Alt+U').key, 'shortcuts.err.window')
    t.eq(refused('toolSelect', 'Q').key, 'shortcuts.err.fixed')
    t.eq(refused('nope', 'Ctrl+Alt+Q').key, 'shortcuts.err.unknown')
    t.eq(refused('record', { key = 999, ctrl = true, alt = true }).key, 'shortcuts.err.key')
    t.eq(refused('record', { key = K.Menu, ctrl = true, alt = true }).key, 'shortcuts.err.key')
    t.eq(sc.validate('record', 'Ctrl+Alt+F8'), false, 'pas une table')
    t.eq(sc.validate('record', sc.parse('Ctrl+Alt+F8')), true)
  end)

  test('choix de l’utilisateur : décodage borné, encodage, résolution', function()
    local user, rejected =
      sc.decodeUser('record:Ctrl+Alt+F8,undo:Ctrl+Y,toolSelect:Q,bogus:Ctrl+Alt+A,redo:none,record:Ctrl+Alt+F10,x')
    t.eq(rejected, 5)
    t.eq(sc.format(user.record), 'Ctrl+Alt+F8')
    t.eq(user.undo, nil)
    t.eq(user.toolSelect, nil)
    t.eq(user.redo, false)
    local text = sc.encodeUser(user)
    t.eq(text, 'record:Ctrl+Alt+F8,redo:none')
    local again = sc.decodeUser(text)
    t.eq(sc.encodeUser(again), text)
    t.eq(settings.coerce(settings.SCHEMA.shortcuts, text), text, 'accepté par le réglage')
    local st = sc.resolve(nil, user, sc.collectTaken(FIXTURE), ALL_PASSED)
    t.eq(st.byId.record.state, 'active')
    t.eq(st.byId.record.custom, true)
    t.eq(sc.format(st.byId.record.combo), 'Ctrl+Alt+F8')
    t.eq(st.byId.redo.state, 'unbound')
    t.eq(st.byId.redo.combo, nil)
    -- Valeur égale au défaut : rien à écrire.
    t.eq(sc.encodeUser({ undo = sc.parse('Ctrl+Z') }), '')
    -- Texte trop long ou de mauvais type : ignoré.
    local _, r = sc.decodeUser(('record:Ctrl+Alt+F8,'):rep(100))
    t.eq(r, 1)
    local none = sc.decodeUser(nil)
    t.eq(next(none), nil)
    -- Un choix modifié à la main et devenu invalide n'est jamais appliqué.
    local st2 = sc.resolve(nil, { undo = sc.parse('Ctrl+Y') }, {}, ALL_PASSED)
    t.eq(sc.format(st2.byId.undo.combo), 'Ctrl+Z')
  end)

  test('doublons internes et risque de double action (Ctrl seul)', function()
    local st = sc.resolve(nil, { record = sc.parse('Ctrl+Alt+F7') }, {}, ALL_PASSED)
    t.eq(st.byId.record.state, 'conflict')
    t.eq(st.byId.record.source.kind, 'self')
    t.eq(st.byId.record.source.name, 'keepLap')
    t.eq(st.byId.keepLap.state, 'conflict')
    -- Ctrl+Alt+Y passe la saisie mais Ctrl+Y est pris par CSP : signalé.
    t.eq(sc.validate('record', sc.parse('Ctrl+Alt+Y')), true)
    local st2 = sc.resolve(nil, { record = sc.parse('Ctrl+Alt+Y') }, sc.collectTaken(nil), ALL_PASSED)
    t.eq(st2.byId.record.state, 'conflict')
    t.eq(st2.byId.record.msg.key, 'shortcuts.conflict.shadow')
    t.eq(st2.byId.record.msg.params.name, '__EXT_TC2_UP')
  end)

  test('controls.ini absent, illisible, malformé ou géant : aucune exception', function()
    local fs = mockfs.new():install()
    local taken, info = sc.readControls(CTRL)
    t.eq(#taken, 0)
    t.eq(info.status, 'missing')
    -- Illisible (fichier présent, lecture en échec).
    fs:put(CTRL, '[ABS]\nKEY=0x41\nBUTTON_MODIFICATOR=-1\n')
    fs:fail('read', 'controls.ini', 'accès refusé')
    taken, info = sc.readControls(CTRL)
    t.eq(info.status, 'unreadable')
    t.eq(#taken, 0)
    fs:clearFailures()
    -- Malformé : octets binaires, sections non fermées, valeurs absurdes, lignes immenses.
    local junk = {
      '\0\1\2\255\254[[[]]]==\n',
      '[ABS\nKEY=0x41\n',
      '[X]\nKEY=0x41\nKEY_MODIFICATOR=17,17,17\n[X2]\nKEY=0x41414141\n',
      '[Y]\nKEY=99999\nKEY_MODIFICATOR=-5\n',
      '[Z]\nKEY=0x\nKEY_MODIFICATOR=,,,\n',
      '[W]\nKEY=0x41\nKEY_MODIFICATOR=' .. ('17,'):rep(5000) .. '\n',
      '[V]\nKEY=' .. ('9'):rep(10000) .. '\n',
      '\239\187\191[BOM]\r\nKEY=0x42\r\nKEY_MODIFICATOR=18\r\n',
      '',
    }
    for i, text in ipairs(junk) do
      fs:put(CTRL, text)
      local ok, tk, inf = pcall(sc.readControls, CTRL)
      t.ok(ok, 'exception sur le cas ' .. i .. ' : ' .. tostring(tk))
      t.eq(inf.status, 'ok', 'cas ' .. i)
      t.eq(type(tk), 'table')
    end
    fs:put(CTRL, junk[8])
    taken = sc.readControls(CTRL)
    t.eq(#sourcesOf(taken, 'Alt+B'), 1, 'BOM et CRLF lus')
    fs:put(CTRL, junk[3])
    taken = sc.readControls(CTRL)
    t.eq(#sourcesOf(taken, 'Ctrl+A'), 1, 'modificateur répété toléré')
    -- Géant : refusé sans être lu.
    fs:put(CTRL, ('[A]\nKEY=0x41\n'):rep(math.floor(sc.MAX_CONTROLS_BYTES / 13) + 10))
    fs.log = {}
    taken, info = sc.readControls(CTRL)
    t.eq(info.status, 'tooBig')
    t.eq(#taken, 0)
    for _, l in ipairs(fs.log) do
      t.ok(not l:find('^read '), 'lu malgré la taille : ' .. l)
    end
    -- Taille inconnue (fileSize indisponible) : bornée après lecture.
    local impl = fs:impl()
    impl.fileSize = function()
      return nil
    end
    platform.set(impl)
    local _, info2 = sc.readControls(CTRL)
    t.eq(info2.status, 'tooBig', 'taille inconnue : bornée après lecture')
    -- Trop de sections : le reste est ignoré, ce qui est lu compte.
    mockfs.new():install():put(CTRL, ('[__EXT_A]\nKEY=0x41\nKEY_MODIFICATOR=17\n'):rep(20))
    local saved = sc.MAX_SECTIONS
    sc.MAX_SECTIONS = 5
    taken, info = sc.readControls(CTRL)
    sc.MAX_SECTIONS = saved
    t.eq(info.truncated, true)
    t.eq(info.sections, 5)
    t.eq(#taken, 5)
    -- La résolution fonctionne sans controls.ini.
    local st = sc.resolve(nil, nil, sc.collectTaken(CTRL .. '.absent'), {})
    t.eq(st.byId.undo.state, 'active')
  end)

  test('autres apps installées : liste bornée, jamais d’exception', function()
    local names, err = sc.readApps('D:\\AC\\apps\\lua', 'WHK_AILineStudio')
    t.eq(#names, 0, 'listDir indisponible hors jeu')
    t.ok(err)
    local fs = mockfs.new():install()
    fs:put('D:\\AC\\apps\\lua\\SuperHUD\\manifest.ini', '[ABOUT]\nNAME=SuperHUD\n')
    fs:put('D:\\AC\\apps\\lua\\SpotterEngineer\\manifest.ini', '[ABOUT]\n')
    fs:put('D:\\AC\\apps\\lua\\WHK_AILineStudio\\manifest.ini', '[ABOUT]\n')
    fs:put('D:\\AC\\apps\\lua\\Empty\\readme.txt', 'x')
    fs:put('D:\\AC\\apps\\lua\\run.txt', 'x')
    names = sc.readApps('D:\\AC\\apps\\lua', 'WHK_AILineStudio')
    t.eq(table.concat(names, ','):lower(), 'spotterengineer,superhud', 'sans soi-même ni dossier sans manifeste')
    local impl = fs:impl()
    impl.listDir = function()
      error('panne')
    end
    platform.set(impl)
    names, err = sc.readApps('D:\\AC\\apps\\lua')
    t.eq(#names, 0)
    t.ok(err:find('panne', 1, true))
  end)

  test('détection : modificateurs exacts (Ctrl+Alt+F7 contre Ctrl+F7)', function()
    local st = sc.resolve(nil, nil, {}, ALL_PASSED)
    t.eq(ids(sc.pressed(st, keyboard({ K.Control, K.Menu }, K.F7))), 'keepLap')
    t.eq(ids(sc.pressed(st, keyboard({ K.Control }, K.F7))), '')
    t.eq(ids(sc.pressed(st, keyboard({ K.Control, K.Menu, K.Shift }, K.F7))), '')
    t.eq(ids(sc.pressed(st, keyboard({ K.Menu }, K.F7))), '')
    -- Ctrl+Alt+Z bascule la ligne sans annuler ; Ctrl+Maj+Z rétablit sans annuler.
    t.eq(ids(sc.pressed(st, keyboard({ K.Control, K.Menu }, K.Z))), 'toggleLine')
    t.eq(ids(sc.pressed(st, keyboard({ K.Control, K.Shift }, K.Z))), 'redo')
    t.eq(ids(sc.pressed(st, keyboard({ K.Control }, K.Z))), 'undo')
    -- Lettre seule : outils de course et des stands (l'interface filtre par portée).
    t.eq(ids(sc.pressed(st, keyboard({}, K.V))), 'toolSelect,pitsSelect')
    t.eq(ids(sc.pressed(st, keyboard({}, K.V), { pits = true })), 'pitsSelect')
    t.eq(ids(sc.pressed(st, keyboard({ K.Control, K.Menu }, K.W), { window = true })), '')
    t.eq(ids(sc.pressed(st, keyboard({ K.Control, K.Menu }, K.W), { global = true })), 'toggleApp')
    t.eq(ids(sc.pressed(st, keyboard({}, nil))), '')
  end)

  test('détection : raccourcis non actifs ignorés, clavier défaillant toléré', function()
    local st = sc.resolve(nil, nil, {}, {})
    t.eq(ids(sc.pressed(st, keyboard({ K.Control, K.Menu }, K.F7))), '', 'T-16 non validé')
    t.eq(ids(sc.pressed(st, keyboard({}, K.V))), '', 'T-15 non validé')
    t.eq(ids(sc.pressed(st, keyboard({ K.Control }, K.Z))), 'undo')
    local broken = {
      down = function()
        error('csp')
      end,
      pressed = function()
        return 1
      end,
    }
    t.eq(ids(sc.pressed(st, broken)), '')
    t.eq(ids(sc.pressed(st, {})), '')
    t.eq(ids(sc.pressed(nil, broken)), '')
    t.eq(ids(sc.pressed(st, nil)), '')
  end)

  test('réglage shortcuts : texte borné, motif strict, chargé du fichier', function()
    local spec = settings.SCHEMA.shortcuts
    t.eq(settings.coerce(spec, 'record:Ctrl+Alt+F8'), 'record:Ctrl+Alt+F8')
    t.eq(settings.coerce(spec, 'a;b'), '')
    t.eq(settings.coerce(spec, 'a//b'), '')
    t.eq(settings.coerce(spec, 'a=b'), '')
    t.eq(settings.coerce(spec, ('a'):rep(2000)), '')
    t.eq(settings.coerce(spec, 42), '')
    t.eq(settings.coerce(spec, nil), '')
    local fs = mockfs.new():install()
    fs:put('D:\\cfg\\settings.ini', '[SETTINGS]\nshortcuts=record:Ctrl+Alt+F8,redo:none ; commentaire\n')
    local store = settings.load('D:\\cfg')
    t.eq(settings.get(store, 'shortcuts'), 'record:Ctrl+Alt+F8,redo:none')
    t.eq(settings.set(store, 'shortcuts', ''), '')
  end)

  test('libellés traduits et clés i18n présentes en anglais et en français', function()
    local i18n = require('src/i18n/init')
    local pack={lang='fr',strings=require('src/i18n/fr/shortcuts')}
    t.eq(i18n.loadPack(require('src/core/json').encode(pack)),'fr')
    t.ok(i18n.setLanguage('fr'))
    t.eq(sc.label(sc.parse('Ctrl+Shift+Z'), i18n.t), 'Ctrl+Maj+Z')
    t.eq(sc.label(sc.parse('Ctrl+Left'), i18n.t), 'Ctrl+←')
    t.eq(sc.label(sc.parse('Ctrl+Return'), i18n.t), 'Ctrl+Entrée')
    t.eq(sc.label(sc.parse('Ctrl+D0'), i18n.t), 'Ctrl+0')
    t.eq(sc.label(sc.parse('Ctrl+Alt+NumPad7'), i18n.t), 'Ctrl+Alt+Pavé 7')
    t.eq(sc.label(sc.parse('Ctrl+Alt+F6'), i18n.t), 'Ctrl+Alt+F6')
    t.eq(sc.label(nil, i18n.t), 'Aucun')
    i18n.unloadPack('fr')
    t.eq(i18n.language(),'en')
    t.eq(sc.label(sc.parse('Ctrl+Shift+Z'), i18n.t), 'Ctrl+Shift+Z')
    local en = require('src/i18n/en/shortcuts')
    local fr = require('src/i18n/fr/shortcuts')
    for k, v in pairs(en) do
      t.ok(fr[k], 'absent en français : ' .. k)
      t.eq(i18n.placeholders(fr[k]), i18n.placeholders(v), k)
    end
    for k in pairs(fr) do
      t.ok(en[k], 'absent en anglais : ' .. k)
    end
    local used = {}
    for _, d in ipairs(sc.SHORTCUTS) do
      used[#used + 1] = d.label
    end
    for _, k in ipairs({ 'ac', 'cm', 'csp', 'app', 'ui', 'self', 'shadow' }) do
      used[#used + 1] = 'shortcuts.conflict.' .. k
    end
    for _, k in ipairs({ 'active', 'unbound', 'needsT15', 'needsT16' }) do
      used[#used + 1] = 'shortcuts.state.' .. k
    end
    for _, k in ipairs({ 'unknown', 'fixed', 'key', 'global', 'window' }) do
      used[#used + 1] = 'shortcuts.err.' .. k
    end
    for _, k in ipairs({ 'global', 'window', 'editor', 'pits' }) do
      used[#used + 1] = 'shortcuts.scope.' .. k
    end
    for _, k in ipairs({ 'ok', 'missing', 'tooBig', 'unreadable', 'modifierBound' }) do
      used[#used + 1] = 'shortcuts.controls.' .. k
    end
    for _, k in ipairs(used) do
      t.ok(en[k] and fr[k], 'clé manquante : ' .. k)
    end
    t.ok(i18n.reference()['shortcuts.action.toggleApp'], 'domaine déclaré dans M.DOMAINS')
  end)
end
