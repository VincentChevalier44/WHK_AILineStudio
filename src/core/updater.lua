-- Métadonnées de packs GitHub et reprise des installations 1.x interrompues.
local atomic = require('src/core/atomic')
local ini = require('src/core/ini_io')
local json = require('src/core/json')
local paths = require('src/core/paths')
local platform = require('src/core/platform')

local M = {}

M.WORK = 'WHK_AILineStudio-update'
M.MARKER = 'installing.json'
M.BACKUP = 'backup'
M.INDEX = 'index.json'
M.FILES = 'files'
M.ENTRY = 'WHK_AILineStudio.lua'
M.MANIFEST = 'manifest.ini'

function M.parseVersion(s)
  if type(s) ~= 'string' or #s>32 then
    return nil
  end
  local beta = s:sub(1, 5) == 'Beta '
  local pattern = beta and '^Beta (%d+)%.(%d+)%.(%d+)$' or '^v?(%d+)%.(%d+)%.(%d+)$'
  local a, b, c = s:match(pattern)
  if not a then
    return nil
  end
  return { tonumber(a), tonumber(b), tonumber(c), beta = beta }
end

M.SHA_MAX=4096
M.HEADERS_API={['User-Agent']='WHK-AILineStudio',Accept='application/vnd.github+json'}
M.HEADERS_FILE={['User-Agent']='WHK-AILineStudio'}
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
  return y.beta and not x.beta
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
      local size = asset.size
      if out[role] or type(size) ~= 'number' or size <= 0 or size % 1 ~= 0 then return {} end
      out[role] = { name = name, url = url, size = size }
    end
  end
  return out
end

---Fichier d'empreinte « <64 hexadécimaux>  <nom> » (sha256sum) : empreinte si le nom est celui attendu.
---@param text any
---@param name string
---@return string?
function M.digest(text, name)
  if type(text) ~= 'string' or #text > M.SHA_MAX then
    return nil
  end
  local hash, file = text:match('^%s*(%x+)%s+%*?([^%s]+)%s*$')
  if not hash or #hash ~= 64 or file ~= name then
    return nil
  end
  return hash:lower()
end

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
    for key,rel in pairs(v) do
      if type(key)~='number' or not M.safeRel(rel) then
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
  local hasManifest,seen=false,{}
  for _,items in ipairs({saved,created}) do
    for _,rel in ipairs(items) do
      local key=rel:lower()
      if seen[key] or not paths.checkInside(u.appDir,paths.join(u.appDir,rel)) then return nil end
      hasManifest=hasManifest or (items==saved and key==M.MANIFEST)
      seen[key]=true
    end
  end
  if not hasManifest then
    return nil
  end
  return { from = data.from, to = data.to, saved = saved, created = created }
end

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
  if platform.isLink(tmp) or platform.exists(tmp) then return false,'temporaire inaccessible' end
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


local function clearMarker(u)
  return atomic.remove(u.work, workPath(u, M.MARKER))
end

-- Remet en place la version sauvegardée : fichiers créés par la copie retirés, fichiers sauvegardés réécrits
-- (manifeste en dernier). Rejouable sans dégât. Renvoie true, ou false et le fichier en cause.
local function restore(u, index)
  -- Tout relire avant la première mutation. La restauration hors ligne reste bornée.
  local payload,total={},0
  for _,rel in ipairs(index.saved) do
    local path=workPath(u,M.BACKUP,M.FILES,rel)
    if not paths.checkInside(u.work,path) then return false,rel end
    local size=platform.fileSize(path)
    if not size or size<0 or total+size>96*1024*1024 then return false,rel end
    local bytes=platform.readFile(path)
    if not bytes or #bytes~=size then return false,rel end
    if rel:lower()==M.MANIFEST and M.manifestVersion(bytes)~=index.from then return false,rel end
    payload[rel],total=bytes,total+size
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
    local data=payload[rel]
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

function M.recover(appDir, stateDir)
  local u={appDir=paths.normalize(appDir),work=paths.join(stateDir,M.WORK)}
  if not u.appDir or not u.work then return nil end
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
    result.outcome = clearMarker(u) and 'finished' or 'failed'
    return result
  end
  local index = readIndex(u)
  local matches = index
    and (
      (marker.kind == 'update' and index.from == marker.from and index.to == marker.to)
      or (marker.kind == 'rollback' and index.to == marker.from and index.from == marker.to)
    )
  if not matches or installed~=marker.from then
    result.outcome = 'failed'
    return result
  end
  local ran,ok=pcall(restore,u,index)
  platform.pauseWatching(false)
  if ran and ok and clearMarker(u) then
    result.outcome = marker.kind == 'update' and 'restored' or 'rolledBack'
    result.restart = true
  else
    result.outcome = 'failed'
  end
  return result
end

return M
