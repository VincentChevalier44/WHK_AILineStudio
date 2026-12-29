local settings=require('src/core/settings')
local widgets=require('src/ui/widgets')
local t=require('src/i18n/init').t
local M={}

-- One local set per editing view. The blank plan keeps its own reference switches.
local function state(app,p,key)
  local editor=require('src/ui/screens/editor')
  local store=app.state().settings
  local owner=app.state().ui.editor
  if owner.layerWorkspace~=app.state().ws then
    owner.layerWorkspace=app.state().ws
    owner.tabLayers={}
  end
  if not p.layers then p.layers=owner.tabLayers[key] end
  if not p.layers then
    p.layers={photo=settings.get(store,key..'Photo'),trees=false,
      surface=settings.get(store,key..'Surface'),line=true,edges=true,real=true,
      pit=true,brake=true,drs=true,marks=settings.get(store,'showBrakeMarkers'),
      ghost=settings.get(store,'showGhost')}
  end
  owner.tabLayers[key]=p.normalLayers or p.layers
  return editor
end

-- Keep the same navigation, spacing and active panel in every editor.
function M.header(app,p,key,x,y,w)
  local editor=require('src/ui/screens/editor')
  local owner=app.state().ui.editor
  if key~='course' then state(app,p,key) end
  local cy=editor.modeSwitch(app,x,y,w)+8
  local bw=(w-4)/2
  for i,name in ipairs({'layers','tools'}) do
    local active=(owner.leftPage or 'tools')==name
    if widgets.button('##rail'..name,t('editor.'..name),x+(i-1)*(bw+4),cy,bw,
      26,active and 'gold' or 'dark',false,12) then
      owner.leftPage=name
    end
  end
  cy=cy+35
  if owner.leftPage=='layers' then
    cy=editor.layerRows(app,p,key,x,cy,w)
    return cy,true
  end
  return cy,false
end

function M.tool(id,label,x,y,w,on,shortcut,disabled)
  local draw=require('src/ui/draw')
  local c=require('src/ui/theme').c
  local hit,hover=draw.hit('##railTool'..id,x,y,w,31)
  draw.rect(x,y,w,31,on and c.bgSelected or hover and c.bgHover or c.bgPanel)
  if on then draw.rect(x,y,3,31,c.accent) end
  draw.textBox(label,'cond',13,x+9,y,w-(shortcut and 34 or 12),31,'start','center',false,
    disabled and c.text3 or on and c.accentText or c.textButton)
  if shortcut then
    draw.frame(x+w-22,y+7,20,16,c.line2,1,2)
    draw.textBox(shortcut,'mono',10,x+w-22,y+7,20,16,'center','center',false,c.text2b)
  end
  return hit and not disabled
end

function M.apply(app,ws,d,p,key,L)
  state(app,p,key).applyLayers(app,ws,d,p,L)
end
return M
