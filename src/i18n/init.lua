-- Traductions (PDR §15.4, §18).
-- L’anglais est la référence intégrée. Le français est distribué séparément.
-- Autres langues : packs JSON téléchargés, validés clé par clé (clés connues, valeurs texte, tailles bornées),
-- jamais exécutés. Une clé absente d'une langue retombe sur l'anglais, puis sur la clé elle-même.
local M = {}

M.MAX_VALUE = 600 -- octets par traduction
M.MAX_PACK = 512 * 1024 -- octets par pack
M.BUILTIN = { 'en' }

-- Domaines : un fichier par domaine dans src/i18n/<langue>/<domaine>.lua.
M.DOMAINS = {
  'common',
  'import',
  'backup',
  'diagnostics',
  'editor',
  'save',
  'ontrack',
  'settings',
  'about',
  'langs',
  'update',
  'shortcuts',
}
-- Un fichier par contrôle et par correction (diag/d01.lua…, fix/f01.lua…) : écrits indépendamment.
for i = 1, 17 do
  M.DOMAINS[#M.DOMAINS + 1] = ('diag/d%02d'):format(i)
end
for i = 1, 17 do
  if i~=11 and i~=14 and i~=16 then M.DOMAINS[#M.DOMAINS + 1] = ('fix/f%02d'):format(i) end
end
-- D21 / F21 (bords élargis au-delà de la piste, 22/12/2026).
M.DOMAINS[#M.DOMAINS + 1] = 'diag/d21'
M.DOMAINS[#M.DOMAINS + 1] = 'fix/f21'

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
    else
      local logOK,log=pcall(require,'src/core/log')
      if logOK and type(log)=='table' and log.warn then
        log.warn('i18n.domain',{lang=lang,domain=d,detail=tostring(mod)})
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
  for name, fmt in s:gmatch('{([%w_]+):?(%w*)}') do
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

M.MAX_NAME = 40 -- octets, nom de la langue écrit dans le pack (« Italiano »)

---@class i18n.Pack
---@field lang string        -- code à deux lettres minuscules
---@field name string?       -- nom de la langue dans cette langue
---@field version string?    -- x.y.z
---@field strings table<string,string>  -- traductions validées
---@field supersedes table<string,boolean>?  -- empreintes des éditions officielles
---@field rejected integer   -- entrées écartées par validate

local function isBuiltin(lang)
  for _, b in ipairs(M.BUILTIN) do
    if b == lang then
      return true
    end
  end
  return false
end
M.isBuiltin = isBuiltin

---Lit un pack JSON ({ "lang": "it", "name": "Italiano", "version": "1.0.0", "strings": { … } }) sans rien
---installer. Le texte n'est jamais exécuté : analyse JSON stricte (src/core/json.lua), puis validate.
---strict (installation d'un pack téléchargé) : nom et version obligatoires, la moindre entrée rejetée refuse tout
---le pack. Non strict (pack déjà installé, relu au lancement) : les entrées rejetées sont écartées, ce qui garde
---un pack utilisable après une mise à jour de l'app qui retire une clé.
---Erreurs : 'size', 'json', 'lang', 'name', 'version', 'strings', 'keys'.
---@param text string
---@param strict boolean?
---@return i18n.Pack? pack, string? err, string? detail
function M.parsePack(text, strict)
  if type(text) ~= 'string' or #text > M.MAX_PACK then
    return nil, 'size'
  end
  local data, e = require('src/core/json').decode(text)
  if type(data) ~= 'table' then
    return nil, 'json', e
  end
  local lang = data.lang
  if type(lang) ~= 'string' or not lang:match('^%l%l$') or isBuiltin(lang) then
    return nil, 'lang'
  end
  local name, version = data.name, data.version
  if name ~= nil or strict then
    if type(name) ~= 'string' or name == '' or #name > M.MAX_NAME or name:find('%c') then
      return nil, 'name'
    end
  end
  if version ~= nil or strict then
    if type(version) ~= 'string' or not version:match('^%d+%.%d+%.%d+$') or #version > 32 then
      return nil, 'version'
    end
  end
  if type(data.strings) ~= 'table' then
    return nil, 'strings'
  end
  local clean, rejected = M.validate(data.strings)
  if not next(clean) then return nil, 'keys', tostring(rejected) end
  if strict and rejected > 0 then
    return nil, 'keys', tostring(rejected)
  end
  local prev, source = nil, data.supersedes
  if type(source)=='string' then source={source} end
  if type(source)=='table' and #source<=16 then
    for _,hash in ipairs(source) do
      if type(hash)=='string' and #hash==64 and hash:match('^[0-9a-f]+$') then
        prev=prev or {}
        prev[hash]=true
      end
    end
  end
  return { lang=lang, name=name, version=version, strings=clean, rejected=rejected, supersedes=prev }
end

local meta = {} -- langue de pack chargée -> { name, version }

---Installe en mémoire une langue à partir d'un texte JSON de pack (lecture non stricte, voir parsePack).
---@param text string
---@return string? lang, string|integer errOrRejected
function M.loadPack(text)
  local pack, e = M.parsePack(text, false)
  if not pack then
    return nil, e == 'size' and 'pack trop gros' or e == 'lang' and 'code de langue invalide' or 'pack illisible'
  end
  return M.activatePack(pack)
end

-- Le contenu a déjà été filtré par parsePack.
function M.activatePack(pack)
  tables[pack.lang] = pack.strings
  meta[pack.lang] = { name = pack.name, version = pack.version }
  return pack.lang, pack.rejected
end

-- La version sur disque reste affichée jusqu’à l’installation explicite.
function M.supplementPack(pack,stock)
  local target=meta[pack.lang] and tables[pack.lang]
  if not target then return end
  for key,value in pairs(pack.strings) do
    if stock or target[key]==nil then target[key]=value end
  end
end

---Retire de la mémoire une langue de pack (désinstallation). Les langues intégrées ne sont jamais retirées ; la
---langue active retirée laisse place à l'anglais.
---@param lang string
---@return boolean
function M.unloadPack(lang)
  if type(lang) ~= 'string' or isBuiltin(lang) or not tables[lang] then
    return false
  end
  tables[lang] = nil
  meta[lang] = nil
  if active == lang then
    active = 'en'
  end
  return true
end

---Langues proposables au sélecteur : intégrées puis packs chargés (triés), et seulement celles-là.
---@return string[]
function M.available()
  local out = {}
  for _, b in ipairs(M.BUILTIN) do
    out[#out + 1] = b
  end
  local packs = {}
  for lang in pairs(meta) do
    if tables[lang] then
      packs[#packs + 1] = lang
    end
  end
  table.sort(packs)
  for _, lang in ipairs(packs) do
    out[#out + 1] = lang
  end
  return out
end

---Nom et version d'une langue de pack chargée, ou nil (langue intégrée ou absente).
---@param lang string
---@return {name:string?, version:string?}?
function M.packMeta(lang)
  return meta[lang]
end

---Change la langue active (intégrée ou pack chargé). Renvoie false si elle n'est pas disponible.
---@param lang string
---@return boolean
function M.setLanguage(lang)
  if lang == 'en' then
    active = 'en'
    return true
  end
  if not tables[lang] and isBuiltin(lang) then
    tables[lang] = M.validate(loadBuiltin(lang))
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

-- Minuscules accentuées UTF-8 (U+00E0–U+00FE sauf ÷) -> majuscules (U+00C0–U+00DE) ; œ -> Œ, ÿ -> Ÿ.
local function upperLatin(c)
  local b = c:byte()
  if b == 0xB7 then
    return nil
  end
  return '\195' .. string.char(b - 32)
end

---Majuscules, lettres accentuées comprises (string.upper ne traite que l'ASCII : « DéTECTé », essai en jeu).
---@param s any
---@return string
function M.upper(s)
  local r = tostring(s):upper()
  r = r:gsub('\195([\160-\190])', upperLatin)
  r = r:gsub('\197\147', '\197\146')
  r = r:gsub('\195\191', '\197\184')
  return r
end

---Texte traduit. params : { nom = valeur } remplace {nom}.
---@param key string
---@param params table?
---@return string
function M.t(key, params)
  local s = (tables[active] and tables[active][key]) or M.reference()[key] or key
  if params then
    s = s:gsub('{([%w_]+):?(%w*)}', function(name, fmt)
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
