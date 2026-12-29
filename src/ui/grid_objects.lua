local grid=require('src/core/start_grid')
local calc=require('src/core/garage_capacity')
local draw=require('src/ui/draw')
local widgets=require('src/ui/widgets')
local workspace=require('src/core/workspace')
local map=require('src/ui/map2d')
local c=require('src/ui/theme').c
local t=require('src/i18n/init').t
local M={}
local copy = require('src/core/shallow_copy')
local function reset(a)
  a.set,a.box,a.moveAll,a.yawAll=nil,nil,false,false
  a.pitDrag,a.placePit=nil,nil
  a.scPlace,a.scSwap,a.scDelete=nil,nil,nil
  a.add,a.drag,a.first,a.creating,a.gesture,a.err,a.confirm=nil,nil,nil,nil,nil,nil,nil
end
function M.tabs(u,a,px,y,w)
  if u.openGarage then
    u.openGarage=nil
    a.tab='garage';a.fit=nil;reset(a)
  end
  a.tab=a.tab or 'places'
  for _,id in ipairs({'places','timing','garage'}) do
    if require('src/ui/aux_layers').tool(id,t('grid.'..id),px,y,w,a.tab==id) then
      a.tab=id;a.fit=nil;reset(a)
    end
    y=y+33
  end
  return y+5
end
local function gate(a,ws,id) return grid.gate(a.source.anchors or {},ws.bundle.objects,id) end
local function middle(q)
  return {x=(q.L.x+q.R.x)/2,z=(q.L.z+q.R.z)/2}
end
function M.paint(a,ws,L)
  L.dots=L.dots or {}
  for i,key in ipairs(grid.gates) do
    local active=a.tab=='timing' and a.id==key
    local q=active and a.gesture and a.gesture.q or gate(a,ws,key)
    if q then
      local color=active and c.accent or i==3 and c.brake or c.realEdge
      L.polylines[#L.polylines+1]={pts={q.L,q.R},width=active and 4 or 2.5,color=color}
      if active then
        for _,p in ipairs({q.L,q.R,middle(q)}) do
          L.dots[#L.dots+1]={x=p.x,z=p.z,color=c.accent,r=6}
        end
      end
    end
  end
  if a.first then L.dots[#L.dots+1]={x=a.first.x,z=a.first.z,r=6,color=c.accent} end
end
local function commit(ws,a,key,val,cap)
  local b=copy(ws.bundle)
  b.objects=copy(b.objects)
  b.objects[key]=val
  if key=='add' and b.objects.manual then
    require('src/ui/manual_pits').save(ws,a,calc.snapshot(cap,val),a.car)
    return
  end
  if key=='add' and b.objects.extraYaw then
    local yaw={}
    for id,n in pairs(b.objects.extraYaw) do if tonumber(id:sub(2))<=val then yaw[id]=n end end
    b.objects.extraYaw=next(yaw) and yaw or nil
  end
  if not ws.readOnly and grid.validObjects(b.objects) and workspace.commit(ws,{key=key=='add'
    and 'garage.title' or 'grid.timing'},b) then
    reset(a)
  else a.err='grid.unsafe' end
end
local function input(ws,d,a,re,ptr)
  local q=gate(a,ws,a.id)
  if ptr.pressed and not ptr.doubleClicked and ptr.wx then
    a.confirm=nil
    if a.creating then
      if not a.first then a.first={x=ptr.wx,z=ptr.wz};return end
      local v=grid.crossing(d.line,re,a.first,{x=ptr.wx,z=ptr.wz})
      if v then commit(ws,a,a.id,v) else a.err='gate.invalid' end
    elseif q then
      local best=16*16
      for _,k in ipairs({'L','R','mid'}) do
        local p=q[k] or middle(q)
        local dd=((p.x-ptr.wx)^2+(p.z-ptr.wz)^2)*a.view.k^2
        if dd<best then
          best=dd
          a.gesture={id=k,x=ptr.wx,z=ptr.wz,version=ws.version}
        end
      end
    end
  elseif a.gesture and q then
    local g=a.gesture
    if g.version~=ws.version then reset(a);return end
    if ptr.dragging and ptr.hovered and ptr.wx then
      local function move(k)
        local p=q[k]
        if g.id~=k and g.id~='mid' then return p end
        return {x=p.x+ptr.wx-g.x,z=p.z+ptr.wz-g.z}
      end
      g.q=grid.crossing(d.line,re,move('L'),move('R'))
      a.err=nil
      if not g.q then a.err='gate.invalid' end
    end
    if ptr.released then
      if g.q and ptr.hovered then commit(ws,a,a.id,g.q) end
      a.gesture=nil
    elseif not ptr.down then a.gesture=nil end
  end
end
function M.panel(app,ws,d,a,L,slots,re,cap,pending,locked,x,y,w)
  local v=a.view
  local function line(s,h,col)
    draw.textBox(s,'body',12,x,y,w,h,'start','start',true,col or c.text2)
    y=y+h+6
  end
  local function btn(id,label,style,disabled)
    local click=widgets.button('##go'..id,label,x,y,w,29,style,disabled,12)
    y=y+35
    return click
  end
  local timing=a.tab=='timing'
  local function fit()
    if timing then
      local q=gate(a,ws,a.id)
      local p=q and middle(q)
      local sx,_,sz=d.line:pos(a.id=='AC_AB_FINISH' and d.line.n-1 or 0)
      local radius=q and math.max(12,((q.L.x-q.R.x)^2+(q.L.z-q.R.z)^2)^0.5*0.68) or 25
      local cx,cz=p and p.x or sx,p and p.z or sz
      v:fit({cx-radius,cz-radius,cx+radius,cz+radius},12)
    else
      local b={math.huge,math.huge,-math.huge,-math.huge}
      for _,list in ipairs({cap and cap.row or d.ctx.game.pits or {},cap and cap.slots or {}}) do
        for _,p in ipairs(list) do
          b[1],b[2]=math.min(b[1],p.x-6),math.min(b[2],p.z-6)
          b[3],b[4]=math.max(b[3],p.x+6),math.max(b[4],p.z+6)
        end
      end
      if b[1]<math.huge then v:fit(b,16)
      else
        local lane=d.pit or d.line
        local cx,_,z=lane:pointAt(d.pit and lane.total/2 or 0)
        v.cx,v.cz,v.k=cx,z,4
      end
    end
    a.fit=true
  end
  if timing then
    local function present(id)
      local o=ws.bundle.objects
      if o and o[id]~=nil then return o[id]~=false end
      local r=a.source.anchors or {}
      return r[id..'_L'] or r[id..'_R']
    end
    local common=present(grid.gates[1])
    local separate=present(grid.gates[2]) or present(grid.gates[3])
    if not a.id then a.id=grid.gates[separate and 2 or 1] end
    for i,id in ipairs(grid.gates) do
      if btn(id,t('gate.'..i)..(present(id) and '  •' or ''),a.id==id and 'gold' or 'dark') then
        a.id=id;reset(a);fit()
      end
    end
    local q=gate(a,ws,a.id)
    local blocked=not present(a.id) and (a.id==grid.gates[1] and separate or a.id~=grid.gates[1] and common)
    line(a.id..(q and ('   ·   %.2f m'):format(((q.L.x-q.R.x)^2+(q.L.z-q.R.z)^2)^0.5) or '   ·   —'),22,c.accentText)
    if q then
      local p=middle(q)
      line(('X %.2f    Z %.2f'):format(p.x,p.z),20)
    end
    if btn('new',t(a.creating and 'common.cancel' or q and 'gate.replace' or 'gate.new'),'dark',locked or blocked) then
      local start=not a.creating
      reset(a);a.creating=start
    end
    if btn('del',t(a.confirm and 'gate.confirm' or 'gate.delete'),'red',locked or not present(a.id)) then
      if a.confirm then commit(ws,a,a.id,false) else reset(a);a.confirm=true end
    end
    line(t(a.confirm and 'gate.warning' or blocked and 'gate.conflict' or a.creating and (a.first
      and 'gate.second' or 'gate.first') or 'gate.help'),56,c.text)
    line(t('gate.paint'),48)
    M.paint(a,ws,L)
  else
    L.dots=L.dots or {}
    if a.manualMode==nil then a.manualMode=true end
    local row=cap and cap.row or d.ctx.game.pits or {}
    if not cap then for _,p in ipairs(row) do L.dots[#L.dots+1]={x=p.x,z=p.z,r=4,color=c.text} end end
    line(t('garage.title'),24,c.accentText)
    line(t('garage.totals',{a=#slots,b=#row+(cap and cap.add or 0)}),24,c.text)
    if cap and not cap.failed then
      y=require('src/ui/safety_box').tabs(a,cap,x,y,w)
    end
    if cap and not cap.failed and a.safety then
      y=require('src/ui/safety_box').panel(a,ws,cap,locked,x,y,w,app.state(),L)
    elseif cap and not cap.failed and a.manualMode then
      y=require('src/ui/manual_pits').panel(a,ws,cap,locked,x,y,w,#slots)
    elseif not cap or not cap.measured then
      line(t(pending and 'maj.working' or 'garage.unavailable'),70,c.warnText)
    else
      local n,current=calc.count(cap,#slots,ws.bundle.objects)
      local possible=#row+#cap.slots
      if a.nMax~=n or a.shown~=ws.version then
        a.nMax,a.shown,a.num=n,ws.version,current>0 and current or n
      end
      line(t('garage.estimate',{d=cap.doors,n=#cap.slots,m=cap.matched}),42)
      line(t('garage.max',{n=math.min(#slots,possible),m=possible}),38,c.accentText)
      if #slots<possible then line(t('garage.extend',{n=possible-#slots}),34,c.text) end
      for i,p in ipairs(cap.slots) do
        local col=i<=a.num and c.realEdge or c.text3
        local m=p.matrix
        local pts={}
        for _,s in ipairs({{-1,-1},{1,-1},{1,1},{-1,1},{-1,-1}}) do
          pts[#pts+1]={x=p.x+s[1]*2.45*m[9]+s[2]*1.1*m[1],z=p.z+s[1]*2.45*m[11]+s[2]*1.1*m[3]}
        end
        if i>current then L.polylines[#L.polylines+1]={pts=pts,color=col,width=2} end
        if i>current then L.dots[#L.dots+1]={x=p.x,z=p.z,r=3,color=col} end
      end
      for i,s in ipairs({-1,1}) do
        if widgets.button('##cap'..i,s<0 and '−' or '+',x+(i-1)*(w-34),y,34,28,'dark',a.num+s<0 or a.num+s>n,15) then
          a.num=a.num+s
        end
      end
      draw.textBox(('+%d   ·   %d / %d'):format(a.num,#row+a.num,#slots),'mono',
        12,x+36,y,w-72,28,'center','center',false,c.text)
      y=y+34
      if btn('apply',t('garage.apply',{n=a.num}),'green',locked or a.num==current) then commit(ws,a,'add',a.num,cap) end
      line(t('garage.preview',{n=current}),46)
      line(t(cap.hasWalls and 'garage.warn' or 'garage.noWall'),55,c.warnText)
    end
  end
  if btn('fit',t('gate.fit'),'dark') or not a.fit or (not timing and cap and not a.fitPlan) then
    fit()
    a.fitPlan=cap~=nil
  end
  if btn('save',t('studio.review'),'gold',locked or not (ws.bundle.objects or ws.bundle.starts)) then
    app.go('verify')
  end
  if not timing then require('src/ui/pit_rotation').paint(a,cap,L) end
  map.draw(v,L)
  local ptr=map.pointer('##startMap',v,fit,{drawing=timing or a.scPlace or a.placePit})
  if not timing then
    if a.safety and a.scPlace then require('src/ui/safety_box').place(a,ws,cap,ptr,locked,d)
    elseif a.placePit then require('src/ui/manual_pits').place(a,ws,cap,ptr,locked,d)
    else require('src/ui/pit_rotation').pick(a,cap,ptr,ws,locked) end
  end
  if timing and not locked then input(ws,d,a,re,ptr) end
end
return M
