-- Journal de diagnostic local (PDR §15.8) : rotation 1 Mo × 3, joignable à un signalement de problème.
-- Fichiers : <réglages>\app.log (courant), app.1.log, app.2.log (le plus ancien). Aucun autre fichier n'est touché.
-- Confidentialité : chaque texte journalisé (message, clés et valeurs des champs) est nettoyé avant d'entrer dans le
-- tampon : dossier utilisateur Windows -> <user>, nom d'utilisateur appris -> <user>, e-mails -> <email>,
-- SteamID64 -> <id>, sauts de ligne et caractères de contrôle neutralisés (une entrée = une ligne).
-- Écritures en lot : le tampon est vidé au plus toutes les FLUSH_INTERVAL_S secondes (log.update) ou sur demande
-- (log.flush, à la fermeture). Pas de primitive d'ajout dans platform : le contenu courant de app.log (≤ 1 Mo) est
-- gardé en mémoire et le fichier réécrit par atomic.write. Aucune fonction publique ne lève d'erreur : un échec
-- d'écriture du journal n'arrête jamais l'app (il est compté, le tampon reste borné).
local atomic = require('src/core/atomic')
local paths = require('src/core/paths')
local platform = require('src/core/platform')

local M = {}

M.MAX_FILE_BYTES = 1024 * 1024 -- octets : taille maximale d'un fichier du journal
M.FILE_COUNT = 3 -- fichiers gardés (app.log, app.1.log, app.2.log)
M.FLUSH_INTERVAL_S = 10 -- s : écart minimal entre deux vidages automatiques
M.MAX_BUFFER_BYTES = 256 * 1024 -- octets : au-delà, les entrées les plus anciennes du tampon sont perdues (comptées)
M.MAX_LINE_BYTES = 2048 -- octets : longueur maximale d'une entrée (coupée au-delà)
M.MAX_FIELDS = 24 -- champs gardés par entrée
M.MIN_SECRET_LEN = 3 -- caractères : nom d'utilisateur plus court non masqué hors chemin (faux positifs)

M.FILES = { 'app.log', 'app.1.log', 'app.2.log' }

local LEVELS = { info = 'INFO ', warn = 'WARN ', error = 'ERROR' }

-- Noms de profils Windows génériques : jamais appris comme nom d'utilisateur à masquer partout.
local GENERIC_PROFILES = { public = true, default = true, ['default user'] = true, ['all users'] = true }

-- État du journal (une seule instance pour l'app).
local S = {
  dir = nil, -- dossier de réglages normalisé
  tail = '', -- contenu actuel de app.log
  buffer = {}, -- entrées en attente (lignes terminées par '\n')
  bufferBytes = 0,
  dropped = 0, -- entrées perdues (tampon plein)
  lastFlush = nil, -- dernier vidage tenté (s)
  failures = 0, -- échecs d'écriture depuis l'ouverture
  lastError = nil,
  secrets = {}, -- noms d'utilisateur appris (minuscules) -> true
}

-- Remplace toutes les occurrences de needle (casse ASCII ignorée) par repl.
local function replaceInsensitive(s, needle, repl)
  local low, n = s:lower(), needle:lower()
  local out, pos = {}, 1
  while true do
    local a, b = low:find(n, pos, true)
    if not a then
      break
    end
    out[#out + 1] = s:sub(pos, a - 1)
    out[#out + 1] = repl
    pos = b + 1
  end
  if pos == 1 then
    return s
  end
  out[#out + 1] = s:sub(pos)
  return table.concat(out)
end

-- Retient un nom d'utilisateur trouvé dans un chemin (masqué ensuite partout, y compris hors chemin).
local function learn(name)
  local low = name:lower():gsub('%s+$', '')
  if #low >= M.MIN_SECRET_LEN and not GENERIC_PROFILES[low] then
    S.secrets[low] = true
  end
end

-- Coupe une chaîne à max octets (points de suspension compris) sans laisser un caractère UTF-8 incomplet.
local ELLIPSIS = '…'
local function cut(s, max)
  if #s <= max then
    return s
  end
  s = s:sub(1, max - #ELLIPSIS)
  local i = #s
  while i > 1 and s:byte(i) >= 0x80 and s:byte(i) < 0xC0 do
    i = i - 1
  end
  local lead = s:byte(i)
  if lead >= 0xC0 then
    local need = lead >= 0xF0 and 4 or lead >= 0xE0 and 3 or 2
    if #s - i + 1 < need then
      s = s:sub(1, i - 1)
    end
  end
  return s .. ELLIPSIS
end

-- Segments de profil : « X:\Users\<nom> » et « X:\Documents and Settings\<nom> », séparateurs \ / ou \\.
-- Le nom s'arrête au séparateur suivant ou à un caractère interdit dans un nom Windows ; il peut contenir des
-- espaces (« Jean Dupont ») : en cas de doute, le masque déborde plutôt que de laisser passer un nom.
local NAME = '([^\\/:%*%?"<>|%c]+)'
local PROFILE_PATTERNS = {
  '%a:[\\/]+[Uu][Ss][Ee][Rr][Ss][\\/]+' .. NAME,
  '%a:[\\/]+[Dd][Oo][Cc][Uu][Mm][Ee][Nn][Tt][Ss] [Aa][Nn][Dd] [Ss][Ee][Tt][Tt][Ii][Nn][Gg][Ss][\\/]+' .. NAME,
}

---Nettoie un texte avant journalisation (chemins personnels, e-mails, identifiants, caractères de contrôle).
---@param s any
---@return string
function M.sanitize(s)
  s = tostring(s)
  for _, pat in ipairs(PROFILE_PATTERNS) do
    s = s:gsub(pat, function(name)
      learn(name)
      return '<user>'
    end)
  end
  -- E-mails avant les noms appris : « alice@x.fr » doit devenir <email>, pas « <user>@x.fr ».
  s = s:gsub('[%w%.%%%+%-_]+@[%w%-]+%.[%w%.%-]+', '<email>')
  for name in pairs(S.secrets) do
    s = replaceInsensitive(s, name, '<user>')
  end
  -- SteamID64 : 17 chiffres commençant par 7656119, isolés.
  s = s:gsub('%f[%d]7656119%d%d%d%d%d%d%d%d%d%d%f[%D]', '<id>')
  s = s:gsub('\r\n', '\n'):gsub('[\r\n]', ' ⏎ '):gsub('%c', ' ')
  return s
end

-- Date UTC « AAAA-MM-JJTHH:MM:SSZ » à partir de secondes depuis l'époque (calcul civil, sans os.date).
local function utc(t)
  t = math.floor(tonumber(t) or 0)
  local days, rem = math.floor(t / 86400), t % 86400
  local z = days + 719468
  local era = math.floor(z / 146097)
  local doe = z - era * 146097
  local yoe = math.floor((doe - math.floor(doe / 1460) + math.floor(doe / 36524) - math.floor(doe / 146096)) / 365)
  local doy = doe - (365 * yoe + math.floor(yoe / 4) - math.floor(yoe / 100))
  local mp = math.floor((5 * doy + 2) / 153)
  local d = doy - math.floor((153 * mp + 2) / 5) + 1
  local m = mp < 10 and mp + 3 or mp - 9
  local y = yoe + era * 400 + (m <= 2 and 1 or 0)
  return ('%04d-%02d-%02dT%02d:%02d:%02dZ'):format(
    y,
    m,
    d,
    math.floor(rem / 3600),
    math.floor(rem % 3600 / 60),
    rem % 60
  )
end
M.utc = utc

local function now()
  local ok, t = pcall(platform.now)
  return ok and tonumber(t) or 0
end

local function fileFor(i)
  return paths.join(S.dir, M.FILES[i])
end

-- Rotation : app.2 supprimé, app.1 -> app.2, app.log -> app.1. Renvoie false si un renommage échoue.
local function rotate()
  local f = {}
  for i = 1, M.FILE_COUNT do
    f[i] = paths.assertInside(S.dir, fileFor(i))
  end
  if platform.exists(f[M.FILE_COUNT]) then
    local ok, e = platform.deleteFile(f[M.FILE_COUNT])
    if not ok then
      return false, e
    end
  end
  for i = M.FILE_COUNT - 1, 1, -1 do
    if platform.exists(f[i]) then
      local ok, e = platform.moveFile(f[i], f[i + 1], false)
      if not ok then
        return false, e
      end
    end
  end
  S.tail = ''
  return true
end

local function writeCurrent(data)
  return atomic.write(S.dir, paths.assertInside(S.dir, fileFor(1)), data)
end

-- Vide le tampon dans app.log (rotations comprises). Les entrées non écrites restent dans le tampon.
local function flushNow()
  S.lastFlush = now()
  if not S.dir or (#S.buffer == 0 and S.dropped == 0) then
    return true
  end
  local lines = S.buffer
  if S.dropped > 0 then
    table.insert(
      lines,
      1,
      ('%s WARN  journal : %d entrée(s) perdue(s) (tampon plein)\n'):format(utc(now()), S.dropped)
    )
    S.dropped = 0
  end
  local parts, size, done = {}, #S.tail, 0
  local function fail(e)
    S.failures = S.failures + 1
    S.lastError = tostring(e)
    local keep, bytes = {}, 0
    for i = done + 1, #lines do
      keep[#keep + 1] = lines[i]
      bytes = bytes + #lines[i]
    end
    S.buffer, S.bufferBytes = keep, bytes
    return false, S.lastError
  end
  for i, line in ipairs(lines) do
    if size + #line > M.MAX_FILE_BYTES then
      if #parts > 0 then
        local data = S.tail .. table.concat(parts)
        local ok, e = writeCurrent(data)
        if not ok then
          return fail(e)
        end
        S.tail, parts = data, {}
        done = i - 1
      end
      local ok, e = rotate()
      if not ok then
        return fail(e)
      end
      size = 0
    end
    parts[#parts + 1] = line
    size = size + #line
  end
  if #parts > 0 then
    local data = S.tail .. table.concat(parts)
    local ok, e = writeCurrent(data)
    if not ok then
      return fail(e)
    end
    S.tail = data
  end
  S.buffer, S.bufferBytes = {}, 0
  return true
end

-- Ajoute une ligne au tampon (borné : les plus anciennes partent en premier).
local function push(line)
  S.buffer[#S.buffer + 1] = line
  S.bufferBytes = S.bufferBytes + #line
  local drop = 0
  while S.bufferBytes > M.MAX_BUFFER_BYTES and #S.buffer - drop > 1 do
    drop = drop + 1
    S.bufferBytes = S.bufferBytes - #S.buffer[drop]
  end
  if drop > 0 then
    local keep = {}
    for i = drop + 1, #S.buffer do
      keep[#keep + 1] = S.buffer[i]
    end
    S.buffer = keep
    S.dropped = S.dropped + drop
  end
end

local function fieldsText(fields)
  if type(fields) ~= 'table' then
    return ''
  end
  local keys = {}
  for k in pairs(fields) do
    keys[#keys + 1] = tostring(k)
  end
  table.sort(keys)
  local out = {}
  for i = 1, math.min(#keys, M.MAX_FIELDS) do
    local k = keys[i]
    local v = fields[k]
    if v == nil then
      v = fields[tonumber(k)]
    end
    local tv = type(v)
    local text = (tv == 'string' or tv == 'number' or tv == 'boolean') and tostring(v) or ('<' .. tv .. '>')
    out[#out + 1] = M.sanitize(k) .. '=' .. M.sanitize(text)
  end
  if #keys > M.MAX_FIELDS then
    out[#out + 1] = ('(+%d champs)'):format(#keys - M.MAX_FIELDS)
  end
  return #out > 0 and (' | ' .. table.concat(out, ' ')) or ''
end

local function entry(level, msg, fields)
  local body = M.sanitize(msg) .. fieldsText(fields)
  local line = cut(utc(now()) .. ' ' .. LEVELS[level] .. ' ' .. body, M.MAX_LINE_BYTES - 1) .. '\n'
  push(line)
  local t = now()
  if S.dir and (not S.lastFlush or t - S.lastFlush >= M.FLUSH_INTERVAL_S) then
    flushNow()
  end
end

---Ouvre le journal dans le dossier de réglages de l'app (créé s'il manque). Ne lève jamais d'erreur.
---Les entrées journalisées avant l'ouverture sont gardées dans le tampon et écrites au premier vidage.
---@param settingsDir string
---@return boolean ok, string? err
function M.open(settingsDir)
  local ok, res, e = pcall(function()
    if S.dir then
      flushNow()
    end
    S.dir, S.tail, S.lastFlush = nil, '', nil
    local dir, err = paths.normalize(settingsDir)
    if not dir then
      return false, err
    end
    -- Le nom d'utilisateur du dossier de réglages est appris tout de suite (masqué même hors chemin).
    M.sanitize(dir)
    if not platform.dirExists(dir) then
      local okDir, eDir = platform.createDir(dir)
      if not okDir then
        return false, eDir
      end
    end
    S.dir = dir
    local cur = paths.assertInside(dir, fileFor(1))
    atomic.recover(dir, cur)
    local attr = platform.attributes(cur)
    if attr and not attr.isDirectory then
      local text = attr.size <= M.MAX_FILE_BYTES and platform.readFile(cur) or nil
      if text and #text <= M.MAX_FILE_BYTES then
        S.tail = text
      else
        -- Trop grand ou illisible : mis de côté par rotation plutôt qu'écrasé.
        local okRot, eRot = rotate()
        if not okRot then
          S.dir = nil
          return false, eRot
        end
      end
    end
    return true
  end)
  if not ok then
    S.dir = nil
    return false, tostring(res)
  end
  return res, e
end

---Entrée d'information.
---@param msg any
---@param fields table?
function M.info(msg, fields)
  pcall(entry, 'info', msg, fields)
end

---Avertissement.
---@param msg any
---@param fields table?
function M.warn(msg, fields)
  pcall(entry, 'warn', msg, fields)
end

---Erreur.
---@param msg any
---@param fields table?
function M.error(msg, fields)
  pcall(entry, 'error', msg, fields)
end

---Vidage périodique (à appeler à chaque frame ou régulièrement) : écrit si l'intervalle est écoulé.
---@param t integer?   -- secondes (défaut : platform.now)
function M.update(t)
  pcall(function()
    t = t or now()
    if S.dir and (#S.buffer > 0 or S.dropped > 0) and (not S.lastFlush or t - S.lastFlush >= M.FLUSH_INTERVAL_S) then
      flushNow()
    end
  end)
end

---Vide le tampon tout de suite (fermeture de l'app, export). Ne lève jamais d'erreur.
---@return boolean ok, string? err
function M.flush()
  local ok, res, e = pcall(flushNow)
  if not ok then
    S.failures = S.failures + 1
    S.lastError = tostring(res)
    return false, S.lastError
  end
  return res, e
end

---Vide le tampon puis ferme le journal (les entrées suivantes attendent une nouvelle ouverture).
function M.close()
  M.flush()
  S.dir, S.tail, S.lastFlush = nil, '', nil
end

---Texte des trois fichiers (du plus ancien au plus récent) et du tampon non écrit, pour un signalement.
---Ne lève jamais d'erreur : renvoie au moins le tampon.
---@return string
function M.export()
  M.flush()
  local out = {}
  pcall(function()
    if not S.dir then
      return
    end
    for i = M.FILE_COUNT, 1, -1 do
      local p = paths.assertInside(S.dir, fileFor(i))
      local attr = platform.attributes(p)
      if attr and not attr.isDirectory and attr.size <= M.MAX_FILE_BYTES then
        local text = platform.readFile(p)
        if text then
          out[#out + 1] = '== ' .. M.FILES[i] .. ' ==\n' .. text
        end
      end
    end
  end)
  if #S.buffer > 0 then
    out[#out + 1] = '== non écrit ==\n' .. table.concat(S.buffer)
  end
  return table.concat(out)
end

---État du journal (pour l'écran des réglages et les tests).
---@return {open:boolean, pending:integer, dropped:integer, failures:integer, lastError:string?}
function M.status()
  return {
    open = S.dir ~= nil,
    pending = #S.buffer,
    dropped = S.dropped,
    failures = S.failures,
    lastError = S.lastError,
  }
end

---Remet le journal à zéro (tests) : ferme sans vider, oublie le tampon et les noms appris.
function M.reset()
  S.dir, S.tail, S.buffer, S.bufferBytes, S.dropped = nil, '', {}, 0, 0
  S.lastFlush, S.failures, S.lastError, S.secrets = nil, 0, nil, {}
end

return M
