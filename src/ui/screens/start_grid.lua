local grid=require('src/core/start_grid')
local workspace=require('src/core/workspace')
local jobs=require('src/core/jobs')
local draw=require('src/ui/draw')
local widgets=require('src/ui/widgets')
local map=require('src/ui/map2d')
local c=require('src/ui/theme').c
local t=require('src/i18n/init').t
local selection=require('src/ui/car_selection')
local M={}
local copy = require('src/core/shallow_copy')
function M.draw(app,ws,d,u,x,y,w,h,l,r,gap)
  local rs=d.ctx.realEdges
  local re=rs and rs.state=='ready' and rs.result
  local a=u.grid
  if not a or a.ws~=ws then
    a={ws=ws,view=require('src/core/view2d').new(),sel=1}
    u.grid=a
  end
  draw.rect(x,y,l,h,c.bgPanel)
  draw.rect(x+w-r,y,r,h,c.bgPanel)
  local px,ww=x+14,l-28
  local cy,panelOnly=require('src/ui/aux_layers').header(app,a,'grid',px,y+14,ww)
  local function note(key,height,col,params)
    draw.textBox(t(key,params),'body',12,px,cy,ww,height,'start','start',true,col or c.text2)
    cy=cy+height+6
  end
  local objects=require('src/ui/grid_objects')

  if not panelOnly or u.openGarage then
    if u.openGarage then u.leftPage='tools';panelOnly=false end
    cy=objects.tabs(u,a,px,cy,ww)
  end
  a.tab=a.tab or 'places'
  if re and re.anchors and not re.partial and (not a.source or a.source.partial and a.cachedModel~=re) then
    a.cachedModel=re
    a.source=grid.scan(ws.layout,d.line,re,ws.game,true)
  end
  if not a.source then
    if not a.job and (not rs or rs.state~='loading') then
      local job=jobs.start('scanStartGrid',function() return grid.scan(ws.layout,d.line,re,ws.game) end)
      a.job=job
      job.onDone=function(j)
        a.job=nil
        a.source=j.ok and j.result or grid.scan(ws.layout,d.line,{anchors={}},ws.game,true)
        if not j.ok then a.source.partial=true end
      end
      app.run(job)
    end
    if not panelOnly then note('maj.working',46) end
    return
  end
  local slots=ws.bundle.starts or a.source.slots
  local cap,pending=require('src/ui/garage_plan').ensure(app,d,ws,a.source)
  local locked=ws.readOnly or (a.tab=='garage' and pending~=nil)
  if a.lastCount~=#slots then selection.clear(a);a.lastCount=#slots end
  if cap and a.pitTotal~=#cap.row then selection.clear(a);a.pitTotal=#cap.row end
  local v=a.view
  require('src/ui/map_tools').frame(v,a.tab=='garage' and d.pit or d.line,x+l+gap,y+8,w-l-r-gap*2,h-16,'grid')
  local function fit()
    if #slots==0 then
      local sx,_,sz=d.line:pos(0)
      v.cx,v.cz,v.k=sx,sz,5
      return
    end
    local b={math.huge,math.huge,-math.huge,-math.huge}
    for _,p in ipairs(slots) do
      b[1],b[2]=math.min(b[1],p.x-4),math.min(b[2],p.z-4)
      b[3],b[4]=math.max(b[3],p.x+4),math.max(b[4],p.z+4)
    end
    v:fit(b,24)
  end
  local L={fast=d.line,edges=true,markers={},polylines={}}
  require('src/ui/aux_layers').apply(app,ws,d,a,'grid',L)
  if a.tab~='places' then
    local statusShown=false
    if not panelOnly then
      if a.tab=='garage' and cap and not cap.failed and #cap.row>0 then
        require('src/ui/pit_rotation').controls(a,ws,cap,locked,px,cy,ww)
        cy=math.max(cy+350,y+h-48)
      else
        note('grid.title',32,c.accentText,{n=#slots})
        note('grid.copy',84)
      end
      if a.tab~='garage' or cy+44<=y+h then
        statusShown=true
        if a.err then note(a.err,44,c.warnText,a.errArgs)
        else note(a.source.partial and 'grid.partial' or 'studio.pick',44,c.text2) end
      end
    end
    objects.panel(app,ws,d,a,L,slots,re,cap,pending,locked,x+w-r+15,y+14,r-30)
    if a.tab=='garage' and not statusShown and (a.err or a.source.partial) then
      draw.rect(v.x+6,v.y+v.h-54,v.w-12,48,c.bgPanel)
      draw.textBox(t(a.err or 'grid.partial'),'body',11,v.x+12,v.y+v.h-52,v.w-24,44,'start','center',true,c.warnText)
    end
    return
  end
  if not a.fit then fit();a.fit=true end
  a.sel=math.max(1,math.min(#slots,a.sel))
  local function change(list,sel)
    if locked or not grid.valid(list) then a.err='grid.unsafe';return end
    if #list>=#slots then
      local i,j=grid.conflict(list,slots)
      if i then a.err='studio.gridCollision';a.errArgs={a=i,b=j};return end
    end
    a.errArgs=nil
    local b=copy(ws.bundle)
    b.starts=list
    if cap and b.objects and (b.objects.add or 0)>0 and #list<#cap.row+b.objects.add then
      b.objects=copy(b.objects)
      b.objects.manual=require('src/core/garage_capacity').snapshot(cap,b.objects.add)
      if not b.objects.manual then a.err='garage.stale';return end
      b.objects.add,b.objects.rot,b.objects.extraYaw=nil,nil,nil
    end
    if workspace.commit(ws,{key='grid.command'},b) then
      slots,a.sel,a.add,a.drag,a.err=list,sel,nil,nil,nil
    end
  end
  local function translate(dx,dz,focus)
    local list=copy(slots)
    for i,q in ipairs(slots) do
      if a.yawAll or selection.has(a,i,focus) then
        local moved,err=grid.place(d.line,re,q.x+dx,q.z+dz,q)
        if not moved then a.err=err;return end
        moved.paint=q.paint
        list[i]=moved
      end
    end
    change(list,focus)
  end
  local function update(key,value)
    local list=copy(slots)
    local p=copy(list[a.sel])
    p[key]=value
    if key=='yaw' then p.matrix=nil end
    if key~='paint' then p.paint=true end
    list[a.sel]=p;change(list,a.sel)
  end
  if not panelOnly then
    note('grid.title',24,c.accentText,{n=#slots})
    local manual=require('src/ui/manual_pits')
    local target=manual.count(a,'gridCount',#slots,px,cy,ww,locked,cap and (#cap.row+(cap.add
      or 0)-(require('src/core/garage_capacity').safetyIndex(cap.row) and 1 or 0)) or #(d.ctx.game.pits or {}))
    cy=cy+62
    if target then
      local list,err=manual.resizeGrid(slots,target,d.line,re)
      if list then change(list,#list);fit() else a.err=err end
    end
    if widgets.button('##startAdd',t(a.add and 'common.cancel' or 'grid.add'),
      px,cy,ww,30,'gold',locked or #slots>=256,12) then
      a.add=not a.add;a.err=nil
    end
    cy=cy+36
    if widgets.button('##startFit',t('grid.fit'),px,cy,ww,28,'dark',false,12) then fit() end
    cy=cy+38
    note(a.add and 'grid.place' or 'studio.pick',52)
    if #slots>0 then
      local angle=v.rot or 0
      local co,si=math.cos(angle),math.sin(angle)
      for i,k in ipairs({{0,-1,'↑'},{-1,0,'←'},{1,0,'→'},{0,1,'↓'}}) do
        if widgets.button('##gridNudge'..i,k[3],px+(i-1)*ww/4,cy,ww/4-2,24,'dark',locked,14) then
          translate(0.1*(k[1]*co+k[2]*si),0.1*(k[2]*co-k[1]*si),a.sel)
        end
      end
      cy=cy+28
    end
    if y+h-cy>245 then note('grid.copy',62,c.text2b) end
    if a.err then note(a.err,74,c.warnText,a.errArgs)
    elseif a.source.partial then note('grid.partial',62,c.warnText) end
    local boxes=d.ctx.game.pits and #d.ctx.game.pits or tonumber(d.ctx.game.pitboxesDeclared)
    if boxes and cap and require('src/core/garage_capacity').safetyIndex(cap.row) then boxes=boxes-1 end
    if boxes and #slots>boxes then note('grid.boxes',74,c.warnText,{n=boxes}) end
  end
  if a.drag and (a.drag.version~=ws.version or locked) then a.drag=nil end
  objects.paint(a,ws,L)
  for i,q in ipairs(slots) do
    local p=q
    if a.drag and a.drag.p and (a.yawAll or selection.has(a,i,a.drag.i)) then
      local origin=slots[a.drag.i]
      p=copy(q);p.x,p.z=q.x+a.drag.p.x-origin.x,q.z+a.drag.p.z-origin.z
    end
    local col=(a.yawAll or selection.has(a,i,a.sel)) and c.accent or c.text
    L.polylines[#L.polylines+1]={pts=grid.corners(p),width=p.paint and 3.5 or 1.5,color=col}
    L.polylines[#L.polylines+1]={pts={p,grid.point(p,p.length/2,0)},width=1.5,color=col}
    L.markers[#L.markers+1]={x=p.x,z=p.z,num=i,selected=a.yawAll or selection.has(a,i,a.sel),color=col,id=i}
  end
  map.draw(v,L)
  local ptr=map.pointer('##startMap',v,fit)
  if not locked and not a.add and not ptr.doubleClicked and (ptr.pressed or a.box) then
    local hit,best=nil,18^2
    for i,p in ipairs(slots) do
      local dist=((p.x-ptr.wx)^2+(p.z-ptr.wz)^2)*v.k^2
      if dist<best then best,hit=dist,i end
    end
    if selection.pick(a,ptr,hit,#slots,function(i) return slots[i] end,'sel','yawAll') then
      ptr.pressed=false
      a.drag=nil
    end
  end
  if ptr.pressed and not ptr.doubleClicked then
    if a.add and not locked then
      local p,err=grid.place(d.line,re,ptr.wx,ptr.wz,nil,slots[#slots])
      if p then local list=copy(slots);list[#list+1]=p;change(list,#list) else a.err=err end
    else
      local best=18^2
      for i,p in ipairs(slots) do
        local dist=((p.x-ptr.wx)^2+(p.z-ptr.wz)^2)*v.k^2
        if dist<best then
          best,a.sel=dist,i
          if not locked then a.drag={version=ws.version,i=i,dx=p.x-ptr.wx,dz=p.z-ptr.wz} end
        end
      end
    end
  elseif a.drag then
    local drag=a.drag
    if ptr.dragging and ptr.hovered and ptr.wx then
      drag.p,a.err=grid.place(d.line,re,ptr.wx+drag.dx,ptr.wz+drag.dz,slots[drag.i])
    end
    if ptr.released then
      if ptr.hovered and drag.p then
        local origin=slots[drag.i]
        translate(drag.p.x-origin.x,drag.p.z-origin.z,drag.i)
      end
      a.drag=nil
    elseif not ptr.down then a.drag=nil end
  end
  px,ww,cy=x+w-r+15,r-30,y+14
  if #slots==0 then note('grid.empty',70);return end
  for k,step in ipairs({-1,1}) do
    if widgets.button('##startSel'..k,step<0 and '‹' or '›',px+(ww-34)*(k-1),cy,34,30,'dark',false,16) then
      selection.clear(a);a.sel=(a.sel-1+step)%#slots+1
      local p=slots[a.sel]
      v.cx,v.cz,v.k=p.x,p.z,math.max(12,v.k)
      a.drag,a.add=nil,nil
    end
  end
  draw.textBox('P'..a.sel..'  ·  AC_START_'..(a.sel-1),'monoSemi',13,px+36,cy,
    ww-72,30,'center','center',false,c.accentText)
  cy=cy+42
  local p=slots[a.sel]
  draw.textBox(('X %.2f   Y %.2f   Z %.2f'):format(p.x,p.y,p.z),'mono',11,px,cy,ww,22,'start','center',false,c.text2)
  cy=cy+34
  local function adjust(key,step,lo,hi)
    local value=p[key]
    local label=key=='yaw' and ('%.1f°'):format(math.deg(value)%360) or ('%.1f m'):format(value)
    draw.textBox(t('grid.'..key)..'   '..label,'body',12,px,cy,ww-84,28,'start','center',false,c.text)
    for k,sign in ipairs({-1,1}) do
      local nextV=value+sign*step
      if widgets.button('##start'..key..k,sign<0 and '−' or '+',px+ww-78+(k-1)*40,cy,
        37,28,'dark',locked or nextV<lo or nextV>hi,14) then
        update(key,nextV)
      end
    end
    cy=cy+36
  end
  if widgets.toggle('##yawAll',a.yawAll==true,px+ww-36,cy,locked) then a.yawAll=not a.yawAll end
  draw.textBox(('%.1f°    '):format(math.deg(p.yaw)%360)..t('studio.scope',{n=a.yawAll and #slots
    or selection.count(a)}),'body',12,px,cy,ww-40,22,'start','center',false,c.text)
  cy=cy+26
  for i,angle in ipairs({-90,-45,-1,1,45,90}) do
    if widgets.button('##rotateGrid'..i,(angle>0 and '+' or '')..angle..'°',
      px+(i-1)*ww/6,cy,ww/6-2,26,'dark',locked,11) then
      local list=copy(slots)
      for j,q in ipairs(slots) do
        if a.yawAll or selection.has(a,j,a.sel) then
          local point=copy(q);point.yaw=(q.yaw+math.rad(angle))%(2*math.pi);point.matrix=nil;list[j]=point
        end
      end
      change(list,a.sel)
    end
  end
  cy=cy+31
  if widgets.button('##alignGrid',t('grid.align'),px,cy,ww,25,'dark',locked,11) then
    local list={}
    for j,q in ipairs(slots) do
      local point=copy(q);point.yaw=p.yaw;point.sign=p.sign;point.matrix=nil;list[j]=point
    end
    change(list,a.sel)
  end
  cy=cy+30
  adjust('width',0.1,1.6,5)
  adjust('length',0.1,2,10)
  cy=cy+5
  if widgets.toggle('##startPaint',p.paint,px,cy,locked) then update('paint',not p.paint) end
  draw.textBox(t('grid.paint'),'body',12,px+43,cy,ww-43,20,'start','center',false,c.text)
  cy=cy+30
  if h>590 then note('grid.paintHelp',50) end
  if widgets.button('##startRemove',t('grid.remove'),px,cy,ww,30,'red',locked or #slots<2,12) then
    local list=copy(slots)
    table.remove(list,a.sel)
    change(list,math.min(a.sel,#list))
  end
  cy=cy+40
  if widgets.button('##startSave',t('studio.review'),px,cy,ww,32,'gold',not (ws.bundle.starts
    or ws.bundle.objects) or locked,12) then
    app.go('verify')
  end
end
return M
