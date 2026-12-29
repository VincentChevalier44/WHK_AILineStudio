-- Inventaire des circuits et tracés installés, et chargement des éléments d'un tracé (PDR §7, §5.4).
-- Partie pure : fichiers seulement. Les éléments issus du jeu (nœuds AC_PIT/AC_START/AC_TIME, bords sondés,
-- limite de vitesse des stands) sont fournis par l'appelant (`game`), lu en jeu par l'interface CSP.
local drs = require('src/core/drs_io')
local hints = require('src/core/hints_io')
local paths = require('src/core/paths')
local platform = require('src/core/platform')
local spline = require('src/core/spline_io')

local utf8Text = require('src/core/utf8_text')
local json = require('src/core/json')
local M = {}

-- Les caches CSP et les enregistrements en attente appartiennent au tracé d'origine.
M.AI_AUX={'fast_lane.ai.candidate','pit_lane.ai.candidate','fast_lane_payloads.bin','pit_lane_payloads.bin'}
local aux={}
for _,file in ipairs(M.AI_AUX) do aux[file]=true end
function M.isAIAux(relative,name)
  if not aux[name:lower()] then return false end
  return ('\\'..relative:lower()):match('\\ai\\[^\\]+$')~=nil
end

M.MAX_UI_JSON = 256 * 1024 -- octets lus dans ui_track.json
M.MAX_NAME = 120 -- octets du nom affiché
M.PIT_SPEED_DEFAULT_KMH = require('src/core/diagnostics/d13').DEFAULT_LIMIT_KMH
M.MAX_AI_BYTES = 768 * 1024 * 1024 -- octets : .ai plus gros jamais lu (Isle of Man, le plus gros connu : 151 Mo)
M.MAX_INI_BYTES = 1024 * 1024 -- octets : ai_hints.ini ou drs_zones.ini plus gros jamais lu (quelques Ko en pratique)
M.MAX_LINE_KM = 20 -- §17 : au-delà, avertissement « ligne > 20 km »

-- Repli pour les fichiers de mods dont certaines parties ne sont pas du JSON.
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
  local raw = text:sub(e, i):gsub('%c', ' ')
  return utf8Text.display(json.decode(raw), M.MAX_NAME)
end
M.jsonField = jsonField

local function quantity(value, distance)
  if type(value) ~= 'number' and type(value) ~= 'string' then return nil end
  local s = tostring(value):lower():gsub('%s', ''):gsub('\194\160', ''):gsub(',', '.')
  local digits, unit = s:match('^(%d+%.?%d*)(%a*)$')
  if not digits or (not distance and unit ~= '') then return nil end
  local n = tonumber(digits)
  if not n then return nil end
  if unit == 'km' or unit == 'kilometers' or unit == 'kilometres' then
    n = n * 1000
  elseif unit == 'mi' or unit == 'mile' or unit == 'miles' then
    n = n * 1609.344
  elseif unit ~= '' and unit ~= 'm' then
    return nil
  elseif distance and n < 100 and digits:match('%.%d%d%d$') then
    -- Même convention que Content Manager : 5.543m (Sepang), 60,720m et 3.602 (Laguna Seca).
    n = n * 1000
  end
  if n > 1000000 or (not distance and n % 1 ~= 0) then return nil end
  return n
end

local function openRoute(s)
  if type(s) ~= 'string' then return false end
  local key = s:lower():gsub('[%s_%-]', '')
  return key == 'a2b' or key == 'atob' or key == 'p2p' or key == 'pointtopoint'
    or key == 'drag' or key == 'dragstrip' or key == 'hillclimb' or key == 'downhill'
end

local function readUi(path)
  local size = platform.fileSize(path)
  if not size or size > M.MAX_UI_JSON then
    return nil
  end
  local text = platform.readFile(path)
  if not text then
    return nil
  end
  local doc = json.trackMetadata(text)
  local function field(key)
    if doc then return utf8Text.display(doc[key], M.MAX_NAME) end
    return jsonField(text, key)
  end
  local function number(key)
    local value
    if doc then value = doc[key]
    else value = field(key) or text:match('"' .. key .. '"%s*:%s*([%d%.]+)') end
    return quantity(value, key == 'length')
  end
  local run = field('run')
  local open = openRoute(run)
  if doc then
    if type(doc.tags) == 'table' then
      for _, tag in ipairs(doc.tags) do
        if openRoute(tag) then open = true; break end
      end
    end
  else
    local tags = text:match('"tags"%s*:%s*%[([^%]]*)%]') or ''
    for tag in tags:gmatch('"([^"]+)"') do
      if openRoute(tag) then open = true; break end
    end
  end
  return {
    pointToPoint = open,
    city = field('city'), author = field('author'),
    name = field('name'), length = number('length'),
    pitboxes = number('pitboxes'), run = run, country = field('country'),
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
      if ldir and platform.dirExists(ldir) and ui then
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
function M.listAll(tracksDir,job)
  local base = paths.normalize(tracksDir)
  local out = {}
  if not base then
    return out
  end
  local names,reason = platform.listDir(base)
  names=names or {}
  table.sort(names, function(a, b)
    return a:lower() < b:lower()
  end)
  for i,n in ipairs(names) do
    if job then job:report(i/math.max(1,#names),'import.scanning') end
    local d = paths.join(base, n)
    if d and platform.dirExists(d) then
      platform.yield()
      for _, l in ipairs(M.layouts(d)) do
        out[#out + 1] = l
      end
    end
  end
  return out,#names,reason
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

local function loadSpline(info, ideal)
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
  if ideal then return spline.readIdeal(data) end
  return spline.read(data)
end

---Charge les fichiers d'un tracé (lecture seule).
---@param layout scan.Layout
---@param game table?   -- { pits = {..}, starts = {..}, timing = {..}, pitSpeedKmh = n, edges = fn }
---@return scan.Loaded
-- A list preview needs counts, never the full spatial grid or a second
-- persistent copy of every spline. The import still checks every field.
local function summary(info, ideal)
  if not info.exists then return nil,{code='E_ABSENT'} end
  local h=platform.openRead(info.path)
  if not h then return nil,{code='E_READ'} end
  local ok,doc=pcall(function()
    local raw=h.read(16)
    if not raw or #raw~=16 then return nil end
    local r=require('src/core/binio').reader(raw)
    local ver,n=r:i32(),r:i32()
    local stride = ideal and spline.idealStride(ver)
    if stride then
      if n < spline.MIN_POINTS or n > spline.MAX_POINTS or h.size ~= 12 + n * stride then return nil end
      return { n = n, legacy = true, version = ver }
    end
    if ver~=spline.VERSION then return {unsupported=true} end
    if n<spline.MIN_POINTS or n>spline.MAX_POINTS or h.size<24+n*92 or h.size>M.MAX_AI_BYTES then return nil end
    local length
    h.seek(16+(n-1)*20)
    local last=h.read(20)
    if last and #last==20 then
      local reader=require('src/core/binio').reader(last)
      reader.pos=12
      local meters=reader:f32()
      if meters>0 and meters<1e6 then length=meters end
    end
    return {n=n,length=length}
  end)
  h.close()
  if not ok or not doc then return nil,{code='E_READ'} end
  if doc.unsupported then return nil,{code='E_VERSION'} end
  return doc
end

function M.load(layout, game, preview)
  local readSpline=preview and summary or loadSpline
  -- Refresh file inventory after a new spline or DRS file has been saved.
  for _,info in pairs(layout.files) do
    info.size=platform.fileSize(info.path); info.exists=info.size~=nil
  end
  layout.hasLine=layout.files.fast_lane.exists
  local r = { layout = layout, warnings = {}, game = game or {} }
  if layout.dir then
    for _,file in ipairs(M.AI_AUX) do
      local path=paths.join(layout.dir,'ai',file)
      if path and platform.fileSize(path) then r.hasAIAux=true;break end
    end
  end
  r.fast, r.fastError = readSpline(layout.files.fast_lane)
  r.pit, r.pitError = readSpline(layout.files.pit_lane)
  if layout.files.ideal_line.exists then
    r.ideal, r.idealError = readSpline(layout.files.ideal_line, true)
  end
  -- Certaines variantes Tourist sont balisées A2B mais leur ligne IA forme une
  -- vraie boucle. Le marqueur exige aussi des extrémités distantes.
  local function markRoute(doc)
    if not doc then return end
    local a, b = doc.points[0], doc.points[doc.n - 1]
    local maxGap = require('src/core/diagnostics/d01').GAP_MAX_M
    if (a.x-b.x)^2 + (a.y-b.y)^2 + (a.z-b.z)^2 > maxGap^2 then
      doc.pointToPoint = true
    end
  end
  if not preview and layout.ui and layout.ui.pointToPoint then
    markRoute(r.fast)
    markRoute(r.ideal)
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
  -- Les zones illisibles sont protégées en écriture.
  local dt, de = readIni(layout.files.drs_zones)
  r.drs, r.drsDoc, r.drsError = drs.read(dt), hints.read(dt), de
  if not preview then
    local ok,sections=pcall(require('src/core/layout_audit').sections,layout)
    r.sections=ok and sections or {}
  end
  r.pitSpeedKmh, r.pitSpeedKnown = require('src/core/diagnostics/d13').limit({
    pitSpeedKmh = game and game.pitSpeedKmh,
    pitSpeedKnown = game and game.pitSpeedKnown ~= false,
  })
  return r
end

return M
