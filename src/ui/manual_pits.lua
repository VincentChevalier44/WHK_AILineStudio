local calc=require('src/core/garage_capacity')
local grid=require('src/core/start_grid')
local workspace=require('src/core/workspace')
local draw=require('src/ui/draw')
local widgets=require('src/ui/widgets')
local t=require('src/i18n/init').t
local c=require('src/ui/theme').c
local selection=require('src/ui/car_selection')
local M={}
local copy = require('src/core/shallow_copy')
function M.save(ws,a,list,select,accept)
  if ws.readOnly or not list then return end
  if ws.bundle.objects and ws.bundle.objects.manual and #list~=#ws.bundle.objects.manual then selection.clear(a) end
  local b=copy(ws.bundle)
  local o=copy(b.objects)
  b.objects=o
  o.manual,o.add,o.rot,o.extraYaw,o.acceptClearance=list,nil,nil,nil,accept
  if not grid.validObjects(o) then a.err='garage.stale';return end
  if workspace.commit(ws,{key='move.manual'},b) then
    a.car=math.max(1,math.min(#list,select or 1))
    a.deg,a.placePit,a.pitDrag,a.err,a.pitCount=nil,nil,nil,nil,nil
  end
end
function M.shift(ws,a,plan,dx,dz,all)
  if not plan or dx*dx+dz*dz<0.000001 then return end
  local list=calc.snapshot(plan)
  for i,q in ipairs(list) do
    if (all and not q.sc) or (not all and selection.has(a,i,a.car)) then q.x,q.z=q.x+dx,q.z+dz end
  end
  M.save(ws,a,list,a.car)
end
function M.count(a,id,num,x,y,w,locked,other)
  if a[id..'From']~=num then a[id..'From']=num;a[id]=nil end
  local n=a[id] or num
  local bw=math.floor((w-43)/4)
  for i,step in ipairs({-5,-1,1,5}) do
    local xx=x+(i-1)*bw+(i>2 and 43 or 0)
    if widgets.button('##'..id..i,(step>0 and '+' or '')..step,xx,y,bw-2,24,'dark',locked
      or (step<0 and n<=1) or (step>0 and n>=256),11) then
      n=math.min(256,math.max(1,n+step))
    end
  end
  draw.textBox(tostring(n),'monoSemi',13,x+2*bw,y,43,24,'center','center',false,c.accentText)
  local match=other and other>0 and other<=256 and other~=num
  local width=match and math.floor(w*0.56) or w
  local function apply(target)
    a[id]=nil
    return target
  end
  if widgets.button('##set'..id,t('move.set',{n=n}),x,y+28,width,26,'gold',locked or n==num or n==0,11) then
    return apply(n)
  end
  if match and widgets.button('##match'..id,'= '..other,x+width+3,y+28,w-width-3,26,'dark',locked,11) then
    return apply(other)
  end
  a[id]=n
end
M.resizeGrid=grid.resizeGrid
local function paired(list,spacing,side)
  local race={}
  for _,p in ipairs(list) do if not p.sc then race[#race+1]=p end end
  local initial=#list
  for i=1,#race do
    local p=race[i]
    local q=copy(p)
    local yaw=math.rad(p.yaw)
    local dx,dz=-math.sin(yaw)*spacing,math.cos(yaw)*spacing
    local off=(side-1)*0.5
    p.x,p.z=p.x+off*dx,p.z+off*dz
    q.x,q.z=p.x+dx,p.z+dz
    list[initial+i]=q
  end
end
local function resize(list,target,spacing,side)
  while #list>target do table.remove(list,list[#list].sc and #list-1 or #list) end
  while #list<target do
    local n=#list
    if n==0 then return end
    for i=1,math.min(n,target-n) do
      local p=list[i]
      if p.sc and n>1 then p=list[i%n+1] end
      local angle=math.rad(p.yaw)
      local dx,dz=-math.sin(angle)*spacing,math.cos(angle)*spacing
      local q=copy(p)
      q.sc=nil
      local found=false
      for k=1,256 do
        for _,sign in ipairs({side==-1 and -1 or 1,side==-1 and 1 or -1}) do
          q.x,q.z=p.x+k*dx*sign,p.z+k*dz*sign
          found=true
          for _,a in ipairs(list) do
            if (a.x-q.x)^2+(a.z-q.z)^2<(spacing-0.01)^2 then found=false;break end
          end
          if found then break end
        end
        if found then break end
      end
      if not found then return end
      list[#list+1]=q
    end
  end
  return list
end
function M.panel(a,ws,plan,locked,x,y,w,starts)
  local list=calc.snapshot(plan)
  local n=#list
  local sc=calc.safetyIndex(list)
  local double=n*2-(sc and 1 or 0)
  local function line(s,col,h)
    draw.textBox(s,'body',11.5,x,y,w,h,'start','center',true,col)
    y=y+h+3
  end
  local function button(id,s,style,disabled)
    local click=widgets.button('##mp'..id,s,x,y,w,26,style,locked or disabled,11)
    y=y+30
    return click
  end
  line(sc and t('sc.total',{n=n-1}) or t('move.actual',{n=n,m=math.min(starts,n)}),c.accentText,23)
  local target=M.count(a,'pitCount',n-(sc and 1 or 0),x,y,w,locked or n==0,starts)
  if target and sc then target=math.min(256,target+1) end
  y=y+59
  a.spacing=a.spacing or 3.2
  a.pairSide=a.pairSide or 0
  if target then
    local out=resize(list,target,a.spacing,a.pairSide)
    if out then M.save(ws,a,out,target);a.fit=nil else a.err='garage.stale' end
    return y
  end
  if button('add',t(a.placePit and 'common.cancel' or 'move.add'),'dark',n>=256) then
    a.placePit=not a.placePit;a.moving=true;a.pitDrag=nil;a.err=nil
  end
  if button('remove',t('move.remove',{n=(a.car or 1)-1}),'red',n<=1 or (sc and (a.car or 1)==sc)) then
    table.remove(list,a.car or 1)
    M.save(ws,a,list,a.car)
    return y
  end
  line(t('move.interval')..('  %.2f m'):format(a.spacing),c.text,20)
  a.spacing=widgets.slider('##pitPitch',a.spacing,2.4,8,0.05,x,y,w,18,locked) or a.spacing
  y=y+23
  for i,s in ipairs({-1,0,1}) do
    if widgets.button('##pairSide'..i,t('move.side'..i),x+(i-1)*w/3,y,w/3-2,23,
      a.pairSide==s and 'gold' or 'dark',locked,11) then
      a.pairSide=s
    end
  end
  y=y+28
  if button('pair',t('move.pair',{n=double}),'green',double==n or double>256) then
    paired(list,a.spacing,a.pairSide)
    M.save(ws,a,list,a.car)
    return y
  end
  if plan.collision then
    line(t('studio.pitCollision',{a=plan.collision[1]-1,b=plan.collision[2]-1}),c.warnText,56)
  elseif plan.conflict then
    line(t(plan.unverified and not plan.noFloor and 'grid.unverified' or plan.noFloor and 'move.floor'
      or 'move.risk')..'  AC_PIT_'..(plan.conflict-1),c.warnText,38)
    if not plan.noFloor and ws.bundle.objects and ws.bundle.objects.manual then
      local on=ws.bundle.objects.acceptClearance
      if button('accept',t(on and 'move.accepted' or 'move.accept'),on and 'amber' or 'dark') then
        M.save(ws,a,list,a.car,not on)
      end
    end
  else
    line(t(a.placePit and 'move.click' or 'move.help'),c.text2,45)
  end
  return y
end
function M.place(a,ws,plan,ptr,locked,d)
  if locked or not plan or not ptr.pressed or ptr.doubleClicked or not ptr.wx then return end
  local list=calc.snapshot(plan)
  if #list>=256 then return end
  local ref=list[a.car or 1]
  local lane=d.pit or d.line
  local pr=lane:project(ptr.wx,ptr.wz)
  local _,y=lane:pointAt(pr.s)
  y=y+0.1
  local tx,tz=lane:tangent(pr.i)
  local q=ref and copy(ref) or {base=0,y=y,yaw=math.deg(math.atan2(tz,tx))%360}
  q.sc=nil
  q.x,q.z=ptr.wx,ptr.wz
  list[#list+1]=q
  M.save(ws,a,list,#list)
end
return M
