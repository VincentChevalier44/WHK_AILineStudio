-- Guide intégré. Fonctionne hors ligne, aucune authentification dans le jeu.
local info = require('src/core/app_info')
local draw = require('src/ui/draw')
local t = require('src/i18n/init').t
local log = require('src/core/log')
local paths = require('src/core/paths')
local platform = require('src/core/platform')
local theme = require('src/ui/theme')
local widgets = require('src/ui/widgets')
local M = {}
local c = theme.c

local function panel(x,y,w,h)
  draw.rect(x,y,w,h,c.bgPanel)
  draw.frame(x,y,w,h,c.line)
  draw.rect(x,y,3,44,c.accent)
end

-- Rapport volontaire et limité à des nombres et versions. Le journal complet
-- reste consultable séparément. Aucun chemin ou nom de pilote dans ce texte.
function M.report(st, patch)
  local p = st.perf or {}
  local version = tostring(patch or ''):match('^[%w%.%+%-]+$') or '?'
  local lines = {
    info.NAME..' '..info.VERSION,
    'CSP '..version,
    ('Update / UI / 3D (ms)  %.2f / %.2f / %.2f'):format(p.update or 0,p.draw or 0,p.draw3D or 0),
  }
  if p.editorMs then
    lines[#lines+1] = ('Last editor sample  %s FPS / %.2f ms UI'):format(
      p.editorFps and ('%.1f'):format(p.editorFps) or '?',p.editorMs)
  end
  local build = require('src/ui/surface_map').metrics()
  if build then
    lines[#lines+1] = ('Surface triangles  %d input / %s output'):format(build.source or 0,build.triangles or '…')
    lines[#lines+1] = ('Preparation  %.2f ms active / %.2f ms peak / %d frames'):format(
      build.activeMs,build.peakMs,build.frames)
  end
  local editor = st.ui.editor
  if editor and editor.photoMap then
    local ready, total, missing = require('src/ui/real_view').progress(editor.photoMap)
    if total then lines[#lines+1] = ('Photo  %d/%d tiles / %d missing'):format(ready,total,missing) end
  end
  return table.concat(lines,'\n')
end

function M.draw(app,x,y,w,h)
  local st=app.state()
  if not st.ui.about then
    local ok,version=pcall(function() return ac.getPatchVersion() end)
    st.ui.about={patch=ok and version or st.env or '—'}
  end
  local u=st.ui.about
  local gap=18
  x,y,w,h=x+gap,y+gap,w-gap*2,h-gap*2
  local left=math.min(406,math.floor((w-gap)*0.43))
  local right=w-gap-left
  local rx=x+left+gap
  panel(x,y,left,h)
  panel(rx,y,right,h)
  x,rx,left,right=x+20,rx+20,left-40,right-40
  draw.image(theme.ASSETS.emblem,x,y+18,60,60)
  draw.textBox(info.NAME,'title',21,x+74,y+17,left-74,33,'start','center',false,c.text)
  draw.textBox(info.PUBLISHER..'   /   '..info.label(t),'mono',11,x+74,y+49,
    left-74,20,'start','center',false,c.accentText)
  draw.rect(x,y+94,left,1,c.line)
  draw.textBox('Assetto Corsa   ·   CSP '..tostring(u.patch),'bodySemi',14,
    x,y+106,left,32,'start','center',false,c.text)
  draw.textBox(t('about.delivery'),'body',13,x,y+143,left,84,'start','start',true,c.text2)
  widgets.caption(t('about.performance'),x,y+238,c.text,11)
  local p=st.perf or {}
  local timed=('%.2f  /  %.2f  /  %.2f ms'):format(p.update or 0,p.draw or 0,p.draw3D or 0)
  draw.textBox(timed,'mono',13,x,y+260,left,28,'start','center',false,c.accentText)
  if p.editorFps then
    local sample = ('%.0f FPS   ·   %.2f ms'):format(p.editorFps,p.editorMs)
    draw.textBox(t('about.sample',{value=sample}),'bodySemi',12,x,y+287,left,23,'start','center',false,c.text2)
  end
  if widgets.button('##guideTests',t('about.tests'),x,y+321,left,33,'dark',false,12) then
    st.screens.settings.open(app,'autotest')
  end
  local by=math.min(y+h-188,y+384)
  draw.textBox(t('about.report'),'body',12,x,by,left,43,'start','center',true,c.text2)
  local bw=(left-8)/2
  if widgets.button('##logShow',t('about.log.show'),x,by+48,bw,32,'dark',not st.settings.dir,11) then
    log.flush()
    local file=paths.join(st.settings.dir,log.FILES[1])
    u.msg=nil
    if not file or not platform.showInExplorer(file) then u.msg='about.log.failed' end
  end
  if widgets.button('##logCopy',t('about.log.copy'),x+bw+8,by+48,bw,32,'dark',false,11) then
    u.msg=platform.setClipboard(log.export()) and 'about.log.copied' or 'about.log.failed'
  end
  if widgets.button('##copyMetrics',t('about.metrics'),x,by+88,left,32,'dark',false,12) then
    u.msg=platform.setClipboard(M.report(st,u.patch)) and 'about.copied' or 'about.log.failed'
  end
  if u.msg then
    draw.textBox(t(u.msg),'body',11,x,by+123,left,23,'start','center',true,
      u.msg=='about.log.failed' and c.warnText or c.ok)
  end
  draw.textBox('Barlow  ·  JetBrains Mono  /  OFL','mono',10,x,y+h-35,left,20,'start','center',false,c.text3)
  draw.textBox(t('about.guide'),'title',21,rx,y+12,right,36,'start','center',false,c.text)
  local row=math.min(139,math.floor((h-126)/4))
  for i=1,4 do
    local top=y+60+(i-1)*row
    draw.rect(rx,top,right,1,c.line)
    widgets.plate('0'..i,rx,top+14,i==1,34,25)
    local key='about.step'..i
    draw.textBox(t(key),'bodySemi',15,rx+48,top+12,right-48,26,'start','center',false,c.text)
    draw.textBox(t(key..'.body'),'body',13,rx+48,top+42,right-48,row-46,'start','start',true,c.text2)
  end
  if widgets.button('##guideBack',t('about.start'),rx,y+h-54,right,36,'gold',false,13) then
    app.go(st.session.current and 'diagnostic' or 'import')
  end
end
return M
