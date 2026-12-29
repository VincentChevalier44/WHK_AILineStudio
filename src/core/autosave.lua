-- Session de travail sauvegardée automatiquement (PDR §16) : document en cours + pile d'annulation, par tracé.
-- Dossier : <réglages>\sessions\<circuit>__<tracé>\ (nom de track_prefs.fileName sans « .json »). Rien n'est
-- jamais écrit ailleurs : toute écriture passe par atomic (garde paths.assertInside(settingsDir, …)).
--
-- Ce qui est enregistré : la pile de commands.lua telle qu'elle est, pas un instantané par état. Une commande
-- garde des différences (plages d'octets avant/après, ou documents entiers si le nombre de points change) : les
-- enregistrer telles quelles donne, après restauration, des annuler/rétablir identiques octet pour octet, et
-- coûte bien moins qu'un document complet par niveau (≈ 1,8 Mo par état sur la Nordschleife).
--
-- Stockage adressé par contenu : chaque chaîne d'octets (corps d'un document, plage modifiée, consignes, grille
-- recalculée) est un fichier <sha256>.bin, écrit une seule fois. Les documents et les commandes sont immuables une
-- fois commités (les éditeurs clonent avant de modifier, commands.lua applique sur une copie) : leurs empreintes
-- sont gardées dans des caches à clés faibles (identité de table), une sauvegarde ne recalcule que le neuf.
-- Les octets d'origine (corps des documents lus à l'import, grille source = fichier entier, consignes lues) ne sont
-- jamais copiés : à la restauration, ils viennent du document d'origine, dont l'empreinte a été vérifiée.
--
-- Ordre d'écriture : blobs (atomic.create) -> session.json (atomic.write, point de validation) -> retrait des
-- blobs que session.json ne cite plus. Une interruption laisse toujours la session précédente lisible.
--
-- Restauration : session.json lu en données (json.lua, jamais de load), chaque champ vérifié, chaque blob relu et
-- son SHA-256 contrôlé, chaque plage bornée. La session n'est proposée que si l'origine enregistrée a la même
-- empreinte que les fichiers lus à l'import (sinon le mod a été mis à jour : session périmée, R4). Tout ou rien :
-- le document de travail n'est modifié qu'une fois tout reconstruit.
local appInfo = require('src/core/app_info')
local atomic = require('src/core/atomic')
local binio = require('src/core/binio')
local commands = require('src/core/commands')
local hintsIo = require('src/core/hints_io')
local json = require('src/core/json')
local paths = require('src/core/paths')
local platform = require('src/core/platform')
local spline = require('src/core/spline_io')
local trackPrefs = require('src/core/track_prefs')

local M = {}

M.FORMAT = 1
M.DIR = 'sessions'
M.MANIFEST = 'session.json'
M.BLOB_EXT = '.bin'
M.INTERVAL_S = 30 -- s : cadence de la sauvegarde automatique (§16)
M.MAX_BYTES = 64 * 1024 * 1024 -- octets : total des blobs d'une session ; au-delà, les plus anciens niveaux partent
M.MAX_MANIFEST_BYTES = json.MAX_SIZE -- octets
M.MAX_LEVELS = commands.MAX_LEVELS -- commandes par liste (annuler, rétablir)
M.MAX_DOCS = 4 * commands.MAX_LEVELS + 8 -- documents distincts cités par une session
M.MAX_LABEL_KEY = 200 -- octets d'une clé i18n de libellé
M.MAX_PLAIN_DEPTH = 4 -- profondeur des tables de données (paramètres de libellé, infos de grille)
M.MAX_PLAIN_ITEMS = 256 -- entrées par table de données
M.MAX_INT = 2 ^ 31 - 1 -- champs int32 des documents
M.MAX_CMD_BYTES = 2 ^ 40 -- borne de vraisemblance du coût mémoire d'une commande (octets)

-- Champs Lua d'un document spline_io (en plus de points et extra). Un champ inconnu bloque la sauvegarde plutôt
-- que d'être perdu en silence.
local HEADER_FIELDS = { version = true, n = true, lapTime = true, sampleCount = true }
local DOC_FIELDS = { hasGrid = 'int', gridOffset = 'int', gridSrc = 'string', grid = 'table', gridRaw = 'string',
  pointToPoint='boolean' }
DOC_FIELDS.gridRawPoints = 'string'
-- Champs pouvant figurer dans les métadonnées d'une commande « plage » (jamais n : la taille ne change pas).
local META_FIELDS = { version = 'int', lapTime = 'int', sampleCount = 'int' }
for k, v in pairs(DOC_FIELDS) do
  META_FIELDS[k] = v
end
local PARTS = { 'fast', 'pit' }

---@class autosave.Session
---@field settingsDir string
---@field circuit string
---@field layout string
---@field dir string               -- dossier de la session
---@field lastSave integer         -- s
---@field savedVersion integer?    -- ws.version de la dernière sauvegarde réussie
---@field originRef table?         -- ws.origin pour lequel les caches valent
---@field docCache table           -- doc -> { desc, key, blobs }   (clés faibles)
---@field cmdCache table           -- commande -> parties encodées (clés faibles)
---@field fpCache table            -- document d'origine -> empreinte des octets (clés faibles)
---@field onDisk table<string, integer>  -- blobs présents et vérifiés -> taille

---@class autosave.Info
---@field savedAt integer
---@field app string
---@field undo integer             -- niveaux d'annulation
---@field redo integer             -- niveaux de rétablissement
---@field truncated boolean        -- des niveaux anciens ont été écartés (borne MAX_BYTES)
---@field bytes integer?           -- octets des blobs de la session
---@field written integer?         -- blobs écrits par cette sauvegarde
---@field empty boolean?           -- rien à garder : session effacée

local function weak()
  return setmetatable({}, { __mode = 'k' })
end

local function hash(data)
  local h = platform.sha256(data)
  if type(h) ~= 'string' or #h ~= 64 then
    error({ autosave = 'empreinte SHA-256 indisponible' })
  end
  return h:lower()
end

local function fail(msg)
  error({ autosave = msg }, 0)
end

local function isInt(v, lo, hi)
  return type(v) == 'number' and v % 1 == 0 and v >= lo and v <= hi
end

local function isHash(v)
  return type(v) == 'string' and #v == 64 and v:find('^[0-9a-f]+$') ~= nil
end

-- Table de données simple (clés texte, ou tableau 1..n ; valeurs texte, nombre fini, booléen, table simple).
local function isPlain(v, depth)
  local tv = type(v)
  if tv == 'string' or tv == 'boolean' then
    return true
  elseif tv == 'number' then
    return v == v and v ~= math.huge and v ~= -math.huge
  elseif tv ~= 'table' or depth > M.MAX_PLAIN_DEPTH or v == json.null or getmetatable(v) ~= nil then
    return false
  end
  local count, allStr, allNum = 0, true, true
  for k, x in pairs(v) do
    count = count + 1
    if count > M.MAX_PLAIN_ITEMS then
      return false
    end
    if type(k) ~= 'string' then
      allStr = false
    end
    if type(k) ~= 'number' or k < 1 or k % 1 ~= 0 then
      allNum = false
    end
    if not isPlain(x, depth + 1) then
      return false
    end
  end
  if allNum and not allStr then
    for i = 1, count do
      if v[i] == nil then
        return false
      end
    end
  end
  return allStr or allNum
end

-- Copie profonde d'une table simple (les tables décodées ne sont jamais partagées avec l'appelant).
local function copyPlain(v)
  if type(v) ~= 'table' then
    return v
  end
  local out = {}
  for k, x in pairs(v) do
    out[k] = copyPlain(x)
  end
  return out
end

---Dossier de la session d'un tracé, ou nil, erreur.
---@param settingsDir string
---@param circuit string
---@param layout string
---@return string?, string?
function M.dirFor(settingsDir, circuit, layout)
  local name = trackPrefs.fileName(circuit, layout):gsub('%.json$', ''):gsub('[%. ]+$', '_')
  local base, e = paths.join(settingsDir, M.DIR)
  if not base then
    return nil, e
  end
  return paths.join(base, name)
end

---Nouvel état de sauvegarde pour un tracé (aucun accès disque).
---@param settingsDir string
---@param circuit string
---@param layout string
---@param now integer?   -- s (défaut platform.now) : la première sauvegarde automatique vient INTERVAL_S après
---@return autosave.Session?, string?
function M.new(settingsDir, circuit, layout, now)
  local ok, dir, e = pcall(M.dirFor, settingsDir, circuit, layout)
  if not ok or not dir then
    return nil, tostring(ok and e or dir)
  end
  return {
    settingsDir = paths.normalize(settingsDir),
    circuit = circuit,
    layout = layout,
    dir = dir,
    lastSave = now or platform.now(),
    savedVersion = nil,
    originRef = nil,
    docCache = weak(),
    cmdCache = weak(),
    fpCache = weak(),
    onDisk = {},
  }
end

---Une sauvegarde automatique est-elle due ? (INTERVAL_S écoulées et document modifié depuis la dernière.)
---@param sess autosave.Session
---@param now integer
---@param ws table?   -- workspace : sans modification depuis la dernière sauvegarde, rien n'est dû
---@return boolean
function M.due(sess, now, ws)
  if not sess or type(now) ~= 'number' then
    return false
  end
  if ws and sess.savedVersion ~= nil and ws.version == sess.savedVersion then
    return false
  end
  return now - (sess.lastSave or 0) >= M.INTERVAL_S
end

-- ---------------------------------------------------------------------------------------------------------------
-- Empreintes d'origine (octets des fichiers lus à l'import)

-- Empreinte des octets du fichier d'où vient un document d'origine, ou false s'il était absent.
-- Spline avec grille : gridSrc est le fichier entier (spline_io.read) ; sans grille, write(read(f)) == f.
local function fingerprint(sess, doc, kind)
  if doc == nil then
    return false
  end
  local c = sess.fpCache[doc]
  if c ~= nil then
    return c
  end
  local fp
  if kind == 'hints' then
    fp = doc.existed and hash(hintsIo.write(doc)) or false
  elseif doc.hasGrid == 1 and type(doc.gridSrc) == 'string' and not doc.gridRaw then
    fp = hash(doc.gridSrc)
  else
    local data = spline.write(doc)
    if type(data) ~= 'string' then
      fail("document d'origine non sérialisable")
    end
    fp = hash(data)
  end
  sess.fpCache[doc] = fp
  return fp
end

local function objectOrigin(ws)
  local l=ws.layout or {}
  local tokens={}
  local function add(s) tokens[#tokens+1]=tostring(s) end
  -- Le relevé du jeu peut être enrichi après l’ouverture. Sur disque, utiliser
  -- la configuration du tracé pour ne pas dépendre du moment de la mesure.
  local disk=l.dir and l.circuit and l.layout~=nil
  local g=disk and {} or (ws.loaded and ws.loaded.game) or ws.game or {}
  for _,key in ipairs({'starts','pits'}) do
    add(key)
    for _,q in ipairs(g[key] or {}) do
      add(('%.3f,%.3f,%.3f'):format(q.x or 0,q.y or 0,q.z or 0))
      add(q.yaw or q.angle or 0)
      add(q.sc or false)
    end
  end
  if l.dir and l.circuit and l.layout then
    local root=l.layout=='' and l.dir or paths.dirname(l.dir)
    local ui=l.layout=='' and paths.join(root,'ui','ui_track.json') or paths.join(root,'ui',l.layout,'ui_track.json')
    local function config(p)
      if not platform.exists(p) then add('-');return end
      local raw=platform.readFile(p)
      if not raw then fail('Lecture impossible / '..p) end
      add(platform.sha256(raw))
    end
    config(ui);config(paths.join(root,'models.ini'))
    if l.layout~='' then config(paths.join(root,'models_'..l.layout..'.ini')) end
    local files=require('src/core/track_edges').modelFiles(root,l.circuit,l.layout)
    for _,p in ipairs(files) do
      local attr=platform.attributes(p) or {}
      add(p);add(attr.size);add(attr.mtime)
      if paths.basename(p):lower():match('^whkgrid_') then
        if not attr.size or attr.size>192*1024*1024 then fail('KN5 / '..p) end
        local bytes=platform.readFile(p)
        if not bytes or #bytes~=attr.size then fail('KN5 / '..p) end
        add(hash(bytes))
        platform.yield()
      end
    end
  end
  return platform.sha256(table.concat(tokens,'|'))
end

local function originPrints(sess, origin)
  return {
    fast = fingerprint(sess, origin.fast, 'spline'),
    pit = fingerprint(sess, origin.pit, 'spline'),
    hints = fingerprint(sess, origin.hints, 'hints'),
    drs = fingerprint(sess, origin.drs, 'hints'),
  }
end

-- ---------------------------------------------------------------------------------------------------------------
-- Description des documents (descripteur JSON + blobs)

-- Corps d'un document : fichier v7 sans grille (en-tête, points, bloc extra, hasGrid = 0), relu par spline_io.read.
local function bodyOf(doc)
  local w = binio.writer()
  w:i32(doc.version)
  w:i32(doc.n)
  w:i32(doc.lapTime)
  w:i32(doc.sampleCount)
  w:block(doc.points, doc.n * spline.POINT_SIZE)
  w:i32(doc.n)
  w:block(doc.extra, doc.n * spline.EXTRA_SIZE)
  w:i32(0)
  return w:result()
end

-- Encode une valeur de champ ; les chaînes deviennent des blobs (ou une référence à la grille source d'origine).
-- blobs[h] = { size, get } ; get() redonne les octets au moment de l'écriture.
local function encValue(v, origin, blobs, strHash)
  local tv = type(v)
  if v == nil then
    return { z = true }
  elseif tv == 'number' then
    if v ~= v or v == math.huge or v == -math.huge then
      fail('valeur non finie dans un document')
    end
    return { n = v }
  elseif tv == 'boolean' then
    return { b = v }
  elseif tv == 'string' then
    for _, k in ipairs(PARTS) do
      local o = origin[k]
      if o and o.gridSrc == v then
        return { o = k }
      end
    end
    local h = strHash[v]
    if not h then
      h = hash(v)
      strHash[v] = h
    end
    blobs[h] = { size = #v, str = v }
    return { s = h }
  elseif tv == 'table' and isPlain(v, 1) then
    return { t = copyPlain(v) }
  end
  fail('valeur de type ' .. tv .. ' non enregistrable')
end

-- Descripteur d'un document spline_io ou hints_io, mis en cache par identité.
-- Le cache ne référence jamais le document (pas d'éphémérons en LuaJIT) : les octets se relisent sur le document.
local function describe(sess, doc, kind, origin, strHash)
  local c = sess.docCache[doc]
  if c then
    return c
  end
  local blobs, desc = {}
  if kind == 'hints' then
    if type(doc.ini) ~= 'table' then
      fail('consignes illisibles')
    end
    local text = hintsIo.write(doc)
    local h = hash(text)
    blobs[h] = { size = #text, hints = true }
    desc = { k = 'hints', text = h, existed = doc.existed == true }
  else
    if doc.version ~= spline.VERSION or not isInt(doc.n, spline.MIN_POINTS, spline.MAX_POINTS) then
      fail('document hors bornes (version ou nombre de points)')
    end
    for k in pairs(doc) do
      if not (HEADER_FIELDS[k] or DOC_FIELDS[k] or k == 'points' or k == 'extra') then
        fail('champ de document inconnu : ' .. tostring(k))
      end
    end
    local body = bodyOf(doc)
    local h = hash(body)
    blobs[h] = { size = #body, body = true }
    local f = {}
    for k in pairs(DOC_FIELDS) do
      if doc[k] ~= nil then
        f[k] = encValue(doc[k], origin, blobs, strHash)
      end
    end
    desc = { k = 'spline', body = h, f = f }
  end
  local sizes = {}
  for h, b in pairs(blobs) do
    sizes[h] = { size = b.size, str = b.str, body = b.body, hints = b.hints }
  end
  c = { desc = desc, key = json.encode(desc), blobs = sizes }
  sess.docCache[doc] = c
  return c
end

-- Octets d'un blob de document.
local function docBlobBytes(doc, b)
  if b.str then
    return b.str
  elseif b.body then
    return bodyOf(doc)
  end
  return hintsIo.write(doc)
end

-- Parties encodées d'une commande (empreintes des plages et métadonnées), mises en cache par identité.
local function encodeCmd(sess, cmd, origin, strHash)
  local c = sess.cmdCache[cmd]
  if c then
    return c
  end
  if type(cmd.label) ~= 'table' or not isPlain(cmd.label, 1) then
    fail('libellé de commande non enregistrable')
  end
  c = { label = copyPlain(cmd.label), bytes = cmd.bytes or 0, parts = {}, blobs = {} }
  for _, key in ipairs(PARTS) do
    local d = cmd.parts[key]
    if d and d.kind == 'range' then
      local p = { kind = 'range', bytes = d.bytes or 0, meta = {} }
      for _, name in ipairs({ 'points', 'extra' }) do
        local r = d[name]
        if r then
          local ho, hn = hash(r.old), hash(r.new)
          c.blobs[ho] = { size = #r.old, str = r.old }
          c.blobs[hn] = { size = #r.new, str = r.new }
          p[name] = { off = r.off, old = ho, new = hn }
        end
      end
      for k, m in pairs(d.meta or {}) do
        if not META_FIELDS[k] then
          fail('métadonnée de commande inconnue : ' .. tostring(k))
        end
        p.meta[k] = { old = encValue(m.old, origin, c.blobs, strHash), new = encValue(m.new, origin, c.blobs, strHash) }
      end
      c.parts[key] = p
    elseif d and d.kind == 'whole' then
      c.parts[key] = { kind = 'whole', bytes = d.bytes or 0 } -- documents relus sur la commande
    elseif d then
      fail('partie de commande inconnue')
    end
  end
  sess.cmdCache[cmd] = c
  return c
end

-- ---------------------------------------------------------------------------------------------------------------
-- Écriture

local function blobPath(sess, h)
  return paths.assertInside(sess.settingsDir, paths.join(sess.dir, h .. M.BLOB_EXT))
end

local function ensureDirs(sess)
  local base = paths.join(sess.settingsDir, M.DIR)
  if not platform.dirExists(sess.settingsDir) then
    local ok, e = platform.createDir(sess.settingsDir)
    if not ok then
      fail('dossier des réglages impossible à créer : ' .. tostring(e))
    end
  end
  for _, d in ipairs({ base, sess.dir }) do
    d = paths.assertInside(sess.settingsDir, d)
    if not platform.dirExists(d) then
      local ok, e = platform.createDir(d)
      if not ok then
        fail('dossier de session impossible à créer : ' .. tostring(e))
      end
    end
  end
end

-- Écrit un blob s'il n'est pas déjà présent. Un blob déjà vérifié (sess.onDisk) est seulement re-stat : il peut
-- avoir été retiré entre deux sauvegardes (autre instance, effacement manuel). getBytes n'est appelé qu'en cas
-- d'écriture (le corps d'un document n'est pas resérialisé pour rien). Renvoie true s'il a fallu l'écrire.
local function writeBlob(sess, h, size, getBytes)
  local p = blobPath(sess, h)
  local attr = platform.attributes(p)
  if sess.onDisk[h] == size and attr and not attr.isDirectory and attr.size == size then
    return false
  end
  local bytes = getBytes()
  if attr then
    if not attr.isDirectory and attr.size == #bytes and platform.readFile(p) == bytes then
      sess.onDisk[h] = #bytes
      return false
    end
    -- Blob abîmé (même nom, autre contenu) : remplacé.
    platform.deleteFile(p)
  end
  local ok, e = atomic.create(sess.settingsDir, p, bytes)
  if not ok then
    fail('écriture de la session impossible : ' .. tostring(e))
  end
  sess.onDisk[h] = #bytes
  return true
end

-- Fichiers de la session que l'app peut retirer : blobs, manifeste, et leurs temporaires d'atomic.
local function ownFile(name)
  local stem = name:gsub('%.whk%.tmp$', ''):gsub('%.whk%.old$', '')
  return stem == M.MANIFEST or (#stem == 64 + #M.BLOB_EXT and isHash(stem:sub(1, 64)) and stem:sub(65) == M.BLOB_EXT)
end

-- Retire les blobs que le manifeste ne cite plus (et les temporaires orphelins).
local function collect(sess, keep)
  local names = platform.listDir(sess.dir)
  for _, name in ipairs(names or {}) do
    if ownFile(name) and name ~= M.MANIFEST then
      local h = name:sub(1, 64)
      if not (keep[h] and name == h .. M.BLOB_EXT) then
        local p = paths.assertInside(sess.settingsDir, paths.join(sess.dir, name))
        if platform.deleteFile(p) then
          sess.onDisk[h] = nil
        end
      end
    end
  end
end

-- Réinitialise les caches si le document de travail a changé d'origine (autre import).
local function bindOrigin(sess, origin)
  if sess.originRef ~= origin then
    sess.originRef = origin
    sess.docCache, sess.cmdCache = weak(), weak()
  end
end

local function sameRefs(a, b)
  return a.objects==b.objects and a.starts==b.starts and a.fast == b.fast and a.pit == b.pit
    and a.hints == b.hints and a.drs == b.drs
end

local function doSave(sess, ws)
  local origin = ws.origin
  bindOrigin(sess, origin)
  -- Instantané : documents et commandes sont immuables, l'édition peut continuer pendant la tâche.
  local version = ws.version
  local bundle = { fast = ws.bundle.fast, pit = ws.bundle.pit, hints = ws.bundle.hints,
    drs = ws.bundle.drs, starts=ws.bundle.starts,objects=ws.bundle.objects }
  local undo, redo = {}, {}
  for i, c in ipairs(ws.stack.undoList) do
    undo[i] = c
  end
  for i, c in ipairs(ws.stack.redoList) do
    redo[i] = c
  end
  if #undo == 0 and #redo == 0 and sameRefs(bundle, origin) then
    local ok, e = M.clear(sess.settingsDir, sess.circuit, sess.layout, sess)
    if not ok then
      fail(e)
    end
    sess.lastSave, sess.savedVersion = platform.now(), version
    return { empty = true, undo = 0, redo = 0, truncated = false, bytes = 0, written = 0 }
  end
  local prints = originPrints(sess, origin)
  local strHash = {}
  -- Blobs d'origine : jamais écrits, relus sur le document d'origine à la restauration.
  local originBlobs = {}
  for _, k in ipairs({ 'fast', 'pit', 'hints', 'drs' }) do
    local o = origin[k]
    if o then
      local d = describe(sess, o, (k == 'hints' or k == 'drs') and 'hints' or 'spline', origin, strHash)
      for h, b in pairs(d.blobs) do
        if b.body or b.hints then
          originBlobs[h] = true
        end
      end
    end
  end
  ensureDirs(sess)

  local docs, docIndex, keyIndex = {}, {}, {}
  local counted, total, written = {}, 0, 0
  local blobSizes = {}

  -- Élément (bundle courant ou commande) : documents cités + blobs ; accepté s'il tient dans la borne.
  local function item(docList, extraBlobs, mandatory)
    local need, add = {}, 0
    local described = {}
    for i, entry in ipairs(docList) do
      local d = describe(sess, entry.doc, entry.kind, origin, strHash)
      described[i] = d
      for h, b in pairs(d.blobs) do
        if not originBlobs[h] and not counted[h] and not need[h] then
          need[h] = { doc = entry.doc, b = b }
          add = add + b.size
        end
      end
    end
    for h, b in pairs(extraBlobs or {}) do
      if not originBlobs[h] and not counted[h] and not need[h] then
        need[h] = { b = b }
        add = add + b.size
      end
    end
    if total + add > M.MAX_BYTES then
      if mandatory then
        fail(('document en cours trop volumineux pour la session (%d octets, borne %d)'):format(add, M.MAX_BYTES))
      end
      return nil
    end
    for h, n in pairs(need) do
      local function getBytes()
        return n.doc and docBlobBytes(n.doc, n.b) or n.b.str
      end
      if writeBlob(sess, h, n.b.size, getBytes) then
        written = written + 1
        platform.yield()
      end
      counted[h] = true
      blobSizes[h] = n.b.size
    end
    total = total + add
    local idx = {}
    for i, entry in ipairs(docList) do
      local d = described[i]
      local j = docIndex[entry.doc] or keyIndex[d.key]
      if not j then
        docs[#docs + 1] = d.desc
        j = #docs
        keyIndex[d.key] = j
      end
      docIndex[entry.doc] = j
      idx[i] = j
    end
    return idx
  end

  local function docRef(doc, kind, list)
    if doc ~= nil then
      list[#list + 1] = { doc = doc, kind = kind }
    end
  end

  -- Bundle courant (toujours gardé).
  local cur = {}
  docRef(bundle.fast, 'spline', cur)
  docRef(bundle.pit, 'spline', cur)
  docRef(bundle.hints, 'hints', cur)
  docRef(bundle.drs, 'hints', cur)
  local curIdx = item(cur, nil, true)
  local current, n = {starts=bundle.starts,objects=bundle.objects}, 0
  for _, k in ipairs({ 'fast', 'pit', 'hints', 'drs' }) do
    if bundle[k] ~= nil then
      n = n + 1
      current[k] = curIdx[n]
    else
      current[k] = 0
    end
  end
  platform.yield()

  -- Commande : encodée puis rattachée à ses documents (parties « entières » et consignes).
  local function cmdItem(cmd)
    local c = encodeCmd(sess, cmd, origin, strHash)
    local list, refs = {}, {}
    for _, key in ipairs(PARTS) do
      local d = cmd.parts[key]
      if d and d.kind == 'whole' then
        refs[#refs + 1] = { key = key, side = 'before', has = d.before ~= nil }
        docRef(d.before, 'spline', list)
        refs[#refs + 1] = { key = key, side = 'after', has = d.after ~= nil }
        docRef(d.after, 'spline', list)
      end
    end
    for _, key in ipairs({'hints','drs'}) do
      local h = cmd.parts[key]
      if h then
        refs[#refs + 1] = { key = key, side = 'before', has = h.before ~= nil }; docRef(h.before, 'hints', list)
        refs[#refs + 1] = { key = key, side = 'after', has = h.after ~= nil }; docRef(h.after, 'hints', list)
      end
    end
    local idx = item(list, c.blobs, false)
    if not idx then
      return nil
    end
    local out = { label = c.label, bytes = c.bytes, starts=cmd.parts.starts,objects=cmd.parts.objects }
    for key, p in pairs(c.parts) do
      local q = {}
      for k, v in pairs(p) do
        q[k] = v
      end
      out[key] = q
    end
    for _, key in ipairs({'hints','drs'}) do if cmd.parts[key] then out[key] = {} end end
    local j = 0
    for _, r in ipairs(refs) do
      local v = 0
      if r.has then
        j = j + 1
        v = idx[j]
      end
      out[r.key][r.side] = v
    end
    return out
  end

  -- Niveaux gardés du plus proche au plus lointain, en alternant annuler / rétablir ; une liste s'arrête au
  -- premier niveau qui ne tient plus (elle doit rester contiguë depuis l'état courant).
  local undoOut, redoOut = {}, {}
  local ui, ri = #undo, #redo
  local truncated = false
  while ui > 0 or ri > 0 do
    if ui > 0 then
      local e = cmdItem(undo[ui])
      if e then
        table.insert(undoOut, 1, e)
        ui = ui - 1
      else
        truncated, ui = true, 0
      end
      platform.yield()
    end
    if ri > 0 then
      local e = cmdItem(redo[ri])
      if e then
        table.insert(redoOut, 1, e)
        ri = ri - 1
      else
        truncated, ri = true, 0
      end
      platform.yield()
    end
  end

  local now = platform.now()
  local withGrid=bundle.starts or bundle.objects
  for _,list in ipairs({undo,redo}) do
    for _,cmd in ipairs(list) do
      if cmd.parts.starts or cmd.parts.objects then withGrid=true;break end
    end
  end
  if withGrid then
    local stamp=objectOrigin(ws)
    if sess.gridSource and stamp~=sess.gridSource then fail('KN5 / grille modifiée pendant la session') end
    sess.gridSource,prints.objects=stamp,stamp
  end
  local manifest = {
    format = M.FORMAT,
    app = appInfo.VERSION,
    circuit = sess.circuit,
    layout = sess.layout,
    savedAt = now,
    origin = prints,
    blobs = blobSizes,
    docs = docs,
    current = current,
    undo = undoOut,
    redo = redoOut,
    truncated = truncated,
  }
  local okEnc, text = pcall(json.encode, manifest)
  if not okEnc then
    fail('session non encodable : ' .. tostring(text))
  end
  if #text > M.MAX_MANIFEST_BYTES then
    fail('session trop grande (manifeste)')
  end
  local target = paths.assertInside(sess.settingsDir, paths.join(sess.dir, M.MANIFEST))
  local ok, e = atomic.write(sess.settingsDir, target, text, function(back)
    return json.decode(back) ~= nil, 'manifeste illisible'
  end)
  if not ok then
    fail('écriture de la session impossible : ' .. tostring(e))
  end
  collect(sess, counted)
  sess.lastSave, sess.savedVersion = now, version
  return {
    savedAt = now,
    app = appInfo.VERSION,
    undo = #undoOut,
    redo = #redoOut,
    truncated = truncated,
    bytes = total,
    written = written,
  }
end

local function protect(fn, ...)
  local ok, res = pcall(fn, ...)
  if ok then
    return res
  end
  if type(res) == 'table' and res.autosave then
    return nil, res.autosave
  end
  return nil, tostring(res)
end

---Enregistre la session (peut tourner dans une tâche de jobs.lua : cède la main entre les gros fichiers).
---Jamais d'exception : renvoie true, infos ou false, message. En cas d'échec, la session précédente reste lisible.
---@param sess autosave.Session
---@param ws table   -- workspace.State
---@return boolean ok, autosave.Info|string
function M.save(sess, ws)
  local info, e = protect(doSave, sess, ws)
  if not info then
    return false, e
  end
  return true, info
end

-- ---------------------------------------------------------------------------------------------------------------
-- Lecture

-- Lit et vérifie session.json. Renvoie manifeste ou nil, raison ('none', 'other', 'corrupt'), détail.
local function readManifest(settingsDir, circuit, layout)
  local dir = M.dirFor(settingsDir, circuit, layout)
  if not dir then
    return nil, 'none'
  end
  local p = paths.join(dir, M.MANIFEST)
  local attr = p and platform.attributes(p)
  if not attr or attr.isDirectory then
    return nil, 'none'
  end
  if attr.size > M.MAX_MANIFEST_BYTES then
    return nil, 'corrupt', 'manifeste trop grand'
  end
  local text = platform.readFile(p)
  if not text then
    return nil, 'corrupt', 'manifeste illisible'
  end
  local m, e = json.decode(text)
  if type(m) ~= 'table' then
    return nil, 'corrupt', e or 'manifeste illisible'
  end
  if m.format ~= M.FORMAT then
    return nil, 'corrupt', 'format de session inconnu'
  end
  if m.circuit ~= circuit or m.layout ~= layout then
    -- Deux tracés aux noms voisins peuvent partager un nom de dossier : jamais la session d'un autre.
    return nil, 'other'
  end
  local o = m.origin
  if type(o) ~= 'table' then
    return nil, 'corrupt', 'origine absente'
  end
  for _, k in ipairs({ 'fast', 'pit', 'hints', 'drs' }) do
    if not (o[k] == false or isHash(o[k]) or (k == 'drs' and o[k] == nil)) then
      return nil, 'corrupt', 'empreinte d’origine invalide'
    end
  end
  if not isInt(m.savedAt, 0, 2 ^ 53) or type(m.truncated) ~= 'boolean' or type(m.app) ~= 'string' then
    return nil, 'corrupt', 'en-tête invalide'
  end
  for _, k in ipairs({ 'docs', 'undo', 'redo', 'blobs', 'current' }) do
    if type(m[k]) ~= 'table' or m[k] == json.null then
      return nil, 'corrupt', 'champ manquant : ' .. k
    end
  end
  if #m.undo > M.MAX_LEVELS or #m.redo > M.MAX_LEVELS or #m.docs > M.MAX_DOCS then
    return nil, 'corrupt', 'session trop longue'
  end
  return m, dir
end

local function infoOf(m)
  return { savedAt = m.savedAt, app = m.app, undo = #m.undo, redo = #m.redo, truncated = m.truncated }
end

local function checkOrigin(sess, m, ws)
  if m.origin.objects and m.origin.objects~=objectOrigin(ws) then return false end
  local prints = originPrints(sess, ws.origin)
  for _, k in ipairs({ 'fast', 'pit', 'hints', 'drs' }) do
    if not (k == 'drs' and m.origin[k] == nil) and prints[k] ~= m.origin[k] then
      return false
    end
  end
  return true
end

---Une session restaurable existe-t-elle pour ce tracé ? (Lecture du manifeste et contrôle de l'origine, sans
---relire les blobs.) Renvoie infos, ou nil, raison : 'none', 'other', 'stale' (mod mis à jour), 'corrupt', 'error'.
---@param settingsDir string
---@param circuit string
---@param layout string
---@param ws table
---@return autosave.Info?, string?, string?
function M.peek(settingsDir, circuit, layout, ws)
  local ok, a, b, c = pcall(function()
    local m, why, detail = readManifest(settingsDir, circuit, layout)
    if not m then
      return nil, why, detail
    end
    local sess = M.new(settingsDir, circuit, layout)
    if not checkOrigin(sess, m, ws) then
      return nil, 'stale'
    end
    return infoOf(m)
  end)
  if not ok then
    return nil, 'error', type(a) == 'table' and a.autosave or tostring(a)
  end
  return a, b, c
end

local function corrupt(msg)
  error({ corrupt = msg }, 0)
end

-- Reconstruit tout depuis le manifeste ; ne touche pas ws. Renvoie { bundle, undo, redo, sess }.
local function rebuild(sess, m, ws)
  local origin = ws.origin
  local strHash = {}
  -- Octets et documents d'origine, servis sans lecture disque.
  -- Tables de données (infos de grille) : workspace.sameDoc les compare par référence ; une table égale à celle
  -- d'un document d'origine redevient cette table, et deux tables égales n'en font qu'une.
  local known, originByKey, tables = {}, {}, {}
  for _, k in ipairs({ 'fast', 'pit', 'hints', 'drs' }) do
    local o = origin[k]
    if o then
      local d = describe(sess, o, (k == 'hints' or k == 'drs') and 'hints' or 'spline', origin, strHash)
      originByKey[d.key] = o
      for h, b in pairs(d.blobs) do
        known[h] = docBlobBytes(o, b)
      end
      for f, kind in pairs(DOC_FIELDS) do
        if kind == 'table' and type(o[f]) == 'table' then
          local okKey, key = pcall(json.encode, o[f])
          if okKey then
            tables[key] = tables[key] or o[f]
          end
        end
      end
    end
  end
  local totalRead = 0
  local function blob(h)
    if not isHash(h) then
      corrupt('empreinte de blob invalide')
    end
    if known[h] then
      return known[h]
    end
    local size = m.blobs[h]
    if not isInt(size, 0, M.MAX_BYTES) then
      corrupt('taille de blob invalide')
    end
    totalRead = totalRead + size
    if totalRead > M.MAX_BYTES then
      corrupt('session plus grande que la borne')
    end
    local p = paths.join(sess.dir, h .. M.BLOB_EXT)
    local attr = p and platform.attributes(p)
    if not attr or attr.isDirectory or attr.size ~= size then
      corrupt('blob absent ou de taille inattendue')
    end
    local data = platform.readFile(p)
    if type(data) ~= 'string' or #data ~= size or hash(data) ~= h then
      corrupt('blob altéré')
    end
    known[h] = data
    sess.onDisk[h] = size
    platform.yield()
    return data
  end

  local function decValue(e, kind)
    if type(e) ~= 'table' then
      corrupt('valeur invalide')
    end
    local nk = 0
    for _ in pairs(e) do
      nk = nk + 1
    end
    if nk ~= 1 then
      corrupt('valeur invalide')
    end
    if e.z == true then
      return nil
    elseif e.b ~= nil then
      if kind~='boolean' or type(e.b)~='boolean' then corrupt('booléen invalide') end
      return e.b
    elseif e.n ~= nil then
      if kind ~= 'int' or not isInt(e.n, -M.MAX_INT - 1, M.MAX_INT) then
        corrupt('nombre invalide')
      end
      return e.n
    elseif e.s ~= nil then
      if kind ~= 'string' then
        corrupt('texte inattendu')
      end
      return blob(e.s)
    elseif e.o ~= nil then
      local o = (e.o == 'fast' or e.o == 'pit') and origin[e.o]
      if kind ~= 'string' or not o or type(o.gridSrc) ~= 'string' then
        corrupt("référence à l'origine invalide")
      end
      return o.gridSrc
    elseif e.t ~= nil then
      if kind ~= 'table' or type(e.t) ~= 'table' or not isPlain(e.t, 1) then
        corrupt('table invalide')
      end
      local key = json.encode(e.t)
      if not tables[key] then
        tables[key] = copyPlain(e.t)
      end
      return tables[key]
    end
    corrupt('valeur invalide')
  end

  -- Documents.
  local docs = {}
  local onlyKeys = function(t, allowed)
    for k in pairs(t) do
      if not allowed[k] then
        corrupt('champ inattendu : ' .. tostring(k))
      end
    end
  end
  for i, d in ipairs(m.docs) do
    if type(d) ~= 'table' then
      corrupt('document invalide')
    end
    local okKey, key = pcall(json.encode, d)
    local doc = okKey and originByKey[key]
    if not doc then
      if d.k == 'hints' then
        onlyKeys(d, { k = true, text = true, existed = true })
        if type(d.existed) ~= 'boolean' then
          corrupt('consignes invalides')
        end
        doc = hintsIo.read(blob(d.text))
        doc.existed = d.existed
      elseif d.k == 'spline' then
        onlyKeys(d, { k = true, body = true, f = true })
        if type(d.f) ~= 'table' then
          corrupt('document invalide')
        end
        local sd, se = spline.read(blob(d.body))
        if not sd then
          corrupt('corps de document illisible : ' .. tostring(se and se.message))
        end
        doc = sd
        for k, e in pairs(d.f) do
          local kind = DOC_FIELDS[k]
          if not kind then
            corrupt('champ de document inconnu : ' .. tostring(k))
          end
          doc[k] = decValue(e, kind)
        end
        if not (doc.hasGrid == 0 or doc.hasGrid == 1) then
          corrupt('drapeau de grille invalide')
        end
        if doc.gridOffset ~= nil and (not doc.gridSrc or doc.gridOffset < 0 or doc.gridOffset > #doc.gridSrc) then
          corrupt('position de grille invalide')
        end
      else
        corrupt('type de document inconnu')
      end
    end
    docs[i] = doc
  end
  local function docAt(j, kind, allowNil)
    if j == 0 and allowNil then
      return nil
    end
    if not isInt(j, 1, #docs) then
      corrupt('référence de document invalide')
    end
    local doc = docs[j]
    local isHints = doc.ini ~= nil
    if (kind == 'hints') ~= isHints then
      corrupt('document de mauvais type')
    end
    return doc
  end

  -- Bundle courant.
  local cur = m.current
  local bundle = {
    fast = docAt(cur.fast, 'spline', true),
    pit = docAt(cur.pit, 'spline', true),
    hints = docAt(cur.hints, 'hints', true),
    drs = origin.drs,
  }

  local function positions(a)
    if a==nil then return nil end
    if not require('src/core/start_grid').valid(a) then corrupt('AC_START') end
    return a
  end
  local function infrastructure(o)
    if o~=nil and not require('src/core/start_grid').validObjects(o) then corrupt('KN5') end
    return o
  end
  bundle.objects=infrastructure(cur.objects)
  bundle.starts=positions(cur.starts)
  if cur.drs ~= nil then bundle.drs=docAt(cur.drs,'hints',true) end

  -- Commandes.
  local function decCmd(e)
    if type(e) ~= 'table' then
      corrupt('commande invalide')
    end
    onlyKeys(e, { label = true, bytes = true, fast = true, pit = true,
      hints = true, drs = true, starts=true,objects=true })
    local label = e.label
    if
      type(label) ~= 'table'
      or not isPlain(label, 1)
      or type(label.key) ~= 'string'
      or #label.key > M.MAX_LABEL_KEY
    then
      corrupt('libellé invalide')
    end
    if not isInt(e.bytes, 0, M.MAX_CMD_BYTES) then
      corrupt('coût de commande invalide')
    end
    local cmd = { label = copyPlain(label), parts = {}, bytes = e.bytes }
    for _, key in ipairs(PARTS) do
      local p = e[key]
      if p ~= nil then
        if type(p) ~= 'table' or not isInt(p.bytes, 0, M.MAX_CMD_BYTES) then
          corrupt('partie invalide')
        end
        if p.kind == 'whole' then
          onlyKeys(p, { kind = true, bytes = true, before = true, after = true })
          cmd.parts[key] = {
            kind = 'whole',
            bytes = p.bytes,
            before = docAt(p.before, 'spline', true),
            after = docAt(p.after, 'spline', true),
          }
        elseif p.kind == 'range' then
          onlyKeys(p, { kind = true, bytes = true, points = true, extra = true, meta = true })
          local d = { kind = 'range', bytes = p.bytes, meta = {} }
          for _, name in ipairs({ 'points', 'extra' }) do
            local r = p[name]
            if r ~= nil then
              if type(r) ~= 'table' then
                corrupt('plage invalide')
              end
              onlyKeys(r, { off = true, old = true, new = true })
              local old, new = blob(r.old), blob(r.new)
              if not isInt(r.off, 0, M.MAX_BYTES) or #old ~= #new or #old == 0 then
                corrupt('plage invalide')
              end
              d[name] = { off = r.off, old = old, new = new }
            end
          end
          if type(p.meta) ~= 'table' then
            corrupt('métadonnées invalides')
          end
          for k, mm in pairs(p.meta) do
            local kind = META_FIELDS[k]
            if not kind or type(mm) ~= 'table' then
              corrupt('métadonnée inconnue : ' .. tostring(k))
            end
            onlyKeys(mm, { old = true, new = true })
            d.meta[k] = { old = decValue(mm.old, kind), new = decValue(mm.new, kind) }
          end
          cmd.parts[key] = d
        else
          corrupt('partie de commande inconnue')
        end
      end
    end
    if e.hints ~= nil then
      if type(e.hints) ~= 'table' then
        corrupt('consignes de commande invalides')
      end
      onlyKeys(e.hints, { before = true, after = true })
      cmd.parts.hints = { before = docAt(e.hints.before, 'hints', true), after = docAt(e.hints.after, 'hints', true) }
    end
    if e.objects then
      if type(e.objects)~='table' then corrupt('KN5') end
      cmd.parts.objects={before=infrastructure(e.objects.before),after=infrastructure(e.objects.after)}
    end
    if e.starts then
      if type(e.starts)~='table' then corrupt('AC_START') end
      cmd.parts.starts={before=positions(e.starts.before),after=positions(e.starts.after)}
    end
    if e.drs ~= nil then
      if type(e.drs) ~= 'table' then corrupt('DRS invalide') end
      onlyKeys(e.drs, { before = true, after = true })
      cmd.parts.drs = { before = docAt(e.drs.before, 'hints', true), after = docAt(e.drs.after, 'hints', true) }
    end
    if next(cmd.parts) == nil then
      corrupt('commande vide')
    end
    return cmd
  end
  local undo, redo = {}, {}
  for i, e in ipairs(m.undo) do
    undo[i] = decCmd(e)
  end
  for i, e in ipairs(m.redo) do
    redo[i] = decCmd(e)
  end

  -- Bornes des plages le long de la pile (aucune copie hors tableau à l'annulation / au rétablissement) :
  -- on suit le nombre de points de chaque document depuis l'état courant, vers le passé puis vers le futur.
  local function walk(list, from, to, stepDir, dir)
    local n = { fast = bundle.fast and bundle.fast.n, pit = bundle.pit and bundle.pit.n }
    for i = from, to, stepDir do
      local cmd = list[i]
      for _, key in ipairs(PARTS) do
        local d = cmd.parts[key]
        if d and d.kind == 'whole' then
          local src, dst = d.after, d.before
          if dir == 'new' then
            src, dst = d.before, d.after
          end
          if (src and src.n) ~= n[key] then
            corrupt('pile incohérente (document entier)')
          end
          n[key] = dst and dst.n
        elseif d then
          if not n[key] then
            corrupt('pile incohérente (plage sans document)')
          end
          for _, part in ipairs({ { 'points', spline.POINT_SIZE }, { 'extra', spline.EXTRA_SIZE } }) do
            local r = d[part[1]]
            if r and r.off + #r.old > n[key] * part[2] then
              corrupt('plage hors du document')
            end
          end
        end
      end
    end
  end
  walk(undo, #undo, 1, -1, 'old')
  walk(redo, #redo, 1, -1, 'new')
  return { bundle = bundle, undo = undo, redo = redo }
end

---Restaure la session d'un tracé dans le document de travail ws (fraîchement importé, sans modification).
---Tout ou rien : ws n'est modifié qu'une fois la session entièrement relue et vérifiée.
---Renvoie l'état de sauvegarde (caches amorcés, à garder pour les sauvegardes suivantes) et les infos, ou
---nil, raison : 'none', 'other', 'stale' (origine différente : mod mis à jour), 'busy' (ws déjà modifié),
---'corrupt' (fichier tronqué, altéré, piégé), 'error' ; plus un détail.
---@param settingsDir string
---@param circuit string
---@param layout string
---@param ws table   -- workspace.State
---@return autosave.Session?, autosave.Info|string|nil, string?
function M.load(settingsDir, circuit, layout, ws)
  local ok, a, b, c = pcall(function()
    local m, why, detail = readManifest(settingsDir, circuit, layout)
    if not m then
      return nil, why, detail
    end
    local sess, e = M.new(settingsDir, circuit, layout)
    if not sess then
      return nil, 'error', e
    end
    bindOrigin(sess, ws.origin)
    if not checkOrigin(sess, m, ws) then
      return nil, 'stale'
    end
    if ws.stack:canUndo() or ws.stack:canRedo() or not sameRefs(ws.bundle, ws.origin) then
      return nil, 'busy'
    end
    local r = rebuild(sess, m, ws)
    -- Application (rien ne peut plus échouer).
    local stack = commands.stack()
    stack.undoList, stack.redoList = r.undo, r.redo
    local bytes = 0
    for _, list in ipairs({ r.undo, r.redo }) do
      for _, cmd in ipairs(list) do
        bytes = bytes + cmd.bytes
      end
    end
    stack.bytes = bytes
    ws.stack = stack
    ws.bundle = r.bundle
    ws.version = ws.version + 1
    ws.resultVersion = -1
    ws.fixed = {}
    -- Les blobs relus sont marqués présents (sess.onDisk) : la prochaine sauvegarde ne les réécrit pas. Les
    -- empreintes des documents relus sont recalculées une fois, à la première sauvegarde.
    sess.gridSource=m.origin.objects
    sess.lastSave, sess.savedVersion = platform.now(), ws.version
    local info = infoOf(m)
    return sess, info
  end)
  if not ok then
    if type(a) == 'table' and a.corrupt then
      return nil, 'corrupt', a.corrupt
    end
    return nil, 'error', type(a) == 'table' and a.autosave or tostring(a)
  end
  return a, b, c
end

---Efface la session d'un tracé (après un enregistrement réussi, ou session refusée). Seuls les fichiers de
---l'app sont retirés (manifeste d'abord, puis blobs et temporaires) ; le dossier est retiré s'il est vide.
---@param settingsDir string
---@param circuit string
---@param layout string
---@param sess autosave.Session?   -- ses caches de présence sont remis à zéro
---@return boolean ok, string? err
function M.clear(settingsDir, circuit, layout, sess)
  local ok, res, e = pcall(function()
    if sess then
      sess.onDisk = {}
    end
    local dir, err = M.dirFor(settingsDir, circuit, layout)
    if not dir then
      return false, err
    end
    dir = paths.assertInside(settingsDir, dir)
    if not platform.dirExists(dir) then
      return true
    end
    local manifest = paths.assertInside(settingsDir, paths.join(dir, M.MANIFEST))
    -- Jamais la session d'un autre tracé : le manifeste doit porter ce circuit et ce tracé exacts.
    local text = platform.readFile(manifest)
    local m = text and #text <= M.MAX_MANIFEST_BYTES and json.decode(text)
    if type(m) == 'table' and (m.circuit ~= circuit or m.layout ~= layout) then
      return false, 'session d’un autre tracé : non effacée'
    end
    if platform.exists(manifest) then
      local okDel, eDel = platform.deleteFile(manifest)
      if not okDel then
        return false, 'session impossible à effacer : ' .. tostring(eDel)
      end
    end
    for _, name in ipairs(platform.listDir(dir) or {}) do
      if ownFile(name) then
        platform.deleteFile(paths.assertInside(settingsDir, paths.join(dir, name)))
      end
    end
    local rest = platform.listDir(dir)
    if rest and #rest == 0 then
      platform.deleteDir(dir)
    end
    return true
  end)
  if not ok then
    return false, type(res) == 'table' and res.autosave or tostring(res)
  end
  return res, e
end

return M
