-- INI tolérant et sans perte (PDR §5.2) : chaque ligne garde son texte exact et sa fin de ligne.
-- Relire puis réécrire sans modification redonne le fichier octet pour octet (BOM, CRLF/LF, espaces,
-- commentaires, ordre, clés inconnues ou en double). Une modification ne réécrit que la ligne concernée.
-- Les fichiers sont des données : rien n'est jamais exécuté (PDR §18).
local M = {}

local index -- défini plus bas (index des sections)

local BOM = '\239\187\191'

---@class ini.Line
---@field text string        -- contenu de la ligne, sans fin de ligne
---@field eol string         -- '\r\n', '\n', '\r' ou '' (dernière ligne)
---@field kind 'section'|'kv'|'comment'|'blank'|'other'
---@field name string?       -- section : nom tel qu'écrit
---@field key string?        -- kv : clé telle qu'écrite (sans espaces)
---@field vStart integer?    -- kv : position (1-based) du premier caractère de la valeur dans text
---@field vEnd integer?      -- kv : position du dernier caractère de la valeur (vStart - 1 si vide)

---@class ini.Doc
---@field bom boolean
---@field lines ini.Line[]

-- Début d'un commentaire en fin de ligne (';' ou '//'), ou nil.
local function commentStart(s, from)
  local a = s:find(';', from, true)
  local b = s:find('//', from, true)
  if a and b then
    return math.min(a, b)
  end
  return a or b
end

---Analyse une ligne et complète ses champs.
---@param line ini.Line
local function classify(line)
  local t = line.text
  line.kind, line.name, line.key, line.vStart, line.vEnd = 'other', nil, nil, nil, nil
  if t:match('^%s*$') then
    line.kind = 'blank'
    return
  end
  if t:match('^%s*;') or t:match('^%s*//') or t:match('^%s*#') then
    line.kind = 'comment'
    return
  end
  local name = t:match('^%s*%[([^%]]*)%]')
  if name then
    line.kind, line.name = 'section', name:match('^%s*(.-)%s*$')
    return
  end
  local eq = t:find('=', 1, true)
  if eq then
    local key = t:sub(1, eq - 1):match('^%s*(.-)%s*$')
    if key ~= '' then
      local c = commentStart(t, eq + 1) or (#t + 1)
      local vs = eq + 1
      while vs < c and t:sub(vs, vs):match('%s') do
        vs = vs + 1
      end
      local ve = c - 1
      while ve >= vs and t:sub(ve, ve):match('%s') do
        ve = ve - 1
      end
      line.kind, line.key, line.vStart, line.vEnd = 'kv', key, vs, ve
    end
  end
end

---Analyse un texte INI.
---@param text string
---@return ini.Doc
function M.parse(text)
  assert(type(text) == 'string', 'ini_io.parse : chaîne attendue')
  local doc = { bom = false, lines = {} }
  local pos = 1
  if text:sub(1, 3) == BOM then
    doc.bom, pos = true, 4
  end
  local len = #text
  -- Une seule recherche par ligne (linéaire) : chercher « \r\n » plus loin à chaque ligne rendait l'analyse
  -- quadratique sur un fichier à fins de ligne LF ou CR seules (fichier de mod piégé, J9 B2).
  while pos <= len do
    local lf = text:find('[\r\n]', pos)
    local line
    if lf and text:byte(lf) == 13 and text:byte(lf + 1) == 10 then
      line = { text = text:sub(pos, lf - 1), eol = '\r\n' }
      pos = lf + 2
    elseif lf then
      line = { text = text:sub(pos, lf - 1), eol = text:sub(lf, lf) }
      pos = lf + 1
    else
      line = { text = text:sub(pos), eol = '' }
      pos = len + 1
    end
    classify(line)
    doc.lines[#doc.lines + 1] = line
  end
  return doc
end

---Sérialise le document (identique à l'original s'il n'a pas été modifié).
---@param doc ini.Doc
---@return string
function M.serialize(doc)
  local out = { doc.bom and BOM or '' }
  for i, l in ipairs(doc.lines) do
    out[i + 1] = l.text .. l.eol
  end
  return table.concat(out)
end

---Fin de ligne dominante du document ('\r\n' par défaut).
---@param doc ini.Doc
---@return string
function M.dominantEol(doc)
  local crlf, lf = 0, 0
  for _, l in ipairs(doc.lines) do
    if l.eol == '\r\n' then
      crlf = crlf + 1
    elseif l.eol == '\n' then
      lf = lf + 1
    end
  end
  return (lf > crlf) and '\n' or '\r\n'
end

---@class ini.Section
---@field name string
---@field first integer   -- index de la ligne d'en-tête (0 pour les clés avant toute section)
---@field last integer    -- dernière ligne appartenant à la section

-- Index des sections, gardé dans le document (doc._idx) : sans lui, chaque recherche de section reparcourait tout
-- le fichier, et l'édition d'un ai_hints.ini à milliers de sections devenait quadratique (J9 B2). Renommer met
-- l'index à jour ; supprimer une section le décale ; ajouter une ligne ou une section l'invalide (rare : actions de
-- l'utilisateur). Contrôle de cohérence : le nombre de lignes.
local function buildIndex(doc)
  local list, byName, cur = {}, {}, nil
  for i, l in ipairs(doc.lines) do
    if l.kind == 'section' then
      if cur then
        cur.last = i - 1
      end
      cur = { name = l.name, first = i, last = i }
      list[#list + 1] = cur
      local up = l.name:upper()
      local same = byName[up]
      if not same then
        same = {}
        byName[up] = same
      end
      same[#same + 1] = cur
    end
  end
  if cur then
    cur.last = #doc.lines
  end
  return { list = list, byName = byName, n = #doc.lines }
end

index = function(doc)
  local idx = rawget(doc, '_idx')
  if not idx or idx.n ~= #doc.lines then
    idx = buildIndex(doc)
    doc._idx = idx
  end
  return idx
end

local function invalidate(doc)
  doc._idx = nil
end

---Liste les sections dans l'ordre du fichier.
---@param doc ini.Doc
---@return ini.Section[]
function M.sections(doc)
  local list = {}
  for i, s in ipairs(index(doc).list) do
    list[i] = { name = s.name, first = s.first, last = s.last }
  end
  return list
end

---Trouve une section par nom (insensible à la casse ; la première si doublon).
---@param doc ini.Doc
---@param name string
---@return ini.Section?
function M.findSection(doc, name)
  local same = index(doc).byName[name:upper()]
  local s = same and same[1]
  return s and { name = s.name, first = s.first, last = s.last } or nil
end

---Valeur brute (texte) d'une ligne clé=valeur.
---@param line ini.Line
---@return string
function M.lineValue(line)
  return line.text:sub(line.vStart, line.vEnd)
end

---Index de la ligne portant la clé dans la section (la dernière en cas de doublon, comme une table qu'on remplit).
---@param doc ini.Doc
---@param sec ini.Section
---@param key string
---@return integer?
function M.findKeyLine(doc, sec, key)
  local up, found = key:upper(), nil
  for i = sec.first + 1, sec.last do
    local l = doc.lines[i]
    if l.kind == 'kv' and l.key:upper() == up then
      found = i
    end
  end
  return found
end

---Lit une valeur (texte, sans espaces ni commentaire) ; nil si absente.
---@param doc ini.Doc
---@param section string
---@param key string
---@return string?
function M.get(doc, section, key)
  local sec = M.findSection(doc, section)
  if not sec then
    return nil
  end
  local i = M.findKeyLine(doc, sec, key)
  return i and M.lineValue(doc.lines[i]) or nil
end

---Toutes les paires clé/valeur d'une section, dans l'ordre (doublons compris).
---@param doc ini.Doc
---@param sec ini.Section
---@return {key:string, value:string, line:integer}[]
function M.entries(doc, sec)
  local list = {}
  for i = sec.first + 1, sec.last do
    local l = doc.lines[i]
    if l.kind == 'kv' then
      list[#list + 1] = { key = l.key, value = M.lineValue(l), line = i }
    end
  end
  return list
end

-- Refuse les valeurs qui casseraient la ligne ou seraient lues comme un commentaire.
local function checkValue(value)
  assert(type(value) == 'string', 'ini_io : valeur texte attendue')
  assert(not value:find('[\r\n]'), 'ini_io : fin de ligne interdite dans une valeur')
  assert(not commentStart(value, 1), 'ini_io : commentaire interdit dans une valeur')
end

---Écrit une valeur. La ligne existante est modifiée en place (espaces et commentaire conservés) ; sinon une ligne
---KEY=VALUE est ajoutée après la dernière clé de la section. La section doit exister.
---@param doc ini.Doc
---@param section string
---@param key string
---@param value string
function M.set(doc, section, key, value)
  checkValue(value)
  assert(key:match('^[%w_%.%-]+$'), 'ini_io : clé invalide')
  local sec = assert(M.findSection(doc, section), 'ini_io : section absente : ' .. section)
  local i = M.findKeyLine(doc, sec, key)
  if i then
    local l = doc.lines[i]
    l.text = l.text:sub(1, l.vStart - 1) .. value .. l.text:sub(l.vEnd + 1)
    classify(l)
    return
  end
  -- Insertion après la dernière ligne non vide de la section, avec la fin de ligne dominante.
  local at = sec.first
  for j = sec.first + 1, sec.last do
    if doc.lines[j].kind ~= 'blank' then
      at = j
    end
  end
  -- Si la ligne précédente terminait le fichier sans fin de ligne, la nouvelle ligne devient la dernière, sans fin
  -- de ligne elle non plus ; sinon elle prend la fin de ligne dominante.
  local eol = M.dominantEol(doc)
  local prev = doc.lines[at]
  local line = { text = key .. '=' .. value, eol = eol }
  if prev.eol == '' then
    prev.eol, line.eol = eol, ''
  end
  classify(line)
  table.insert(doc.lines, at + 1, line)
  invalidate(doc)
end

---Ajoute une section vide en fin de fichier (précédée d'une ligne vide si besoin).
---@param doc ini.Doc
---@param name string
function M.addSection(doc, name)
  assert(name:match('^[%w_%.%-]+$'), 'ini_io : nom de section invalide')
  assert(not M.findSection(doc, name), 'ini_io : section déjà présente : ' .. name)
  local eol = M.dominantEol(doc)
  local n = #doc.lines
  if n > 0 then
    if doc.lines[n].eol == '' then
      doc.lines[n].eol = eol
    end
    if doc.lines[n].kind ~= 'blank' then
      doc.lines[#doc.lines + 1] = { text = '', eol = eol, kind = 'blank' }
    end
  end
  local line = { text = '[' .. name .. ']', eol = '' }
  classify(line)
  doc.lines[#doc.lines + 1] = line
  invalidate(doc)
end

---Renomme l'en-tête d'une section (le reste de la ligne est conservé).
---@param doc ini.Doc
---@param oldName string
---@param newName string
function M.renameSection(doc, oldName, newName)
  assert(newName:match('^[%w_%.%-]+$'), 'ini_io : nom de section invalide')
  local idx = index(doc)
  local same = idx.byName[oldName:upper()]
  local sec = assert(same and same[1], 'ini_io : section absente : ' .. oldName)
  local l = doc.lines[sec.first]
  l.text = l.text:gsub('%[[^%]]*%]', '[' .. newName .. ']', 1)
  classify(l)
  -- Index : la section quitte la liste de son ancien nom et rejoint celle du nouveau, à sa place dans le fichier.
  table.remove(same, 1)
  if #same == 0 then
    idx.byName[oldName:upper()] = nil
  end
  sec.name = l.name
  local up = l.name:upper()
  local dest = idx.byName[up]
  if not dest then
    dest = {}
    idx.byName[up] = dest
  end
  local at = #dest + 1
  while at > 1 and dest[at - 1].first > sec.first do
    at = at - 1
  end
  table.insert(dest, at, sec)
end

---Supprime une section et ses lignes. Les commentaires placés juste avant la section suivante lui restent attachés.
---@param doc ini.Doc
---@param name string
function M.removeSection(doc, name)
  local sec = assert(M.findSection(doc, name), 'ini_io : section absente : ' .. name)
  local last = sec.last
  if last < #doc.lines then
    while last > sec.first and doc.lines[last].kind == 'comment' do
      last = last - 1
    end
  end
  -- Un seul décalage des lignes suivantes (table.remove en boucle : quadratique sur un grand fichier).
  local lines, cnt, n = doc.lines, last - sec.first + 1, #doc.lines
  for k = last + 1, n do
    lines[k - cnt] = lines[k]
  end
  for k = n - cnt + 1, n do
    lines[k] = nil
  end
  -- Index : la section disparaît (ses lignes de commentaire finales, gardées, rejoignent la section d'avant),
  -- les suivantes reculent de cnt lignes.
  local idx = rawget(doc, '_idx')
  if idx then
    local pos
    for k, s in ipairs(idx.list) do
      if s.first == sec.first then
        pos = k
      elseif s.first > sec.first then
        s.first, s.last = s.first - cnt, s.last - cnt
      end
    end
    local removed = table.remove(idx.list, pos)
    local same = idx.byName[removed.name:upper()]
    for k, s in ipairs(same) do
      if s == removed then
        table.remove(same, k)
        break
      end
    end
    if #same == 0 then
      idx.byName[removed.name:upper()] = nil
    end
    local prev = idx.list[pos - 1]
    if prev then
      prev.last = (idx.list[pos] and idx.list[pos].first - 1) or (n - cnt)
    end
    idx.n = n - cnt
  end
  -- Pas de fin de ligne orpheline : si la section supprimée était la dernière, la nouvelle dernière ligne
  -- garde sa fin de ligne (comportement identique à un fichier qui se termine par une ligne vide).
end

return M
