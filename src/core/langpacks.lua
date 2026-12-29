-- Catalogue local et GitHub Releases. Seul l’anglais est intégré.
-- Un pack est un fichier JSON de données ({ lang, name, version, strings }), jamais du Lua : analysé par
-- src/core/json.lua, validé clé par clé par i18n.parsePack (clés connues, valeurs texte bornées, mêmes paramètres
-- que l'anglais). À l'installation la validation est stricte (la moindre entrée refusée refuse le pack) et rien
-- n'est écrit avant qu'elle réussisse ; au lancement, un pack installé est relu sans être strict (voir parsePack).
-- Release d'un pack : tag « it-1.0.0 », fichiers WHK_AILineStudio-it-1.0.0.json et son empreinte (.json.sha256 ou
-- .sha256, format sha256sum), aux seules adresses de release du dépôt. Pas de zip : le pack est un seul fichier.
-- Packs installés : <settingsDir>/lang/<code>.json (octets téléchargés, empreinte vérifiée), écrits par
-- src/core/atomic.lua sous paths.assertInside(settingsDir, …).
local atomic = require('src/core/atomic')
local i18n = require('src/i18n/init')
local json = require('src/core/json')
local paths = require('src/core/paths')
local platform = require('src/core/platform')
local settings = require('src/core/settings')
local updater = require('src/core/updater')

local M = {}

-- Renseigner propriétaire/dépôt une fois le catalogue public créé.
M.REPO = ''
M.API = M.REPO:match('^[%w%-_]+/[%w%._%-]+$') and ('https://api.github.com/repos/'..M.REPO..'/releases?per_page=100')
M.ASSET_PREFIX = 'WHK_AILineStudio-'
M.DIR = 'lang'
M.EXT = '.json'
M.SIZE_MAX = i18n.MAX_PACK -- octets par pack
-- Noms des langues dans leur propre langue (noms propres, identiques dans toutes les langues de l'interface) ;
-- un pack installé donne le sien (champ name).
M.NAMES = { en = 'English', fr = 'Français', it = 'Italiano', es = 'Español', de = 'Deutsch' }

---@class langpacks.Error
---@field key string
---@field params table?

---@class langpacks.Release
---@field code string
---@field version string
---@field tag string
---@field file {name:string, url:string, size:integer}
---@field sha {name:string, url:string, size:integer}

---@class langpacks.State
---@field dir string?           -- dossier des réglages (nil : rien n'est lu ni écrit)
---@field langDir string?
---@field phase string          -- catalogue : idle, checking, ready, failed
---@field error langpacks.Error?
---@field remote table<string, langpacks.Release>?
---@field installed table<string, {version:string?, name:string?}>
---@field ignored table<string, string>   -- fichiers de pack illisibles au lancement : code -> raison
---@field job table?            -- { code, phase = downloading|verifying|done|failed, error }
---@field gen integer

local function isBuiltin(code)
  return i18n.isBuiltin(code)
end

-- Tout pack à code ISO de deux lettres reste sélectionnable après redémarrage.
function M.validCode(code)
  return type(code)=='string' and code:match('^[a-z][a-z]$')~=nil and not isBuiltin(code)
end

local function err(key, params)
  return { key = 'langs.err.' .. key, params = params }
end

---Nouvel état. settingsDir : Documents/Assetto Corsa/cfg/apps/whk_ailinestudio (nil hors jeu : rien n'est écrit).
---@param settingsDir string?
---@return langpacks.State
function M.new(settingsDir)
  local dir = settingsDir and paths.normalize(settingsDir)
  return {
    dir = dir,
    langDir = dir and paths.join(dir, M.DIR),
    phase = 'idle',
    installed = {},
    ignored = {},
    gen = 0,
  }
end

local function packPath(m, code)
  return assert(paths.join(m.langDir, code .. M.EXT))
end

---Relit les packs installés (<settingsDir>/lang/<code>.json) et les charge dans i18n. Un fichier illisible, trop
---gros ou d'un autre code est ignoré (m.ignored). À appeler au lancement, avant i18n.setLanguage(langue réglée).
---@param m langpacks.State
---@return string[] codes chargés
function M.scan(m)
  local out = {}
  m.ignored = {}
  if not m.langDir or not platform.dirExists(m.langDir) then
    return out
  end
  local names = platform.listDir(m.langDir) or {}
  table.sort(names)
  for _, name in ipairs(names) do
    local code = name:match('^(%l%l)%.json$')
    if code and M.validCode(code) then
      local path = packPath(m, code)
      local size = platform.fileSize(path)
      local text = size and size <= M.SIZE_MAX and platform.readFile(path) or nil
      -- Lu d'abord sans rien charger : un fichier d'un autre code ne remplace jamais une langue déjà chargée.
      local pack, e = nil, 'size'
      if text then
        pack, e = i18n.parsePack(text, false)
      end
      if pack and pack.lang == code and i18n.activatePack(pack) == code then
        m.installed[code] = { version = pack.version, name = pack.name }
        out[#out + 1] = code
      else
        m.ignored[code] = tostring(pack and 'code' or e)
      end
    end
  end
  return out
end

---Nom affiché d'une langue : celui de son pack installé, sinon le nom connu, sinon le code.
---@param m langpacks.State
---@param code string
---@return string
function M.name(m, code)
  local inst = m.installed[code]
  return (inst and inst.name) or M.NAMES[code] or code
end

---Langues proposées au sélecteur : intégrées et packs installés, rien d'autre.
---@param m langpacks.State
---@return {code:string, name:string, builtin:boolean, version:string?}[]
function M.languages(m)
  local out = {}
  for _, code in ipairs(i18n.available()) do
    local inst = m.installed[code]
    if isBuiltin(code) or inst then
      out[#out + 1] =
        { code = code, name = M.name(m, code), builtin = isBuiltin(code), version = inst and inst.version }
    end
  end
  return out
end

-- Catalogue distant -------------------------------------------------------------------------------------------------

---Release d'un pack (un élément de la réponse de l'API) -> release, ou nil.
---@param data any
---@return langpacks.Release?
function M.release(data)
  if type(data) ~= 'table' or data.draft == true or data.prerelease == true then
    return nil
  end
  local tag = type(data.tag_name) == 'string' and data.tag_name or ''
  local code, version = tag:match('^(%l%l)%-(%d+%.%d+%.%d+)$')
  if not code or not M.validCode(code) or not updater.parseVersion(version) then
    return nil
  end
  local file = M.ASSET_PREFIX .. code .. '-' .. version .. M.EXT
  local found = updater.assets(data, M.REPO, tag, {
    [file] = 'file',
    [file .. '.sha256'] = 'sha',
    [M.ASSET_PREFIX .. code .. '-' .. version .. '.sha256'] = 'sha',
  })
  if not found.file or not found.sha or found.sha.size>updater.SHA_MAX
    or found.file.size <= 0 or found.file.size > M.SIZE_MAX then
    return nil
  end
  return { code = code, version = version, tag = tag, file = found.file, sha = found.sha }
end

-- Le français interne 2.0.0 à 2.0.3 précède la première branche publique 1.x.
-- Cette exception ne concerne ni les autres langues ni les versions de l’application.
local function newerPack(code,a,b)
  if code=='fr' then
    if a:match('^1%.') and b:match('^2%.0%.[0-3]$') then return true end
    if b:match('^1%.') and a:match('^2%.0%.[0-3]$') then return false end
  end
  return updater.newer(a,b)
end

---Liste des releases -> dernière version de chaque langue, ou nil (réponse illisible).
---@param list any
---@return table<string, langpacks.Release>?
function M.releases(list)
  if type(list) ~= 'table' or list == json.null then return nil end
  local n = #list
  for k in pairs(list) do
    if type(k) ~= 'number' or k < 1 or k > n or k % 1 ~= 0 then return nil end
  end
  local out = {}
  for _, data in ipairs(list) do
    local r = M.release(data)
    if r and (not out[r.code] or newerPack(r.code,r.version,out[r.code].version)) then
      out[r.code] = r
    end
  end
  return out
end

---Demande le catalogue (sur clic). Renvoie false si une demande est déjà en cours.
---@param m langpacks.State
---@return boolean
function M.check(m)
  if not M.API or m.phase == 'checking' then
    return false
  end
  m.gen = m.gen + 1
  local gen = m.gen
  m.phase, m.error = 'checking', nil
  platform.httpGet(M.API, updater.HEADERS_API, function(e, status, body)
    if m.gen ~= gen or m.phase ~= 'checking' then
      return
    end
    if e or not status then
      m.phase, m.error = 'failed', err('network', { detail = tostring(e or '') })
    elseif status == 403 or status == 429 then
      m.phase, m.error = 'failed', err('rate', { status = status })
    elseif status ~= 200 then
      m.phase, m.error = 'failed', err('status', { status = status })
    else
      local list = type(body)=='string' and body:match('^%s*%[') and M.releases(json.decode(body))
      if not list then
        m.phase, m.error = 'failed', err('format')
      else
        for code,r in pairs(m.offline or {}) do
          if not list[code] or not newerPack(code,list[code].version,r.version) then list[code]=r end
        end
        m.phase, m.remote = 'ready', list
      end
    end
  end)
  return true
end

-- Même validation pour la lecture hors ligne, l'installation et le téléchargement.
local function verified(code,r,text,want)
  if type(text)~='string' or not want then return nil,'format' end
  if #text~=r.file.size or #text>M.SIZE_MAX then
    return nil,'size',{got=#text,want=r.file.size}
  end
  if platform.sha256(text)~=want then return nil,'hash' end
  local pack,why,detail=i18n.parsePack(text,true)
  if not pack then return nil,'pack.'..tostring(why),{detail=detail or ''} end
  if pack.lang~=code or pack.version~=r.version then return nil,'mismatch' end
  return pack
end

local function localText(r)
  local sha=r.path..'.sha256'
  local size=platform.fileSize(sha)
  local want=size and size<=updater.SHA_MAX and updater.digest(platform.readFile(sha),r.file.name)
  if want and platform.fileSize(r.path)==r.file.size then return platform.readFile(r.path),want end
end

-- Les mêmes fichiers de release peuvent être déposés dans languages pour une installation hors ligne.
function M.localCatalog(m,appDir,preferred)
  local dir=appDir and paths.join(appDir,'languages')
  local found,count={},0
  local files=dir and platform.dirExists(dir) and platform.listDir(dir)
  for _,name in ipairs(files or {}) do
    local code,version=name:match('^WHK_AILineStudio%-(%l%l)%-(%d+%.%d+%.%d+)%.json$')
    if M.validCode(code) and updater.parseVersion(version) then
      local path=paths.join(dir,name)
      local size=path and platform.fileSize(path)
      if size and size>0 and size<=M.SIZE_MAX and platform.exists(path..'.sha256')
          and (not found[code] or newerPack(code,version,found[code].version)) then
        if not found[code] then count=count+1 end
        found[code]={code=code,version=version,path=path,file={name=name,size=size}}
      end
    end
  end
  m.offline,m.remote=found,found
  -- Migration des utilisateurs francophones de 1.x avec le pack local fourni.
  if preferred=='fr' and found.fr and not m.installed.fr and not m.ignored.fr then
    M.install(m,'fr')
  elseif preferred and M.offer(m,preferred)=='update' then
    -- Le choix de mise à jour reste explicite. Pour un pack personnalisé, compléter
    -- uniquement les libellés absents. Aucune écriture au lancement.
    local release=found[preferred]
    local pack=verified(preferred,release,localText(release))
    if pack then
      local stock=false
      if pack.supersedes then
        local path=packPath(m,preferred)
        local size=path and platform.fileSize(path)
        local data=size and size<=M.SIZE_MAX and platform.readFile(path)
        stock=data and #data==size and pack.supersedes[platform.sha256(data)]==true
      end
      i18n.supplementPack(pack,stock)
    end
  end
  return count
end

---Action proposée pour une langue : 'install' (publiée, absente), 'update' (publiée plus récente), ou nil.
---@param m langpacks.State
---@param code string
---@return string?, langpacks.Release?
function M.offer(m, code)
  local r = m.remote and m.remote[code]
  if not r or isBuiltin(code) then
    return nil
  end
  local inst = m.installed[code]
  if not inst then
    return 'install', r
  end
  if not inst.version or newerPack(code,r.version,inst.version) then
    return 'update', r
  end
  return nil
end

---Lignes de l'écran Langues : intégrées, installées et publiées, triées (intégrées d'abord).
---@param m langpacks.State
---@param st settings.Store?   -- réglages (langue par défaut) ; nil : langue active
---@return {code:string, name:string, builtin:boolean, installed:string?, available:string?, action:string?,
---  removable:boolean, isDefault:boolean, job:string?, error:langpacks.Error?}[]
function M.catalog(m, st)
  local codes, seen = {}, {}
  local function add(code)
    if not seen[code] then
      seen[code] = true
      codes[#codes + 1] = code
    end
  end
  for _, b in ipairs(i18n.BUILTIN) do
    add(b)
  end
  local extra = {}
  for code in pairs(m.installed) do
    extra[#extra + 1] = code
  end
  for code in pairs(m.remote or {}) do
    extra[#extra + 1] = code
  end
  table.sort(extra)
  for _, code in ipairs(extra) do
    add(code)
  end
  local default = st and settings.get(st, 'language') or i18n.language()
  local rows = {}
  for _, code in ipairs(codes) do
    local inst = m.installed[code]
    local r = m.remote and m.remote[code]
    local job = m.job and m.job.code == code and m.job or nil
    rows[#rows + 1] = {
      code = code,
      name = M.name(m, code),
      builtin = isBuiltin(code),
      installed = inst and (inst.version or '') or nil,
      available = r and r.version or nil,
      action = (M.offer(m, code)),
      removable = inst ~= nil and not isBuiltin(code),
      isDefault = default == code,
      job = job and job.phase or nil,
      error = job and job.error or nil,
    }
  end
  return rows
end

-- Installation -----------------------------------------------------------------------------------------------------

---Une installation est-elle en cours ?
---@param m langpacks.State
---@return boolean
function M.busy(m)
  return m.job ~= nil and (m.job.phase == 'downloading' or m.job.phase == 'verifying')
end

local function jobFail(m, job, key, params)
  if m.job ~= job then
    return
  end
  job.phase, job.error = 'failed', err(key, params)
end

-- Écrit le pack vérifié (octets téléchargés) puis le charge. Rien n'est écrit si le dossier n'est pas sûr.
local function writePack(m, job, text, pack)
  local okDir = platform.dirExists(m.dir) or platform.createDir(m.dir) == true
  local okLang = okDir
    and pcall(paths.assertInside, m.dir, m.langDir)
    and (platform.dirExists(m.langDir) or platform.createDir(m.langDir) == true)
  if not okLang then
    return jobFail(m, job, 'write', { detail = 'dossier' })
  end
  local ok, e = atomic.write(m.dir, packPath(m, job.code), text, function(back)
    return back == text, 'pack relu différent'
  end)
  if not ok then
    return jobFail(m, job, 'write', { detail = tostring(e) })
  end
  i18n.activatePack(pack)
  m.installed[job.code] = { version = pack.version, name = pack.name }
  m.ignored[job.code] = nil
  job.phase = 'done'
end

local function verify(m,job,r,text,want)
  job.phase='verifying'
  local pack,key,params=verified(job.code,r,text,want)
  if not pack then return jobFail(m,job,key,params) end
  writePack(m,job,text,pack)
end

---Installe (ou met à jour) le pack publié d'une langue : empreinte, pack, vérifications, écriture atomique.
---Renvoie false (avec l'erreur) si l'installation ne peut pas commencer.
---@param m langpacks.State
---@param code string
---@return boolean ok, langpacks.Error? err
function M.install(m, code)
  if M.busy(m) then
    return false, err('busy')
  end
  if not m.dir then
    return false, err('noDir')
  end
  if code == 'en' then
    return false, err('english')
  elseif isBuiltin(code) then
    return false, err('builtin')
  end
  local r = M.validCode(code) and m.remote and m.remote[code]
  if not r then
    return false, err('notPublished')
  end
  local job = { code = code, phase = 'downloading', version = r.version }
  m.job = job
  if r.path then
    verify(m,job,r,localText(r))
    return job.phase=='done',job.error
  end
  platform.httpGet(r.sha.url, updater.HEADERS_FILE, function(e, status, shaText)
    if m.job ~= job or job.phase ~= 'downloading' then
      return
    end
    if e or status ~= 200 then
      return jobFail(m, job, 'network', { detail = tostring(e or status) })
    end
    local want = updater.digest(shaText, r.file.name)
    if not want then
      return jobFail(m, job, 'format')
    end
    platform.httpGet(r.file.url, updater.HEADERS_FILE, function(e2, status2, text)
      if m.job ~= job or job.phase ~= 'downloading' then
        return
      end
      if e2 or status2 ~= 200 or type(text) ~= 'string' then
        return jobFail(m, job, 'network', { detail = tostring(e2 or status2) })
      end
      verify(m, job, r, text, want)
    end)
  end)
  return true
end

---Oublie un travail terminé ou en échec (le message disparaît de l'écran).
---@param m langpacks.State
function M.dismiss(m)
  if m.job and not M.busy(m) then
    m.job = nil
  end
end

---Désinstalle un pack : fichier retiré, langue retirée de la mémoire ; si c'était la langue active ou par
---défaut, retour à l'anglais (réglage enregistré si store est fourni). L'anglais et le français intégrés ne sont
---jamais désinstallables.
---@param m langpacks.State
---@param code string
---@param store settings.Store?
---@return boolean ok, langpacks.Error? err
function M.uninstall(m, code, store)
  if code == 'en' then
    return false, err('english')
  end
  if isBuiltin(code) then
    return false, err('builtin')
  end
  if not M.validCode(code) or not m.installed[code] then
    return false, err('notInstalled')
  end
  if m.job and m.job.code == code and M.busy(m) then
    return false, err('busy')
  end
  local ok, e = atomic.remove(m.dir, packPath(m, code))
  if not ok then
    return false, err('write', { detail = tostring(e) })
  end
  i18n.unloadPack(code)
  m.installed[code] = nil
  if m.job and m.job.code == code then
    m.job = nil
  end
  if store and settings.get(store, 'language') == code then
    settings.set(store, 'language', 'en')
    local saved, se = settings.save(store)
    if not saved and store.dir then
      return false, err('write', { detail = tostring(se) })
    end
  end
  return true
end

---Choisit la langue par défaut (intégrée ou pack installé), l'active et l'enregistre dans les réglages.
---@param m langpacks.State
---@param store settings.Store?
---@param code string
---@return boolean ok, langpacks.Error? err
function M.setDefault(m, store, code)
  if not (isBuiltin(code) or m.installed[code]) or not i18n.setLanguage(code) then
    return false, err('notInstalled')
  end
  if store then
    if settings.set(store, 'language', code) ~= code then
      return false, err('code')
    end
    local ok, e = settings.save(store)
    if not ok and store.dir then
      return false, err('write', { detail = tostring(e) })
    end
  end
  return true
end

return M
