local zones=require('src/core/brake_zones')
local draw=require('src/ui/draw')
local c=require('src/ui/theme').c
local widgets=require('src/ui/widgets')
local settings=require('src/core/settings')
local workspace=require('src/core/workspace')
local t=require('src/i18n/init').t
local M={}
function M.activate(u)
  u.panel,u.stroke,u.drsCreate,u.drsDraft,u.drsDrag,u.msg='corner',nil,nil,nil,nil,nil
  u.layers.line,u.layers.brake,u.layers.marks=true,true,true
end

local function get(d)
  if not d.zones then d.zones=zones.index(d.line) end
  return d.zones
end

local function msg(u,key)
  u.msg=key and {key=key} or nil
end

local function commit(ws,d,u,z,p,peak)
  if ws.readOnly or d.version~=ws.version or d.line.doc~=ws.bundle.fast then return end
  local b=ws.bundle
  local doc=zones.write(d.line,z,p,peak)
  local key=not p and 'brake.remove' or (z and 'brake.edit' or 'brake.add')
  if workspace.commit(ws,{key=key},{fast=doc,pit=b.pit,hints=b.hints,drs=b.drs}) then
    u.brakeAt=p and p.a or nil
    msg(u,nil)
  end
end

function M.paint(d,u,L,active)
  local line=d.line
  local idx=get(d)
  local selected=active and idx.owner[u.brakeAt]
  local stroke=active and u.stroke
  local draft=stroke and stroke.kind=='brake' and stroke.version==d.version and stroke.plan
  local function mark(i,label,chosen)
    local x,_,z=line:pos(i)
    L.markers[#L.markers+1]={x=x,z=z,num=label,color=label=='B' and c.brake or c.ok,selected=chosen,id=false,brake=true}
  end
  for _,z in ipairs(idx.list) do
    if not draft or draft.old~=z then
      mark(z.a,'B',z==selected)
    end
  end
  local p=draft or selected
  if p then
    if draft then mark(p.a,'B',true) end
    if p.b~=p.a then mark(p.b,'E',false) end
    if draft or u.layers.brake then
      L.ranges[#L.ranges+1]={sFrom=line.s[p.a],sTo=line.s[(p.b+1)%line.n],exact=true,color=c.accent,width=4}
    end
  end
end

local function hit(u,d,ptr)
  local idx,line=get(d),d.line
  local best,handle,dist=nil,nil,15^2
  local function try(z,key)
    local x,_,w=line:pos(z[key])
    local a,b=u.view:toScreen(x,w)
    local v=(a-ptr.x)^2+(b-ptr.y)^2
    if v<=dist then best,handle,dist=z,key,v end
  end
  local sel=idx.owner[u.brakeAt]
  if sel then try(sel,'b') end
  for _,z in ipairs(idx.list) do try(z,'a') end
  return best,handle
end

local function project(u,line,ptr)
  if not ptr.x or not u.view:contains(ptr.x,ptr.y) then return end
  local p=line:project(ptr.wx,ptr.wz)
  if p and p.dist*u.view.k<=14 and p.dist<=18 then return zones.nearest(line,p.s) end
end

function M.pointer(ws,d,u,ptr,store)
  local idx,line=get(d),d.line
  if not ptr.x then u.stroke,u.deleteB=nil,nil;return end
  if line.total<=0 or line.n<3 then return end
  local st=u.stroke
  if st and (st.version~=ws.version or st.kind~='brake') then u.stroke=nil; st=nil end
  if ptr.rightPressed then
    u.stroke=nil
    local z=hit(u,d,ptr)
    u.deleteB=z and {zone=z,version=ws.version,x=ptr.x,y=ptr.y} or nil
    return
  end
  local del=u.deleteB
  if del then
    if not ptr.x or not ptr.hovered or ptr.rightDragged or del.version~=ws.version
      or (ptr.x-del.x)^2+(ptr.y-del.y)^2>16 then u.deleteB=nil
    elseif ptr.rightReleased then
      u.deleteB=nil
      if hit(u,d,ptr)==del.zone then commit(ws,d,u,del.zone,nil) end
    elseif not ptr.rightDown then u.deleteB=nil end
    return
  end
  if ptr.pressed then
    msg(u,nil)
    local z,key=hit(u,d,ptr)
    local i=not z and project(u,line,ptr)
    if i then z=idx.owner[i] end
    if not z and not i then u.brakeAt=nil; return end
    u.brakeAt=z and z.a or nil
    st={kind='brake',version=ws.version,z=z,key=key or (z and 'move' or 'create'),i=i}
    if z and ptr.ctrl then st.key='move';st.i=i or z[key] end
    if not z then
      st.plan,st.err=zones.create(line,idx,i,settings.get(store,'brakeCat'),d.ctx.calib)
    end
    u.stroke=st
  elseif st and (ptr.dragging or ptr.released) then
    if ptr.dragging then st.dragged=true end
    if st.dragged then
      local i=project(u,line,ptr)
      st.plan,st.err=nil,'brake.invalid'
      if i then
        local z=st.z
        local a,b=st.i,i
        if st.key=='move' then
          a=z.a+i-st.i
          if line.closed then a=a%line.n else a=math.max(0,math.min(a,line.n-z.count)) end
          b=(a+z.count-1)%line.n
        elseif st.key=='a' then a,b=i,z.b
        elseif st.key=='b' then a=z.a end
        st.plan,st.err=zones.plan(line,idx,z,a,b)
      end
    end
    msg(u,st.err)
    if ptr.released then
      if ptr.hovered and st.plan and (not st.z or st.plan.a~=st.z.a or st.plan.b~=st.z.b) then
        commit(ws,d,u,st.z,st.plan)
      end
      u.stroke=nil
    end
  elseif st and not ptr.down then u.stroke=nil end
end

function M.panel(ws,d,u,store,x,y,w)
  local idx,line=get(d),d.line
  local z=idx.owner[u.brakeAt]
  local function note(s,h,color)
    draw.textBox(s,'body',13,x,y,w,h,'start','start',true,color or c.text2)
    y=y+h+6
  end
  note(t('brake.title',{n=#idx.list}),24,c.text)
  note(t('brake.help'),86)
  if u.msg then note(t(u.msg.key),44,c.warnText) end
  if not z or d.version~=ws.version then return end
  local step=settings.get(store,'brakeStep')
  local function row(label,value,key)
    local ro=ws.readOnly or u.stroke~=nil
    draw.textBox(label..'  '..value,'mono',11,x+39,y,w-78,30,'center','center',false,c.text)
    for _,dir in ipairs({-1,1}) do
      if widgets.button('##bz'..key..dir,dir<0 and '−' or '+',dir<0 and x or x+w-36,y,36,30,'dark',ro,15) then
        local a,b,peak=z.a,z.b,nil
        if key=='peak' then peak=math.min(1,math.max(0.1,z.peak+dir*0.05))
        else
          local j=zones.nearest(line,line.s[z[key]]+dir*step)
          if j==z[key] then
            j=line.closed and (j+dir)%line.n or math.max(0,math.min(j+dir,line.n-1))
          end
          if key=='a' then a=j else b=j end
        end
        local p,err=zones.plan(line,idx,z,a,b)
        if p then commit(ws,d,u,z,p,peak) else msg(u,err) end
      end
    end
    y=y+36
  end
  row('B',('%.1f m'):format(line.s[z.a]),'a')
  row('E',('%.1f m'):format(line.s[z.b]),'b')
  row(t('brake.peak'),('%.0f %%'):format(z.peak*100),'peak')
  note(t('brake.length',{m=math.floor(line:forward(line.s[z.a],line.s[z.b])+0.5)}),22,c.text)
  if widgets.button('##removeB',t('brake.remove'),x,y,w,34,'amber',ws.readOnly,13) then commit(ws,d,u,z,nil) end
  y=y+46
  note(t('brake.pedals'),82)
end
return M
