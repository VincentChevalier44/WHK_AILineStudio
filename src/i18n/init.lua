-- Traductions (PDR §15.4, §18).
-- Langues intégrées : anglais (référence, non désinstallable) et français (éditeur de l'app : WHK Racing).
-- Autres langues : packs JSON téléchargés, validés clé par clé (clés connues, valeurs texte, tailles bornées),
-- jamais exécutés. Une clé absente d'une langue retombe sur l'anglais, puis sur la clé elle-même.
local M = {}

M.MAX_VALUE = 600 -- octets par traduction
M.MAX_PACK = 512 * 1024 -- octets par pack
M.BUILTIN = { 'en', 'fr' }

-- Domaines : un fichier par domaine dans src/i18n/<langue>/<domaine>.lua.
M.DOMAINS =
  { 'common', 'import', 'backup', 'diagnostics', 'fixes', 'editor', 'save', 'ontrack', 'settings', 'about', 'track' }
-- Un fichier par contrôle et par correction (diag/d01.lua…, fix/f01.lua…) : écrits indépendamment.
for i = 1, 14 do
  M.DOMAINS[#M.DOMAINS + 1] = ('diag/d%02d'):format(i)
end
for i = 1, 13 do
  M.DOMAINS[#M.DOMAINS + 1] = ('fix/f%02d'):format(i)
end

local tables = {} -- langue -> table plate
local active = 'en'

local function loadBuiltin(lang)
  local t = {}
  for _, d in ipairs(M.DOMAINS) do
    local ok, mod = pcall(require, 'src/i18n/' .. lang .. '/' .. d)
    if ok and type(mod) == 'table' then
      for k, v in pairs(mod) do
        t[k] = v
      end
    end
  end
  return t
end

---Table anglaise complète (référence des clés).
---@return table<string,string>
function M.reference()
  if not tables.en then
    tables.en = loadBuiltin('en')
  end
  return tables.en
end

-- Paramètres {nom} d'un texte, triés.
local function placeholders(s)
  local out = {}
  for name, fmt in s:gmatch('{([%w_]+):?(%a*)}') do
    out[#out + 1] = fmt ~= '' and (name .. ':' .. fmt) or name
  end
  table.sort(out)
  return table.concat(out, ',')
end
M.placeholders = placeholders

---Valide une table de traductions venue d'un pack : seules les clés connues, à valeur texte bornée et aux mêmes
---paramètres que l'anglais, sont gardées. Renvoie la table propre et le nombre d'entrées rejetées.
---@param raw table
---@return table<string,string>, integer
function M.validate(raw)
  local ref = M.reference()
  local clean, rejected = {}, 0
  if type(raw) ~= 'table' then
    return clean, 1
  end
  for k, v in pairs(raw) do
    local en = type(k) == 'string' and ref[k]
    if
      en
      and type(v) == 'string'
      and #v <= M.MAX_VALUE
      and not v:find('%z')
      and placeholders(v) == placeholders(en)
    then
      clean[k] = v
    else
      rejected = rejected + 1
    end
  end
  return clean, rejected
end

---Installe une langue à partir d'un texte JSON de pack ({ "lang": "it", "strings": { … } }).
---@param text string
---@return string? lang, string|integer errOrRejected
function M.loadPack(text)
  if type(text) ~= 'string' or #text > M.MAX_PACK then
    return nil, 'pack trop gros'
  end
  local data, e = require('src/core/json').decode(text)
  if type(data) ~= 'table' then
    return nil, e or 'pack illisible'
  end
  local lang = data.lang
  if type(lang) ~= 'string' or not lang:match('^%l%l$') or lang == 'en' then
    return nil, 'code de langue invalide'
  end
  local clean, rejected = M.validate(data.strings)
  tables[lang] = clean
  return lang, rejected
end

---Change la langue active (intégrée ou pack chargé). Renvoie false si elle n'est pas disponible.
---@param lang string
---@return boolean
function M.setLanguage(lang)
  if lang == 'en' then
    active = 'en'
    return true
  end
  if not tables[lang] then
    for _, b in ipairs(M.BUILTIN) do
      if b == lang then
        tables[lang] = M.validate(loadBuiltin(lang))
      end
    end
  end
  if tables[lang] then
    active = lang
    return true
  end
  return false
end

---@return string
function M.language()
  return active
end

-- Unités d'affichage (réglage « unités ») : 'metric' (km/h, m) ou 'imperial' (mph, pieds).
local units = 'metric'
M.FT_PER_M = 3.28084
M.MPH_PER_MS = 2.23694
M.KMH_PER_MS = 3.6

---@param u string
function M.setUnits(u)
  units = (u == 'imperial') and 'imperial' or 'metric'
end

---@return string
function M.units()
  return units
end

-- Séparateur décimal de la langue active.
local function dec(str)
  if active == 'fr' or active == 'it' or active == 'es' or active == 'de' then
    return (str:gsub('%.', ','))
  end
  return str
end

---Formate une valeur SI selon un type de paramètre : m (mètres), km (mètres → km), kmh (m/s → vitesse),
---mps2 (m/s²), pct (fraction → %), deg (rad → degrés), s (secondes), int, n1 (1 décimale). Sans type : texte.
---@param v any
---@param fmt string
---@return string
function M.format(v, fmt)
  if type(v) ~= 'number' or fmt == nil or fmt == '' then
    return tostring(v)
  end
  if v ~= v then
    return '—'
  end
  if fmt == 'm' then
    if units == 'imperial' then
      return dec(('%.0f ft'):format(v * M.FT_PER_M))
    end
    return dec(math.abs(v) < 10 and ('%.1f m'):format(v) or ('%.0f m'):format(v))
  elseif fmt == 'km' then
    if units == 'imperial' then
      return dec(('%.2f mi'):format(v / 1609.344))
    end
    return dec(('%.2f km'):format(v / 1000))
  elseif fmt == 'kmh' then
    if units == 'imperial' then
      return dec(('%.0f mph'):format(v * M.MPH_PER_MS))
    end
    return dec(('%.0f km/h'):format(v * M.KMH_PER_MS))
  elseif fmt == 'mps2' then
    return dec(('%.1f m/s²'):format(v))
  elseif fmt == 'pct' then
    return dec(('%.0f %%'):format(v * 100))
  elseif fmt == 'deg' then
    return dec(('%.0f°'):format(math.deg(v)))
  elseif fmt == 's' then
    return dec(('%.1f s'):format(v))
  elseif fmt == 'int' then
    return ('%d'):format(math.floor(v + 0.5))
  elseif fmt == 'n1' then
    return dec(('%.1f'):format(v))
  end
  return tostring(v)
end

---Texte traduit. params : { nom = valeur } remplace {nom}.
---@param key string
---@param params table?
---@return string
function M.t(key, params)
  local s = (tables[active] and tables[active][key]) or M.reference()[key] or key
  if params then
    s = s:gsub('{([%w_]+):?(%a*)}', function(name, fmt)
      local v = params[name]
      if v == nil then
        return '{' .. name .. (fmt ~= '' and (':' .. fmt) or '') .. '}'
      end
      return M.format(v, fmt)
    end)
  end
  return s
end

---Texte d'un message { key, params } (diagnostics, erreurs).
---@param msg {key:string, params:table?}|string|nil
---@return string
function M.msg(msg)
  if type(msg) == 'table' and msg.key then
    return M.t(msg.key, msg.params)
  end
  return msg and tostring(msg) or ''
end

return M
