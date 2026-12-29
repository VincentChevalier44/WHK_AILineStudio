-- Mise à jour de l'app (PDR §15.8) : réseau et zip simulés (tests/mockfs.lua), aucune écriture réelle.
local t = require('tests/lib')
local mockfs = require('tests/mockfs')
local json = require('src/core/json')
local REPO='example/LineStudio-languages'
local updater = require('src/core/updater')

local APP = 'D:\\AC\\apps\\lua\\WHK_AILineStudio'
local STATE = 'C:\\Users\\u\\Documents\\Assetto Corsa\\cfg\\extension\\state'
local WORK = STATE .. '\\WHK_AILineStudio-update'
local DL = 'https://github.com/' .. REPO .. '/releases/download/'

local function manifest(v)
  return '[ABOUT]\nNAME = WHK AI LineStudio\nAUTHOR = WHK Racing\nVERSION = ' .. v .. '\n\n[CORE]\nLAZY = NONE\n'
end

local marker=WORK..'\\installing.json'
local function recovery(kind)
  local fs=mockfs.new():install()
  fs:put(APP..'\\manifest.ini',manifest(kind=='rollback' and '1.1.0' or '1.0.0'))
  fs:put(APP..'\\src\\a.lua','new')
  fs:put(APP..'\\src\\extra.lua','additional')
  fs:put(WORK..'\\backup\\files\\manifest.ini',manifest('1.0.0'))
  fs:put(WORK..'\\backup\\files\\src\\a.lua','old')
  local index={from='1.0.0',to='1.1.0',saved={'manifest.ini','src/a.lua'},created={'src/extra.lua'}}
  fs:put(WORK..'\\backup\\index.json',json.encode(index))
  fs:put(marker,json.encode({kind=kind or 'update',from=kind and index.to or index.from,
    to=kind and index.from or index.to}))
  return fs,index
end

return function(test)
  test('versions, adresses, empreinte, chemins du paquet', function()
    t.eq(updater.manifestVersion(manifest('Beta 1.0.0')), 'Beta 1.0.0')
    t.ok(updater.newer('1.0.0', 'Beta 1.0.0'))
    t.ok(updater.newer('Beta 1.1.0', '1.0.0'))
    t.ok(not updater.newer('Beta 1.0.0', '1.0.0'))
    t.eq(updater.parseVersion('Beta v1.0.0'), nil)
    t.ok(updater.newer('1.10.0', '1.9.9'))
    t.ok(updater.newer('v2.0.0', '1.99.99'))
    t.ok(not updater.newer('1.0.0', '1.0.0'))
    t.ok(not updater.newer('2026', '1.0.0'), 'numéro sans points refusé')
    t.eq(updater.manifestVersion(manifest('1.2.3')), '1.2.3')
    t.eq(updater.manifestVersion('\239\187\191' .. manifest('1.2.4')), '1.2.4', 'BOM toléré')
    t.eq(updater.manifestVersion('[OTHER]\nVERSION = 9.9.9\n'), nil, 'autre section ignorée')
    local R = REPO
    t.ok(updater.allowedURL('https://api.github.com/repos/' .. R .. '/releases/latest', R))
    t.ok(updater.allowedURL(DL .. 'v1.1.0/WHK_AILineStudio-1.1.0.zip', R))
    t.ok(not updater.allowedURL('http://api.github.com/repos/' .. R .. '/releases/latest', R), 'HTTP refusé')
    t.ok(not updater.allowedURL('https://evil.example/repos/' .. R .. '/x', R), 'autre hôte refusé')
    t.ok(not updater.allowedURL('https://github.com/autre/depot/releases/download/v1/x.zip', R), 'autre dépôt')
    t.ok(not updater.allowedURL(DL .. 'v1/../../x.zip', R), '« .. » refusé')
    t.ok(not updater.allowedURL(DL .. 'v1/x zip', R), 'espace refusée')
    local h = ('a'):rep(64)
    t.eq(updater.digest(h .. '  WHK_AILineStudio-1.1.0.zip\n', 'WHK_AILineStudio-1.1.0.zip'), h)
    t.eq(updater.digest(h .. ' *WHK_AILineStudio-1.1.0.zip', 'WHK_AILineStudio-1.1.0.zip'), h)
    t.eq(updater.digest(h .. '  autre.zip', 'WHK_AILineStudio-1.1.0.zip'), nil, 'autre nom refusé')
    t.eq(updater.digest(('a'):rep(63) .. '  WHK_AILineStudio-1.1.0.zip', 'WHK_AILineStudio-1.1.0.zip'), nil)
    for _, bad in ipairs({
      '../x.lua',
      'src/../../x.lua',
      '/abs.lua',
      'C:/x.lua',
      'src\\x.lua',
      'CON.lua',
      'src/nul.txt',
      'x.lua.',
      'x.lua ',
      'a//b.lua',
    }) do
      t.ok(not updater.safeRel(bad), 'chemin refusé : ' .. bad)
    end
    t.ok(updater.safeRel('src/core/notes..md'), '« .. » dans un nom permis')
  end)

  for _,kind in ipairs({'update','rollback'}) do
    test('reprise 1.x de '..kind..' puis démarrage normal',function()
      local fs=recovery(kind=='rollback' and kind or nil)
      local r=updater.recover(APP,STATE)
      t.eq(r.outcome,kind=='rollback' and 'rolledBack' or 'restored')
      t.ok(r.restart)
      t.eq(fs:get(APP..'\\src\\a.lua'),'old')
      t.eq(fs:get(APP..'\\src\\extra.lua'),nil)
      t.eq(fs:get(APP..'\\manifest.ini'),manifest('1.0.0'))
      t.eq(fs:get(marker),nil)
      t.eq(updater.recover(APP,STATE),nil)
    end)
  end

  test('installation déjà finie, seul le repère est retiré',function()
    local fs=recovery()
    fs:put(APP..'\\manifest.ini',manifest('1.1.0'))
    t.eq(updater.recover(APP,STATE).outcome,'finished')
    t.eq(fs:get(APP..'\\src\\a.lua'),'new')
    t.eq(fs:get(marker),nil)
  end)

  test('installation manuelle plus récente et manifeste illisible préservés',function()
    for _,v in ipairs({manifest('2.0.0'),'??'}) do
      local fs=recovery()
      fs:put(APP..'\\manifest.ini',v)
      t.eq(updater.recover(APP,STATE).outcome,'failed')
      t.eq(#fs:mutations(),0)
    end
  end)

  test('index ambigu ou incomplet, aucune modification',function()
    for _,invalid in ipairs({'../file','src/a.lua','SRC/EXTRA.LUA','src\\extra.lua'}) do
      local fs,index=recovery()
      table.insert(index.created,invalid)
      fs:put(WORK..'\\backup\\index.json',json.encode(index))
      t.eq(updater.recover(APP,STATE).outcome,'failed',invalid)
      t.eq(#fs:mutations(),0)
    end
  end)

  test('sauvegarde illisible, incohérente ou absente, pas de suppression',function()
    for _,mode in ipairs({'missing','unreadable','wrong'}) do
      local fs=recovery()
      local rel=WORK..'\\backup\\files\\src\\a.lua'
      if mode=='missing' then fs.files[rel:lower()]=nil
      elseif mode=='unreadable' then fs:fail('read','a.lua','lecture')
      else fs:put(WORK..'\\backup\\files\\manifest.ini',manifest('9.9.9')) end
      t.eq(updater.recover(APP,STATE).outcome,'failed',mode)
      t.eq(fs:get(APP..'\\src\\extra.lua'),'additional')
      t.ok(fs:get(marker))
    end
  end)

  test('panne de copie suivie d’une reprise',function()
    local fs=recovery()
    fs:fail('write','a.lua.whk.tmp','panne')
    t.eq(updater.recover(APP,STATE).outcome,'failed')
    t.ok(fs:get(marker))
    fs:clearFailures()
    t.eq(updater.recover(APP,STATE).outcome,'restored')
  end)
end
