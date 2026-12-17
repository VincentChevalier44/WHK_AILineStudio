-- Mise à jour de l'app depuis GitHub (PDR §15.8, V-17), sur le modèle de SpotterEngineer (src/update.lua,
-- src/remote.lua) : vérification manuelle seulement (rien ne part sans clic), dernière release du dépôt officiel,
-- empreinte puis paquet, contenu vérifié, sauvegarde de la version courante, copie fichier par fichier (manifeste en
-- dernier), retour arrière automatique en cas d'échec, retour arrière manuel, redémarrage.
-- Machine à états pure pilotée par l'interface : réseau, zip, empreinte et fichiers passent par src/core/platform.
-- Adresses codées en dur, HTTPS, api.github.com et adresses de release du dépôt seulement ; aucune donnée de
-- l'utilisateur n'est envoyée (en-têtes : User-Agent générique et Accept, rien d'autre).
-- L'empreinte vient de la même release que le paquet : elle garantit le transport, pas l'éditeur (aucune signature),
-- d'où l'adresse exacte exigée, l'installation sur clic seulement et jamais vers une version plus ancienne.
-- Écritures : dans le dossier de l'app (copie finale, retour arrière) et dans <stateDir>/WHK_AILineStudio-update
-- (sauvegarde, repère), chacune par paths.assertInside. Exception voulue au PDR §3, autorisée par le §15.8.
-- Dossier de travail :
--   backup/index.json     sauvegarde : { from, to, saved = [chemins], created = [chemins] }, écrit en dernier ;
--   backup/files/<chemin> fichiers de l'app que la copie remplace (contenu d'avant) ;
--   installing.json       repère d'une copie en cours { kind = 'update'|'rollback', from, to } (M.recover).
local app_info = require('src/core/app_info')
local atomic = require('src/core/atomic')
local ini = require('src/core/ini_io')
local json = require('src/core/json')
local paths = require('src/core/paths')
local platform = require('src/core/platform')

local M = {}

-- Dépôt officiel : par analogie avec VincentChevalier44/SpotterEngineer, à confirmer à la publication.
M.REPO = 'VincentChevalier44/WHK_AILineStudio'
M.API_LATEST = 'https://api.github.com/repos/' .. M.REPO .. '/releases/latest'
M.PAGE = 'https://github.com/' .. M.REPO .. '/releases'
M.USER_AGENT = 'WHK-AILineStudio'
M.HEADERS_API = { ['User-Agent'] = M.USER_AGENT, ['Accept'] = 'application/vnd.github+json' }
M.HEADERS_FILE = { ['User-Agent'] = M.USER_AGENT }

-- Paquet publié : WHK_AILineStudio-<x.y.z>.zip et son empreinte (.sha256 ou .zip.sha256, format sha256sum) ;
-- entrées sous apps/lua/WHK_AILineStudio/ (comme les paquets de SpotterEngineer).
M.ASSET_PREFIX = 'WHK_AILineStudio-'
M.ZIP_PREFIX = 'apps/lua/WHK_AILineStudio/'
M.WORK = 'WHK_AILineStudio-update'
M.MARKER = 'installing.json'
M.BACKUP = 'backup'
M.INDEX = 'index.json'
M.FILES = 'files'
M.ENTRY = 'WHK_AILineStudio.lua'
M.MANIFEST = 'manifest.ini'
-- Fichiers sans lesquels une version ne pourrait plus démarrer ni se mettre à jour.
M.REQUIRED = { M.MANIFEST, M.ENTRY, 'src/core/updater.lua', 'src/core/platform.lua', 'src/core/platform_csp.lua' }
-- Extensions acceptées dans le paquet (ce que l'app livre : code, manifeste, images, polices, licences).
M.EXTENSIONS = { lua = true, ini = true, png = true, ttf = true, txt = true, md = true, json = true }

M.ZIP_MAX = 32 * 1024 * 1024 -- octets, paquet téléchargé
M.UNPACKED_MAX = 96 * 1024 * 1024 -- octets, total des fichiers lus dans le paquet
M.FILES_MAX = 2000 -- entrées du paquet
M.SHA_MAX = 1024 -- octets, fichier d'empreinte
M.NOTES_LINES = 40 -- lignes de notes de version gardées
M.NOTE_LINE_MAX = 200 -- octets par ligne de notes
M.NOTES_BODY_MAX = 16 * 1024 -- octets du corps de release examinés (coût borné, J9 M3)
M.BACKUP_STEP = 16 -- fichiers sauvegardés par appel de M.step (une image)

---@class updater.Error
---@field key string           -- clé i18n (domaine update)
---@field params table?

---@class updater.Release
---@field version string
---@field tag string
---@field notes string[]
---@field published string
---@field page string
---@field zip {name:string, url:string, size:integer}
---@field sha {name:string, url:string}

---@class updater.State
---@field appDir string
---@field stateDir string
---@field work string
---@field installed string?
---@field phase string
---@field progress number      -- 0..1, opération en cours
---@field error updater.Error?
---@field release updater.Release?
---@field previous string?     -- version rétablie par un retour arrière manuel, ou nil
---@field rolledBack boolean?  -- échec de copie défait automatiquement
---@field gen integer

-- Versions ------------------------------------------------------------------------------------------------------

---Numéro x.y.z (préfixe « v » toléré) -> { x, y, z }, ou nil.
---@param s any
---@return integer[]?
function M.parseVersion(s)
  if type(s) ~= 'string' then
    return nil
  end
  local a, b, c = s:match('^v?(%d+)%.(%d+)%.(%d+)$')
  if not a or #s > 32 then
    return nil
  end
  return { tonumber(a), tonumber(b), tonumber(c) }
end

---a strictement plus récente que b (version illisible : jamais).
---@param a string?
---@param b string?
---@return boolean
function M.newer(a, b)
  local x, y = M.parseVersion(a), M.parseVersion(b)
  if not x or not y then
    return false
  end
  for i = 1, 3 do
    if x[i] ~= y[i] then
      return x[i] > y[i]
    end
  end
  return false
end

---Version écrite dans un manifest.ini ([ABOUT] VERSION), ou nil.
---@param text string?
---@return string?
function M.manifestVersion(text)
  if type(text) ~= 'string' then
    return nil
  end
  local ok, doc = pcall(ini.parse, text)
  if not ok then
    return nil
  end
  local v = ini.get(doc, 'ABOUT', 'VERSION')
  v = v and v:match('^%s*(.-)%s*$')
  return M.parseVersion(v) and v or nil
end

---Version installée : manifeste du dossier de l'app, sinon src/core/app_info.lua.
---@param appDir string?
---@return string
function M.installedVersion(appDir)
  local p = appDir and paths.join(appDir, M.MANIFEST)
  return (p and M.manifestVersion(platform.readFile(p))) or app_info.VERSION
end

-- Adresses et release ---------------------------------------------------------------------------------------------

---Adresse permise : HTTPS, api.github.com/repos/<repo>/ ou github.com/<repo>/releases/download/, caractères
---d'adresse simples, sans « .. » ni « // » après le préfixe.
---@param url any
---@param repo string
---@return boolean
function M.allowedURL(url, repo)
  if type(url) ~= 'string' or #url > 512 then
    return false
  end
  for _, prefix in ipairs({
    'https://api.github.com/repos/' .. repo .. '/',
    'https://github.com/' .. repo .. '/releases/download/',
  }) do
    if url:sub(1, #prefix) == prefix then
      local rest = url:sub(#prefix + 1)
      return rest ~= ''
        and rest:match('^[%w%._%-/%?=&]+$') ~= nil
        and not rest:find('..', 1, true)
        and not rest:find('//', 1, true)
    end
  end
  return false
end

---Adresse de téléchargement d'un fichier d'une release.
---@param repo string
---@param tag string
---@param name string
---@return string
function M.assetURL(repo, tag, name)
  return 'https://github.com/' .. repo .. '/releases/download/' .. tag .. '/' .. name
end

local function str(v)
  return type(v) == 'string' and v or nil
end

---Fichiers d'une release (réponse de l'API décodée) : seuls ceux dont le nom est attendu et dont l'adresse est
---exactement celle du tag dans ce dépôt. names : nom -> rôle. Renvoie rôle -> { name, url, size }.
---@param data table
---@param repo string
---@param tag string
---@param names table<string,string>
---@return table<string,{name:string, url:string, size:integer}>
function M.assets(data, repo, tag, names)
  local out = {}
  if type(data.assets) ~= 'table' then
    return out
  end
  for _, asset in ipairs(data.assets) do
    local name = type(asset) == 'table' and str(asset.name)
    local url = type(asset) == 'table' and str(asset.browser_download_url)
    local role = name and names[name]
    if role and url == M.assetURL(repo, tag, name) and M.allowedURL(url, repo) then
      out[role] = { name = name, url = url, size = math.floor(tonumber(asset.size) or 0) }
    end
  end
  return out
end

-- Coupe un texte UTF-8 à n octets au plus, jamais au milieu d'un caractère.
local function cut(text, n)
  if #text <= n then
    return text
  end
  local i = n
  while i > 0 do
    local b = text:byte(i + 1)
    if not b or b < 0x80 or b >= 0xC0 then
      break
    end
    i = i - 1
  end
  return text:sub(1, i)
end

---Notes de version (corps de la release) : balises Markdown simples retirées, lignes et longueur bornées.
---@param body any
---@return string[]
function M.notes(body)
  local out = {}
  if type(body) ~= 'string' then
    return out
  end
  -- Corps et lignes coupés AVANT les substitutions : un long blanc sans fin de ligne rendait « %s+$ » quadratique.
  body = body:sub(1, M.NOTES_BODY_MAX)
  for raw in (body:gsub('\r', '') .. '\n'):gmatch('([^\n]*)\n') do
    raw = raw:sub(1, 4 * M.NOTE_LINE_MAX)
    local line = raw:gsub('^%s*#+%s*', ''):gsub('%*%*', ''):gsub('`', ''):gsub('%c', ' '):gsub('%s+$', '')
    if #line > M.NOTE_LINE_MAX then
      line = cut(line, M.NOTE_LINE_MAX - 3) .. '...'
    end
    if line ~= '' or (#out > 0 and out[#out] ~= '') then
      out[#out + 1] = line
    end
    if #out >= M.NOTES_LINES then
      break
    end
  end
  while #out > 0 and out[#out] == '' do
    out[#out] = nil
  end
  return out
end

---Dernière release (réponse de api.github.com/…/releases/latest décodée) -> release, ou nil.
---@param data any
---@return updater.Release?
function M.release(data)
  if type(data) ~= 'table' or data.draft == true or data.prerelease == true then
    return nil
  end
  local tag = str(data.tag_name)
  if not tag or not tag:match('^[%w%._%-]+$') or not M.parseVersion(tag) then
    return nil
  end
  local version = tag:gsub('^v', '')
  local zipName = M.ASSET_PREFIX .. version .. '.zip'
  local found = M.assets(data, M.REPO, tag, {
    [zipName] = 'zip',
    [zipName .. '.sha256'] = 'sha',
    [M.ASSET_PREFIX .. version .. '.sha256'] = 'sha',
  })
  if not found.zip or not found.sha or found.zip.size <= 0 or found.zip.size > M.ZIP_MAX then
    return nil
  end
  local html = str(data.html_url)
  local published = str(data.published_at)
  return {
    version = version,
    tag = tag,
    notes = M.notes(data.body),
    published = published and published:match('^%d%d%d%d%-%d%d%-%d%d') or '',
    page = (html and html:sub(1, #M.PAGE + 1) == M.PAGE .. '/' and html:match('^[%w%._%-/:]+$') and not html:find(
      '..',
      1,
      true
    ) and not html:find('//', #M.PAGE + 1, true)) and html or M.PAGE,
    zip = found.zip,
    sha = found.sha,
  }
end

---Fichier d'empreinte « <64 hexadécimaux>  <nom> » (sha256sum) : empreinte si le nom est celui attendu.
---@param text any
---@param name string
---@return string?
function M.digest(text, name)
  if type(text) ~= 'string' or #text > M.SHA_MAX then
    return nil
  end
  local hash, file = text:match('^%s*(%x+)%s+%*?([^%s]+)')
  if not hash or #hash ~= 64 or file ~= name then
    return nil
  end
  return hash:lower()
end

-- Contenu du paquet ----------------------------------------------------------------------------------------------

---Chemin relatif sûr (séparateur « / ») : ni absolu, ni « \ », ni « : », segments vérifiés par
---paths.checkSegment (« .. », noms réservés, caractères interdits, point ou espace final).
---@param rel any
---@return boolean
function M.safeRel(rel)
  if type(rel) ~= 'string' or rel == '' or #rel > 240 or rel:find('[\\:]') or rel:sub(1, 1) == '/' then
    return false
  end
  -- Paquet de l'app : noms ASCII simples seulement. Pas d'octet ≥ 0x80 (doublons de casse non ASCII, sosies), pas
  -- de « ~ » (noms courts 8.3 qui désignent un autre fichier), J9 m2/m5.
  if not rel:match('^[%w%._%-/ ]+$') then
    return false
  end
  for seg in (rel .. '/'):gmatch('([^/]*)/') do
    if not paths.checkSegment(seg) then
      return false
    end
  end
  return true
end

---Entrées du paquet -> fichiers (chemins relatifs au dossier de l'app), ou nil, la raison et l'entrée en cause.
---Toutes sous M.ZIP_PREFIX, chemins sûrs, extensions attendues, sans doublon à la casse près, fichiers
---indispensables présents. Raisons (clés update.err.content.<raison>) : empty, tooMany, outside, path, type,
---duplicate, required.
---@param entries any
---@return string[]? files, string? why, string? entry
function M.checkEntries(entries)
  if type(entries) ~= 'table' or #entries == 0 then
    return nil, 'empty', ''
  end
  if #entries > M.FILES_MAX then
    return nil, 'tooMany', tostring(#entries)
  end
  local files, folded = {}, {}
  for _, name in ipairs(entries) do
    -- Entrées de dossier qui mènent au dossier de l'app (« apps/ », « apps/lua/ ») : permises, rien à écrire.
    local above = type(name) == 'string' and name:sub(-1) == '/' and M.ZIP_PREFIX:sub(1, #name) == name
    if not above and (type(name) ~= 'string' or name:sub(1, #M.ZIP_PREFIX) ~= M.ZIP_PREFIX) then
      return nil, 'outside', tostring(name)
    end
    local rel = above and '' or name:sub(#M.ZIP_PREFIX + 1)
    local isDir = above or rel:sub(-1) == '/'
    if isDir and rel ~= '' then
      rel = rel:sub(1, -2)
    end
    if rel ~= '' or not isDir then
      if not M.safeRel(rel) then
        return nil, 'path', name
      end
      if not isDir then
        local ext = rel:match('%.([%w]+)$')
        if not ext or not M.EXTENSIONS[ext:lower()] then
          return nil, 'type', rel
        end
        local key = rel:lower()
        if folded[key] then
          return nil, 'duplicate', rel
        end
        folded[key] = true
        files[#files + 1] = rel
      end
    end
  end
  for _, req in ipairs(M.REQUIRED) do
    if not folded[req:lower()] then
      return nil, 'required', req
    end
  end
  return files
end

-- Ordre de copie : src/ d'abord, puis les autres fichiers, le script principal, le manifeste en dernier.
local function rank(rel)
  if rel == M.MANIFEST then
    return 4
  elseif rel == M.ENTRY then
    return 3
  elseif rel:sub(1, 4) == 'src/' then
    return 1
  end
  return 2
end

---Trie des chemins dans l'ordre de copie (manifeste en dernier).
---@param list string[]
---@return string[]
function M.ordered(list)
  table.sort(list, function(a, b)
    local x, y = rank(a), rank(b)
    if x ~= y then
      return x < y
    end
    return a < b
  end)
  return list
end

-- État ------------------------------------------------------------------------------------------------------------

local BUSY = {
  checking = true,
  downloading = true,
  verifying = true,
  backingUp = true,
  installing = true,
  rollingBack = true,
}

-- Phases : idle, checking, none (aucune release), upToDate, available, downloading, verifying, ready (paquet
-- vérifié, en mémoire), backingUp, installing, installed (redémarrage à faire), rollingBack, rolledBack
-- (redémarrage à faire), failed, broken (retour arrière impossible : repère gardé, repris au lancement suivant).
M.PHASES = {
  'idle',
  'checking',
  'none',
  'upToDate',
  'available',
  'downloading',
  'verifying',
  'ready',
  'backingUp',
  'installing',
  'installed',
  'rollingBack',
  'rolledBack',
  'failed',
  'broken',
}

local function workPath(u, ...)
  return assert(paths.join(u.work, ...))
end

local function readIndex(u)
  local text = platform.readFile(workPath(u, M.BACKUP, M.INDEX))
  local data = text and json.decode(text)
  if type(data) ~= 'table' or not M.parseVersion(data.from) or not M.parseVersion(data.to) then
    return nil
  end
  local function list(v)
    if type(v) ~= 'table' or v == json.null then
      return nil
    end
    for _, rel in ipairs(v) do
      if not M.safeRel(rel) then
        return nil
      end
    end
    return v
  end
  local saved, created = list(data.saved), list(data.created)
  if not saved or not created then
    return nil
  end
  -- Une sauvegarde sans manifest.ini ne remet rien de reconnaissable en place ; un même chemin sauvegardé ET créé
  -- serait supprimé puis réécrit : index refusé (J9 m4).
  local hasManifest, inSaved = false, {}
  for _, rel in ipairs(saved) do
    hasManifest = hasManifest or rel:lower() == M.MANIFEST
    inSaved[rel:lower()] = true
  end
  for _, rel in ipairs(created) do
    if inSaved[rel:lower()] then
      return nil
    end
  end
  if not hasManifest then
    return nil
  end
  return { from = data.from, to = data.to, saved = saved, created = created }
end

-- Sauvegarde utilisable pour revenir de la version installée : index lisible posé par-dessus elle, version plus
-- ancienne, tous les fichiers sauvegardés présents.
local function usableBackup(u)
  local index = readIndex(u)
  if not index or index.to ~= u.installed or not M.newer(index.to, index.from) then
    return nil
  end
  for _, rel in ipairs(index.saved) do
    if not platform.exists(workPath(u, M.BACKUP, M.FILES, rel)) then
      return nil
    end
  end
  return index
end

---Nouvel état. opts.appDir : dossier de l'app (ac.getFolder(ac.FolderID.ScriptOrigin)) ; opts.stateDir :
---cfg/extension/state de CSP (ac.getFolder(ac.FolderID.ExtCfgState)), le travail se fait dans son sous-dossier
---WHK_AILineStudio-update.
---@param opts {appDir:string, stateDir:string}
---@return updater.State
function M.new(opts)
  local appDir = assert(paths.normalize(opts.appDir), 'updater : dossier de l’app invalide')
  local stateDir = assert(paths.normalize(opts.stateDir), 'updater : dossier d’état invalide')
  local u = {
    appDir = appDir,
    stateDir = stateDir,
    work = assert(paths.join(stateDir, M.WORK)),
    phase = 'idle',
    progress = 0,
    gen = 0,
  }
  u.installed = M.installedVersion(appDir)
  local index = usableBackup(u)
  u.previous = index and index.from or nil
  return u
end

---Opération en cours (boutons à griser) ?
---@param u updater.State
---@return boolean
function M.busy(u)
  return BUSY[u.phase] == true
end

local function fail(u, key, params, phase)
  u.phase = phase or 'failed'
  u.error = { key = 'update.err.' .. key, params = params }
  u.plan = nil
  u.job = nil
end

local function live(u, gen)
  return u.gen == gen
end

---Vérifie la dernière release (sur clic). Renvoie false si une opération est en cours.
---@param u updater.State
---@return boolean
function M.check(u)
  if M.busy(u) then
    return false
  end
  u.gen = u.gen + 1
  local gen = u.gen
  u.phase, u.error, u.release, u.plan, u.progress, u.rolledBack = 'checking', nil, nil, nil, 0, nil
  platform.httpGet(M.API_LATEST, M.HEADERS_API, function(err, status, body)
    if not live(u, gen) or u.phase ~= 'checking' then
      return
    end
    if err or not status then
      return fail(u, 'network', { detail = tostring(err or '') })
    end
    if status == 404 then
      u.phase, u.progress = 'none', 1
      return
    end
    if status == 403 or status == 429 then
      return fail(u, 'rate', { status = status })
    end
    if status ~= 200 then
      return fail(u, 'status', { status = status })
    end
    local r = M.release(json.decode(body or ''))
    if not r then
      return fail(u, 'format')
    end
    u.release, u.progress = r, 1
    u.phase = M.newer(r.version, u.installed) and 'available' or 'upToDate'
  end)
  return true
end

-- Vérifie le paquet téléchargé et prépare la copie : empreinte, entrées, lecture de chaque fichier (taille totale
-- bornée), manifeste à la version publiée et plus récent que l'installé. Rien n'est écrit.
local function verify(u, r, data, want)
  u.phase, u.progress = 'verifying', 0.6
  if platform.sha256(data) ~= want then
    return fail(u, 'hash')
  end
  local entries, ze = platform.zipList(data)
  if not entries then
    return fail(u, 'content.unreadable', { file = '', detail = tostring(ze) })
  end
  local files, why, bad = M.checkEntries(entries)
  if not files then
    return fail(u, 'content.' .. why, { file = bad })
  end
  local contents, total = {}, 0
  for _, rel in ipairs(files) do
    local text = platform.zipRead(data, M.ZIP_PREFIX .. rel)
    if type(text) ~= 'string' then
      return fail(u, 'content.unreadable', { file = rel })
    end
    total = total + #text
    if total > M.UNPACKED_MAX then
      return fail(u, 'content.tooBig', { file = rel })
    end
    contents[rel] = text
  end
  local version = M.manifestVersion(contents[M.MANIFEST])
  if version ~= r.version then
    return fail(u, 'manifest', { version = tostring(version) })
  end
  if not M.newer(version, u.installed) then
    return fail(u, 'notNewer', { version = version })
  end
  u.plan = { version = version, files = M.ordered(files), contents = contents }
  u.phase, u.progress = 'ready', 1
end

---Télécharge et vérifie la release disponible (empreinte puis paquet). Le paquet vérifié reste en mémoire.
---@param u updater.State
---@return boolean
function M.download(u)
  local r = u.release
  if u.phase ~= 'available' or not r then
    return false
  end
  u.gen = u.gen + 1
  local gen = u.gen
  u.phase, u.error, u.progress = 'downloading', nil, 0.05
  platform.httpGet(r.sha.url, M.HEADERS_FILE, function(err, status, text)
    if not live(u, gen) or u.phase ~= 'downloading' then
      return
    end
    if err or status ~= 200 then
      return fail(u, 'network', { detail = tostring(err or status) })
    end
    local want = M.digest(text, r.zip.name)
    if not want then
      return fail(u, 'format')
    end
    u.progress = 0.15
    platform.httpGet(r.zip.url, M.HEADERS_FILE, function(err2, status2, data)
      if not live(u, gen) or u.phase ~= 'downloading' then
        return
      end
      if err2 or status2 ~= 200 or type(data) ~= 'string' then
        return fail(u, 'network', { detail = tostring(err2 or status2) })
      end
      if #data ~= r.zip.size or #data > M.ZIP_MAX then
        return fail(u, 'size', { got = #data, want = r.zip.size })
      end
      verify(u, r, data, want)
    end)
  end)
  return true
end

---Abandonne un téléchargement ou un paquet prêt (rien n'a encore été écrit).
---@param u updater.State
---@return boolean
function M.cancel(u)
  if u.phase ~= 'downloading' and u.phase ~= 'verifying' and u.phase ~= 'ready' then
    return false
  end
  u.gen = u.gen + 1
  u.plan, u.error, u.progress = nil, nil, 0
  u.phase = u.release and 'available' or 'idle'
  return true
end

-- Fichiers ----------------------------------------------------------------------------------------------------------

-- Crée les dossiers parents de target (sous base seulement).
local function ensureParent(base, target)
  local dir = paths.dirname(target)
  if platform.dirExists(dir) then
    return true
  end
  if not paths.checkInside(base, dir) and not paths.same(base, dir) then
    return false
  end
  return platform.createDir(dir) == true
end

local function writeIn(base, target, data)
  local okPath, e = pcall(paths.assertInside, base, target)
  if not okPath then
    return false, e
  end
  if not ensureParent(base, target) then
    return false, 'dossier impossible à créer'
  end
  return atomic.write(base, target, data)
end

local function appPath(u, rel)
  return assert(paths.join(u.appDir, rel))
end

-- Écriture d'un fichier de l'app : <cible>.whk.tmp écrit et relu, puis un seul renommage qui remplace (io.move avec
-- remplacement, comme le swap de SpotterEngineer). Une coupure laisse l'ancien fichier entier ou le nouveau, jamais
-- aucun fichier : un manifeste absent empêcherait CSP de charger l'app, donc M.recover de réparer. L'ancien contenu
-- est déjà dans backup/ (pas de .whk.old, contrairement à atomic.write).
local function appWrite(u, target, data)
  local okPath, e = pcall(paths.assertInside, u.appDir, target)
  if not okPath then
    return false, e
  end
  if not ensureParent(u.appDir, target) then
    return false, 'dossier impossible à créer'
  end
  atomic.recover(u.appDir, target)
  local tmp = target .. atomic.TMP
  local ok = platform.writeFile(tmp, data)
  if not ok or platform.readFile(tmp) ~= data then
    if platform.exists(tmp) then
      platform.deleteFile(tmp)
    end
    return false, 'écriture impossible'
  end
  ok = platform.moveFile(tmp, target, true)
  if not ok then
    platform.deleteFile(tmp)
    return false, 'remplacement impossible'
  end
  if platform.readFile(target) ~= data then
    return false, 'relecture différente'
  end
  return true
end

local function writeMarker(u, kind, from, to)
  return writeIn(u.work, workPath(u, M.MARKER), json.encode({ kind = kind, from = from, to = to }))
end

local function clearMarker(u)
  return atomic.remove(u.work, workPath(u, M.MARKER))
end

-- Remet en place la version sauvegardée : fichiers créés par la copie retirés, fichiers sauvegardés réécrits
-- (manifeste en dernier). Rejouable sans dégât. Renvoie true, ou false et le fichier en cause.
local function restore(u, index)
  -- Tous les fichiers sauvegardés d'abord présents : sinon rien n'est supprimé (J9 m3 : une restauration qui
  -- échoue à mi-chemin après avoir retiré des fichiers laissait l'app cassée à chaque lancement).
  for _, rel in ipairs(index.saved) do
    if not platform.exists(workPath(u, M.BACKUP, M.FILES, rel)) then
      return false, rel
    end
  end
  for _, rel in ipairs(index.created) do
    local ok = atomic.remove(u.appDir, appPath(u, rel))
    if not ok then
      return false, rel
    end
  end
  local saved = {}
  for i, rel in ipairs(index.saved) do
    saved[i] = rel
  end
  for _, rel in ipairs(M.ordered(saved)) do
    local data = platform.readFile(workPath(u, M.BACKUP, M.FILES, rel))
    if data == nil then
      return false, rel
    end
    local target = appPath(u, rel)
    -- Écriture coupée (.whk.tmp / .whk.old laissés par atomic) remise en ordre avant la comparaison.
    atomic.recover(u.appDir, target)
    if platform.readFile(target) ~= data then
      platform.pauseWatching(true)
      local ok = appWrite(u, target, data)
      if not ok then
        return false, rel
      end
    end
  end
  return true
end

---Lance l'installation du paquet prêt : la sauvegarde avance par M.step (M.BACKUP_STEP fichiers par appel), puis
---la copie se fait en un seul appel (rechargement en direct suspendu), manifeste en dernier.
---@param u updater.State
---@return boolean
function M.install(u)
  if u.phase ~= 'ready' or not u.plan then
    return false
  end
  local plan = u.plan
  -- Fichiers à écrire : différents de ceux de l'app ou absents ; le manifeste toujours.
  local changed, saved, created = {}, {}, {}
  for _, rel in ipairs(plan.files) do
    local current = platform.readFile(appPath(u, rel))
    if current == nil and platform.exists(appPath(u, rel)) then
      fail(u, 'write', { file = rel })
      return false
    end
    if current ~= plan.contents[rel] or rel == M.MANIFEST then
      changed[#changed + 1] = rel
      if current == nil then
        created[#created + 1] = rel
      else
        saved[#saved + 1] = rel
      end
    end
  end
  u.gen = u.gen + 1
  u.job = {
    changed = changed,
    saved = saved,
    created = created,
    from = u.installed,
    to = plan.version,
    at = 0, -- 0 : ancienne sauvegarde à retirer ; ensuite index du fichier sauvegardé
  }
  u.phase, u.error, u.progress = 'backingUp', nil, 0
  return true
end

-- Ancienne sauvegarde retirée : index d'abord (une sauvegarde incomplète n'est jamais prise pour valable), puis
-- ses fichiers listés, et eux seuls.
local function dropBackup(u)
  local old = readIndex(u)
  local ok = atomic.remove(u.work, workPath(u, M.BACKUP, M.INDEX))
  if not ok then
    return false
  end
  if old then
    for _, rel in ipairs(old.saved) do
      if not atomic.remove(u.work, workPath(u, M.BACKUP, M.FILES, rel)) then
        return false
      end
    end
  end
  return true
end

local function copy(u, job)
  u.phase = 'installing'
  local plan = u.plan
  if not writeMarker(u, 'update', job.from, job.to) then
    return fail(u, 'write', { file = M.MARKER })
  end
  local index = { from = job.from, to = job.to, saved = job.saved, created = job.created }
  for i, rel in ipairs(job.changed) do
    -- Rechargement en direct suspendu avant chaque fichier (CSP le rétablit seul au bout de quelques secondes).
    platform.pauseWatching(true)
    local ok = appWrite(u, appPath(u, rel), plan.contents[rel])
    if not ok then
      local back, bad = restore(u, index)
      platform.pauseWatching(false)
      if back and clearMarker(u) then
        u.rolledBack = true
        return fail(u, 'copy', { file = rel })
      end
      return fail(u, 'rollbackFailed', { file = bad or M.MARKER }, 'broken')
    end
    u.progress = 0.5 + 0.5 * i / #job.changed
  end
  platform.pauseWatching(false)
  clearMarker(u)
  u.installed, u.previous, u.plan, u.job = job.to, job.from, nil, nil
  u.phase, u.progress = 'installed', 1
end

---Avance l'opération en cours d'une étape (à appeler à chaque image) : sauvegarde par tranches, puis copie.
---@param u updater.State
function M.step(u)
  local job = u.job
  if u.phase ~= 'backingUp' or not job then
    return
  end
  if job.at == 0 then
    if not dropBackup(u) then
      return fail(u, 'write', { file = M.BACKUP })
    end
    job.at = 1
  end
  local stop = math.min(#job.saved, job.at + M.BACKUP_STEP - 1)
  for i = job.at, stop do
    local rel = job.saved[i]
    local data = platform.readFile(appPath(u, rel))
    if data == nil or not writeIn(u.work, workPath(u, M.BACKUP, M.FILES, rel), data) then
      return fail(u, 'write', { file = rel })
    end
  end
  job.at = stop + 1
  u.progress = #job.saved > 0 and 0.5 * (job.at - 1) / #job.saved or 0.5
  if job.at <= #job.saved then
    return
  end
  -- Index écrit en dernier : la sauvegarde n'est valable que complète.
  local index = { from = job.from, to = job.to, saved = job.saved, created = job.created }
  if not writeIn(u.work, workPath(u, M.BACKUP, M.INDEX), json.encode(index)) then
    return fail(u, 'write', { file = M.INDEX })
  end
  copy(u, job)
end

---Retour arrière manuel vers la version sauvegardée (u.previous). Synchrone : retrait des fichiers ajoutés,
---réécriture des fichiers sauvegardés, manifeste en dernier.
---@param u updater.State
---@return boolean
function M.rollback(u)
  if M.busy(u) then
    return false
  end
  local index = usableBackup(u)
  if not index then
    fail(u, 'noBackup')
    return false
  end
  -- Un paquet prêt (en mémoire) est oublié : il visait la version installée avant le retour arrière.
  u.gen, u.plan = u.gen + 1, nil
  u.phase, u.error, u.progress = 'rollingBack', nil, 0
  if not writeMarker(u, 'rollback', index.to, index.from) then
    fail(u, 'write', { file = M.MARKER })
    return false
  end
  local ok, bad = restore(u, index)
  platform.pauseWatching(false)
  if not ok then
    fail(u, 'rollbackFailed', { file = bad }, 'broken')
    return false
  end
  clearMarker(u)
  u.installed, u.previous = index.from, nil
  u.phase, u.progress = 'rolledBack', 1
  return true
end

---Redémarre l'app (après installation ou retour arrière). Renvoie ok et l'erreur éventuelle.
---@param u updater.State
---@return boolean ok, updater.Error? err
function M.restart(u)
  if u.phase ~= 'installed' and u.phase ~= 'rolledBack' then
    return false, { key = 'update.err.busy' }
  end
  local ok = platform.restartApp()
  if not ok then
    return false, { key = 'update.err.unavailable' }
  end
  return true
end

---Ouvre la page des releases du dépôt officiel dans le navigateur.
---@param u updater.State
---@return boolean
function M.openPage(u)
  local url = u.release and u.release.page or M.PAGE
  return platform.openURL(url) == true
end

---Clé i18n de la phase (update.phase.<phase>).
---@param u updater.State
---@return string
function M.phaseKey(u)
  return 'update.phase.' .. u.phase
end

---Au lancement, avant tout autre module : copie interrompue (jeu fermé, plantage) reprise. Repère présent :
---manifeste à la version visée -> copie finie, repère levé ; sinon la version sauvegardée est remise en place
---(mise à jour défaite, ou retour arrière terminé). Renvoie nil sans repère, sinon
---{ outcome = 'finished'|'restored'|'rolledBack'|'failed', kind, from, to, restart } ; texte :
---update.recover.<outcome>.
---@param appDir string
---@param stateDir string
---@return table?
function M.recover(appDir, stateDir)
  local okNew, u = pcall(M.new, { appDir = appDir, stateDir = stateDir })
  if not okNew then
    return nil
  end
  local text = platform.readFile(workPath(u, M.MARKER))
  if text == nil then
    return nil
  end
  local marker = json.decode(text)
  if type(marker) ~= 'table' or (marker.kind ~= 'update' and marker.kind ~= 'rollback') then
    -- Repère illisible : rien n'est copié sans savoir dans quel sens.
    return { outcome = 'failed', restart = false }
  end
  local result = { kind = marker.kind, from = marker.from, to = marker.to, restart = false }
  -- Décision sur le seul manifeste du dossier de l'app (jamais app_info, qui vient du code tout juste chargé,
  -- peut-être à moitié copié) ; manifeste illisible : repère gardé, rien n'est copié.
  local installed = M.manifestVersion(platform.readFile(appPath(u, M.MANIFEST)))
  if not installed then
    result.outcome = 'failed'
    return result
  end
  if installed == marker.to and M.parseVersion(marker.to) then
    clearMarker(u)
    result.outcome = 'finished'
    return result
  end
  local index = readIndex(u)
  local matches = index
    and (
      (marker.kind == 'update' and index.from == marker.from and index.to == marker.to)
      or (marker.kind == 'rollback' and index.to == marker.from and index.from == marker.to)
    )
  if not matches then
    result.outcome = 'failed'
    return result
  end
  local ok = restore(u, index)
  platform.pauseWatching(false)
  if ok and clearMarker(u) then
    result.outcome = marker.kind == 'update' and 'restored' or 'rolledBack'
    result.restart = true
  else
    result.outcome = 'failed'
  end
  return result
end

return M
