-- Grid order is the AC_START ordinal, never race position or KN5 tree order.
local ffi=require('ffi')
local paths=require('src/core/paths')
local platform=require('src/core/platform')
local te=require('src/core/track_edges')
local kn5=require('src/core/kn5_io')
local ini=require('src/core/ini_io')
local M={}
local function finite(n) return type(n)=='number' and n==n and math.abs(n)<1e6 end
function M.valid(a)
  if type(a)~='table' or #a<1 or #a>256 then return false end
  for _,p in ipairs(a) do
    if type(p)~='table' or not (finite(p.x) and finite(p.y) and finite(p.z) and finite(p.yaw)
        and finite(p.ground) and finite(p.width) and finite(p.length) and finite(p.sign))
        or math.abs(p.sign)~=1 or p.width<1.6 or p.width>5 or p.length<2 or p.length>10
        or type(p.paint)~='boolean' then return false end
    if p.matrix then
      if type(p.matrix)~='table' or #p.matrix~=16 then return false end
      for _,v in ipairs(p.matrix) do if not finite(v) then return false end end
    end
  end
  return true
end
local function surface(re,x,y,z)
  if not re or not re.index then return end
  local k,h=te.surfaceAt(re.index,x,y,z)
  if k and h and math.abs(h-y)<2 then
    local v=re.keys and re.keys[k]
    return h,v and v.declared and not v.valid
  end
end
local function tangent(line,x,z)
  local pr=line:project(x,z)
  local a,_,b=line:pointAt(pr.s-3)
  local c,_,d=line:pointAt(pr.s+3)
  local _,height=line:pointAt(pr.s)
  return math.atan2(d-b,c-a),height,pr.dist
end
local function ignoreMesh() return false end
function M.scan(layout,line,re,game,cached)
  local dir=layout.layout=='' and layout.dir or paths.dirname(layout.dir)
  local files,skipped={},{}
  if not cached then files,skipped=te.modelFiles(dir,layout.circuit,layout.layout,ignoreMesh) end
  local found,bad,anchors={},#skipped>0,cached and re.anchors or {}
  if cached then
    for name,p in pairs(re.anchors) do
      local id=tonumber(name:match('^AC_START_(%d+)$'))
      if id then found[id]=p end
    end
  end
  for _,f in ipairs(files) do
    local r=kn5.load(f,ignoreMesh)
    if not r or r.partial then bad=true end
    for name,p in pairs(r and r.anchors or {}) do
      if anchors[name] then bad=true end
      anchors[name]=p
      local num=tonumber(name:match('^AC_START_(%d+)$'))
      if num then
        if found[num] then bad=true end
        found[num]=p
      end
    end
    platform.yield()
  end
  local ids,slots={},{}
  for id in pairs(found) do ids[#ids+1]=id end
  table.sort(ids)
  if #ids==0 and game and game.starts and #game.starts>0 then
    bad=true
    for i,p in ipairs(game.starts) do ids[i]=i-1;found[i-1]=p end
  end
  for _,id in ipairs(ids) do
    local p=found[id]
    local yaw,y=tangent(line,p.x,p.z)
    local sign=1
    if p.fx and p.fz and p.fx^2+p.fz^2>0.1 then
      if p.fx*math.cos(yaw)+p.fz*math.sin(yaw)<0 then sign=-1 end
      yaw=math.atan2(sign*p.fz,sign*p.fx)
    end
    local h=surface(re,p.x,p.y,p.z)
    slots[#slots+1]={x=p.x,y=p.y,z=p.z,yaw=yaw,sign=sign,ground=h or (math.abs(p.y-y)<1 and y or p.y),
      matrix=p.matrix,paint=p.painted==true,width=p.width or 2.6,length=p.length or 5.2,source=id}
  end
  return {slots=slots,anchors=anchors,partial=bad or #ids>256}
end

function M.place(line,re,x,z,old,template)
  local yaw,y,dist=tangent(line,x,z)
  local h,bad=surface(re,x,y,z)
  if bad or dist>25 or (not h and dist>12) then return nil,'grid.off' end
  local base=old or template
  local lift=base and math.min(1,math.max(0,base.y-base.ground)) or 0.1
  return {x=x,y=(h or y)+lift,z=z,ground=h or y,yaw=base and base.yaw or yaw,sign=base and base.sign or 1,
    width=base and base.width or 2.6,length=base and base.length or 5.2,paint=true}
end
local footprint=require('src/core/footprint')
function M.overlap(slots,p,skip)
  for i,q in ipairs(slots) do
    if i~=skip and footprint.hits(p,q) then return true,i end
  end
  return false
end
function M.conflict(slots,previous)
  for i=2,#slots do
    local p=slots[i]
    for j=1,i-1 do
      if (not previous or p~=previous[i] or slots[j]~=previous[j]) and footprint.hits(p,slots[j]) then
        return i,j
      end
    end
    if i%32==0 then platform.yield() end
  end
end
function M.resizeGrid(slots,target,line,re)
  if type(target)~='number' or target%1~=0 or target<1 or target>256 then return nil,'grid.off' end
  local list={}
  for i,q in ipairs(slots) do list[i]=q end
  while #list>target do table.remove(list) end
  if #list==0 then
    local x,_,z=line:pointAt(-8)
    local p,err=M.place(line,re,x,z)
    if not p then return nil,err end
    list[1]=p
  end
  if #list==target then return list end
  local last=list[#list]
  local pr=line:project(last.x,last.z,nil,last.y)
  local other=list[#list-1]
  local prev=other and line:project(other.x,other.z,nil,other.y)
  local step=prev and line:forward(pr.s,prev.s) or 8
  if step<5.4 or step>18 then step=8 end
  local alt=prev and prev.lateral*pr.lateral<0
  local s=pr.s
  for i=1,target-#list do
    if not line.closed and s<step then return nil,'grid.off' end
    s=line:wrapS(s-step)
    local x,_,z=line:pointAt(s)
    local nx,nz=line:leftNormal(line:locate(s))
    local offset=(alt and i%2==1) and prev.lateral or pr.lateral
    local q,err=M.place(line,re,x+nx*offset,z+nz*offset,nil,last)
    if not q then return nil,err end
    if M.overlap(list,q) then return nil,'grid.overlap' end
    list[#list+1]=q
  end
  return list
end
function M.point(p,u,v)
  local a,b=math.cos(p.yaw),math.sin(p.yaw)
  return {x=p.x+u*a-v*b,z=p.z+u*b+v*a}
end
function M.corners(p)
  local a,b=p.length/2,p.width/2
  return {M.point(p,-a,-b),M.point(p,a,-b),M.point(p,a,b),M.point(p,-a,b)}
end

-- Standalone visual KN5. One tiny opaque DDS shared by all U-shaped marks.
local function int(n)
  local buf=ffi.new('int32_t[1]',n)
  return ffi.string(ffi.cast('const char*',buf),4)
end
local function floats(t)
  local a=ffi.new('float[?]',#t)
  for i,v in ipairs(t) do a[i-1]=v end
  return ffi.string(ffi.cast('const char*',a),#t*4)
end
local function str(s) return int(#s)..s end
local zero=int(0)
local identity={1,0,0,0,0,1,0,0,0,0,1,0,0,0,0,1}
local function node(name,m,n)
  return int(1)..str(name)..int(n)..string.char(1)..floats(m)
end
local function material()
  local tex='whk_grid.dds'
  local dds='DDS '..int(124)..int(4111)..int(1)..int(1)..int(4)..zero:rep(13)
    ..int(32)..int(65)..zero..int(32)..int(16711680)..int(65280)..int(255)..int(-16777216)
    ..int(4096)..zero:rep(4)..string.char(236,236,236,255)
  local function prop(name,value) return str(name)..floats({value})..zero:rep(9) end
  return int(1)..int(1)..str(tex)..int(#dds)..dds..int(1)..str('WHK_GRID_WHITE')..str('ksPerPixel')
    ..string.char(0,0)..zero..int(4)..prop('ksAmbient',0.5)..prop('ksDiffuse',0.55)
    ..prop('ksSpecular',0.05)..prop('ksSpecularEXP',10)..int(1)..str('txDiffuse')..zero..str(tex)
end
local function stripe(p,i,re)
  local a,b=p.length/2,p.width/2
  local verts,indices={},{}
  local function rect(u,v,r,s)
    local n=#verts
    for _,pair in ipairs({{u,v},{r,v},{r,s},{u,s}}) do
      local q=M.point(p,pair[1],pair[2])
      local y=surface(re,q.x,p.ground,q.z)
      verts[#verts+1]=floats({q.x,(y or p.ground)+0.012,q.z,0,1,0,0.5,0.5,1,0,0})
    end
    for _,k in ipairs({0,2,1,0,3,2,0,1,2,0,2,3}) do indices[#indices+1]=string.char(n+k,0) end
  end
  rect(a-0.1,-b,a,b)
  for j=0,3 do
    local u,r=-a+j*(p.length-0.1)/4,-a+(j+1)*(p.length-0.1)/4
    rect(u,-b,r,-b+0.1);rect(u,b-0.1,r,b)
  end
  local name=('WHK_GRID_%d_%d_%d'):format(i,math.floor(p.width*100+0.5),math.floor(p.length*100+0.5))
  return int(2)..str(name)..zero..string.char(1,0,1,0)..int(#verts)..table.concat(verts)
    ..int(#indices)..table.concat(indices)..zero..zero..floats({0,1500,p.x,p.ground,p.z,9})..string.char(1)
end
M.gates={'AC_TIME_0','AC_AB_START','AC_AB_FINISH'}
function M.validObjects(o)
  if type(o)~='table' then return false end
  for k,v in pairs(o) do
    if k=='manual' then
      if type(v)~='table' or #v<1 or #v>256 or o.rot or o.extraYaw or (o.add or 0)~=0 then return false end
      local hasSC=false
      for _,q in ipairs(v) do
        if type(q)~='table' or not finite(q.x) or not finite(q.z) or not finite(q.y)
          or not finite(q.base) or q.base~=math.floor(q.base) or q.base<0 or q.base>256
          or not finite(q.yaw) or q.yaw<0 or q.yaw>=360 then return false end
        if q.sc~=nil then
          if hasSC or (q.sc~='ADD' and q.sc~='PIT') then return false end
          hasSC=true
        end
      end
    elseif k=='acceptClearance' then
      if not o.manual or type(v)~='boolean' then return false end
    elseif k=='rot' or k=='extraYaw' then
      if type(v)~='table' then return false end
      for id,a in pairs(v) do
        local i=type(id)=='string' and tonumber(id:match('^p(%d+)$'))
        if not i or i<1 or i>256 or not finite(a) or a<0 or a>=360 then return false end
      end
    elseif k=='add' then
      if not finite(v) or v<0 or v>256 or v~=math.floor(v) then return false end
    elseif k=='AC_TIME_0' or k=='AC_AB_START' or k=='AC_AB_FINISH' then
      if v~=false then
        if type(v)~='table' then return false end
        for _,id in ipairs({'L','R'}) do
          local p=v[id]
          if type(p)~='table' or not finite(p.x) or not finite(p.y) or not finite(p.z) then return false end
        end
        local w=(v.L.x-v.R.x)^2+(v.L.z-v.R.z)^2
        if w<4 or w>14400 then return false end
      end
    else return false end
  end
  return true
end
function M.gate(anchors,o,id)
  if o and o[id]~=nil then return o[id] end
  local a,b=anchors[id..'_L'],anchors[id..'_R']
  if a and b then return {L=a,R=b} end
end
function M.crossing(line,re,a,b)
  local pr=line:project((a.x+b.x)/2,(a.z+b.z)/2)
  local nx,nz=line:leftNormal(pr.i)
  local x,y,z=line:pointAt(pr.s)
  local function at(p)
    local height=surface(re,p.x,y,p.z)
    return {x=p.x,y=height or y,z=p.z},nx*(p.x-x)+nz*(p.z-z)
  end
  local l,u=at(a)
  local r,v=at(b)
  if u<v then l,r,u,v=r,l,v,u end
  if u<0.25 or v> -0.25 or (u-v)^2<0.5*((a.x-b.x)^2+(a.z-b.z)^2) then return end
  local q={L=l,R=r}
  if M.validObjects({AC_TIME_0=q}) then return q end
end
function M.build(slots,re,objects,pits)
  local nodes={}
  for _,id in ipairs(M.gates) do
    local q=objects and objects[id]
    if q then
      for _,side in ipairs({'L','R'}) do
        local p=q[side]
        local m={1,0,0,0,0,1,0,0,0,0,1,0,p.x,p.y,p.z,1}
        nodes[#nodes+1]=node(id..'_'..side,m,0)
      end
    end
  end
  if pits then
    for i,p in ipairs(pits.row) do
      -- The actual spawn is an ordinary AC_PIT. The extra dummy only
      -- identifies the reservation when a WHK copy is reopened.
      if objects.manual and p.sc then nodes[#nodes+1]=node('WHK_SC_'..p.sc..'_'..(i-1),p.matrix,0) end
      if (objects.rot and objects.rot['p'..i]) or objects.manual then
        nodes[#nodes+1]=node('AC_PIT_'..(i-1),p.matrix,0)
      end
    end
    for i=1,(objects.add or 0) do
      nodes[#nodes+1]=node('AC_PIT_'..(#pits.row+i-1),pits.slots[i].matrix,0)
    end
  end
  for i,p in ipairs(slots or {}) do
    local x,z=math.cos(p.yaw)*p.sign,math.sin(p.yaw)*p.sign
    local m=p.matrix or {z,0,-x,0,0,1,0,0,x,0,z,0,p.x,p.y,p.z,1}
    nodes[#nodes+1]=node('AC_START_'..(i-1),m,0)
    if p.paint then nodes[#nodes+1]=stripe(p,i-1,re) end
  end
  return 'sc6969'..int(5)..material()..node('WHK_START_GRID',identity,#nodes)..table.concat(nodes)
end

-- Only create new files. Rename the old position dummies in a private copy
-- of each affected model, preserving every matrix, mesh and child count.
function M.prepare(layout,id,slots,re,objects)
  local function fail(key) return nil,{key=key or 'grid.unsafe'} end
  if (slots and not M.valid(slots)) or (objects and not M.validObjects(objects)) or not (slots or objects) then
    return fail()
  end
  if slots then
    local i,j=M.conflict(slots)
    if i then return nil,{key='studio.gridCollision',params={a=i,b=j}} end
  end
  local count,originals=0,{}
  local pits
  local dir=layout.layout=='' and layout.dir or paths.dirname(layout.dir)
  local base=layout.layout=='' and 'models.ini' or 'models_'..layout.layout..'.ini'
  local text=platform.readFile(paths.join(dir,base)) or platform.readFile(paths.join(dir,'models.ini'))
  if not text then text='[MODEL_0]\r\nFILE='..layout.circuit..'.kn5\r\nPOSITION=0,0,0\r\nROTATION=0,0,0\r\n' end
  local doc=ini.parse(text)
  local files,skipped=te.modelFiles(dir,layout.circuit,layout.layout,ignoreMesh)
  if #files==0 or #skipped>0 then return fail() end
  local function matches(section,path)
    if not section:upper():match('^MODEL_%d+$') then return false end
    local f=(ini.get(doc,section,'FILE') or ''):gsub('^%s*"',''):gsub('"%s*$',''):gsub('^%.[/\\]','')
    local p=dir
    for part in f:gmatch('[^/\\]+') do
      if not paths.checkSegment(part) then return false end
      p=paths.join(p,part)
      if not p then return false end
    end
    return paths.same(p,path)
  end
  local writes,seen={},{}
  local used=0
  local reuse
  local prefix='whkgrid_'..id
  for idx,f in ipairs(files) do
    local r=kn5.load(f,ignoreMesh)
    if not r or r.partial then return fail() end
    local changes={}
    local replaceable=not reuse and paths.basename(f):lower():match('^whkgrid_v%d+_%x+%.kn5$')
      and (slots or not next(r.marks or {}))
    for name,a in pairs(r.anchors) do
      local start=name:match('^AC_START_%d+$')
      if start then count=count+1 end
      if name:match('^AC_PIT_%d+$') then
        if originals[name] then return fail() end
        originals[name]=a
      end
      local gate=name:match('^(AC_.+)_[LR]$')
      local pit=tonumber(name:match('^AC_PIT_(%d+)$'))
      local move=pit and objects and ((objects.rot and objects.rot['p'..(pit+1)])
        or objects.manual)
      local marker=objects and objects.manual and name:match('^WHK_SC_%u+_%d+$')
      if marker or move or (slots and start) or (gate and objects and objects[gate]~=nil) then
        if seen[name] then return fail() end
        seen[name]=true
        changes[#changes+1]={offset=a.offset,old=name,new=(marker and 'XX' or 'WH')..name:sub(3)}
      else replaceable=false end
    end
    for _,a in pairs(slots and r.marks or {}) do
      changes[#changes+1]={offset=a.activeOffset,old=string.char(1),new=string.char(0)}
    end
    if replaceable and #changes>0 then
      for _,sec in ipairs(ini.sections(doc)) do
        if matches(sec.name,f) then
          if reuse then return fail() end
          reuse=sec.name
        end
      end
      if not reuse then return fail() end
    elseif #changes>0 then
      local size=platform.fileSize(f)
      used=used+(size or 0)
      if not size or used>192*1024*1024 then return fail('grid.size') end
      local raw=platform.readFile(f)
      if not raw or #raw~=size then return fail() end
      table.sort(changes,function(a,b) return a.offset<b.offset end)
      local pieces,j={},1
      for _,q in ipairs(changes) do
        if q.offset<j or raw:sub(q.offset,q.offset+#q.old-1)~=q.old then return fail() end
        pieces[#pieces+1]=raw:sub(j,q.offset-1)
        pieces[#pieces+1]=q.new
        j=q.offset+#q.old
      end
      pieces[#pieces+1]=raw:sub(j)
      local filename=prefix..'_'..idx..'.kn5'
      writes[filename]=table.concat(pieces)
      local matchesFound=0
      for _,sec in ipairs(ini.sections(doc)) do
        if matches(sec.name,f) then
          ini.set(doc,sec.name,'FILE',filename);matchesFound=matchesFound+1
        end
      end
      if matchesFound~=1 then return fail() end
    end
    platform.yield()
  end
  if objects and (objects.rot or objects.manual or (objects.add or 0)>0) then
    if not re or not re.index or re.partial then
      if not objects.manual then return fail('garage.stale') end
      -- A manual layout can be rebuilt from the fully re-read KN5 nodes.
      -- Unmeasured clearance always requires explicit acknowledgement.
      re={anchors=originals,index=re and re.index,keys=re and re.keys,partial=true}
    end
    pits=require('src/core/garage_capacity').plan(re,objects)
    if pits.stale or (objects.manual and #objects.manual~=#pits.row) then return fail('garage.stale') end
    if pits.collision then
      return nil,{key='studio.pitCollision',params={a=pits.collision[1]-1,b=pits.collision[2]-1}}
    end
    if pits.conflict and (not objects.acceptClearance or pits.noFloor) then return fail('garage.conflict') end
    if (not pits.measured and (objects.add or 0)>0) or #pits.slots<(objects.add or 0) then
      return fail('garage.stale')
    end
    for slotId in pairs(objects.rot or {}) do
      if tonumber(slotId:sub(2))>#pits.row then return fail('garage.stale') end
    end
  end
  if pits then
    local row=require('src/core/garage_capacity').row(originals)
    local baseRow=require('src/core/garage_capacity').row(re.anchors)
    if #row~=#baseRow or (not objects.manual and #row~=#pits.row) then return fail('garage.stale') end
    for i,p in ipairs(row) do
      for j=1,16 do if math.abs(p.matrix[j]-baseRow[i].matrix[j])>0.001 then return fail('garage.stale') end end
    end
  end
  local k=0
  while ini.findSection(doc,'MODEL_'..k) do k=k+1 end
  local sec=reuse or 'MODEL_'..k
  if not reuse then ini.addSection(doc,sec) end
  ini.set(doc,sec,'FILE',prefix..'.kn5')
  ini.set(doc,sec,'POSITION','0,0,0')
  ini.set(doc,sec,'ROTATION','0,0,0')
  writes[prefix..'.kn5']=M.build(slots,re,objects,pits)
  return {files=writes,ini=ini.serialize(doc),models=base,pitCount=pits and (#pits.row+(objects.add or 0))}
end

return M
