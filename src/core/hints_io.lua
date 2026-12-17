-- data/ai_hints.ini (PDR §5.2, v1.1).
-- Sections observées (V-04) : HINT_n (START, END, VALUE), BRAKEHINT_n, DANGER_n (START, END, LEFT, RIGHT), MAXSPEED_n.
-- Seules les HINT_n sont modifiées par l'app ; les autres sont lues pour affichage et conservées à l'identique.
-- START et END sont des positions normalisées sur la ligne (0–1) ; VALUE un coefficient de vitesse.
local ini = require('src/core/ini_io')

local M = {}

-- Bornes de l'interface (PDR §5.2) et du diagnostic (§8, D12).
M.UI_VALUE_MIN = 0.80 -- coefficient
M.UI_VALUE_MAX = 1.10 -- coefficient
M.FILE_VALUE_MIN = 0.50 -- coefficient
M.FILE_VALUE_MAX = 1.20 -- coefficient

M.KINDS = { 'HINT', 'BRAKEHINT', 'DANGER', 'MAXSPEED' }

---@class hints.Zone
---@field kind string          -- HINT, BRAKEHINT, DANGER, MAXSPEED
---@field section string       -- nom de section tel qu'écrit
---@field index integer        -- n de KIND_n
---@field start number?        -- nil si absent ou illisible
---@field finish number?
---@field value number?
---@field left number?         -- DANGER
---@field right number?        -- DANGER
---@field raw table<string,string>  -- toutes les clés, en majuscules, valeur texte

---@class hints.Doc
---@field ini ini.Doc
---@field zones hints.Zone[]   -- toutes les zones reconnues, dans l'ordre du fichier
---@field existed boolean      -- faux si le fichier n'existait pas (créé à la première consigne, §17)

local function num(s)
  if not s then
    return nil
  end
  local v = tonumber(s)
  if v and v == v and v ~= math.huge and v ~= -math.huge then
    return v
  end
  return nil
end

local function collect(doc)
  local zones = {}
  for _, sec in ipairs(ini.sections(doc)) do
    local kind, idx = sec.name:upper():match('^(%u+)_(%d+)$')
    if kind == 'HINT' or kind == 'BRAKEHINT' or kind == 'DANGER' or kind == 'MAXSPEED' then
      local raw = {}
      for _, e in ipairs(ini.entries(doc, sec)) do
        raw[e.key:upper()] = e.value
      end
      zones[#zones + 1] = {
        kind = kind,
        section = sec.name,
        index = tonumber(idx),
        start = num(raw.START),
        finish = num(raw.END),
        value = num(raw.VALUE),
        left = num(raw.LEFT),
        right = num(raw.RIGHT),
        raw = raw,
      }
    end
  end
  return zones
end

---Lit ai_hints.ini. text = nil pour un fichier absent (document vide, créé à la première consigne).
---@param text string?
---@return hints.Doc
function M.read(text)
  local doc = ini.parse(text or '')
  return { ini = doc, zones = collect(doc), existed = text ~= nil }
end

---Sérialise (identique à l'original sans modification).
---@param hd hints.Doc
---@return string
function M.write(hd)
  return ini.serialize(hd.ini)
end

---Zones d'un type donné, dans l'ordre du fichier.
---@param hd hints.Doc
---@param kind string
---@return hints.Zone[]
function M.zonesOf(hd, kind)
  local out = {}
  for _, z in ipairs(hd.zones) do
    if z.kind == kind then
      out[#out + 1] = z
    end
  end
  return out
end

-- Format décimal compact et stable (6 décimales pour les positions : ~5 mm sur 5 km).
local function fmt(v, decimals)
  local s = ('%.' .. decimals .. 'f'):format(v)
  s = s:gsub('(%..-)0+$', '%1'):gsub('%.$', '.0')
  return s
end
M.fmt = fmt

---@class hints.Hint
---@field start number
---@field finish number
---@field value number

---Remplace l'ensemble des consignes HINT_n par la liste donnée, sans toucher aux autres sections.
---Les sections HINT existantes sont réutilisées dans l'ordre du fichier (valeurs modifiées en place),
---les manquantes ajoutées en fin de fichier, les surnuméraires supprimées ; la numérotation est rendue
---contiguë (HINT_0…HINT_k-1), car on ne sait pas si le jeu lit au-delà d'un numéro manquant.
---@param hd hints.Doc
---@param list hints.Hint[]
function M.setHints(hd, list)
  for i, h in ipairs(list) do
    assert(
      type(h.start) == 'number' and type(h.finish) == 'number' and type(h.value) == 'number',
      'hints_io.setHints : consigne ' .. i .. ' incomplète'
    )
    assert(h.start >= 0 and h.finish <= 1 and h.start < h.finish, 'hints_io.setHints : consigne ' .. i .. ' hors 0–1')
    assert(h.value >= M.FILE_VALUE_MIN and h.value <= M.FILE_VALUE_MAX, 'hints_io.setHints : VALUE hors bornes')
  end
  local doc = hd.ini
  local existing = M.zonesOf(hd, 'HINT')
  -- Les noms temporaires évitent les collisions pendant la renumérotation.
  for i, z in ipairs(existing) do
    ini.renameSection(doc, z.section, '__WHK_HINT_TMP_' .. i)
  end
  for i = #list + 1, #existing do
    ini.removeSection(doc, '__WHK_HINT_TMP_' .. i)
  end
  for i, h in ipairs(list) do
    local name = 'HINT_' .. (i - 1)
    if i <= #existing then
      ini.renameSection(doc, '__WHK_HINT_TMP_' .. i, name)
    else
      ini.addSection(doc, name)
    end
    ini.set(doc, name, 'START', fmt(h.start, 6))
    ini.set(doc, name, 'END', fmt(h.finish, 6))
    ini.set(doc, name, 'VALUE', fmt(h.value, 3))
  end
  hd.zones = collect(doc)
end

return M
