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
  prefixes = {}, -- débuts de chemin personnels appris à l'ouverture (« E:\Jean Dupont »)
}

-- Minuscules ASCII et latines accentuées (À–Þ, Ā–ž) à longueur d'octets égale : « Élodie » et « élodie »
-- sont le même nom appris, et les positions trouvées dans le texte replié valent pour le texte d'origine.
local function fold(s)
  s = s:lower()
  s = s:gsub('\195([\128-\158])', function(c)
    local b = c:byte()
    return b == 0x97 and nil or ('\195' .. string.char(b + 0x20))
  end)
  return (
    s:gsub('([\196\197])([\128-\191])', function(a, c)
      local cp = (a:byte() - 0xC0) * 64 + (c:byte() - 0x80)
      local pairEven = (cp >= 0x100 and cp <= 0x137) or (cp >= 0x14A and cp <= 0x177)
      local pairOdd = (cp >= 0x139 and cp <= 0x148) or (cp >= 0x179 and cp <= 0x17E)
      if (pairEven and cp % 2 == 0) or (pairOdd and cp % 2 == 1) then
        cp = cp + 1
        return string.char(0xC0 + math.floor(cp / 64), 0x80 + cp % 64)
      end
      return nil
    end)
  )
end

-- Remplace toutes les occurrences de needle (casse ignorée, voir fold) par repl.
local function replaceInsensitive(s, needle, repl)
  local low, n = fold(s), fold(needle)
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

-- Retient un nom d'utilisateur trouvé dans un chemin (masqué ensuite partout, y compris hors chemin). La
-- ponctuation finale (« 'C:\\Users\\bob'. ») n'en fait pas partie ; d'un nom à espaces, le premier mot est aussi
-- retenu (« Jean Dupont » : « jean » seul est masqué aussi). En cas de doute, masquer trop.
local function learnOne(low)
  if #low >= M.MIN_SECRET_LEN and not GENERIC_PROFILES[low] then
    S.secrets[low] = true
  end
end
local function learn(name)
  local low = fold(name):gsub("^[%s'%.]+", ''):gsub("[%s'%.]+$", '')
  learnOne(low)
  -- Premier mot seul aussi (« bob » de « bob introuvable » quand le message suit le chemin sans séparateur).
  local first = low:match('^([^%s]+)%s')
  if first then
    learnOne((first:gsub("['%.]+$", '')))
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

-- Segments de profil, avec ou sans lettre de lecteur (UNC, file:///C%3A/…) : « \Users\<nom> »,
-- « \Documents and Settings\<nom> », « \home\<nom> » (Proton, Wine, Linux), séparateurs \ / ou \\.
-- Le nom s'arrête au séparateur suivant ou à un caractère interdit dans un nom d'utilisateur Windows
-- (" / \ [ ] : ; | = , + * ? < >) ; il peut contenir des espaces (« Jean Dupont ») : en cas de doute, le masque
-- déborde plutôt que de laisser passer un nom.
local NAME = '([^\\/:;|=,%+%*%?"<>%[%]%c]+)'
local ROOTS = {
  '[Uu][Ss][Ee][Rr][Ss]',
  '[Dd][Oo][Cc][Uu][Mm][Ee][Nn][Tt][Ss] [Aa][Nn][Dd] [Ss][Ee][Tt][Tt][Ii][Nn][Gg][Ss]',
  '[Hh][Oo][Mm][Ee]',
}
-- Avec lettre de lecteur, tout le début du chemin devient <user> ; sans, la racine est gardée telle quelle.
local PROFILE_PATTERNS = {}
for _, root in ipairs(ROOTS) do
  PROFILE_PATTERNS[#PROFILE_PATTERNS + 1] = { '()%a:[\\/]+' .. root .. '[\\/]+' .. NAME, false }
end
for _, root in ipairs(ROOTS) do
  PROFILE_PATTERNS[#PROFILE_PATTERNS + 1] = { '([\\/]' .. root .. '[\\/]+)' .. NAME, true }
end

M.MAX_INPUT_BYTES = 4 * M.MAX_LINE_BYTES -- octets : texte coupé avant nettoyage (coût borné, voir sanitize)

-- E-mails : recherche ancrée sur « @ » puis extension à gauche et à droite (un motif glouton relancé à chaque
-- position était quadratique sur un long mot sans « @ », J9 M1).
local function maskEmails(s)
  if not s:find('@', 1, true) then
    return s
  end
  local out, pos = {}, 1
  local at = s:find('@', pos, true)
  while at do
    local a = at
    while a > pos and s:sub(a - 1, a - 1):match('[%w%.%%%+%-_]') do
      a = a - 1
    end
    local b = s:match('^[%w%-]+%.[%w%.%-]+()', at + 1)
    if a < at and b then
      out[#out + 1] = s:sub(pos, a - 1)
      out[#out + 1] = '<email>'
      pos = b
      at = s:find('@', pos, true)
    else
      at = s:find('@', at + 1, true)
    end
  end
  out[#out + 1] = s:sub(pos)
  return table.concat(out)
end

---Nettoie un texte avant journalisation (chemins personnels, e-mails, identifiants, caractères de contrôle).
---@param s any
---@return string
function M.sanitize(s)
  s = tostring(s)
  -- Coupé d'abord : le coût du nettoyage reste borné quel que soit le texte reçu (clé géante d'un fichier).
  if #s > M.MAX_INPUT_BYTES then
    s = cut(s, M.MAX_INPUT_BYTES)
  end
  for _, pat in ipairs(PROFILE_PATTERNS) do
    s = s:gsub(pat[1], function(prefix, name)
      -- « C:\Users\bob vers C:\… » : le nom s'arrête avant « : », la lettre du chemin suivant lui est rendue.
      local head, drive = name:match('^(.-)(%s+%a)$')
      if head and head ~= '' then
        name = head
      else
        drive = ''
      end
      learn(name)
      return (pat[2] and prefix or '') .. '<user>' .. drive
    end)
  end
  -- Partage réseau : nom de la machine (« \\PC-DE-BOB\ »), sauf le préfixe « \\?\ ».
  s = s:gsub('^\\\\[^\\/%?%s]+([\\/])', '\\\\<host>%1')
  s = s:gsub('([%s"\'=%(%[])\\\\[^\\/%?%s]+([\\/])', '%1\\\\<host>%2')
  -- Préfixes littéraux appris à l'ouverture (dossier Documents redirigé hors de \Users).
  for _, pre in ipairs(S.prefixes) do
    s = replaceInsensitive(s, pre, '<user>')
  end
  -- E-mails avant les noms appris : « alice@x.fr » doit devenir <email>, pas « <user>@x.fr ».
  s = maskEmails(s)
  -- Les plus longs d'abord : « jean dupont » avant « jean » (sinon « <user> DUPONT » selon l'ordre de pairs).
  local names = {}
  for name in pairs(S.secrets) do
    names[#names + 1] = name
  end
  table.sort(names, function(a, b)
    return #a > #b or (#a == #b and a < b)
  end)
  for _, name in ipairs(names) do
    s = replaceInsensitive(s, name, '<user>')
  end
  -- Identifiants : SteamID64 (17 chiffres commençant par 7656119, isolés), SteamID3, compte Steam des dossiers
  -- userdata, nom d'organisation OneDrive.
  s = s:gsub('%f[%d]7656119%d%d%d%d%d%d%d%d%d%d%f[%D]', '<id>')
  s = s:gsub('%[U:%d:%d+%]', '<id>')
  s = s:gsub('([Uu][Ss][Ee][Rr][Dd][Aa][Tt][Aa][\\/]+)%d+', '%1<id>')
  s = s:gsub('(OneDrive %- )[^\\/]+', '%1<org>')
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
    -- Le nom d'utilisateur du dossier de réglages est appris tout de suite (masqué même hors chemin). Documents
    -- redirigé hors de \Users (« E:\Jean Dupont\Documents ») : le début du chemin et le dossier parent de
    -- Documents sont appris tels quels.
    M.sanitize(dir)
    local pre = dir:match('^(.-)[\\/][Dd][Oo][Cc][Uu][Mm][Ee][Nn][Tt][Ss][\\/]')
    if pre and #pre > 3 and not fold(pre):find('[\\/]users[\\/]') then
      S.prefixes[#S.prefixes + 1] = pre
      local parent = pre:match('([^\\/]+)$')
      if parent then
        learn(parent)
      end
    end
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
  S.lastFlush, S.failures, S.lastError, S.secrets, S.prefixes = nil, 0, nil, {}, {}
end

return M
