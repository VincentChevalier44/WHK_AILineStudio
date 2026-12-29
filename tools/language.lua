-- Génération du fichier de données indépendant de l'application.
local i18n=require('src/i18n/init')
local json=require('src/core/json')
local code=arg[1]
local strings={}
for _,domain in ipairs(i18n.DOMAINS) do
  for key,value in pairs(require('src/i18n/'..code..'/'..domain)) do
    assert(strings[key]==nil, 'Duplicate key in '..domain..' / '..key)
    strings[key]=value
  end
end
local clean,bad=i18n.validate(strings)
if bad>0 then
  for k in pairs(strings) do
    if not clean[k] then io.stderr:write('Invalid language entry: '..k..'\n') end
  end
  error('Language export failed')
end
-- Le pack officiel accompagne une version anglaise complète. Les packs
-- externes restent libres de traduire seulement une partie des textes.
for key in pairs(i18n.reference()) do
  assert(clean[key], 'Missing language entry: '..key)
end
io.write(json.encode(clean))
