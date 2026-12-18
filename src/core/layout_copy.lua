-- Enregistrement « Nouveau tracé » (PDR §14.1, v1.2) : copie du tracé courant en tracé frère du même circuit,
-- visible dans Content Manager et dans le jeu, puis écriture des fichiers modifiés dans la copie. Le tracé
-- d'origine n'est jamais modifié.
--
-- Seule exception à la règle « aucune écriture hors du dossier du tracé courant », décidée par l'utilisateur.
-- Garde-fous :
--   * circuits à plusieurs tracés seulement (tracé d'origine dans un sous-dossier) ;
--   * trois cibles permises, toutes sous le dossier du circuit (paths.checkInside) : <circuit>\<nouveau>\,
--     <circuit>\models_<nouveau>.ini, <circuit>\ui\<nouveau>\ ;
--   * création seulement : copie avec échec si la cible existe ; une cible existante sans le marqueur de l'app
--     (<nouveau>\ai\WHK_AILineStudio\copy.json) fait tout refuser avant la première écriture ;
--   * échec en cours de copie : tout ce qui a été créé est retiré (fichiers puis dossiers vides), dans l'ordre
--     inverse ; le marqueur est écrit en dernier, donc une copie incomplète n'est jamais prise pour une copie de
--     l'app ;
--   * copie existante de l'app (marqueur présent) : mise à jour comme un enregistrement normal (versions.save,
--     R5 et R6), sans rien recopier.
local paths = require('src/core/paths')
local platform = require('src/core/platform')
local json = require('src/core/json')
local backup = require('src/core/backup')
local versions = require('src/core/versions')
local app = require('src/core/app_info')

local M = {}

M.INFIX = '_whk_' -- entre l'identifiant du tracé d'origine et le nom choisi
M.ID_MAX = 48 -- caractères, identifiant complet du nouveau tracé
M.NAME_MAX = 40 -- caractères, nom choisi
M.MARKER = 'copy.json'
M.MAX_FILES = 2000 -- fichiers copiés au plus (un tracé normal en a quelques dizaines)
M.MAX_DEPTH = 8 -- niveaux de dossiers parcourus

-- Lettres accentuées courantes → lettre de base (UTF-8), pour l'identifiant.
local FOLD = {
  ['à'] = 'a',
  ['â'] = 'a',
  ['ä'] = 'a',
  ['á'] = 'a',
  ['ã'] = 'a',
  ['å'] = 'a',
  ['ç'] = 'c',
  ['é'] = 'e',
  ['è'] = 'e',
  ['ê'] = 'e',
  ['ë'] = 'e',
  ['î'] = 'i',
  ['ï'] = 'i',
  ['í'] = 'i',
  ['ì'] = 'i',
  ['ñ'] = 'n',
  ['ô'] = 'o',
  ['ö'] = 'o',
  ['ó'] = 'o',
  ['ò'] = 'o',
  ['õ'] = 'o',
  ['ø'] = 'o',
  ['ù'] = 'u',
  ['û'] = 'u',
  ['ü'] = 'u',
  ['ú'] = 'u',
  ['ÿ'] = 'y',
  ['ß'] = 'ss',
  ['œ'] = 'oe',
  ['æ'] = 'ae',
  -- string.lower ne connaît que l'ASCII : majuscules accentuées courantes.
  ['À'] = 'a',
  ['Â'] = 'a',
  ['Ä'] = 'a',
  ['Ç'] = 'c',
  ['É'] = 'e',
  ['È'] = 'e',
  ['Ê'] = 'e',
  ['Ë'] = 'e',
  ['Î'] = 'i',
  ['Ï'] = 'i',
  ['Ô'] = 'o',
  ['Ö'] = 'o',
  ['Ù'] = 'u',
  ['Û'] = 'u',
  ['Ü'] = 'u',
  ['Œ'] = 'oe',
}

---Coupe un texte UTF-8 à maxBytes octets au plus sans couper un caractère en deux.
---@param s string
---@param maxBytes integer
---@return string
function M.cut(s, maxBytes)
  if #s <= maxBytes then
    return s
  end
  local i = maxBytes + 1
  -- Recule tant que l'octet suivant la coupe est un octet de continuation (10xxxxxx).
  while i > 1 and s:byte(i) >= 0x80 and s:byte(i) < 0xC0 do
    i = i - 1
  end
  return s:sub(1, i - 1)
end

---Identifiant sûr à partir d'un nom saisi : minuscules, chiffres et « _ » seulement (nil s'il ne reste rien).
---@param name string
---@param maxLen integer
---@return string?
function M.slug(name, maxLen)
  if type(name) ~= 'string' then
    return nil
  end
  local s = name:lower()
  for k, v in pairs(FOLD) do
    s = s:gsub(k, v)
  end
  s = s:gsub('[^a-z0-9_]', '_'):gsub('_+', '_'):gsub('^_', ''):gsub('_$', '')
  s = s:sub(1, maxLen):gsub('_$', '')
  if s == '' then
    return nil
  end
  return s
end

---@class layout_copy.Target
---@field id string           -- identifiant du nouveau tracé (nom du dossier)
---@field circuitDir string
---@field dir string          -- <circuit>\<id>
---@field displayName string  -- nom affiché dans Content Manager
---@field modelsSrc string
---@field modelsDst string
---@field uiSrc string
---@field uiDst string
---@field marker string

---Cible d'un nouveau tracé pour un nom choisi.
---@param layout {circuit:string, layout:string, dir:string, name:string?}
---@param name string
---@return layout_copy.Target? target
---@return table? err   -- { key, params }
function M.target(layout, name)
  if not layout or layout.layout == '' or not layout.dir then
    return nil, { key = 'save.copy.err.root' }
  end
  local base = layout.layout .. M.INFIX
  local room = M.ID_MAX - #base
  if room < 1 then
    return nil, { key = 'save.copy.err.long' }
  end
  local slug = M.slug(name, math.min(room, M.NAME_MAX))
  if not slug then
    return nil, { key = 'save.copy.err.name' }
  end
  local id = base .. slug
  local circuitDir = paths.dirname(paths.normalize(layout.dir))
  if not paths.checkSegment(id) then
    return nil, { key = 'save.copy.err.name' }
  end
  local clean = M.cut(name:gsub('[%c]', ''), 60)
  local orig = layout.name and layout.name ~= '' and layout.name or layout.layout
  local dir = paths.join(circuitDir, id)
  return {
    id = id,
    circuitDir = circuitDir,
    dir = dir,
    displayName = orig .. ' – ' .. clean,
    modelsSrc = paths.join(circuitDir, 'models_' .. layout.layout .. '.ini'),
    modelsDst = paths.join(circuitDir, 'models_' .. id .. '.ini'),
    uiSrc = paths.join(circuitDir, 'ui', layout.layout),
    uiDst = paths.join(circuitDir, 'ui', id),
    marker = paths.join(dir, 'ai', backup.DIR, M.MARKER),
  }
end

---État de la cible : 'new' (rien n'existe), 'ours' (copie de l'app pour ce tracé d'origine), 'foreign' (une
---cible existe sans le marqueur : refus).
---@param target layout_copy.Target
---@param layout {layout:string}
---@return 'new'|'ours'|'foreign'
function M.state(target, layout)
  local any = platform.dirExists(target.dir)
    or platform.exists(target.dir)
    or platform.exists(target.modelsDst)
    or platform.dirExists(target.uiDst)
    or platform.exists(target.uiDst)
  if not any then
    return 'new'
  end
  local text = platform.readFile(target.marker)
  local m = text and json.decode(text)
  if type(m) == 'table' and m.app == app.NAME and m.source == layout.layout and m.id == target.id then
    return 'ours'
  end
  return 'foreign'
end

-- Exclusions par défaut : ai\WHK_AILineStudio à la racine du tracé (ses versions) et fichiers temporaires.
local function defaultSkip(r, n)
  return r:lower() == ('ai\\' .. backup.DIR):lower() or n:find('%.whk%.') ~= nil
end

-- Fichiers d'un dossier, récursivement : out.dirs et out.files (chemins relatifs). skip(rel, nom) écarte une
-- entrée (défaut : versions du tracé et fichiers temporaires de l'écriture atomique).
local function listTree(root, out, rel, depth, skip, maxFiles)
  skip = skip or defaultSkip
  maxFiles = maxFiles or M.MAX_FILES
  if depth > M.MAX_DEPTH then
    return nil, 'dossiers trop imbriqués'
  end
  local names, e = platform.listDir(root)
  if not names then
    return nil, e
  end
  table.sort(names)
  for _, n in ipairs(names) do
    local r = rel == '' and n or (rel .. '\\' .. n)
    local p = paths.join(root, n)
    if not p then
      return nil, 'nom de fichier refusé : ' .. tostring(n)
    end
    if platform.isLink(p) then
      return nil, 'lien symbolique ou jonction refusé : ' .. p
    end
    if not skip(r, n) then
      if platform.dirExists(p) then
        out.dirs[#out.dirs + 1] = r
        local ok, le = listTree(p, out, r, depth + 1, skip, maxFiles)
        if not ok then
          return nil, le
        end
      else
        out.files[#out.files + 1] = r
        if #out.files > maxFiles then
          return nil, 'trop de fichiers'
        end
      end
    end
  end
  return true
end

---Inventaire récursif d'un dossier (voir listTree) : { dirs = {…}, files = {…} } ou nil + message.
---@param root string
---@param skip (fun(rel:string, name:string):boolean)?
---@param maxFiles integer?
---@return {dirs:string[], files:string[]}? tree
---@return string? err
function M.listTree(root, skip, maxFiles)
  local tree = { dirs = {}, files = {} }
  local ok, e = listTree(root, tree, '', 0, skip, maxFiles)
  if not ok then
    return nil, e
  end
  return tree
end

local function jsonEscape(s)
  return (
    s:gsub('[%c"\\]', function(ch)
      if ch == '"' then
        return '\\"'
      elseif ch == '\\' then
        return '\\\\'
      end
      return ('\\u%04x'):format(ch:byte())
    end)
  )
end

---Remplace la valeur du premier champ "name" d'un ui_track.json, sans toucher au reste du texte (les fichiers
---de mods ne sont pas toujours du JSON strict : virgules finales, commentaires).
---@param text string
---@param newName string
---@return string? text
function M.renameUi(text, newName)
  local a, b = text:find('"name"%s*:%s*"')
  if not a then
    return nil
  end
  local i = b + 1
  while i <= #text do
    local ch = text:sub(i, i)
    if ch == '\\' then
      i = i + 2
    elseif ch == '"' then
      return text:sub(1, b) .. jsonEscape(newName) .. text:sub(i)
    else
      i = i + 1
    end
  end
  return nil
end

-- Garde d'écriture : sous le circuit, et sous l'une des trois cibles permises.
local function allowed(target, p)
  local ok = paths.checkInside(target.circuitDir, p)
  if not ok then
    return false
  end
  local lp = p:lower()
  local function under(root)
    local r = root:lower()
    return lp == r or lp:sub(1, #r + 1) == r .. '\\'
  end
  return under(target.dir) or lp == target.modelsDst:lower() or under(target.uiDst)
end

---Crée la copie (dossier du tracé, models_<id>.ini, ui\<id>\ renommé, marqueur). Rien n'est écrasé.
---@param layout {circuit:string, layout:string, dir:string, name:string?}
---@param target layout_copy.Target
---@return boolean ok
---@return table? err   -- { key, params }
function M.create(layout, target)
  -- Inventaire et contrôles avant toute écriture.
  local tree = { dirs = {}, files = {} }
  local ok, e = listTree(paths.normalize(layout.dir), tree, '', 0)
  if not ok then
    return false, { key = 'save.copy.err.read', params = { message = tostring(e) } }
  end
  local uiTree = { dirs = {}, files = {} }
  if platform.dirExists(target.uiSrc) then
    ok, e = listTree(target.uiSrc, uiTree, '', 0)
    if not ok then
      return false, { key = 'save.copy.err.read', params = { message = tostring(e) } }
    end
  end
  local uiText = platform.readFile(paths.join(target.uiSrc, 'ui_track.json'))
  local renamed = uiText and M.renameUi(uiText, target.displayName)
  if not renamed then
    return false, { key = 'save.copy.err.ui' }
  end
  -- Opérations, dans l'ordre : dossiers puis fichiers ; ui_track.json écrit, pas copié.
  local ops = { { mk = target.dir } }
  for _, d in ipairs(tree.dirs) do
    ops[#ops + 1] = { mk = paths.join(target.dir, d) }
  end
  for _, f in ipairs(tree.files) do
    ops[#ops + 1] = { src = paths.join(layout.dir, f), dst = paths.join(target.dir, f) }
  end
  if platform.exists(target.modelsSrc) then
    ops[#ops + 1] = { src = target.modelsSrc, dst = target.modelsDst }
  end
  ops[#ops + 1] = { mk = target.uiDst }
  for _, d in ipairs(uiTree.dirs) do
    ops[#ops + 1] = { mk = paths.join(target.uiDst, d) }
  end
  for _, f in ipairs(uiTree.files) do
    if f:lower() ~= 'ui_track.json' then
      ops[#ops + 1] = { src = paths.join(target.uiSrc, f), dst = paths.join(target.uiDst, f) }
    end
  end
  ops[#ops + 1] = { write = paths.join(target.uiDst, 'ui_track.json'), data = renamed }
  ops[#ops + 1] = { mk = paths.join(target.dir, 'ai') }
  ops[#ops + 1] = { mk = paths.join(target.dir, 'ai', backup.DIR) }
  local marker = json.encode({
    app = app.NAME,
    appVersion = app.VERSION,
    source = layout.layout,
    id = target.id,
    name = target.displayName,
    created = platform.now(),
  })
  ops[#ops + 1] = { write = target.marker, data = marker }
  return M.run(ops, function(p)
    return allowed(target, p)
  end)
end

---Exécute une liste d'opérations de création ({ mk = dossier }, { src, dst } copie sans écrasement,
---{ write, data } écriture relue) : toutes contrôlées par allowedFn avant la première, et tout ce qui a été
---créé est retiré, dans l'ordre inverse, au premier échec. progress(q, op) est appelé après chaque opération.
---@param ops table[]
---@param allowedFn fun(path:string):boolean
---@param progress (fun(q:integer, op:table))?
---@return boolean ok
---@return table? err   -- { key, params }
function M.run(ops, allowedFn, progress)
  for _, op in ipairs(ops) do
    local p = op.mk or op.dst or op.write
    if not p or not allowedFn(p) then
      return false, { key = 'save.copy.err.outside', params = { path = tostring(p) } }
    end
  end
  -- Exécution, avec retrait de tout ce qui a été créé en cas d'échec.
  local created = {}
  local function rollback()
    local left = {}
    for k = #created, 1, -1 do
      local c = created[k]
      local done = c.dir and platform.deleteDir(c.dir) or (c.file and platform.deleteFile(c.file))
      if not done then
        left[#left + 1] = c.dir or c.file
      end
    end
    return left
  end
  for q, op in ipairs(ops) do
    local okOp, oe
    if op.mk then
      if platform.dirExists(op.mk) then
        okOp = true
      else
        okOp, oe = platform.createDir(op.mk)
        if okOp then
          created[#created + 1] = { dir = op.mk }
        end
      end
    elseif op.src then
      okOp, oe = platform.copyFile(op.src, op.dst, true)
      if okOp then
        created[#created + 1] = { file = op.dst }
      end
    else
      if platform.exists(op.write) then
        okOp, oe = false, 'fichier déjà présent : ' .. op.write
      else
        okOp, oe = platform.writeFile(op.write, op.data)
        if okOp then
          created[#created + 1] = { file = op.write }
          if platform.readFile(op.write) ~= op.data then
            okOp, oe = false, 'relecture différente : ' .. op.write
          end
        end
      end
    end
    if not okOp then
      local left = rollback()
      return false,
        {
          key = #left > 0 and 'save.copy.err.partial' or 'save.copy.err.write',
          params = { message = tostring(oe), left = table.concat(left, ', ') },
        }
    end
    if progress then
      progress(q, op)
    end
    if q % 50 == 0 or op.src then
      platform.yield()
    end
  end
  return true
end

---@class layout_copy.Result
---@field ok boolean
---@field created boolean?        -- la copie vient d'être créée (sinon mise à jour d'une copie de l'app)
---@field target layout_copy.Target?
---@field written string[]?
---@field error {key:string, params:table?}?
---@field warn string?
---@field reset versions.WriteResult?  -- remise à l'origine du tracé source (si demandée)

---Enregistrement en nouveau tracé : cible, copie si besoin, puis écriture des fichiers modifiés dans la copie.
---Sans modification (contents vide), la copie reprend les fichiers actuels du tracé : seulement à la création.
---opts.resetSource : état de sauvegarde du tracé source, remis à son origine (R7) une fois la copie faite.
---@param layout {circuit:string, layout:string, dir:string, name:string?}
---@param name string
---@param contents table<string, string|false>
---@param opts {name:string?, validate:table<string,function>?, resetSource:backup.State?}
---@return layout_copy.Result
function M.save(layout, name, contents, opts)
  local target, te = M.target(layout, name)
  if not target then
    return { ok = false, error = te }
  end
  local state = M.state(target, layout)
  if state == 'foreign' then
    return { ok = false, error = { key = 'save.copy.err.exists', params = { id = target.id } }, target = target }
  end
  local empty = next(contents) == nil
  if empty and state ~= 'new' then
    return { ok = false, error = { key = 'save.err.nothing' }, target = target }
  end
  local created = false
  if state == 'new' then
    local ok, ce = M.create(layout, target)
    if not ok then
      return { ok = false, error = ce, target = target }
    end
    created = true
  end
  -- Le tracé copié a ses propres sauvegardes : son origine est la copie de l'original (R1), puis R5 et R6.
  local st, be = backup.open(target.dir)
  if not st then
    return {
      ok = false,
      created = created,
      target = target,
      error = { key = 'save.copy.err.backup', params = { message = tostring(be and be.message) } },
    }
  end
  local res = { ok = true, written = {} }
  if not empty then
    res = versions.save(st, contents, { mode = 'version', name = opts.name or name, validate = opts.validate })
    if not res.ok then
      return {
        ok = false,
        created = created,
        target = target,
        error = { key = 'save.copy.err.write', params = { message = tostring(res.error), left = '' } },
      }
    end
  end
  -- Remise à l'origine du tracé source, seulement après une copie réussie : l'état actuel du source est
  -- archivé par versions.restore avant toute écriture (R5), et la copie garde les corrections.
  local reset
  if opts.resetSource then
    reset = versions.restore(opts.resetSource, { origin = 'latest' })
  end
  return { ok = true, created = created, target = target, written = res.written, warn = res.error, reset = reset }
end

return M
