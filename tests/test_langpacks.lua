-- Packs de langue (PDR §15.4, §18) : catalogue et téléchargements simulés (tests/mockfs.lua), aucune écriture réelle.
local t = require('tests/lib')
local mockfs = require('tests/mockfs')
local i18n = require('src/i18n/init')
local json = require('src/core/json')
local langpacks = require('src/core/langpacks')
local platform = require('src/core/platform')
local settings = require('src/core/settings')
local sha256 = require('src/core/sha256')
local updater = require('src/core/updater')

local SET = 'C:\\Users\\u\\Documents\\Assetto Corsa\\cfg\\apps\\whk_ailinestudio'
local DL = 'https://github.com/' .. langpacks.REPO .. '/releases/download/'

local STRINGS = {
  ['step.edit'] = 'Modifica',
  ['common.ok'] = 'OK',
  ['common.error'] = 'Errore: {message}',
}

local function packText(over)
  local p = { lang = 'it', name = 'Italiano', version = '1.0.0', strings = STRINGS }
  for k, v in pairs(over or {}) do
    p[k] = v
  end
  return json.encode(p)
end

-- Release simulée d'un pack. opts : code, version, text, sha (texte d'empreinte), size, url.
local function releaseOf(fs, opts)
  local code, version = opts.code or 'it', opts.version or '1.0.0'
  local tag = code .. '-' .. version
  local file = 'WHK_AILineStudio-' .. code .. '-' .. version .. '.json'
  local text = opts.text or packText({ lang = code, version = version })
  fs.web[DL .. tag .. '/' .. file] = { status = 200, body = text }
  fs.web[DL .. tag .. '/' .. file .. '.sha256'] =
    { status = 200, body = opts.sha or (sha256.hex(text) .. '  ' .. file .. '\n') }
  return {
    tag_name = tag,
    draft = false,
    prerelease = false,
    assets = {
      { name = file, browser_download_url = opts.url or (DL .. tag .. '/' .. file), size = opts.size or #text },
      { name = file .. '.sha256', browser_download_url = DL .. tag .. '/' .. file .. '.sha256', size = 100 },
    },
  }
end

local function publish(fs, list)
  local rels = {}
  for i, opts in ipairs(list) do
    rels[i] = releaseOf(fs, opts)
  end
  fs.web[langpacks.API] = { status = 200, body = json.encode(rels) }
end

local function fresh()
  local fs = mockfs.new():install()
  fs.dirs[(SET:lower():match('^(.*)\\[^\\]+$'))] = true
  return fs
end

-- Remet i18n dans son état de départ (les langues chargées sont globales au module).
local function resetI18n()
  for _, code in ipairs({ 'it', 'es', 'de' }) do
    i18n.unloadPack(code)
  end
  i18n.setLanguage('en')
end

local function writesInside(fs)
  local base = SET:lower() .. '\\'
  for _, m in ipairs(fs:mutations()) do
    local own = m.op == 'mkdir' and m.path == SET:lower() -- création du dossier des réglages lui-même
    t.ok(own or m.path:sub(1, #base) == base, 'écriture hors du dossier des réglages : ' .. m.path)
  end
end

local function noWrite(fs)
  t.eq(#fs:mutations(), 0, 'aucune écriture')
end

local function requestsClean(fs)
  for _, r in ipairs(fs.requests) do
    t.ok(updater.allowedURL(r.url, langpacks.REPO), 'adresse permise : ' .. r.url)
    for k in pairs(r.headers) do
      t.ok(k == 'User-Agent' or k == 'Accept', 'en-tête inattendu : ' .. k)
    end
  end
end

local function installed(fs)
  return fs:get(SET .. '\\lang\\it.json')
end

return function(test)
  test('installation, langue par défaut, sélecteur limité aux langues installées', function()
    local fs = fresh()
    publish(fs, { { code = 'it' } })
    local m = langpacks.new(SET)
    local st = settings.load(SET)
    t.eq(#langpacks.languages(m), 2, 'anglais et français seulement')
    t.ok(langpacks.check(m))
    t.eq(m.phase, 'ready')
    local rows = langpacks.catalog(m, st)
    t.eq(rows[1].code, 'en')
    t.ok(rows[1].builtin and not rows[1].removable)
    t.eq(rows[3].code, 'it')
    t.eq(rows[3].action, 'install')
    t.ok(langpacks.install(m, 'it'))
    t.eq(m.job.phase, 'done', m.job.error and m.job.error.key)
    t.eq(installed(fs), packText())
    local langs = langpacks.languages(m)
    t.eq(#langs, 3)
    t.eq(langs[3].code, 'it')
    t.eq(langs[3].name, 'Italiano')
    t.eq(langs[3].version, '1.0.0')
    t.eq(langpacks.catalog(m, st)[3].action, nil, 'à jour')
    t.ok(langpacks.setDefault(m, st, 'it'))
    t.eq(i18n.language(), 'it')
    t.eq(i18n.t('step.edit'), 'Modifica')
    t.eq(i18n.t('common.error', { message = 'x' }), 'Errore: x')
    t.eq(settings.load(SET).values.language, 'it', 'réglage enregistré')
    writesInside(fs)
    requestsClean(fs)
    -- Relance : le pack installé est relu et sélectionnable.
    resetI18n()
    local m2 = langpacks.new(SET)
    t.eq(table.concat(langpacks.scan(m2), ','), 'it')
    t.ok(i18n.setLanguage('it'))
    t.eq(i18n.t('step.edit'), 'Modifica')
    resetI18n()
    mockfs.uninstall()
  end)

  test('mise à jour d’un pack installé', function()
    local fs = fresh()
    publish(fs, { { code = 'it' } })
    local m = langpacks.new(SET)
    langpacks.check(m)
    langpacks.install(m, 'it')
    local newer = packText({ version = '1.1.0', strings = { ['step.edit'] = 'Modificare' } })
    publish(fs, { { code = 'it', version = '1.0.0' }, { code = 'it', version = '1.1.0', text = newer } })
    langpacks.check(m)
    local row = langpacks.catalog(m)[3]
    t.eq(row.action, 'update')
    t.eq(row.available, '1.1.0')
    t.eq(row.installed, '1.0.0')
    t.ok(langpacks.install(m, 'it'))
    t.eq(m.job.phase, 'done')
    t.eq(installed(fs), newer)
    t.ok(i18n.setLanguage('it'))
    t.eq(i18n.t('step.edit'), 'Modificare')
    t.eq(i18n.t('common.ok'), 'OK', 'clé absente du nouveau pack : anglais')
    resetI18n()
    mockfs.uninstall()
  end)

  test('empreinte fausse : refusé, rien écrit', function()
    local fs = fresh()
    publish(fs, { { code = 'it', sha = ('0'):rep(64) .. '  WHK_AILineStudio-it-1.0.0.json' } })
    local m = langpacks.new(SET)
    langpacks.check(m)
    t.ok(langpacks.install(m, 'it'))
    t.eq(m.job.phase, 'failed')
    t.eq(m.job.error.key, 'langs.err.hash')
    noWrite(fs)
    t.eq(#langpacks.languages(m), 2)
    resetI18n()
    mockfs.uninstall()
  end)

  test('packs piégés : refusés sans rien écrire', function()
    local huge = {}
    for k, v in pairs(STRINGS) do
      huge[k] = v
    end
    huge['step.edit'] = ('a'):rep(i18n.MAX_VALUE + 1)
    local unknown = { ['step.edit'] = 'Modifica', ['clé.inconnue'] = 'x' }
    local cases = {
      { packText({ strings = unknown }), 'langs.err.pack.keys', 'clé inconnue' },
      { packText({ strings = huge }), 'langs.err.pack.keys', 'valeur géante' },
      { packText({ strings = { ['common.error'] = 'Errore: {autre}' } }), 'langs.err.pack.keys', 'paramètre changé' },
      { packText({ strings = { ['step.edit'] = 5 } }), 'langs.err.pack.keys', 'valeur non texte' },
      { 'return { lang = "it", strings = { ["step.edit"] = os.execute("x") } }', 'langs.err.pack.json', 'code Lua' },
      { '{"lang":"it","strings":{"step.edit":"x"', 'langs.err.pack.json', 'JSON tronqué' },
      { packText({ lang = 'es' }), 'langs.err.mismatch', 'autre langue' },
      { packText({ version = '9.9.9' }), 'langs.err.mismatch', 'autre version' },
      { packText({ lang = 'en' }), 'langs.err.pack.lang', 'anglais remplacé' },
      { packText({ lang = 'fr' }), 'langs.err.pack.lang', 'français intégré remplacé' },
      { packText({ name = 'Ital\niano' }), 'langs.err.pack.name', 'nom avec contrôle' },
      { packText({ name = json.null }), 'langs.err.pack.name', 'nom absent' },
      { packText({ strings = 'x' }), 'langs.err.pack.strings', 'textes absents' },
      { '[' .. ('['):rep(100), 'langs.err.pack.json', 'imbrication profonde' },
    }
    for _, c in ipairs(cases) do
      local fs = fresh()
      publish(fs, { { code = 'it', text = c[1] } })
      local m = langpacks.new(SET)
      langpacks.check(m)
      t.ok(langpacks.install(m, 'it'), c[3])
      t.eq(m.job.phase, 'failed', c[3])
      t.eq(m.job.error.key, c[2], c[3])
      noWrite(fs)
      t.eq(#i18n.available(), 2, c[3] .. ' : aucune langue chargée')
      resetI18n()
      mockfs.uninstall()
    end
  end)

  test('pack trop gros : écarté du catalogue, ou refusé au téléchargement', function()
    local fs = fresh()
    local big = packText({ name = 'Italiano', strings = STRINGS }):gsub('}$', '') .. (' '):rep(i18n.MAX_PACK) .. '}'
    publish(fs, { { code = 'it', text = big } })
    local m = langpacks.new(SET)
    langpacks.check(m)
    t.eq(langpacks.offer(m, 'it'), nil, 'taille annoncée trop grande : non proposé')
    local ok, e = langpacks.install(m, 'it')
    t.ok(not ok)
    t.eq(e.key, 'langs.err.notPublished')
    -- Taille annoncée petite, fichier réel énorme.
    publish(fs, { { code = 'it', text = big, size = 100 } })
    langpacks.check(m)
    t.ok(langpacks.install(m, 'it'))
    t.eq(m.job.error.key, 'langs.err.size')
    noWrite(fs)
    resetI18n()
    mockfs.uninstall()
  end)

  test('catalogue : adresses hors dépôt, codes inconnus, brouillons écartés', function()
    local fs = fresh()
    publish(fs, {
      { code = 'it', url = 'https://evil.example/WHK_AILineStudio-it-1.0.0.json' },
      { code = 'pt' },
      { code = 'fr' },
      { code = 'en' },
      { code = 'de' },
    })
    local list = json.decode(fs.web[langpacks.API].body)
    list[#list + 1] = { tag_name = 'es-1.0.0', draft = true, assets = list[5].assets }
    fs.web[langpacks.API].body = json.encode(list)
    local m = langpacks.new(SET)
    langpacks.check(m)
    t.eq(m.remote.it, nil, 'adresse hors dépôt')
    t.eq(m.remote.pt, nil, 'code hors des langues prévues')
    t.eq(m.remote.fr, nil, 'langue intégrée')
    t.eq(m.remote.en, nil)
    t.eq(m.remote.es, nil, 'brouillon')
    t.ok(m.remote.de)
    fs.web[langpacks.API] = { status = 429, body = '' }
    langpacks.check(m)
    t.eq(m.error.key, 'langs.err.rate')
    fs.web[langpacks.API] = { status = 200, body = '{"pas":"une liste"' }
    langpacks.check(m)
    t.eq(m.error.key, 'langs.err.format')
    noWrite(fs)
    requestsClean(fs)
    mockfs.uninstall()
  end)

  test('désinstallation : anglais et français refusés, pack retiré, retour à l’anglais', function()
    local fs = fresh()
    publish(fs, { { code = 'it' } })
    local m = langpacks.new(SET)
    local st = settings.load(SET)
    local ok, e = langpacks.uninstall(m, 'en', st)
    t.ok(not ok)
    t.eq(e.key, 'langs.err.english')
    ok, e = langpacks.uninstall(m, 'fr', st)
    t.ok(not ok)
    t.eq(e.key, 'langs.err.builtin')
    ok, e = langpacks.uninstall(m, 'it', st)
    t.ok(not ok)
    t.eq(e.key, 'langs.err.notInstalled')
    ok, e = langpacks.uninstall(m, '../settings', st)
    t.ok(not ok, 'code piégé')
    t.eq(e.key, 'langs.err.notInstalled')
    noWrite(fs)
    ok, e = langpacks.install(m, 'en')
    t.ok(not ok)
    t.eq(e.key, 'langs.err.english')
    langpacks.check(m)
    langpacks.install(m, 'it')
    t.ok(langpacks.setDefault(m, st, 'it'))
    t.ok(langpacks.uninstall(m, 'it', st))
    t.eq(installed(fs), nil, 'fichier retiré')
    t.eq(i18n.language(), 'en')
    t.eq(settings.get(st, 'language'), 'en')
    t.eq(settings.load(SET).values.language, 'en', 'réglage enregistré')
    t.eq(#langpacks.languages(m), 2)
    t.ok(not langpacks.setDefault(m, st, 'it'), 'langue désinstallée non sélectionnable')
    writesInside(fs)
    resetI18n()
    mockfs.uninstall()
  end)

  test('lancement : seuls les packs valides de leur propre code sont chargés', function()
    local fs = fresh()
    fs:put(SET .. '\\lang\\it.json', packText())
    -- es.json annonce l'italien : ignoré, sans remplacer l'italien déjà chargé.
    fs:put(SET .. '\\lang\\es.json', packText({ strings = { ['step.edit'] = 'piège' } }))
    fs:put(SET .. '\\lang\\de.json', '{ cassé')
    fs:put(SET .. '\\lang\\pt.json', packText({ lang = 'pt' }))
    fs:put(SET .. '\\lang\\fr.json', packText({ lang = 'fr' }))
    fs:put(SET .. '\\lang\\it.json.whk.tmp', 'reste')
    local m = langpacks.new(SET)
    t.eq(table.concat(langpacks.scan(m), ','), 'it')
    t.eq(m.ignored.es, 'code')
    t.eq(m.ignored.de, 'json')
    t.eq(m.ignored.pt, nil, 'code hors liste : pas même lu')
    t.ok(i18n.setLanguage('it'))
    t.eq(i18n.t('step.edit'), 'Modifica')
    t.ok(i18n.setLanguage('fr'))
    t.eq(i18n.t('step.edit'), 'Éditer', 'français intégré intact')
    t.ok(not i18n.setLanguage('es'))
    t.ok(not i18n.setLanguage('de'))
    -- Pack installé contenant une clé retirée de l'app : relu sans la clé (lecture non stricte).
    fs:put(SET .. '\\lang\\it.json', packText({ strings = { ['step.edit'] = 'Modifica', ['vieille.clé'] = 'x' } }))
    resetI18n()
    t.eq(table.concat(langpacks.scan(langpacks.new(SET)), ','), 'it')
    noWrite(fs)
    resetI18n()
    mockfs.uninstall()
  end)

  test('réseau indisponible, installation concurrente, pas de dossier de réglages', function()
    platform.reset()
    local m = langpacks.new(SET)
    t.ok(langpacks.check(m))
    t.eq(m.phase, 'failed')
    t.eq(m.error.key, 'langs.err.network')
    local m0 = langpacks.new(nil)
    t.eq(#langpacks.scan(m0), 0)
    m0.remote = { it = { code = 'it' } }
    local ok, e = langpacks.install(m0, 'it')
    t.ok(not ok)
    t.eq(e.key, 'langs.err.noDir')
    local fs = fresh()
    publish(fs, { { code = 'it' }, { code = 'de' } })
    fs.webQueue = {}
    local m2 = langpacks.new(SET)
    langpacks.check(m2)
    fs:flushWeb()
    t.ok(langpacks.install(m2, 'it'))
    ok, e = langpacks.install(m2, 'de')
    t.ok(not ok)
    t.eq(e.key, 'langs.err.busy')
    fs:flushWeb()
    fs:flushWeb()
    t.eq(m2.job.phase, 'done')
    langpacks.dismiss(m2)
    t.eq(m2.job, nil)
    resetI18n()
    mockfs.uninstall()
  end)
end
