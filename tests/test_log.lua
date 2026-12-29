-- Journal de diagnostic (PDR §15.8) : rotation 1 Mo × 3, nettoyage des données personnelles, pannes silencieuses.
local t = require('tests/lib')
local mockfs = require('tests/mockfs')
local log = require('src/core/log')

local SET = 'C:\\Users\\alice\\Documents\\Assetto Corsa\\cfg\\apps\\whk_ailinestudio'
local SET_KEY = SET:lower()
local APP = SET .. '\\app.log'
local APP1 = SET .. '\\app.1.log'
local APP2 = SET .. '\\app.2.log'

-- Ligne d'entrée : « AAAA-MM-JJTHH:MM:SSZ INFO  msg\n » = 28 octets + message.
local OVERHEAD = 28

local saved = {}
local function setLimits(file, buffer)
  saved.file, saved.buffer, saved.interval = log.MAX_FILE_BYTES, log.MAX_BUFFER_BYTES, log.FLUSH_INTERVAL_S
  log.MAX_FILE_BYTES = file or log.MAX_FILE_BYTES
  log.MAX_BUFFER_BYTES = buffer or log.MAX_BUFFER_BYTES
end
local function restoreLimits()
  if saved.file then
    log.MAX_FILE_BYTES, log.MAX_BUFFER_BYTES, log.FLUSH_INTERVAL_S = saved.file, saved.buffer, saved.interval
    saved.file = nil
  end
end

local function fresh()
  restoreLimits()
  log.reset()
  local fs = mockfs.new():install()
  return fs
end

-- Aucune opération d'écriture hors du dossier de réglages.
local function onlyInside(fs)
  for _, line in ipairs(fs.log) do
    local op, p = line:match('^(%S+) (.*)$')
    local k = p:lower()
    if op == 'mkdir' then
      t.eq(k, SET_KEY, 'seul le dossier de réglages est créé')
    elseif op ~= 'read' then
      t.ok(k:sub(1, #SET_KEY + 1) == SET_KEY .. '\\', 'opération hors du dossier de réglages : ' .. line)
    end
  end
end

local function msgOf(size, ch)
  return (ch or 'x'):rep(size - OVERHEAD)
end

return function(test)
  test('horodatage UTC sans os.date', function()
    t.eq(log.utc(0), '1970-01-01T00:00:00Z')
    t.eq(log.utc(951782400), '2000-02-29T00:00:00Z')
    t.eq(log.utc(1797500000), '2026-12-17T09:33:20Z')
    t.eq(log.utc(4102444799), '2099-12-31T23:59:59Z')
  end)

  test('nettoyage : dossier utilisateur, nom appris, e-mails, SteamID64, sauts de ligne', function()
    log.reset()
    t.eq(log.sanitize('C:\\Users\\xxx\\Documents\\a.ini'), '<user>\\Documents\\a.ini')
    t.eq(log.sanitize('lu c:/users/Jean Dupont/AppData/x'), 'lu <user>/AppData/x')
    t.eq(log.sanitize('"D:\\\\USERS\\\\bob\\\\cfg"'), '"<user>\\\\cfg"')
    t.eq(log.sanitize('C:\\Documents and Settings\\zoe\\x'), '<user>\\x')
    -- Les noms appris sont masqués partout, même hors chemin et quelle que soit la casse.
    t.eq(log.sanitize('xxx et JEAN DUPONT et Bob'), '<user> et <user> et <user>')
    -- Profils génériques : pas appris (le texte reste lisible).
    t.eq(log.sanitize('C:\\Users\\Public\\x'), '<user>\\x')
    t.eq(log.sanitize('Public'), 'Public')
    t.eq(log.sanitize('écrire à jean.dupont+ac@example.co.uk svp'), 'écrire à <email> svp')
    t.eq(log.sanitize('id 76561198012345678 fin'), 'id <id> fin')
    t.eq(log.sanitize('n 765611980123456789'), 'n 765611980123456789', '18 chiffres : pas un SteamID64')
    t.eq(log.sanitize('a\r\nb\nc\td'), 'a ⏎ b ⏎ c d')
  end)

  test('J9 B3/M1 : profils hors C:\\Users, noms collés au texte, accents, identifiants, coût borné', function()
    local cases = {
      { { 'dossier C:\\Users\\bob introuvable, essai C:\\Users\\bob\\Documents' }, 'bob' },
      { { "ouverture impossible 'C:\\Users\\bob'", 'utilisateur bob' }, 'bob' },
      { { 'lu \\\\PC-DE-BOB\\partage\\x' }, 'PC-DE-BOB' },
      { { 'échec Z:\\home\\bob\\.steam\\x' }, 'bob' },
      { { 'échec /home/bob/.steam/x' }, 'bob' },
      { { 'C:\\Users\\Élodie\\x', 'élodie' }, 'élodie' },
      { { 'file:///C%3A/Users/bob/x' }, 'bob' },
      { { 'D:\\Steam\\userdata\\52179950\\config' }, '52179950' },
      { { 'joueur [U:1:52179950]' }, '52179950' },
      { { 'C:\\Users\\x\\OneDrive - ACME Industries\\y' }, 'ACME' },
    }
    for _, c in ipairs(cases) do
      log.reset()
      local out
      for _, line in ipairs(c[1]) do
        out = log.sanitize(line)
      end
      t.ok(not out:lower():find(c[2]:lower(), 1, true), out)
    end
    t.eq(log.sanitize('\\\\?\\D:\\Jeux\\x'), '\\\\?\\D:\\Jeux\\x', 'préfixe \\\\?\\ intact')
    -- Documents redirigé hors de \Users : appris à l'ouverture.
    log.reset()
    mockfs.new():install()
    log.open('E:\\Jean Dupont\\Documents\\Assetto Corsa\\cfg\\apps\\whk_ailinestudio')
    local out = log.sanitize('écriture E:\\Jean Dupont\\Documents\\x ; Jean a cliqué')
    t.ok(not out:find('Jean', 1, true), out)
    mockfs.uninstall()
    -- Coût borné : mot géant sans @, texte géant.
    log.reset()
    local t0 = os.clock()
    log.sanitize(('a'):rep(4 * 1024 * 1024))
    log.sanitize(('a.'):rep(100000) .. '@')
    t.ok(os.clock() - t0 < 1, 'nettoyage borné')
  end)

  test('entrées : format, champs nettoyés, nom du dossier de réglages appris, écritures en lot', function()
    local fs = fresh()
    t.ok(log.open(SET))
    log.info('ouverture par alice', { path = 'C:\\Users\\alice\\x', ['mail alice@a.fr'] = 1, n = 3 })
    -- La première entrée est écrite tout de suite (aucun vidage auparavant).
    local first = fs:get(APP)
    t.ok(first, 'app.log écrit')
    t.ok(first:find('INFO  ouverture par <user> | mail <email>=1 n=3 path=<user>\\x\n', 1, true), first)
    t.ok(not first:lower():find('alice', 1, true), 'aucun nom d’utilisateur')
    -- Dans l'intervalle : en tampon.
    log.warn('deux')
    log.error('trois')
    log.update({})
    log.update(0/0)
    t.eq(fs:get(APP), first, 'pas de vidage avant FLUSH_INTERVAL_S')
    t.eq(log.status().pending, 2)
    fs.clock = fs.clock + log.FLUSH_INTERVAL_S
    log.update()
    local text = fs:get(APP)
    t.ok(text:find('WARN  deux\n', 1, true) and text:find('ERROR trois\n', 1, true), text)
    t.eq(log.status().pending, 0)
    -- Ligne trop longue : coupée.
    log.info(('é'):rep(5000))
    log.flush()
    for line in fs:get(APP):gmatch('[^\n]*\n') do
      t.ok(#line <= log.MAX_LINE_BYTES, 'ligne bornée')
    end
    onlyInside(fs)
    log.close()
  end)

  test('rotation exacte aux bornes : MAX tient, MAX+1 tourne, trois fichiers au plus', function()
    local fs = fresh()
    setLimits(200)
    t.ok(log.open(SET))
    log.info(msgOf(100, 'a'))
    log.info(msgOf(100, 'b'))
    log.flush()
    t.eq(#fs:get(APP), 200, 'exactement MAX : pas de rotation')
    t.ok(not fs:get(APP1))
    log.info(msgOf(1, 'c') .. '') -- ligne de 28 octets : déborde
    log.flush()
    t.eq(#fs:get(APP1), 200, 'app.1 = ancien app.log')
    t.eq(#fs:get(APP), OVERHEAD)
    -- MAX + 1 : 28 + 172 = 200 tient ; une ligne de 173 octets fait 201 -> rotation.
    log.info(msgOf(172, 'd'))
    log.flush()
    t.eq(#fs:get(APP), 200)
    log.info(msgOf(101, 'e'))
    log.flush()
    t.eq(#fs:get(APP), 101)
    t.eq(#fs:get(APP1), 200)
    t.eq(#fs:get(APP2), 200, 'app.2 = plus ancien')
    t.ok(fs:get(APP2):find('aaaa', 1, true), 'app.2 garde les premières entrées')
    -- Rotation suivante : le plus ancien disparaît.
    log.info(msgOf(150, 'f'))
    log.flush()
    t.ok(not fs:get(APP2):find('aaaa', 1, true), 'le plus ancien est retiré')
    t.ok(fs:get(APP2):find('dddd', 1, true))
    t.ok(fs:get(APP1):find('eeee', 1, true))
    t.ok(fs:get(APP):find('ffff', 1, true))
    -- Plusieurs rotations dans un seul vidage, jamais un fichier au-delà de MAX.
    for i = 1, 9 do
      log.info(msgOf(90, tostring(i)))
    end
    log.flush()
    for _, p in ipairs({ APP, APP1, APP2 }) do
      t.ok(#fs:get(p) <= 200, 'fichier borné : ' .. p)
    end
    t.ok(fs:get(APP):find('9999', 1, true))
    for k in pairs(fs.files) do
      t.ok(not k:find('%.whk%.'), 'temporaire restant : ' .. k)
    end
    onlyInside(fs)
    log.close()
    restoreLimits()
  end)

  test('panne d’écriture : silencieuse, entrées gardées puis écrites', function()
    local fs = fresh()
    t.ok(log.open(SET))
    fs:fail('write', 'app.log')
    log.info('une')
    log.info('deux')
    local ok = log.flush()
    t.eq(ok, false)
    t.eq(log.status().pending, 2, 'entrées gardées')
    t.ok(log.status().failures >= 1)
    t.ok(not fs:get(APP), 'rien d’écrit')
    -- Panne levée par la plateforme elle-même (plantage simulé) : toujours aucune exception.
    fs:clearFailures()
    fs.crashAt = fs.ops + 1
    log.info('trois')
    t.eq(log.flush(), false)
    fs:clearFailures()
    t.ok(log.flush())
    local text = fs:get(APP)
    t.ok(text:find('une', 1, true) and text:find('deux', 1, true) and text:find('trois', 1, true), text)
    -- Rotation impossible (fichier verrouillé) : rien ne dépasse la borne, entrées gardées.
    setLimits(120)
    fs:fail('move', 'app.log')
    log.info(msgOf(100, 'z'))
    t.eq(log.flush(), false)
    t.ok(#fs:get(APP) <= 120 or #fs:get(APP) == #text, 'aucun dépassement')
    t.eq(log.status().pending, 1)
    log.close()
    restoreLimits()
  end)

  test('tampon borné : anciennes entrées perdues et comptées', function()
    local fs = fresh()
    setLimits(nil, 300)
    -- Journal pas encore ouvert : tout reste en mémoire.
    for i = 1, 20 do
      log.info(('entrée %02d '):format(i) .. ('.'):rep(40))
    end
    t.ok(log.status().dropped > 0)
    t.ok(log.open(SET))
    t.ok(log.flush())
    local text = fs:get(APP)
    t.ok(text:find('entrée(s) perdue(s)', 1, true), text)
    t.ok(text:find('entrée 20', 1, true), 'la plus récente est gardée')
    t.ok(not text:find('entrée 01', 1, true), 'la plus ancienne est perdue')
    log.close()
    restoreLimits()
  end)

  test('ouverture : chemin refusé sans exception, app.log géant mis de côté, export', function()
    local fs = fresh()
    t.eq((log.open('relatif\\dossier')), false)
    t.eq((log.open(nil)), false)
    log.info('rien ne casse')
    -- Fichier étranger trop grand : jamais relu ni écrasé, il part en app.1.log.
    local big = ('G'):rep(log.MAX_FILE_BYTES + 10)
    fs:put(APP, big)
    t.ok(log.open(SET))
    t.eq(fs:get(APP1), big)
    log.info('après')
    log.flush()
    t.ok(fs:get(APP):find('rien ne casse', 1, true), 'entrée d’avant l’ouverture écrite')
    -- Export : du plus ancien au plus récent, données personnelles absentes.
    fs:put(APP2, 'vieux\n')
    local out = log.export()
    local a, b, c =
      out:find('== app.2.log ==', 1, true), out:find('== app.1.log ==', 1, true), out:find('== app.log ==')
    t.ok(a and c and a < c, 'ordre des fichiers')
    t.ok(not b, 'app.1 trop grand (étranger) : pas joint')
    t.ok(out:find('après', 1, true))
    t.ok(not out:lower():find('alice', 1, true))
    onlyInside(fs)
    log.close()
    -- Export sans journal ouvert : jamais d'erreur.
    log.reset()
    log.info('tampon seul')
    t.ok(log.export():find('tampon seul', 1, true))
    log.reset()
  end)
end
