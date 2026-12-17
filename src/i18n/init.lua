-- Traductions (PDR §15.4, §18).
-- Langues intégrées : anglais (référence, non désinstallable) et français (éditeur de l'app : WHK Racing).
-- Autres langues : packs JSON téléchargés, validés clé par clé (clés connues, valeurs texte, tailles bornées),
-- jamais exécutés. Une clé absente d'une langue retombe sur l'anglais, puis sur la clé elle-même.
local M = {}

M.MAX_VALUE = 600 -- octets par traduction
M.MAX_PACK = 512 * 1024 -- octets par pack
M.BUILTIN = { 'en', 'fr' }

-- Domaines : un fichier par domaine dans src/i18n/<langue>/<domaine>.lua.
M.DOMAINS = { 'common', 'import', 'backup', 'diagnostics', 'fixes', 'editor', 'save', 'settings', 'about', 'track' }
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
  for name in s:gmatch('{([%w_]+)}') do
    out[#out + 1] = name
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

---Texte traduit. params : { nom = valeur } remplace {nom}.
---@param key string
---@param params table?
---@return string
function M.t(key, params)
  local s = (tables[active] and tables[active][key]) or M.reference()[key] or key
  if params then
    s = s:gsub('{([%w_]+)}', function(name)
      local v = params[name]
      if v == nil then
        return '{' .. name .. '}'
      end
      return tostring(v)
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
