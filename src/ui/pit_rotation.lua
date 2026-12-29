local calc=require('src/core/garage_capacity')
local draw=require('src/ui/draw')
local widgets=require('src/ui/widgets')
local c=require('src/ui/theme').c
local t=require('src/i18n/init').t
local manual=require('src/ui/manual_pits')
local selection=require('src/ui/car_selection')
local M={}
local function selectPit(a,i)
  a.car,a.deg,a.previewYaw=i,nil,nil
end
local function pos(plan,i)
  return plan.row[i] or plan.slots[i-#plan.row]
end
function M.controls(a,ws,plan,locked,x,y,w)
  if not plan or plan.failed or #plan.row==0 then return end
  local n=#plan.row
  local total=n+math.min(#plan.slots,plan.add or 0)
  if a.carVersion~=ws.version then a.deg=nil;a.previewYaw=nil;a.pitDrag=nil;a.carVersion=ws.version end
  local sc=calc.safetyIndex(plan.row)
  if a.safety and sc and not a.scSwap then
    if a.car~=sc then selectPit(a,sc) end
    a.moveAll=false
  end
  if a.safety and (not sc or a.scPlace or a.scSwap) then
    draw.textBox(t(a.scPlace and 'sc.click' or 'sc.pick'),'body',12,x,y,w,70,'start','start',true,c.text2)
    return
  end
  a.car=math.min(total,math.max(1,a.car or 1))
  local function line(s,h,col)
    draw.textBox(s,'body',11.5,x,y,w,h,'start','center',true,col or c.text2)
    y=y+h+4
  end
  for j,key in ipairs({'rotate','shift'}) do
    if widgets.button('##pitMode'..j,t('move.'..key),x+(j-1)*w/2,y,w/2-2,25,
      (j==2)==(a.moving==true) and 'gold' or 'dark',false,11) then
      a.moving=j==2;a.deg=nil;a.pitDrag=nil;a.placePit=nil
    end
  end
  y=y+30
  for j,dir in ipairs({-1,1}) do
    if widgets.button('##choosePit'..j,dir<0 and '‹' or '›',x+(j-1)*(w-30),y,30,26,'dark',a.safety,15) then
      selection.clear(a);selectPit(a,(a.car-1+dir)%total+1)
      local p=pos(plan,a.car)
      a.view.cx,a.view.cz,a.view.k=p.x,p.z,math.max(a.view.k,12)
    end
  end
  draw.textBox((sc==a.car and 'SC · ' or '')..'AC_PIT_'..(a.car-1),'mono',12,
    x+31,y,w-62,26,'center','center',false,c.text)
  y=y+29
  local p=pos(plan,a.car)
  if not p or not p.matrix then return end
  local angle=calc.angle(p)
  a.deg=a.deg or angle
  line(('%.1f°    X %.1f   Z %.1f'):format(a.deg,p.x,p.z),21,c.text)
  if sc==a.car then a.moveAll=false end
  if a.moving then
    for j,key in ipairs({'one','all'}) do
      if widgets.button('##moveWho'..j,j==1 and selection.count(a)>1 and t('studio.selected',
        {n=selection.count(a)}) or t('move.'..key),x+(j-1)*w/2,y,w/2-2,24,(j==2)==(a.moveAll==true)
          and 'gold' or 'dark',locked or (j==2 and sc==a.car),11) then
        a.moveAll=j==2;a.pitDrag=nil
      end
    end
    y=y+29
    a.moveStep=a.moveStep or 0.1
    line(t('move.step'),16,c.text2)
    for i,step in ipairs({0.01,0.1,0.5,1}) do
      if widgets.button('##stepPit'..i,({'1 cm','10 cm','50 cm','1 m'})[i],x+(i-1)*w/4,y,w/4-2,
        24,a.moveStep==step and 'gold' or 'dark',locked,10) then
        a.moveStep=step
      end
    end
    y=y+29
    local bw=math.min(w/3,58)
    for i,dir in ipairs({{0,-1,'↑'},{-1,0,'←'},{1,0,'→'},{0,1,'↓'}}) do
      local bx=x+w/2+(dir[1]-0.5)*bw
      if widgets.button('##movePit'..i,dir[3],bx,y+(1+dir[2])*26,bw-2,24,'dark',locked or a.placePit,16) then
        local rotation=a.view.rot or 0
        local co,si=math.cos(rotation),math.sin(rotation)
        manual.shift(ws,a,plan,a.moveStep*(dir[1]*co+dir[2]*si),a.moveStep*(dir[2]*co-dir[1]*si),a.moveAll)
        return
      end
    end
    y=y+81
    local g=a.pitDrag
    if g and g.dx then line(('ΔX %+.2f   ΔZ %+.2f m'):format(g.dx,g.dz),27,c.accentText)
    elseif plan.conflict then line(t('move.risk')..'  AC_PIT_'..(plan.conflict-1),46,c.warnText)
    else line(t(a.placePit and 'move.click' or 'move.drag'),48,c.text2) end
    return
  end
  local before=a.deg
  a.deg=widgets.slider('##pitDegrees',a.deg,0,360,0.5,x,y,w,20,locked) or angle
  y=y+25
  local bw=(w-9)/4
  for i,step in ipairs({-90,-1,1,90}) do
    if widgets.button('##pitDegree'..i,(step>0 and '+' or '')..step..'°',x+(i-1)*(bw+3),y,bw,25,'dark',locked,11) then
      a.deg=(a.deg+step)%360
    end
  end
  y=y+30
  if before~=a.deg then a.previewYaw=true end
  local function apply(all)
    local list=calc.snapshot(plan)
    if not list then a.err='garage.stale';return end
    for i,pit in ipairs(list) do
      if (all and not pit.sc) or (not all and selection.has(a,i,a.car)) then pit.yaw=a.deg%360 end
    end
    manual.save(ws,a,list,a.car)
  end
  if widgets.button('##pitApplyOne',selection.count(a)>1 and t('studio.applyN',{n=selection.count(a)})
    or t('garage.one'),x,y,w,27,'gold',locked,11) then
    apply(false)
    return
  end
  y=y+31
  if widgets.button('##pitApplyRow',t('garage.all'),x,y,w,27,'dark',locked or sc==a.car,11) then apply(true);return end
  y=y+32
  if plan.conflict then line(t('garage.conflict')..'  AC_PIT_'..(plan.conflict-1),55,c.warnText)
  else line(t('garage.rotateHelp'),64) end
end
function M.paint(a,plan,L)
  if not plan then return end
  for i=1,#plan.row+math.min(#plan.slots,plan.add or 0) do
    local p=pos(plan,i)
    if p.matrix then
      local active=selection.has(a,i,a.car) or (a.moving and a.moveAll and not p.sc)
      if active and a.previewYaw and a.deg and not a.moving then p=calc.rotate(p,a.deg) end
      local col=i==plan.conflict and c.brake or active and c.accent or i>#plan.row and c.realEdge or c.text
      local g=a.pitDrag
      local shifted=g and g.dx and ((g.all and not p.sc) or (not g.all and selection.has(a,i,g.i)))
      local x,z=p.x+(shifted and g.dx or 0),p.z+(shifted and g.dz or 0)
      if shifted then col=c.accent end
      if p.sc then
        if i~=plan.conflict then col=c.pit end
        L.markers=L.markers or {}
        L.markers[#L.markers+1]={x=x,z=z,num='SC',id='safety',color=col,selected=active}
      end
      L.dots[#L.dots+1]={x=x,z=z,color=col,r=active and 4 or 3}
      local function at(u,v)
        local m=p.matrix
        return {x=x+m[9]*u+m[1]*v,z=z+m[11]*u+m[3]*v}
      end
      local function stroke(pts)
        L.polylines[#L.polylines+1]={pts=pts,color=col,width=active and 3 or 1.5}
      end
      stroke({at(-2.45,-1.05),at(2.45,-1.05),at(2.45,1.05),at(-2.45,1.05),at(-2.45,-1.05)})
      stroke({at(-1.5,0),at(2,0),at(0.85,-0.72),at(2,0),at(0.85,0.72)})
    end
  end
end
function M.pick(a,plan,ptr,ws,locked)
  if not plan or locked or plan.failed or ptr.doubleClicked then a.pitDrag=nil;return end
  if a.box and not ptr.pressed then
    selection.pick(a,ptr,nil,#plan.row+math.min(#plan.slots,plan.add or 0),function(i) return pos(plan,
      i) end,'car','moveAll',calc.safetyIndex(plan.row))
    return
  end
  if ptr.pressed and ptr.wx then
    a.pitDrag=nil
    local best=math.max(13/a.view.k,1.1)^2
    local index
    for i=1,#plan.row+math.min(#plan.slots,plan.add or 0) do
      local p=pos(plan,i)
      local dx,dz=ptr.wx-p.x,ptr.wz-p.z
      local m=p.matrix
      local inside=math.abs(dx*m[9]+dz*m[11])<=2.45 and math.abs(dx*m[1]+dz*m[3])<=1.05
      local ds=dx*dx+dz*dz
      if inside or ds<best then best=ds;index=i end
      if inside then break end
    end
    local sc=calc.safetyIndex(plan.row)
    if not a.safety and selection.pick(a,ptr,index,#plan.row+math.min(#plan.slots,plan.add or 0),
      function(i) return pos(plan,i) end,'car','moveAll',sc) then
      return
    end
    if index then
      if a.safety and sc and not a.scSwap and index~=sc then return end
      if index==sc then a.moveAll=false end
      selectPit(a,index)
      if a.safety and (not sc or a.scSwap) then return end
      if a.moving then a.pitDrag={x=ptr.wx,z=ptr.wz,i=index,all=a.moveAll,version=ws.version} end
    end
  elseif a.pitDrag then
    local g=a.pitDrag
    if g.version~=ws.version or g.i~=a.car then a.pitDrag=nil;return end
    if ptr.dragging and ptr.hovered and ptr.wx then g.dx,g.dz=ptr.wx-g.x,ptr.wz-g.z end
    if ptr.released then
      a.pitDrag=nil
      if g.dx and ptr.hovered and ptr.wx then manual.shift(ws,a,plan,ptr.wx-g.x,ptr.wz-g.z,g.all) end
    elseif not ptr.down then a.pitDrag=nil end
  end
end
return M
