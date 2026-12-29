-- Proposals use physical observations. Only explicit edits move existing nodes.
local te=require('src/core/track_edges')
local boxes=require('src/core/pit_boxes')
local platform=require('src/core/platform')
local M={}
function M.row(anchors)
  local row,n={},0
  for name,p in pairs(anchors or {}) do
    local i=tonumber(name:match('^AC_PIT_(%d+)$'))
    if i then
      if i>=256 or row[i+1] then return {} end
      row[i+1]=p;n=n+1
    end
  end
  for i=1,n do if not row[i] then return {} end end
  for i=1,n do
    for _,kind in ipairs({'ADD','PIT'}) do
      if anchors['WHK_SC_'..kind..'_'..(i-1)] then
        local p={}
        for k,v in pairs(row[i]) do p[k]=v end
        p.sc=kind;row[i]=p
        return row
      end
    end
  end
  return row
end
function M.safetyIndex(row)
  for i,p in ipairs(row or {}) do if p.sc then return i end end
end
local function wallIndex(walls,x,z,X,Z)
  local list={}
  for _,m in ipairs(walls or {}) do
    for i=0,m.nIdx-3,3 do
      local a,b,c=m.v[m.idx[i]],m.v[m.idx[i+1]],m.v[m.idx[i+2]]
      if math.max(a.x,b.x,c.x)>=x and math.min(a.x,b.x,c.x)<=X
        and math.max(a.z,b.z,c.z)>=z and math.min(a.z,b.z,c.z)<=Z then
        list[#list+1]={a,b,c,math.min(a.y,b.y,c.y),math.max(a.y,b.y,c.y)}
      end
      if i%12000==0 then platform.yield() end
    end
  end
  return list
end
local function clear(walls,x,y,z,fx,fz)
  for _,tri in ipairs(walls) do
    if tri[5]>y+0.12 and tri[4]<y+2.6 then
      local a,b={},{}
      for j=1,3 do
        local u,v=tri[j].x-x,tri[j].z-z
        a[j],b[j]=u*fx+v*fz,v*fx-u*fz
      end
      if boxes.triHitsRect(a,b,2.85,1.55) then return false end
    end
  end
  return true
end
function M.angle(p)
  return math.deg(math.atan2(p.matrix[11],p.matrix[9]))%360
end
-- Apply a world-space yaw delta to the three basis vectors. Keep the
-- original pitch, roll, scale, elevation and translation.
function M.rotate(p,degrees)
  if not degrees or not p or not p.matrix then return p end
  local q,m={},{}
  for k,v in pairs(p) do q[k]=v end
  for i=1,16 do m[i]=p.matrix[i] end
  local a=math.rad(degrees-M.angle(p))
  local c,s=math.cos(a),math.sin(a)
  for i=1,9,4 do m[i],m[i+2]=c*m[i]-s*m[i+2],s*m[i]+c*m[i+2] end
  q.matrix,q.fx,q.fz=m,m[9],m[11]
  return q
end
local footprint=require('src/core/footprint')
local function overlaps(p,q)
  if math.abs(p.y-q.y)>2.6 then return false end
  local dx,dz=p.x-q.x,p.z-q.z
  if dx*dx+dz*dz>43 then return false end
  local function radius(m,u,v)
    return 2.85*math.abs(m[9]*u+m[11]*v)+1.55*math.abs(m[1]*u+m[3]*v)
  end
  for _,m in ipairs({p.matrix,q.matrix}) do
    for j=1,9,8 do
      local u,v=m[j],m[j+2]
      if math.abs(dx*u+dz*v)>=radius(p.matrix,u,v)+radius(q.matrix,u,v)-0.001 then return false end
    end
  end
  return true
end
-- Materialise the staged positions before manual editing. Every row entry
-- refers to its original basis, even after deleting or renumbering a pit.
function M.snapshot(plan,add)
  local list={}
  for i=1,#plan.row+(add or plan.add or 0) do
    local q=plan.row[i] or plan.slots[i-#plan.row]
    if not q then return nil end
    list[i]={x=q.x,z=q.z,y=q.y,base=q.base or i,yaw=M.angle(q),sc=q.sc}
  end
  return list
end
local function relocate(re,p,target)
  local q,m={},{}
  for k,v in pairs(p) do q[k]=v end
  for i=1,16 do m[i]=p.matrix[i] end
  local key,h=te.surfaceAt(re.index,p.x,p.y,p.z)
  local floor,y=te.surfaceAt(re.index,target.x,target.y or p.y,target.z)
  q.x,q.z=target.x,target.z
  q.y=h and y and (y+p.y-h) or p.y
  q.noFloor=not key or not h or not floor or not y or math.abs(p.y-h)>1.5
    or floor:find('GRASS') or floor:find('GRAVEL') or floor:find('WALL')
  m[13],m[14],m[15]=q.x,q.y,q.z
  q.matrix,q.fx,q.fz=m,m[9],m[11]
  return q
end
function M.analyse(re,rot,objects)
  local row=M.row(re.anchors)
  local manual=objects and objects.manual
  local result={row=row,slots={},doors=0,matched=0,manual=manual}
  local limited=re.partial or not re.index
  if manual then
    local original=row
    row={}
    result.row=row
    for i,item in ipairs(manual) do
      local ref=original[item.base]
      if item.base==0 then
        local h
        if re.index then local _,height=te.surfaceAt(re.index,item.x,item.y,item.z);h=height end
        local y=h and h+0.1 or item.y
        ref={x=item.x,y=y,z=item.z,matrix={0,0,-1,0,0,1,0,0,1,0,0,0,item.x,y,item.z,1}}
      end
      if not ref then result.stale=true;return result end
      local p
      if re.index then p=relocate(re,ref,item)
      else
        local m={}
        for j=1,16 do m[j]=ref.matrix[j] end
        m[13],m[14],m[15]=item.x,item.y,item.z
        p={x=item.x,y=item.y,z=item.z,matrix=m,fx=m[9],fz=m[11]}
      end
      p.base,p.sc=item.base,item.sc
      row[i]=M.rotate(p,item.yaw)
    end
  end
  if #row==0 then return result end
  if rot then
    for i,p in ipairs(row) do row[i]=M.rotate(p,rot['p'..i]) end
  end
  if limited then result.unverified=true;return result end
  local source={}
  for i,p in ipairs(row) do source[p]=i end
  local working={}
  for _,p in ipairs(row) do if not p.sc then working[#working+1]=p end end
  local first=working[1] or row[1]
  local X,Z,x,z=first.x,first.z,first.x,first.z
  local ux,uz,len=0,0,0
  for _,p in ipairs(row) do
    X,Z,x,z=math.max(X,p.x),math.max(Z,p.z),math.min(x,p.x),math.min(z,p.z)
    local a,b=p.x-first.x,p.z-first.z
    if not p.sc and a*a+b*b>len then ux,uz,len=a,b,a*a+b*b end
  end
  for _,p in ipairs(result.slots) do
    X,Z,x,z=math.max(X,p.x),math.max(Z,p.z),math.min(x,p.x),math.min(z,p.z)
  end
  local bounds=re.wallBounds
  if not bounds or x-26<bounds[1] or z-26<bounds[2] or X+26>bounds[3] or Z+26>bounds[4] then
    re.pitWalls=wallIndex(re.walls,x-40,z-40,X+40,Z+40)
    re.wallBounds={x-40,z-40,X+40,Z+40}
  end
  local walls=re.pitWalls
  result.hasWalls=#walls>0
  result.measured=#result.slots>0
  if len<9 or #working<2 or #row>=256 then return result end
  row=working
  ux,uz=ux/math.sqrt(len),uz/math.sqrt(len)
  local sorted,gaps={},{}
  for i,p in ipairs(row) do
    local a,b=p.x-first.x,p.z-first.z
    if math.abs(a*uz-b*ux)>3 then return result end
    sorted[i]={p=p,t=a*ux+b*uz}
  end
  table.sort(sorted,function(a,b) return a.t<b.t end)
  for i=2,#row do gaps[i-1]=sorted[i].t-sorted[i-1].t end
  table.sort(gaps)
  local pitch=gaps[math.floor(#gaps/2)+1]
  if pitch<3 or pitch>35 then return result end
  local start,finish=sorted[1].t,sorted[#row].t
  local doors={}
  for _,d in ipairs(re.doors or {}) do
    local a,b=d.x-first.x,d.z-first.z
    local t=a*ux+b*uz
    if math.abs(a*uz-b*ux)<22 and t>=start-pitch*0.65 and t<=finish+pitch*0.65
      and math.abs(d.y-first.y)<6 then doors[#doors+1]=t end
  end
  table.sort(doors)
  local function propose(t,viaDoor)
    if #result.slots+#result.row>=256 then return end
    local i=2
    while i<#row and sorted[i].t<t do i=i+1 end
    local a,b=sorted[i-1],sorted[i]
    local span=b.t-a.t
    if span<2 or span>math.min(40,pitch*2.6) then return end
    local f=(t-a.t)/span
    local p=f<0.5 and a.p or b.p
    local fx,fz=p.fx or ux,p.fz or uz
    local n=math.sqrt(fx*fx+fz*fz)
    if n<0.8 or n>1.2 or not p.matrix then return end
    fx,fz=fx/n,fz/n
    local bx,by,bz=a.p.x+f*(b.p.x-a.p.x),a.p.y+f*(b.p.y-a.p.y),a.p.z+f*(b.p.z-a.p.z)
    local trial={x=bx,y=by,z=bz,matrix=p.matrix}
    local function conflict(q) return overlaps(trial,q) end
    for _,q in ipairs(result.row) do if conflict(q) then return end end
    for _,q in ipairs(result.slots) do if conflict(q) then return end end
    local key,h=te.surfaceAt(re.index,p.x,p.y,p.z)
    if not key or not h or math.abs(p.y-h)>1 or key:find('GRASS') or key:find('GRAVEL') then return end
    local k,y=te.surfaceAt(re.index,bx,by,bz)
    if k~=key or not y or math.abs(y+p.y-h-by)>0.55 then return end
    for du=-2,2 do
      for dv=-1,1 do
        local s,v=te.surfaceAt(re.index,bx+du*1.4*fx-dv*1.5*fz,y,bz+du*1.4*fz+dv*1.5*fx)
        if s~=key or not v or math.abs(v-y)>0.35 then return end
      end
    end
    if not clear(walls,bx,y,bz,fx,fz) then return end
    local m={}
    for j=1,16 do m[j]=p.matrix[j] end
    m[13],m[14],m[15]=bx,y+(p.y-h),bz
    result.slots[#result.slots+1]={x=bx,y=m[14],z=bz,matrix=m,door=viaDoor,base=p.base or source[p]}
    if viaDoor then result.matched=result.matched+1 end
  end
  local prev
  for _,t in ipairs(doors) do
    if not prev or t-prev>=2.4 then
      result.doors=result.doors+1
      propose(t,true)
      prev=t
    end
    platform.yield()
  end
  -- With no individual door records only infer space inside the row,
  -- plus one half-pitch at a single end for a regular double row.
  local function subdivisions(p,span)
    local along=math.abs((p.fx or ux)*ux+(p.fz or uz)*uz)
    local cross=math.abs((p.fx or ux)*uz-(p.fz or uz)*ux)
    return math.min(4,math.floor(span/math.min(5.7/math.max(0.01,along),3.1/math.max(0.01,cross))+1e-5))
  end
  for i=2,#row do
    local a,b=sorted[i-1],sorted[i]
    local n=subdivisions(a.p,b.t-a.t)
    for j=1,n-1 do propose(a.t+(b.t-a.t)*j/n,false) end
    platform.yield()
  end
  if #row>=4 and gaps[1]>pitch*0.92 and gaps[#gaps]<pitch*1.08 and subdivisions(first,
    pitch)>=2 and #result.slots<#row then
    local old=#result.slots
    propose(finish+pitch/2,false)
    if old==#result.slots then propose(start-pitch/2,false) end
  end
  result.measured=true
  result.hasWalls=#walls>0
  return result
end
function M.plan(re,objects)
  local rot=objects and objects.rot
  local extra=objects and objects.extraYaw
  local result=M.analyse(re,rot,objects)
  result.rot,result.extraYaw=rot,extra
  local all={}
  for i,p in ipairs(result.row) do all[i]=p end
  for i,p in ipairs(result.slots) do
    result.slots[i]=M.rotate(p,extra and extra['p'..i])
    if i<=(objects and objects.add or 0) then all[#all+1]=result.slots[i] end
  end
  local n=#result.row
  for i,p in ipairs(all) do
    if result.manual or (i<=n and rot and rot['p'..i]) or i>n then
      if p.noFloor then result.conflict=i;result.noFloor=true end
      for j,q in ipairs(all) do
        if j~=i then
          if footprint.hits(p,q,true) then
            result.collision=result.collision or {i,j}
            result.conflict=i
          elseif overlaps(p,q) then result.conflict=i end
        end
      end
      if re.index then
        local k,h=te.surfaceAt(re.index,p.x,p.y,p.z)
        if not h or not clear(re.pitWalls or {},p.x,h,p.z,p.fx,p.fz) then result.conflict=i end
        for _,u in ipairs({-2.8,0,2.8}) do
          for _,v in ipairs({-1.5,0,1.5}) do
            local key,y=te.surfaceAt(re.index,p.x+u*p.fx-v*p.fz,p.y,p.z+u*p.fz+v*p.fx)
            if not k or not key or (not result.manual and key~=k) or not y or not h or math.abs(y-h)>0.4 then
              result.conflict=i
            end
          end
        end
      end
      platform.yield()
    end
  end
  if result.collision then result.conflict=result.collision[1] end
  if result.unverified and result.manual then result.conflict=result.conflict or 1 end
  result.add=objects and objects.add or 0
  return result
end
function M.count(plan,starts,objects)
  local n=math.min(#plan.slots,math.max(0,starts-#plan.row+(M.safetyIndex(plan.row) and 1 or 0)))
  return n,math.min(n,objects and objects.add or 0)
end
return M
