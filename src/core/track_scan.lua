-- Inventaire des circuits et tracés installés, et chargement des éléments d'un tracé (PDR §7, §5.4).
-- Partie pure : fichiers seulement. Les éléments issus du jeu (nœuds AC_PIT/AC_START/AC_TIME, bords sondés,
-- limite de vitesse des stands) sont fournis par l'appelant (`game`), lu en jeu par l'interface CSP.
local drs = require('src/core/drs_io')
local hints = require('src/core/hints_io')
local paths = require('src/core/paths')
local platform = require('src/core/platform')
local spline = require('src/core/spline_io')

local M = {}

M.MAX_UI_JSON = 256 * 1024 -- octets lus dans ui_track.json
M.MAX_NAME = 120 -- octets du nom affiché
M.PIT_SPEED_DEFAULT_KMH = 80 -- §7 : valeur par défaut si la session ne la donne pas (V-08)
M.MAX_AI_BYTES = 768 * 1024 * 1024 -- octets : .ai plus gros jamais lu (Isle of Man, le plus gros connu : 151 Mo)
M.MAX_INI_BYTES = 1024 * 1024 -- octets : ai_hints.ini ou drs_zones.ini plus gros jamais lu (quelques Ko en pratique)
M.MAX_LINE_KM = 20 -- §17 : au-delà, avertissement « ligne > 20 km »

-- Lit un champ texte de ui_track.json sans décoder tout le JSON : beaucoup de fichiers de mods ne sont pas du JSON
-- strict (virgules finales, commentaires). Seuls \" \\ \/ et \uXXXX (BMP) sont décodés.
local function jsonField(text, field)
  -- Lecture caractère par caractère jusqu'au guillemet fermant non échappé : un motif « .-[^\\]" » prenait, pour
  -- une valeur vide, le texte du champ suivant (J9 m8) et manquait une valeur finie par « \\ ».
  local _, e = text:find('"' .. field .. '"%s*:%s*"')
  if not e then
    return nil
  end
  local i, n = e + 1, #text
  while i <= n do
    local b = text:byte(i)
    if b == 92 then
      i = i + 2
    elseif b == 34 then
      break
    else
      i = i + 1
    end
  end
  if i > n then
    return nil
  end
  local v = text:sub(e + 1, i - 1)
  v = v:gsub('\\u(%x%x%x%x)', function(h)
    local cp = tonumber(h, 16)
    if cp < 0x80 then
      return string.char(cp)
    elseif cp < 0x800 then
      return string.char(0xC0 + math.floor(cp / 64), 0x80 + cp % 64)
    end
    return string.char(0xE0 + math.floor(cp / 4096), 0x80 + math.floor(cp / 64) % 64, 0x80 + cp % 64)
  end)
  v = v:gsub('\\(["\\/])', '%1'):gsub('%c', ' ')
  if #v > M.MAX_NAME then
    v = v:sub(1, M.MAX_NAME)
    -- Ne pas couper un caractère UTF-8.
    while #v > 0 and v:byte(#v) >= 0x80 and v:byte(#v) < 0xC0 do
      v = v:sub(1, -2)
    end
    if #v > 0 and v:byte(#v) >= 0xC0 then
      v = v:sub(1, -2)
    end
  end
  return v
end
M.jsonField = jsonField

local function readUi(path)
  local size = platform.fileSize(path)
  if not size or size > M.MAX_UI_JSON then
    return nil
  end
  local text = platform.readFile(path)
  if not text then
    return nil
  end
  if text:sub(1, 3) == '\239\187\191' then
    text = text:sub(4)
  end
  return {
    name = jsonField(text, 'name'),
    length = tonumber(jsonField(text, 'length') or ''),
    pitboxes = tonumber(jsonField(text, 'pitboxes') or ''),
    run = jsonField(text, 'run'),
    country = jsonField(text, 'country'),
  }
end

---@class scan.FileInfo
---@field path string
---@field exists boolean
---@field size integer?

---@class scan.Layout
---@field circuit string     -- dossier du circuit
---@field layout string      -- dossier du tracé ('' : tracé unique)
---@field dir string         -- dossier du tracé (garde d'écriture)
---@field name string        -- nom affiché
---@field ui table?          -- champs de ui_track.json
---@field files table<string, scan.FileInfo>
---@field hasLine boolean    -- fast_lane.ai présent

local FILES = {
  fast_lane = { 'ai', 'fast_lane.ai' },
  pit_lane = { 'ai', 'pit_lane.ai' },
  ideal_line = { 'data', 'ideal_line.ai' },
  ai_hints = { 'data', 'ai_hints.ini' },
  drs_zones = { 'data', 'drs_zones.ini' },
}
M.FILES = FILES

local function layoutInfo(circuitDir, circuit, layout, ui)
  local dir = layout == '' and circuitDir or paths.join(circuitDir, layout)
  if not dir then
    return nil
  end
  local files = {}
  for key, rel in pairs(FILES) do
    local p = paths.join(dir, rel[1], rel[2])
    local size = p and platform.fileSize(p)
    files[key] = { path = p, exists = size ~= nil, size = size }
  end
  local name = ui and ui.name
  if not name or name == '' then
    name = layout == '' and circuit or (circuit .. ' · ' .. layout)
  end
  return {
    circuit = circuit,
    layout = layout,
    dir = dir,
    name = name,
    ui = ui,
    files = files,
    hasLine = files.fast_lane.exists,
  }
end

---Tracés d'un circuit. Règle d'AC : ui/ui_track.json = tracé à la racine ; ui/<tracé>/ui_track.json = tracé
---dans <circuit>/<tracé>/. Les deux peuvent coexister. Sans ui_track.json, AC ne propose pas le tracé : ignoré.
---@param circuitDir string
---@return scan.Layout[]
function M.layouts(circuitDir)
  circuitDir = paths.normalize(circuitDir)
  if not circuitDir or not platform.dirExists(circuitDir) then
    return {}
  end
  local circuit = paths.basename(circuitDir)
  local out = {}
  local uiDir = paths.join(circuitDir, 'ui')
  local rootUi = uiDir and readUi(paths.join(uiDir, 'ui_track.json'))
  if rootUi then
    out[#out + 1] = layoutInfo(circuitDir, circuit, '', rootUi)
  end
  local names = uiDir and platform.listDir(uiDir) or {}
  table.sort(names)
  for _, n in ipairs(names) do
    local sub = paths.join(uiDir, n)
    if sub and platform.dirExists(sub) then
      local ui = readUi(paths.join(sub, 'ui_track.json'))
      local ldir = paths.join(circuitDir, n)
      if ui and ldir and platform.dirExists(ldir) then
        out[#out + 1] = layoutInfo(circuitDir, circuit, n, ui)
      end
    end
  end
  return out
end

---Tracé chargé dans le jeu : cherché parmi les tracés déclarés, sinon construit directement. Le jeu l'a chargé,
---c'est donc un tracé même sans ui_track.json à l'endroit attendu (circuit mal rangé, mod).
---@param tracksDir string
---@param circuit string    -- ac.getTrackID()
---@param layout string     -- ac.getTrackLayout(), '' sans tracé
---@return scan.Layout?
function M.layoutFor(tracksDir, circuit, layout)
  if type(circuit) ~= 'string' or circuit == '' or not paths.checkSegment(circuit) then
    return nil
  end
  layout = layout or ''
  if layout ~= '' and not paths.checkSegment(layout) then
    return nil
  end
  local circuitDir = paths.join(tracksDir, circuit)
  if not circuitDir or not platform.dirExists(circuitDir) then
    return nil
  end
  for _, l in ipairs(M.layouts(circuitDir)) do
    if l.layout:lower() == layout:lower() then
      return l
    end
  end
  local dir = layout == '' and circuitDir or paths.join(circuitDir, layout)
  if not dir or not platform.dirExists(dir) then
    return nil
  end
  local uiPath = layout == '' and paths.join(circuitDir, 'ui', 'ui_track.json')
    or paths.join(circuitDir, 'ui', layout, 'ui_track.json')
  return layoutInfo(paths.normalize(circuitDir), paths.basename(circuitDir), layout, uiPath and readUi(uiPath))
end

---Dossier du tracé d'après un fichier choisi dans ce tracé (« Autre dossier… ») :
---  <tracé>/ai/x, <tracé>/data/x → <tracé> ; <circuit>/ui/ui_track.json → <circuit> ;
---  <circuit>/ui/<tracé>/ui_track.json → <circuit>/<tracé> ; sinon le dossier du fichier.
---@param filePath string
---@return string?
function M.folderFromFile(filePath)
  local p = paths.normalize(filePath)
  if not p then
    return nil
  end
  local dir = paths.dirname(p)
  if not dir then
    return nil
  end
  local last = paths.basename(dir):lower()
  if last == 'ai' or last == 'data' then
    return paths.dirname(dir)
  end
  if last == 'ui' then
    return paths.dirname(dir)
  end
  local parent = paths.dirname(dir)
  if parent and paths.basename(parent):lower() == 'ui' then
    local circuit = paths.dirname(parent)
    return circuit and paths.join(circuit, paths.basename(dir))
  end
  return dir
end

---Tous les tracés installés (dossier content/tracks).
---@param tracksDir string
---@return scan.Layout[]
function M.listAll(tracksDir)
  local base = paths.normalize(tracksDir)
  local out = {}
  if not base then
    return out
  end
  local names = platform.listDir(base) or {}
  table.sort(names, function(a, b)
    return a:lower() < b:lower()
  end)
  for _, n in ipairs(names) do
    local d = paths.join(base, n)
    if d and platform.dirExists(d) then
      platform.yield()
      for _, l in ipairs(M.layouts(d)) do
        out[#out + 1] = l
      end
    end
  end
  return out
end

---Un dossier choisi par l'utilisateur (« Autre dossier… ») est-il un tracé valide ? Il doit contenir ai/ ou
---data/ et un ui_track.json au niveau du circuit (§17). Renvoie le tracé ou nil, code de refus
---('notFound' | 'link' | 'notTrack', texte : import.folder.<code>).
---@param dir string
---@return scan.Layout?, string?
-- Signe d'un vrai circuit dans un dossier sans ui_track.json : un modèle .kn5, un models*.ini, data/surfaces.ini,
-- ou une ligne ai/fast_lane.ai lisible. Un dossier quelconque qui contient seulement ai/ est refusé (§17).
local function looksLikeTrack(d)
  for _, name in ipairs(platform.listDir(d) or {}) do
    local low = name:lower()
    if low:match('%.kn5$') or low:match('^models.*%.ini$') then
      return true
    end
  end
  if platform.exists(paths.join(d, 'data', 'surfaces.ini') or '') then
    return true
  end
  local fast = paths.join(d, 'ai', 'fast_lane.ai')
  local size = fast and platform.fileSize(fast)
  if size and size <= M.MAX_AI_BYTES then
    local data = platform.readFile(fast)
    return data ~= nil and spline.read(data) ~= nil
  end
  return false
end

function M.validateFolder(dir)
  local d = paths.normalize(dir)
  if not d or not platform.dirExists(d) then
    return nil, 'notFound'
  end
  if platform.isLink(d) then
    return nil, 'link'
  end
  -- Le dossier peut être un tracé dans un circuit, ou le circuit lui-même (tracé à la racine).
  local parent = paths.dirname(d)
  if parent then
    for _, l in ipairs(M.layouts(parent)) do
      if l.layout ~= '' and paths.same(l.dir, d) then
        return l
      end
    end
  end
  for _, l in ipairs(M.layouts(d)) do
    if l.layout == '' then
      return l
    end
  end
  -- Sans ui_track.json mais avec un dossier ai/ : tracé mal rangé (mod). Tracé à la racine si le dossier a son
  -- propre ui/ ou si le parent n'en a pas ; sinon tracé du circuit parent. §17 : un dossier quelconque qui
  -- contient ai/ ne suffit pas, il faut un signe de circuit (voir looksLikeTrack).
  if platform.dirExists(paths.join(d, 'ai') or '') and parent and looksLikeTrack(d) then
    local grand = paths.dirname(parent)
    local asLayout = grand
      and not platform.dirExists(paths.join(d, 'ui') or '')
      and platform.dirExists(paths.join(parent, 'ui') or '')
    local l
    if asLayout then
      l = M.layoutFor(grand, paths.basename(parent), paths.basename(d))
    else
      l = M.layoutFor(parent, paths.basename(d), '')
    end
    if l then
      return l
    end
  end
  return nil, 'notTrack' -- ni ui_track.json ni dossier ai/
end

---@class scan.Loaded
---@field layout scan.Layout
---@field fast table?            -- document spline_io
---@field fastError table?       -- erreur typée (D14)
---@field pit table?
---@field pitError table?
---@field ideal table?           -- ideal_line.ai lisible (version 7) ou nil
---@field idealError table?
---@field hints table            -- hints_io (fichier absent : document vide)
---@field hintsError string?      -- ai_hints.ini présent mais illisible ou trop gros : édition bloquée (sinon
---                                  -- un enregistrement remplacerait le fichier par les seules nouvelles consignes)
---@field drs drs.Zone[]
---@field game table             -- éléments issus du jeu (nœuds, bords, limite stands)
---@field warnings string[]

local function loadSpline(info)
  platform.yield()
  if not info.exists then
    return nil, { code = 'E_ABSENT', message = 'fichier absent' }
  end
  local size = platform.fileSize(info.path)
  if size and size > M.MAX_AI_BYTES then
    return nil,
      { code = 'E_TOO_BIG', message = ('fichier de %d Mo, au-delà de la limite'):format(math.floor(size / 1048576)) }
  end
  local data, e = platform.readFile(info.path)
  if not data then
    return nil, { code = 'E_READ', message = 'lecture impossible (' .. tostring(e) .. ')' }
  end
  return spline.read(data)
end

---Charge les fichiers d'un tracé (lecture seule).
---@param layout scan.Layout
---@param game table?   -- { pits = {..}, starts = {..}, timing = {..}, pitSpeedKmh = n, edges = fn }
---@return scan.Loaded
function M.load(layout, game)
  local r = { layout = layout, warnings = {}, game = game or {} }
  r.fast, r.fastError = loadSpline(layout.files.fast_lane)
  r.pit, r.pitError = loadSpline(layout.files.pit_lane)
  if layout.files.ideal_line.exists then
    r.ideal, r.idealError = loadSpline(layout.files.ideal_line)
  end
  local function readIni(info)
    if not info.exists then
      return nil
    end
    local size = platform.fileSize(info.path)
    if size and size > M.MAX_INI_BYTES then
      return nil, 'E_TOO_BIG'
    end
    local text = platform.readFile(info.path)
    if not text then
      return nil, 'E_READ'
    end
    if #text > M.MAX_INI_BYTES then
      return nil, 'E_TOO_BIG'
    end
    return text
  end
  local h, he = readIni(layout.files.ai_hints)
  r.hints, r.hintsError = hints.read(h), he
  if he then
    r.hints.existed = true
  end
  -- drs_zones.ini n'est jamais écrit : illisible ou trop gros, il est simplement ignoré.
  r.drs = drs.read((readIni(layout.files.drs_zones)))
  r.pitSpeedKmh = (game and game.pitSpeedKmh) or M.PIT_SPEED_DEFAULT_KMH
  r.pitSpeedKnown = (game and game.pitSpeedKmh) ~= nil
  return r
end

return M
