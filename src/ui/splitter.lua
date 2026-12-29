local draw=require('src/ui/draw')
local settings=require('src/core/settings')
local c=require('src/ui/theme').c
local t=require('src/i18n/init').t
local M={}
local function clamp(v,lo,hi) return math.max(lo,math.min(hi,v)) end
function M.handle(u,store,id,hx,hy,hw,hh,axis,value,low,high)
    local _,hovered=draw.hit('##resize'..id,hx,hy,hw,hh)
    local active=not draw.inert and ui.itemActive() and ui.mouseDown(ui.MouseButton.Left)
    local vertical=axis=='x'
    local cx,cy=hx+hw/2,hy+hh/2
    local hot=active or hovered
    draw.rect(hx,hy,hw,hh,c.bgWindow)
    draw.rect(cx-(vertical and 1 or 27),cy-(vertical and 27 or 1),vertical and 2 or 54,vertical and 54 or 2,c.line2)
    draw.rect(cx-(vertical and 5 or 20),cy-(vertical and 20 or 5),vertical and 10 or 40,
      vertical and 40 or 10,hot and c.accent or c.bgButton,4)
    for n=-1,1 do
      draw.circle(cx+(vertical and 0 or n*8),cy+(vertical and n*8 or 0),1.7,hot and c.onAccent or c.accentText)
    end
    if hovered and ui.setTooltip then ui.setTooltip(t('editor.resize')) end
    if active then
      local mx,my=draw.mouse()
      local pos=vertical and mx or my
      if pos then
        local r=u.dragSplit
        if not r or r.id~=id then r={id=id,pos=pos,value=value};u.dragSplit=r end
        local v=math.floor(clamp(r.value+(pos-r.pos)*((id=='editorLeftW'
          or id=='diagnosticLeftW') and 1 or -1),low,high)+0.5)
        if v~=settings.get(store,id) then settings.set(store,id,v) end
      end
    elseif u.dragSplit and u.dragSplit.id==id then u.dragSplit=nil end
    if hovered and ui.mouseClicked and ui.mouseClicked(ui.MouseButton.Right) then
      settings.set(store,id,settings.SCHEMA[id][2])
    end
  end
return M
