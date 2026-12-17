-- Système de fichiers Windows simulé en mémoire, avec pannes injectables (disque plein, droits, plantage du jeu).
-- S'installe à la place de la plateforme : mockfs.install() ; mockfs.uninstall() pour revenir.
local platform = require('src/core/platform')
local sha256 = require('src/core/sha256')

local M = {}

---@class mockfs.FS
local FS = {}
FS.__index = FS

local function key(p)
  return (p:gsub('/', '\\'):gsub('\\+$', ''):lower())
end

local function parent(p)
  return p:match('^(.*)\\[^\\]+$')
end

---Nouveau système de fichiers vide (le lecteur D:\ existe).
---@return mockfs.FS
function M.new()
  local fs = setmetatable({
    files = {}, -- clé -> { name, data, readOnly }
    dirs = { ['d:'] = 'D:', ['c:'] = 'C:' },
    links = {},
    capacity = math.huge, -- octets libres
    clock = 1797500000,
    failures = {}, -- { op, match, error, once }
    ops = 0, -- opérations qui modifient le disque, comptées
    crashAt = nil, -- numéro de l'opération pendant laquelle le jeu « se ferme » (erreur 'CRASH')
    log = {},
    -- Réseau simulé : adresse -> { status, body } ou { err = message } ou fonction(url, headers) -> réponse.
    web = {},
    requests = {}, -- { url, headers } de chaque requête, dans l'ordre
    webQueue = nil, -- table : réponses gardées jusqu'à FS:flushWeb() (asynchrone) ; nil : réponse immédiate
    restarts = 0,
    opened = {},
    clipboard = nil,
    watchPaused = nil,
  }, FS)
  return fs
end

-- Zips simulés : les « données » d'un zip sont une chaîne unique (son empreinte SHA-256 est réelle), dont les
-- entrées sont gardées dans ce registre.
local zips = {}

---Fabrique un zip simulé. entries : liste { nom, contenu } (contenu nil : entrée de dossier).
---@param entries {[1]:string, [2]:string?}[]
---@return string data
function M.zip(entries)
  local parts, files, names = { 'MOCKZIP' }, {}, {}
  for _, e in ipairs(entries) do
    names[#names + 1] = e[1]
    files[e[1]] = e[2]
    parts[#parts + 1] = e[1] .. '=' .. sha256.hex(e[2] or '')
  end
  local data = table.concat(parts, '\n')
  zips[data] = { names = names, files = files }
  return data
end

---Rend les réponses HTTP gardées (mode asynchrone), dans l'ordre.
function FS:flushWeb()
  local q = self.webQueue or {}
  self.webQueue = {}
  for _, f in ipairs(q) do
    f()
  end
end

---Injecte une panne : l'opération op sur un chemin contenant match échoue.
function FS:fail(op, match, message, once)
  self.failures[#self.failures + 1] =
    { op = op, match = match and match:lower(), error = message or 'panne simulée', once = once }
end

function FS:clearFailures()
  self.failures = {}
  self.crashAt = nil
end

local MUTATING = { write = true, copy = true, move = true, delete = true, mkdir = true, rmdir = true }

-- Renvoie le message de panne injectée, ou nil ; lève 'CRASH' si le plantage est programmé pour cette opération.
-- Une écriture interrompue laisse un fichier partiel, comme sous Windows.
function FS:check(op, path, partial)
  self.log[#self.log + 1] = op .. ' ' .. path
  if MUTATING[op] then
    self.ops = self.ops + 1
    if self.crashAt == self.ops then
      self.crashAt = nil
      if partial then
        partial()
      end
      error('CRASH', 0)
    end
  end
  for i, f in ipairs(self.failures) do
    if f.op == op and (not f.match or key(path):find(f.match, 1, true)) then
      if f.once then
        table.remove(self.failures, i)
      end
      return f.error
    end
  end
  return nil
end

function FS:used()
  local n = 0
  for _, f in pairs(self.files) do
    n = n + #f.data
  end
  return n
end

function FS:put(path, data)
  self.clock = self.clock + 1
  local k = key(path)
  local d = parent(k)
  while d and not self.dirs[d] do
    self.dirs[d] = true
    d = parent(d)
  end
  self.files[k] = { name = path, data = data, mtime = self.clock }
end

function FS:get(path)
  local f = self.files[key(path)]
  return f and f.data
end

---Implémentation de la plateforme.
function FS:impl()
  local fs = self
  return {
    readFile = function(p)
      local e = fs:check('read', p)
      if e then
        return nil, e
      end
      local f = fs.files[key(p)]
      if not f then
        return nil, 'fichier absent : ' .. p
      end
      return f.data
    end,
    openRead = function(p)
      local e = fs:check('read', p)
      if e then
        return nil, e
      end
      local f = fs.files[key(p)]
      if not f then
        return nil, 'fichier absent : ' .. p
      end
      local data, pos = f.data, 0
      return {
        size = #data,
        read = function(n)
          local s = data:sub(pos + 1, pos + n)
          pos = pos + #s
          return s ~= '' and s or nil
        end,
        seek = function(at)
          pos = at
        end,
        close = function() end,
      }
    end,
    writeFile = function(p, data)
      local e = fs:check('write', p, function()
        if fs.dirs[parent(key(p)) or ''] then
          fs.files[key(p)] = { name = p, data = data:sub(1, math.floor(#data / 2)), mtime = fs.clock }
        end
      end)
      if e then
        return false, e
      end
      local k = key(p)
      if not fs.dirs[parent(k) or ''] then
        return false, 'dossier parent absent'
      end
      local old = fs.files[k]
      if old and old.readOnly then
        return false, 'lecture seule'
      end
      if fs:used() - (old and #old.data or 0) + #data > fs.capacity then
        -- Disque plein : comme Windows, un fichier partiel peut rester.
        fs.files[k] = { name = p, data = data:sub(1, math.max(0, fs.capacity - fs:used())) }
        return false, 'disque plein'
      end
      fs.clock = fs.clock + 1
      fs.files[k] = { name = p, data = data, mtime = fs.clock }
      return true
    end,
    exists = function(p)
      local k = key(p)
      return fs.files[k] ~= nil or fs.dirs[k] ~= nil
    end,
    dirExists = function(p)
      return fs.dirs[key(p)] ~= nil
    end,
    createDir = function(p)
      local e = fs:check('mkdir', p)
      if e then
        return false, e
      end
      local k = key(p)
      if fs.files[k] then
        return false, 'un fichier porte ce nom'
      end
      local d = k
      local chain = {}
      while d and not fs.dirs[d] do
        chain[#chain + 1] = d
        d = parent(d)
      end
      for i = #chain, 1, -1 do
        fs.dirs[chain[i]] = true
      end
      return true
    end,
    copyFile = function(src, dst, failIfExists)
      local e = fs:check('copy', dst)
      if e then
        return false, e
      end
      local f = fs.files[key(src)]
      if not f then
        return false, 'source absente'
      end
      if failIfExists ~= false and fs.files[key(dst)] then
        return false, 'destination existante'
      end
      if not fs.dirs[parent(key(dst)) or ''] then
        return false, 'dossier parent absent'
      end
      if fs:used() + #f.data > fs.capacity then
        return false, 'disque plein'
      end
      fs.clock = fs.clock + 1
      fs.files[key(dst)] = { name = dst, data = f.data, mtime = fs.clock }
      return true
    end,
    moveFile = function(src, dst, replace)
      local e = fs:check('move', src) or fs:check('moveto', dst)
      if e then
        return false, e
      end
      local ks, kd = key(src), key(dst)
      if not fs.dirs[parent(kd) or ''] then
        return false, 'dossier parent absent'
      end
      local f = fs.files[ks]
      if not f then
        return false, 'source absente'
      end
      if fs.files[kd] then
        if not replace then
          return false, 'destination existante'
        end
        if fs.files[kd].readOnly then
          return false, 'lecture seule'
        end
      end
      fs.files[kd] = { name = dst, data = f.data, mtime = f.mtime, readOnly = f.readOnly }
      fs.files[ks] = nil
      return true
    end,
    replaceFile = function()
      return false, 'replaceFile non simulé (non utilisé par le noyau)'
    end,
    deleteFile = function(p)
      local e = fs:check('delete', p)
      if e then
        return false, e
      end
      local f = fs.files[key(p)]
      if not f then
        return false, 'absent'
      end
      if f.readOnly then
        return false, 'lecture seule'
      end
      fs.files[key(p)] = nil
      return true
    end,
    deleteDir = function(p)
      local e = fs:check('rmdir', p)
      if e then
        return false, e
      end
      local k = key(p)
      for fk in pairs(fs.files) do
        if fk:sub(1, #k + 1) == k .. '\\' then
          return false, 'dossier non vide'
        end
      end
      for dk in pairs(fs.dirs) do
        if dk:sub(1, #k + 1) == k .. '\\' then
          return false, 'dossier non vide'
        end
      end
      fs.dirs[k] = nil
      return true
    end,
    listDir = function(p)
      local k = key(p)
      if not fs.dirs[k] then
        return nil, 'dossier absent'
      end
      local seen, out = {}, {}
      local function add(full, name)
        local rest = full:sub(#k + 2)
        if full:sub(1, #k + 1) == k .. '\\' and rest ~= '' and not rest:find('\\', 1, true) then
          if not seen[rest] then
            seen[rest] = true
            out[#out + 1] = name and name:match('([^\\/]+)$') or rest
          end
        end
      end
      for fk, f in pairs(fs.files) do
        add(fk, f.name)
      end
      for dk in pairs(fs.dirs) do
        add(dk)
      end
      table.sort(out)
      return out
    end,
    isLink = function(p)
      return fs.links[key(p)] == true
    end,
    fileSize = function(p)
      local f = fs.files[key(p)]
      return f and #f.data
    end,
    attributes = function(p)
      local k = key(p)
      local f = fs.files[k]
      if f then
        return {
          size = #f.data,
          mtime = f.mtime or 0,
          isDirectory = false,
          isLink = fs.links[k] == true,
          readOnly = f.readOnly == true,
        }
      end
      if fs.dirs[k] then
        return { size = 0, mtime = 0, isDirectory = true, isLink = fs.links[k] == true, readOnly = false }
      end
      return nil
    end,
    now = function()
      return fs.clock
    end,
    sha256 = function(data)
      return sha256.hex(data)
    end,
    httpGet = function(url, headers, cb)
      local copy = {}
      for k, v in pairs(headers or {}) do
        copy[k] = v
      end
      fs.requests[#fs.requests + 1] = { url = url, headers = copy }
      local r = fs.web[url]
      if type(r) == 'function' then
        r = r(url, headers)
      end
      local function answer()
        if not r then
          cb('hôte injoignable (simulé)', nil, nil)
        elseif r.err then
          cb(r.err, nil, nil)
        else
          cb(nil, r.status or 200, r.body)
        end
      end
      if fs.webQueue then
        fs.webQueue[#fs.webQueue + 1] = answer
      else
        answer()
      end
      return true
    end,
    zipList = function(data)
      local z = zips[data]
      if not z then
        return nil, 'zip illisible'
      end
      local out = {}
      for i, n in ipairs(z.names) do
        out[i] = n
      end
      return out
    end,
    zipRead = function(data, entry)
      local z = zips[data]
      local text = z and z.files[entry]
      if type(text) ~= 'string' then
        return nil, 'entrée absente'
      end
      return text
    end,
    pauseWatching = function(paused)
      fs.watchPaused = paused
      return true
    end,
    restartApp = function()
      fs.restarts = fs.restarts + 1
      return true
    end,
    openURL = function(url)
      fs.opened[#fs.opened + 1] = url
      return true
    end,
    setClipboard = function(text)
      fs.clipboard = text
      return true
    end,
  }
end

---Opérations qui ont modifié le disque (écriture, copie, renommage, suppression, création de dossier), chemins
---en minuscules : { op, path }.
---@return {op:string, path:string}[]
function FS:mutations()
  local out = {}
  for _, line in ipairs(self.log) do
    local op, path = line:match('^(%a+) (.*)$')
    if op and (MUTATING[op] or op == 'moveto') then
      out[#out + 1] = { op = op, path = key(path) }
    end
  end
  return out
end

---Installe ce système de fichiers comme plateforme active.
function FS:install()
  platform.set(self:impl())
  return self
end

function M.uninstall()
  platform.reset()
end

return M
