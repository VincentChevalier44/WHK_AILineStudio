-- Executed only in a clean extraction. No access to a game installation or the network.
package.path = './?.lua'
package.cpath = ''
require('tests/fakecsp').install()
local fs = require('tests/mockfs').new()
local platform = require('src/core/platform_csp')
platform.impl = function() return fs:impl() end
local tracks = 'D:\\Offline\\content\\tracks'
local folders = {Root='D:\\Offline', ContentTracks=tracks, Cfg='D:\\Offline\\cfg'}
rawset(_G,'ac',{FolderID=folders,getFolder=function(id) return id end,
  getSim=function() return {carsCount=0} end})
rawset(_G,'script',{})
local gui = rawget(_G,'ui')
gui.windowSize = function() return rawget(_G,'vec2')(1440,900) end
gui.textColored = function(msg) error(msg) end
fs:put(tracks..'\\test\\ai\\fast_lane.ai',require('tests/synth').ai())
local i18n = require('src/i18n/init')
local log = require('src/core/log')
local errors={}
log.error=function(key) errors[#errors+1]=key end
local lp=require('src/core/langpacks')
assert(lp.REPO==arg[2] and (lp.API~=nil)==(arg[2]~=''))
dofile('WHK_AILineStudio.lua')
local app=require('src/ui/app')
local st=assert(app.state(),'initialization')
assert(i18n.language()=='en')
local info=require('src/core/app_info')
local manifest=assert(io.open('manifest.ini','rb'))
assert(require('src/core/updater').manifestVersion(manifest:read('*a'))==info.VERSION)
manifest:close()
assert(info.label(i18n.t)==info.VERSION)
local scriptAPI=rawget(_G,'script')
scriptAPI.update(1/60)
scriptAPI.windowMain()
scriptAPI.draw3D()
assert(not st.ui.crash and not next(errors),table.concat(errors,','))
local file=assert(io.open(arg[1],'rb'))
local pack=assert(i18n.parsePack(file:read('*a'),true))
file:close()
local n=0
for key in pairs(i18n.reference()) do
  assert(pack.strings[key],key)
  n=n+1
end
assert(i18n.activatePack(pack)=='fr')
app.go('settings')
app.draw(1008,630)
assert(st.screen=='settings' and not st.ui.crash, tostring(st.ui.crash or st.screen))
for _,language in ipairs({'en','fr'}) do
  i18n.setLanguage(language)
  assert(i18n.language()==language)
  local expected=language=='fr' and info.VERSION:gsub('^Beta ','Bêta ') or info.VERSION
  assert(info.label(i18n.t)==expected,language..' version')
  for _,tab in ipairs({'general','langs','versions','shortcuts','autotest','about'}) do
    st.ui.settings.tab=tab
    app.draw(1008,630)
    assert(not st.ui.crash and not next(errors),tab..' '..table.concat(errors,','))
  end
end
assert(#fs.requests==0,'unexpected network request')
print('OK',lp.REPO=='' and 'offline' or 'catalog',n,'translated keys')
