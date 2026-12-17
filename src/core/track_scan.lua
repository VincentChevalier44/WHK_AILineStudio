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
M.MAX_LINE_KM = 20 -- §17 : au-delà, avertissement « ligne > 20 km »

-- Lit un champ texte de ui_track.json sans décoder tout le JSON : beaucoup de fichiers de mods ne sont pas du JSON
-- strict (virgules finales, commentaires). Seuls \" \\ \/ et \uXXXX (BMP) sont décodés.
local function jsonField(text, field)
  local v = text:match('"' .. field .. '"%s*:%s*"(.-[^\\])"') or text:match('"' .. field .. '"%s*:%s*""') and ''
  if not v then
    return nil
  end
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
  return nil, 'notTrack' -- ui_track.json introuvable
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
---@field drs drs.Zone[]
---@field game table             -- éléments issus du jeu (nœuds, bords, limite stands)
---@field warnings string[]

local function loadSpline(info)
  platform.yield()
  if not info.exists then
    return nil, { code = 'E_ABSENT', message = 'fichier absent' }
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
  local h = layout.files.ai_hints.exists and platform.readFile(layout.files.ai_hints.path) or nil
  r.hints = hints.read(h)
  local d = layout.files.drs_zones.exists and platform.readFile(layout.files.drs_zones.path) or nil
  r.drs = drs.read(d)
  r.pitSpeedKmh = (game and game.pitSpeedKmh) or M.PIT_SPEED_DEFAULT_KMH
  r.pitSpeedKnown = (game and game.pitSpeedKmh) ~= nil
  return r
end

return M
