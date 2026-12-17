-- Mise à jour de l'app (PDR §15.8) : réseau et zip simulés (tests/mockfs.lua), aucune écriture réelle.
local t = require('tests/lib')
local mockfs = require('tests/mockfs')
local json = require('src/core/json')
local platform = require('src/core/platform')
local sha256 = require('src/core/sha256')
local updater = require('src/core/updater')

local APP = 'D:\\AC\\apps\\lua\\WHK_AILineStudio'
local STATE = 'C:\\Users\\u\\Documents\\Assetto Corsa\\cfg\\extension\\state'
local WORK = STATE .. '\\WHK_AILineStudio-update'
local DL = 'https://github.com/' .. updater.REPO .. '/releases/download/'

local function manifest(v)
  return '[ABOUT]\nNAME = WHK AI LineStudio\nAUTHOR = WHK Racing\nVERSION = ' .. v .. '\n\n[CORE]\nLAZY = NONE\n'
end

local OLD = {
  ['manifest.ini'] = manifest('1.0.0'),
  ['WHK_AILineStudio.lua'] = '-- principal v1',
  ['src/core/updater.lua'] = '-- updater v1',
  ['src/core/platform.lua'] = '-- platform',
  ['src/core/platform_csp.lua'] = '-- platform csp',
  ['src/core/a.lua'] = '-- a v1',
  ['assets/fonts/Barlow.ttf'] = 'TTF',
}

local function newFiles(version)
  local f = {}
  for k, v in pairs(OLD) do
    f[k] = v
  end
  f['manifest.ini'] = manifest(version or '1.1.0')
  f['WHK_AILineStudio.lua'] = '-- principal v1.1'
  f['src/core/a.lua'] = '-- a v1.1'
  f['src/core/b.lua'] = '-- b, nouveau'
  return f
end

local function sorted(tbl)
  local keys = {}
  for k in pairs(tbl) do
    keys[#keys + 1] = k
  end
  table.sort(keys)
  return keys
end

local function appPath(rel)
  return APP .. '\\' .. rel:gsub('/', '\\')
end

local function fresh()
  local fs = mockfs.new():install()
  for rel, data in pairs(OLD) do
    fs:put(appPath(rel), data)
  end
  fs.dirs[(STATE:lower())] = true
  return fs
end

-- Paquet : entrées sous apps/lua/WHK_AILineStudio/ (dossiers compris), ou liste brute d'entrées.
local function zipOf(files, raw)
  local entries = raw or {}
  if not raw then
    entries[1] = { updater.ZIP_PREFIX }
    for _, rel in ipairs(sorted(files)) do
      entries[#entries + 1] = { updater.ZIP_PREFIX .. rel, files[rel] }
    end
  end
  return mockfs.zip(entries)
end

-- Publie une release simulée. opts : version, files, raw (entrées brutes), sha (texte d'empreinte), size, zipURL.
local function publish(fs, opts)
  opts = opts or {}
  local version = opts.version or '1.1.0'
  local tag = 'v' .. version
  local zipName = 'WHK_AILineStudio-' .. version .. '.zip'
  local shaName = 'WHK_AILineStudio-' .. version .. '.sha256'
  local data = zipOf(opts.files or newFiles(version), opts.raw)
  local release = {
    tag_name = tag,
    draft = false,
    prerelease = false,
    html_url = 'https://github.com/' .. updater.REPO .. '/releases/tag/' .. tag,
    published_at = '2026-12-20T10:00:00Z',
    body = '## Nouveautés\n- **Packs** de langue\n',
    assets = {
      {
        name = zipName,
        browser_download_url = opts.zipURL or (DL .. tag .. '/' .. zipName),
        size = opts.size or #data,
      },
      { name = shaName, browser_download_url = DL .. tag .. '/' .. shaName, size = 90 },
    },
  }
  fs.web[updater.API_LATEST] = { status = 200, body = json.encode(release) }
  fs.web[DL .. tag .. '/' .. shaName] =
    { status = 200, body = opts.sha or (sha256.hex(data) .. '  ' .. zipName .. '\n') }
  fs.web[DL .. tag .. '/' .. zipName] = { status = 200, body = data }
  return data
end

local function snapshot(fs)
  local out = {}
  local prefix = APP:lower() .. '\\'
  for k, f in pairs(fs.files) do
    if k:sub(1, #prefix) == prefix then
      out[k:sub(#prefix + 1):gsub('\\', '/')] = f.data
    end
  end
  return out
end

local function sameApp(fs, files, msg)
  local got = snapshot(fs)
  local want = {}
  for rel, data in pairs(files) do
    want[rel:lower()] = data
  end
  for rel, data in pairs(want) do
    t.eq(got[rel], data, (msg or '') .. ' ' .. rel)
  end
  for rel in pairs(got) do
    t.ok(want[rel] ~= nil, (msg or '') .. ' fichier en trop : ' .. rel)
  end
end

local function finish(u)
  local guard = 0
  while u.phase == 'backingUp' do
    updater.step(u)
    guard = guard + 1
    assert(guard < 1000, 'sauvegarde sans fin')
  end
end

local function update(u)
  t.ok(updater.check(u), 'vérification lancée')
  t.eq(u.phase, 'available')
  t.ok(updater.download(u), 'téléchargement lancé')
  if u.phase ~= 'ready' then
    return false
  end
  t.ok(updater.install(u))
  finish(u)
  return true
end

-- Toute modification du disque est sous le dossier de l'app ou sous le dossier de travail.
local function writesInside(fs)
  local app, work = APP:lower() .. '\\', WORK:lower()
  for _, m in ipairs(fs:mutations()) do
    t.ok(m.path:sub(1, #app) == app or m.path:sub(1, #work) == work, 'écriture hors des dossiers permis : ' .. m.path)
  end
end

local function noWrite(fs)
  t.eq(#fs:mutations(), 0, 'aucune écriture')
end

local function requestsClean(fs)
  for _, r in ipairs(fs.requests) do
    t.ok(updater.allowedURL(r.url, updater.REPO), 'adresse permise : ' .. r.url)
    for k in pairs(r.headers) do
      t.ok(k == 'User-Agent' or k == 'Accept', 'en-tête inattendu : ' .. k)
    end
    t.eq(r.headers['User-Agent'], 'WHK-AILineStudio')
  end
end

return function(test)
  test('versions, adresses, empreinte, chemins du paquet', function()
    t.ok(updater.newer('1.10.0', '1.9.9'))
    t.ok(updater.newer('v2.0.0', '1.99.99'))
    t.ok(not updater.newer('1.0.0', '1.0.0'))
    t.ok(not updater.newer('2026', '1.0.0'), 'numéro sans points refusé')
    t.eq(updater.manifestVersion(manifest('1.2.3')), '1.2.3')
    t.eq(updater.manifestVersion('\239\187\191' .. manifest('1.2.4')), '1.2.4', 'BOM toléré')
    t.eq(updater.manifestVersion('[OTHER]\nVERSION = 9.9.9\n'), nil, 'autre section ignorée')
    local R = updater.REPO
    t.ok(updater.allowedURL('https://api.github.com/repos/' .. R .. '/releases/latest', R))
    t.ok(updater.allowedURL(DL .. 'v1.1.0/WHK_AILineStudio-1.1.0.zip', R))
    t.ok(not updater.allowedURL('http://api.github.com/repos/' .. R .. '/releases/latest', R), 'HTTP refusé')
    t.ok(not updater.allowedURL('https://evil.example/repos/' .. R .. '/x', R), 'autre hôte refusé')
    t.ok(not updater.allowedURL('https://github.com/autre/depot/releases/download/v1/x.zip', R), 'autre dépôt')
    t.ok(not updater.allowedURL(DL .. 'v1/../../x.zip', R), '« .. » refusé')
    t.ok(not updater.allowedURL(DL .. 'v1/x zip', R), 'espace refusée')
    local h = ('a'):rep(64)
    t.eq(updater.digest(h .. '  WHK_AILineStudio-1.1.0.zip\n', 'WHK_AILineStudio-1.1.0.zip'), h)
    t.eq(updater.digest(h .. ' *WHK_AILineStudio-1.1.0.zip', 'WHK_AILineStudio-1.1.0.zip'), h)
    t.eq(updater.digest(h .. '  autre.zip', 'WHK_AILineStudio-1.1.0.zip'), nil, 'autre nom refusé')
    t.eq(updater.digest(('a'):rep(63) .. '  WHK_AILineStudio-1.1.0.zip', 'WHK_AILineStudio-1.1.0.zip'), nil)
    for _, bad in ipairs({
      '../x.lua',
      'src/../../x.lua',
      '/abs.lua',
      'C:/x.lua',
      'src\\x.lua',
      'CON.lua',
      'src/nul.txt',
      'x.lua.',
      'x.lua ',
      'a//b.lua',
    }) do
      t.ok(not updater.safeRel(bad), 'chemin refusé : ' .. bad)
    end
    t.ok(updater.safeRel('src/core/notes..md'), '« .. » dans un nom permis')
    local P = updater.ZIP_PREFIX
    local base = {}
    for _, r in ipairs(updater.REQUIRED) do
      base[#base + 1] = P .. r
    end
    t.ok(updater.checkEntries(base), 'paquet minimal accepté')
    local function with(extra)
      local l = {}
      for _, e in ipairs(base) do
        l[#l + 1] = e
      end
      l[#l + 1] = extra
      return l
    end
    t.eq(updater.checkEntries(with(P .. 'tools/x.exe')), nil, 'extension refusée')
    t.eq(updater.checkEntries(with(P .. 'SRC/CORE/UPDATER.LUA')), nil, 'doublon à la casse près')
    t.eq(updater.checkEntries(with('apps/lua/AutreApp/x.lua')), nil, 'hors du dossier de l’app')
    t.eq(updater.checkEntries(with(P .. '../AutreApp/x.lua')), nil, '« .. »')
    t.eq(updater.checkEntries({ P .. 'manifest.ini' }), nil, 'fichiers indispensables absents')
    t.eq(updater.ordered({ 'manifest.ini', 'WHK_AILineStudio.lua', 'assets/a.png', 'src/z.lua' })[4], 'manifest.ini')
  end)

  test('mise à jour complète : fichiers copiés, sauvegarde, redémarrage, requêtes propres', function()
    local fs = fresh()
    publish(fs)
    local u = updater.new({ appDir = APP, stateDir = STATE })
    t.eq(u.installed, '1.0.0')
    t.eq(u.previous, nil)
    t.ok(update(u), 'paquet prêt')
    t.eq(u.phase, 'installed', u.error and u.error.key)
    t.eq(u.installed, '1.1.0')
    t.eq(u.previous, '1.0.0')
    t.eq(u.progress, 1)
    t.eq(u.release.notes[1], 'Nouveautés')
    t.eq(u.release.published, '2026-12-20')
    sameApp(fs, newFiles('1.1.0'), 'après mise à jour')
    t.ok(not fs:get(WORK .. '\\installing.json'), 'repère levé')
    t.ok(fs:get(WORK .. '\\backup\\index.json'), 'index de sauvegarde écrit')
    t.eq(fs:get(WORK .. '\\backup\\files\\src\\core\\a.lua'), '-- a v1')
    t.ok(not fs:get(WORK .. '\\backup\\files\\assets\\fonts\\Barlow.ttf'), 'fichier identique non sauvegardé')
    t.eq(fs.watchPaused, false, 'rechargement en direct rétabli')
    for k in pairs(fs.files) do
      t.ok(not k:find('%.whk%.'), 'temporaire restant : ' .. k)
    end
    t.ok(updater.restart(u))
    t.eq(fs.restarts, 1)
    writesInside(fs)
    requestsClean(fs)
    -- Nouvelle instance (après redémarrage) : version et retour arrière proposés.
    local u2 = updater.new({ appDir = APP, stateDir = STATE })
    t.eq(u2.installed, '1.1.0')
    t.eq(u2.previous, '1.0.0')
    mockfs.uninstall()
  end)

  test('retour arrière manuel : même contenu et même liste de fichiers qu’avant', function()
    local fs = fresh()
    publish(fs)
    local u = updater.new({ appDir = APP, stateDir = STATE })
    update(u)
    t.ok(updater.rollback(u), u.error and u.error.key)
    t.eq(u.phase, 'rolledBack')
    t.eq(u.installed, '1.0.0')
    t.eq(u.previous, nil)
    sameApp(fs, OLD, 'après retour arrière')
    t.ok(not fs:get(WORK .. '\\installing.json'))
    t.ok(updater.restart(u))
    -- Plus de sauvegarde valable pour la version revenue.
    local u2 = updater.new({ appDir = APP, stateDir = STATE })
    t.eq(u2.previous, nil)
    t.ok(not updater.rollback(u2))
    t.eq(u2.error.key, 'update.err.noBackup')
    writesInside(fs)
    mockfs.uninstall()
  end)

  test('empreinte fausse : refusée, rien écrit', function()
    local fs = fresh()
    publish(fs, { sha = ('0'):rep(64) .. '  WHK_AILineStudio-1.1.0.zip' })
    local u = updater.new({ appDir = APP, stateDir = STATE })
    update(u)
    t.eq(u.phase, 'failed')
    t.eq(u.error.key, 'update.err.hash')
    noWrite(fs)
    sameApp(fs, OLD)
    mockfs.uninstall()
  end)

  test('taille différente de celle annoncée, empreinte illisible : refusées', function()
    local fs = fresh()
    publish(fs, { size = 12 })
    local u = updater.new({ appDir = APP, stateDir = STATE })
    update(u)
    t.eq(u.error.key, 'update.err.size')
    publish(fs, { sha = 'pas une empreinte' })
    u = updater.new({ appDir = APP, stateDir = STATE })
    update(u)
    t.eq(u.error.key, 'update.err.format')
    noWrite(fs)
    mockfs.uninstall()
  end)

  test('paquets piégés : chemins, extensions, manifeste, version : refusés, rien écrit', function()
    local P = updater.ZIP_PREFIX
    local function rawWith(extra)
      local files = newFiles('1.1.0')
      local raw = {}
      for _, rel in ipairs(sorted(files)) do
        raw[#raw + 1] = { P .. rel, files[rel] }
      end
      raw[#raw + 1] = extra
      return raw
    end
    local cases = {
      { rawWith({ P .. '../SpotterEngineer/src/update.lua', 'x' }), 'update.err.content.path' },
      { rawWith({ P .. 'src/../../../x.lua', 'x' }), 'update.err.content.path' },
      { rawWith({ '/Windows/System32/x.lua', 'x' }), 'update.err.content.outside' },
      { rawWith({ 'C:/x.lua', 'x' }), 'update.err.content.outside' },
      { rawWith({ P .. 'src\\core\\x.lua', 'x' }), 'update.err.content.path' },
      { rawWith({ P .. 'bin/run.exe', 'MZ' }), 'update.err.content.type' },
      { rawWith({ P .. 'src/core/AUX.lua', 'x' }), 'update.err.content.path' },
      { rawWith({ P .. 'SRC/CORE/A.LUA', 'x' }), 'update.err.content.duplicate' },
    }
    for i, c in ipairs(cases) do
      local fs = fresh()
      publish(fs, { raw = c[1] })
      local u = updater.new({ appDir = APP, stateDir = STATE })
      update(u)
      t.eq(u.phase, 'failed', 'cas ' .. i)
      t.eq(u.error.key, c[2], 'cas ' .. i)
      noWrite(fs)
      mockfs.uninstall()
    end
    -- Manifeste du paquet à une autre version que la release.
    local fs = fresh()
    local u = updater.new({ appDir = APP, stateDir = STATE })
    local files = newFiles('1.1.0')
    files['manifest.ini'] = manifest('1.2.0')
    publish(fs, { files = files })
    update(u)
    t.eq(u.error.key, 'update.err.manifest')
    -- Fichier indispensable absent.
    files = newFiles('1.1.0')
    files['src/core/updater.lua'] = nil
    publish(fs, { files = files })
    u = updater.new({ appDir = APP, stateDir = STATE })
    update(u)
    t.eq(u.error.key, 'update.err.content.required')
    t.eq(u.error.params.file, 'src/core/updater.lua')
    noWrite(fs)
    mockfs.uninstall()
  end)

  test('release hors du dépôt, brouillon, version plus ancienne : rien proposé', function()
    local fs = fresh()
    publish(fs, { zipURL = 'https://evil.example/WHK_AILineStudio-1.1.0.zip' })
    local u = updater.new({ appDir = APP, stateDir = STATE })
    updater.check(u)
    t.eq(u.phase, 'failed')
    t.eq(u.error.key, 'update.err.format')
    publish(fs, { version = '1.0.0' })
    updater.check(u)
    t.eq(u.phase, 'upToDate')
    t.ok(not updater.download(u), 'rien à télécharger')
    publish(fs, { version = '0.9.0', files = newFiles('0.9.0') })
    updater.check(u)
    t.eq(u.phase, 'upToDate')
    local rel = json.decode(fs.web[updater.API_LATEST].body)
    rel.draft = true
    fs.web[updater.API_LATEST].body = json.encode(rel)
    updater.check(u)
    t.eq(u.error.key, 'update.err.format')
    fs.web[updater.API_LATEST] = { status = 404, body = '{}' }
    updater.check(u)
    t.eq(u.phase, 'none')
    fs.web[updater.API_LATEST] = { status = 403, body = '{}' }
    updater.check(u)
    t.eq(u.error.key, 'update.err.rate')
    fs.web[updater.API_LATEST] = { err = 'timeout' }
    updater.check(u)
    t.eq(u.error.key, 'update.err.network')
    fs.web[updater.API_LATEST] = { status = 200, body = '{ pas du json' }
    updater.check(u)
    t.eq(u.error.key, 'update.err.format')
    noWrite(fs)
    mockfs.uninstall()
  end)

  test('panne au milieu de la copie : retour arrière complet', function()
    local fs = fresh()
    publish(fs)
    -- Copie : src/core/a.lua, src/core/b.lua, puis WHK_AILineStudio.lua qui échoue, manifeste jamais écrit.
    fs:fail('write', 'apps\\lua\\whk_ailinestudio\\whk_ailinestudio.lua.whk.tmp')
    local u = updater.new({ appDir = APP, stateDir = STATE })
    update(u)
    t.eq(u.phase, 'failed')
    t.eq(u.error.key, 'update.err.copy')
    t.eq(u.error.params.file, 'WHK_AILineStudio.lua')
    t.ok(u.rolledBack)
    t.eq(u.installed, '1.0.0')
    sameApp(fs, OLD, 'après panne')
    t.ok(not fs:get(WORK .. '\\installing.json'), 'repère levé')
    t.eq(fs.watchPaused, false)
    writesInside(fs)
    -- Manifeste verrouillé (dernier fichier) : même retour arrière.
    fs:clearFailures()
    fs:fail('moveto', 'apps\\lua\\whk_ailinestudio\\manifest.ini', 'verrouillé', true)
    u = updater.new({ appDir = APP, stateDir = STATE })
    update(u)
    t.eq(u.error.key, 'update.err.copy')
    sameApp(fs, OLD, 'manifeste verrouillé')
    mockfs.uninstall()
  end)

  test('sauvegarde impossible : rien copié dans l’app', function()
    local fs = fresh()
    publish(fs)
    fs:fail('write', 'whk_ailinestudio-update\\backup\\files\\src\\core\\a.lua')
    local u = updater.new({ appDir = APP, stateDir = STATE })
    update(u)
    t.eq(u.error.key, 'update.err.write')
    sameApp(fs, OLD)
    local app = APP:lower() .. '\\'
    for _, m in ipairs(fs:mutations()) do
      t.ok(m.path:sub(1, #app) ~= app, 'écriture dans l’app : ' .. m.path)
    end
    mockfs.uninstall()
  end)

  -- Numéro (relatif au début de la copie) de la première opération qui vérifie pred(op, chemin), relevé sur une
  -- exécution témoin identique.
  local function opNumber(pred)
    local probe = fresh()
    publish(probe)
    local u0 = updater.new({ appDir = APP, stateDir = STATE })
    t.ok(updater.check(u0) and updater.download(u0) and updater.install(u0))
    local before = probe.ops
    local mark
    local orig = probe.check
    probe.check = function(self, op, path, partial)
      if not mark and pred(op, path:lower()) then
        mark = self.ops + 1 - before
      end
      return orig(self, op, path, partial)
    end
    finish(u0)
    mockfs.uninstall()
    return assert(mark, 'opération repérée')
  end

  local function crashThenRecover(pred, check)
    local mark = opNumber(pred)
    local fs = fresh()
    publish(fs)
    local u = updater.new({ appDir = APP, stateDir = STATE })
    t.ok(updater.check(u) and updater.download(u) and updater.install(u))
    fs.crashAt = fs.ops + mark
    local ok, e = pcall(finish, u)
    t.ok(not ok and tostring(e):find('CRASH'), 'plantage simulé')
    t.ok(fs:get(WORK .. '\\installing.json'), 'repère présent après le plantage')
    check(fs)
    -- Lancement suivant.
    local r = updater.recover(APP, STATE)
    t.eq(r.outcome, 'restored')
    t.ok(r.restart)
    sameApp(fs, OLD, 'après reprise')
    t.ok(not fs:get(WORK .. '\\installing.json'))
    t.eq(updater.recover(APP, STATE), nil, 'plus rien à reprendre')
    writesInside(fs)
    mockfs.uninstall()
  end

  test('jeu fermé pendant la copie : reprise au lancement (version d’avant remise)', function()
    crashThenRecover(function(op, path)
      return op == 'write' and path:find('whk_ailinestudio\\whk_ailinestudio.lua.whk.tmp', 1, true) ~= nil
    end, function(fs)
      t.eq(fs:get(appPath('src/core/a.lua')), '-- a v1.1', 'copie à moitié faite')
    end)
  end)

  test('jeu fermé pendant le remplacement du manifeste : manifeste d’avant toujours là, puis reprise', function()
    crashThenRecover(function(op, path)
      return op == 'move' and path:find('whk_ailinestudio\\manifest.ini.whk.tmp', 1, true) ~= nil
    end, function(fs)
      t.eq(fs:get(appPath('manifest.ini')), manifest('1.0.0'), 'manifeste jamais absent')
      t.eq(fs:get(appPath('WHK_AILineStudio.lua')), '-- principal v1.1')
    end)
  end)

  test('reprise : manifeste illisible -> repère gardé, rien copié', function()
    local fs = fresh()
    publish(fs)
    local u = updater.new({ appDir = APP, stateDir = STATE })
    update(u)
    fs:put(WORK .. '\\installing.json', json.encode({ kind = 'update', from = '1.0.0', to = '1.1.0' }))
    fs:put(appPath('manifest.ini'), 'illisible')
    local before = #fs:mutations()
    local r = updater.recover(APP, STATE)
    t.eq(r.outcome, 'failed')
    t.eq(#fs:mutations(), before, 'rien écrit')
    t.ok(fs:get(WORK .. '\\installing.json'), 'repère gardé')
    mockfs.uninstall()
  end)

  test('reprise : copie déjà finie (manifeste à la version visée) -> repère levé seulement', function()
    local fs = fresh()
    publish(fs)
    local u = updater.new({ appDir = APP, stateDir = STATE })
    update(u)
    fs:put(WORK .. '\\installing.json', json.encode({ kind = 'update', from = '1.0.0', to = '1.1.0' }))
    local r = updater.recover(APP, STATE)
    t.eq(r.outcome, 'finished')
    sameApp(fs, newFiles('1.1.0'))
    -- Repère illisible : rien n'est copié.
    fs:put(WORK .. '\\installing.json', 'n’importe quoi')
    r = updater.recover(APP, STATE)
    t.eq(r.outcome, 'failed')
    sameApp(fs, newFiles('1.1.0'))
    mockfs.uninstall()
  end)

  test('annulation et plateforme sans réseau', function()
    local fs = fresh()
    publish(fs)
    fs.webQueue = {}
    local u = updater.new({ appDir = APP, stateDir = STATE })
    updater.check(u)
    t.eq(u.phase, 'checking')
    t.ok(updater.busy(u))
    fs:flushWeb()
    t.eq(u.phase, 'available')
    updater.download(u)
    t.ok(updater.cancel(u))
    t.eq(u.phase, 'available')
    fs:flushWeb()
    fs:flushWeb()
    t.eq(u.phase, 'available', 'réponse tardive ignorée')
    noWrite(fs)
    mockfs.uninstall()
    -- Plateforme par défaut (hors jeu) : erreur « non disponible », jamais d'exception ni d'attente.
    platform.reset()
    local u2 = updater.new({ appDir = APP, stateDir = STATE })
    t.ok(updater.check(u2))
    t.eq(u2.phase, 'failed')
    t.eq(u2.error.key, 'update.err.network')
    t.eq(platform.restartApp(), nil)
    t.eq(platform.openURL('https://example.com'), nil)
    t.eq(platform.setClipboard('x'), nil)
    t.eq(platform.zipList('x'), nil)
    t.eq(platform.pauseWatching(true), nil)
  end)
end
