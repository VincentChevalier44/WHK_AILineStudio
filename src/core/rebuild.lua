local ffi=require('ffi')
local sp=require('src/core/spline_io')
local geo=require('src/core/geometry')
local edit=require('src/core/edit')
local te=require('src/core/track_edges')
local hints=require('src/core/hints_io')
local drs=require('src/core/drs_io')
local tools=require('src/core/course_tools')
local platform=require('src/core/platform')
local F=sp.F
local M={}
local copy = require('src/core/shallow_copy')
local function road(re,x,y,z)
  if not re or not re.index then return end
  local k,h=te.surfaceAt(re.index,x,y,z)
  if k and h and math.abs(h-y)<2 and not k:find('WALL') and not k:find('GRASS') and not k:find('GRAVEL') then
    return h
  end
end
local function dist(p,q) return ((p.x-q.x)^2+(p.z-q.z)^2)^0.5 end
local function sample(line,s)
  local x,y,z=line:pointAt(s)
  return {x=x,y=y,z=z}
end
-- Smooth interpolation with distance-weighted tangents, sampled every two metres.
function M.path(points,closed,width,re,straight,pointToPoint)
  local main = closed
  if pointToPoint then closed = false end
  local n=#points
  if n<(closed and 4 or 2) then return nil,'few' end
  local function at(i) return points[closed and (i-1)%n+1 or math.max(1,math.min(n,i))] end
  local out={}
  for i=1,n-(closed and 0 or 1) do
    local a,b,c,d=at(i-1),at(i),at(i+1),at(i+2)
    local l=dist(b,c)
    if l<0.25 then return nil,'few' end
    local m=math.ceil(l/2)
    if #out+m>90000 then return nil,'few' end
    local ca, cb = l / (l + dist(a,b)), l / (l + dist(c,d))
    for j=0,m-1 do
      local t=j/m
      local t0,t1,t2=t,0,0
      if not straight then t0,t1,t2=t*t*(3-2*t),ca*t*(1-t)^2,cb*t*t*(1-t) end
      local x=b.x+(c.x-b.x)*t0+(c.x-a.x)*t1-(d.x-b.x)*t2
      local y=b.y+(c.y-b.y)*t0+(c.y-a.y)*t1-(d.y-b.y)*t2
      local z=b.z+(c.z-b.z)*t0+(c.z-a.z)*t1-(d.z-b.z)*t2
      out[#out+1]={x=x,y=road(re,x,y,z) or y,z=z}
      if j%512==511 then platform.yield() end
    end
    if i%20==0 then platform.yield() end
  end
  if not closed then out[#out+1]=points[n] end
  local count=#out
  if count<50 then return nil,'few' end
  local doc={version=7,n=count,lapTime=0,sampleCount=0,hasGrid=0,points=ffi.new('whk_ai_point[?]',
    count),extra=ffi.new('whk_ai_extra[?]',count)}
  for i,q in ipairs(out) do
    local p,v=doc.points[i-1],doc.extra[i-1].v
    p.x,p.y,p.z=q.x,q.y,q.z
    v[F.speed],v[F.sideLeft],v[F.sideRight]=15,width/2,width/2
    v[F.normalY],v[F.forwardX],v[F.radius],v[F.direction]=1,1,1000,1
  end
  if main and not closed then doc.pointToPoint = true end
  edit.refresh(doc,closed,0,count-1)
  if main then return require('src/core/line_generate').prepare(doc) end
  return doc
end
local function pit(line,row,re)
  local a={}
  for _,p in ipairs(row or {}) do if not p.sc then a[#a+1]=p end end
  if #a<2 then return nil end
  local first,last=a[1],a[#a]
  local dx,dz=last.x-first.x,last.z-first.z
  local pr=line:project(first.x,first.z)
  local tx,tz=line:tangent(pr.i)
  if tx*dx+tz*dz<0 then dx,dz=-dx,-dz end
  local length=math.sqrt(dx*dx+dz*dz)
  if length<4 then return end
  dx,dz=dx/length,dz/length
  table.sort(a,function(p,q) return p.x*dx+p.z*dz<q.x*dx+q.z*dz end)
  local pts={}
  local s=line:project(a[1].x,a[1].z).s
  local e=line:project(a[#a].x,a[#a].z).s
  for _,v in ipairs({-85,-65}) do pts[#pts+1]=sample(line,s+v) end
  for _,p in ipairs(a) do
    local side=line:project(p.x,p.z).lateral>=0 and 1 or -1
    local x,z=p.x+side*geo.SIDE_SIGN*dz*5,p.z-side*geo.SIDE_SIGN*dx*5
    local q={x=x,y=road(re,x,p.y,z) or p.y,z=z}
    if dist(q,pts[#pts])>2 then pts[#pts+1]=q end
  end
  for _,v in ipairs({65,85}) do pts[#pts+1]=sample(line,e+v) end
  return M.path(pts,false,4,re)
end
local borders=require('src/core/plan_edges')
-- Keep the original cross sections for reversible edits, including across lap zero.
local tag=';WHK_LANE '
function M.sections(bundle)
  local data,mask={},{}
  local raw=bundle.hints and hints.write(bundle.hints) or ''
  -- Keep unrelated comments and blank lines byte-for-byte, even inline tags.
  local keep={}
  for row,eol in raw:gmatch('([^\r\n]*)([\r\n]*)') do
    local n,i,hand,x,z,l,r=row:match('^;WHK_LANE (%d+) (%d+) ([LR]) ([%d%.%-]+) ([%d%.%-]+) ([%d%.]+) ([%d%.]+)$')
    i,x,z,l,r=tonumber(i),tonumber(x),tonumber(z),tonumber(l),tonumber(r)
    if tonumber(n)==bundle.fast.n and i and i<bundle.fast.n and x and z and math.abs(x)<1e6
      and math.abs(z)<1e6 and l and r and l<=40 and r<=40 then
      data[i]={x=x,z=z,l=l,r=r};mask[i]=hand
      keep[#keep+1]=eol:sub(eol:sub(1,2)=='\r\n' and 3 or 2)
    else
      keep[#keep+1]=row..eol
    end
  end
  return data,mask,table.concat(keep)
end
function M.section(bundle,a,b,hand,both)
  local base,mask,raw=M.sections(bundle)
  local out=copy(bundle)
  local doc=sp.clone(bundle.fast)
  local line=geo.line(doc,true)
  local n=doc.n
  for i,q in pairs(base) do
    local p,v=doc.points[i],doc.extra[i].v
    if (p.x-q.x)^2+(p.z-q.z)^2>1600 then return nil,'stale' end
    p.x,p.z,v[F.sideLeft],v[F.sideRight]=q.x,q.z,q.l,q.r
  end
  line:update()
  if not line.closed and b<a then a,b=b,a end
  local len=b-a
  if len<0 then len=len+line.total end
  if len<5 then return nil,'few' end
  local bins,selected,changed={},{},{}
  local function bin(x,z) return math.floor(x/8)*1000000+math.floor(z/8) end
  for i=0,n-1 do
    local d=line:forward(a,line.s[i])
    if d>=0 and d<=len then
      selected[i]=true
      if both then
        local x,y,z=line:pos(i)
        local tx,tz=line:tangent(i)
        local key=bin(x,z)
        bins[key]=bins[key] or {}
        table.insert(bins[key],{x=x,y=y,z=z,tx=tx,tz=tz})
      end
    end
  end
  -- Only pair existing passes with opposing headings on the same road level.
  local function opposite(i)
    local x,y,z=line:pos(i)
    local tx,tz=line:tangent(i)
    local key=bin(x,z)
    for dx=-1,1 do
      for dz=-1,1 do
        local list=bins[key+dx*1000000+dz]
        if list then
          for _,q in ipairs(list) do
            if math.abs(y-q.y)<1.5 and tx*q.tx+tz*q.tz< -0.91 and (x-q.x)^2+(z-q.z)^2<36 then return true end
          end
        end
      end
    end
  end
  for i=0,n-1 do
    if selected[i] or (both and opposite(i)) then
      local nextHand=hand~='S' and hand or nil
      if mask[i]~=nextHand then changed[i]=true end
      mask[i]=nextHand
    end
    if i%2048==0 then platform.yield() end
  end
  local src=geo.line(sp.clone(doc),true)
  local affected={}
  for i in pairs(changed) do
    affected[i]=true
    for _,dir in ipairs({-1,1}) do
      for k=1,64 do
        if not src.closed and (i+dir*k<0 or i+dir*k>=n) then break end
        local j=(i+dir*k)%n
        if changed[j] or src:separation(src.s[i], src.s[j])>=35 then break end
        affected[j]=true
      end
    end
  end
  local rows={}
  for i=0,n-1 do
    if mask[i] then
      local p,v=doc.points[i],doc.extra[i].v
      local l,r=v[F.sideLeft],v[F.sideRight]
      if l+r<5 or l<0.1 or r<0.1 then return nil,'narrow' end
      rows[#rows+1]=('%s%d %d %s %.8f %.8f %.6f %.6f'):format(tag,n,i,mask[i],p.x,p.z,l,r)
      local t=1
      for _,dir in ipairs({-1,1}) do
        for k=1,64 do
          if not src.closed and (i+dir*k<0 or i+dir*k>=n) then break end
          local j=(i+dir*k)%n
          local span=src:separation(src.s[i], src.s[j])
          if span>=35 then break end
          if mask[j]~=mask[i] then t=math.min(t,span/35);break end
        end
      end
      t=t*t*(3-2*t)
      local half=(l+r)/4
      local offset=((l-r)/2+(mask[i]=='L' and half or -half))*t
      local nx,nz=src:leftNormal(i)
      p.x,p.z=p.x+nx*offset,p.z+nz*offset
      v[F.sideLeft],v[F.sideRight]=l+(half-l)*t,r+(half-r)*t
      if not affected[i] then
        local keep=bundle.fast.points[i]
        p.x,p.z=keep.x,keep.z
        local old=bundle.fast.extra[i].v
        v[F.sideLeft],v[F.sideRight]=old[F.sideLeft],old[F.sideRight]
      end
    end
  end
  edit.refresh(doc,true,0,n-1)
  out.fast=doc
  if #rows>0 and raw~='' and not raw:match('[\r\n]$') then raw=raw..'\r\n' end
  local text=raw..(#rows>0 and (table.concat(rows,'\r\n')..'\r\n') or '')
  if #text>1024*1024 then return nil,'tooLong' end
  out.hints=hints.read(text)
  return out
end
function M.inventory(ws,d,re)
  local game=d.ctx.game or {}
  local row=game.pits or {}
  local starts=#(game.starts or {})
  if re and re.anchors then
    local physical=require('src/core/garage_capacity').row(re.anchors)
    if #physical>0 then row=physical end
    local n=0
    for name in pairs(re.anchors) do if name:match('^AC_START_%d+$') then n=n+1 end end
    starts=math.max(starts,n)
  end
  local o=ws.bundle.objects
  if o and o.manual then row=o.manual end
  if ws.bundle.starts then starts=#ws.bundle.starts end
  return row,starts
end
-- Both entry points use the same cross sections. Keep hand-assigned
-- two-way lanes unchanged even when their road has a wider physical mesh.
function M.autoEdges(bundle,saved,re,width,fillOnly)
  local line=geo.line(bundle.fast,true)
  line.saved=saved
  local lanes=M.sections(bundle)
  local doc,info=borders.complete(line,re,width,nil,not fillOnly,false,lanes)
  local changed=0
  for i=0,line.n-1 do
    local v,old=doc.extra[i].v,bundle.fast.extra[i].v
    local L,R=F.sideLeft,F.sideRight
    if v[L]~=old[L] or v[R]~=old[R] then changed=changed+1 end
  end
  info.changed=changed
  return doc,info
end
function M.run(ws,d,a,task,re)
  local b=copy(ws.bundle)
  local info={}
  local line=d.line
  if task=='autoEdges' or (task=='edges' and a.physical) then
    b.fast,info=M.autoEdges(b,line.saved or ws.origin.fast,re,a.width)
    return b,nil,info
  end
  if task=='side' or task=='trace' then
    local doc,why
    if task=='trace' then doc,why=borders.stroke(line,a.points,a.side,re,not a.edgeStraight and a.radius,a.edgeStraight)
    else doc,info=borders.complete(line,re,a.width,a.side,a.physical,not a.physical) end
    if not doc then return nil,why end
    b.fast=doc
    return b,nil,info
  end
  if task=='manualBrake' or task=='manualDrs' then
    local p,q=a.points[1],a.points[2]
    if not p or not q then return nil,'few' end
    if task=='manualBrake' then
      local zones=require('src/core/brake_zones')
      local plan,err=zones.plan(line,zones.index(line),nil,zones.nearest(line,p.s),zones.nearest(line,q.s))
      if not plan then return nil,err end
      b.fast=zones.write(line,nil,plan,0.65)
    else
      if ws.loaded.drsError then return nil,'maj.drsUnreadable' end
      local zones,err=drs.addZone(d.ctx.drs,p.s/line.total,q.s/line.total,line.total,line.closed)
      if not zones then return nil,err end
      b.drs,err=drs.update(b.drs,zones,line.closed)
      if not b.drs then return nil,err end
    end
    return b
  end
  local route=task=='routeAll'
  local full=task=='all' or route
  if route and ws.loaded.drsError then return nil,'maj.drsUnreadable' end
  if route then task='path' end
  local hasRoute=not a.draft or a.done.line
  if full and not route and a.draft and not hasRoute and not a.done.edges then
    b.fast=ws.origin.fast or line.saved or b.fast
    b.hints=ws.origin.hints
  end
  local manual=task=='path' or task=='pitPath'
  if manual then
    local doc,why=a.seed,nil
    if not doc then
      local open = task=='path' and line and not line.closed
      doc,why=M.path(a.points,task=='path',task=='path' and a.width or 4,re,a.straight,open)
    end
    if not doc then return nil,why end
    if task=='path' then b.fast=a.seed and doc or borders.transfer(line,doc) else b.pit=doc end
  end
  if task=='path' then
    local _,_,text=M.sections(b)
    if b.hints then b.hints=hints.read(text) end
  end
  if full or task=='edges' or task=='ideal' or task=='path' then
    local prev=task~='path' and M.sections(b)
    local updated
    local reference=geo.line(b.fast,true)
    if task~='path' then reference.saved=line.saved end
    if route or (full and a.draft and not a.done.edges) then
      updated,info=M.autoEdges(b,reference.saved,re,a.width)
    else
      updated,info=borders.complete(reference,re,a.width,nil,false,false,prev)
    end
    if prev then
      for i in pairs(prev) do
        for _,k in ipairs({F.sideLeft,F.sideRight}) do updated.extra[i].v[k]=b.fast.extra[i].v[k] end
      end
    end
    b.fast=updated
  end
  line=geo.line(b.fast,true)
  if task=='ideal' or full then
    local lanes=M.sections(b)
    local doc,reason,_
    if next(lanes) then reason='laneLock'
    else
      local ctx=copy(d.ctx)
      if route then ctx.drs={} end
      doc,reason,_,info.idealStamp=tools.ideal(line,line:turns(),a.margin or 1.1,re,a.category or 'gt3',ctx)
    end
    if doc then
      b.fast=doc;line=geo.line(doc,true) elseif not full then return nil,reason or 'course.unsafe' else info.ideal=false
    end
  end
  if route or (a.draft and (full or task=='ideal' or task=='path')) then
    local ready=require('src/core/line_generate').prepare(b.fast)
    if ready then
      b.fast=ready
      if not full then
        for i=0,b.fast.n-1 do b.fast.extra[i].v[F.brake]=0 end
      end
      line=geo.line(b.fast,true)
    elseif not full then return nil,'maj.genUnavailable' else info.ideal=false end
  end
  if full or task=='brake' then
    local doc=sp.clone(b.fast)
    for i=0,doc.n-1 do
      local v=doc.extra[i].v
      if v[F.brake]>0 then v[F.gas]=0 end
      v[F.brake]=0
    end
    local ctx=copy(d.ctx)
    if route then ctx.drs={} end
    local built=tools.brakes(geo.line(doc,true),ctx,a.category or 'gt3')
    if built then
      b.fast=built;line=geo.line(built,true) elseif not full then return nil,'course.noBrake' else info.brake=false
    end
  end
  if (full or task=='drs') and not ws.loaded.drsError then
    local zones=drs.generate(line,{minLength=100,maxCurvature=1/400})
    local updated,why
    if #zones>0 then updated,why=drs.update(b.drs,zones,line.closed)
    elseif route and b.drs then
      local empty,e=drs.update(b.drs,{})
      if not empty then return nil,e or 'maj.drsUnreadable' end
      b.drs=empty
    end
    if route and #zones>0 and not updated then return nil,why or 'maj.drsUnreadable' end
    if updated then b.drs=updated elseif not full then return nil,why or 'maj.drsNoStraight' else info.drs=false end
  elseif task=='drs' then return nil,'maj.drsUnreadable'
  elseif full then info.drs=false
  end
  local row,starts=M.inventory(ws,d,re)
  local count=0
  for _,q in ipairs(row) do if not q.sc then count=count+1 end end
  if task=='pit' or full then
    local doc=full and (b.pit or ws.origin.pit) or nil
    if not doc then doc=pit(line,row,re) or ws.origin.pit end
    if doc then
      if route and (b.pit or ws.origin.pit) then info.pitReview=true end
      b.pit=doc
      if line and line.n>=3 and doc.n>=3 then
        local check=require('src/core/diagnostics/d09')
        local fix=require('src/core/fixes/f09')
        local ctx={fast=line,pit=geo.line(doc,false)}
        for _,issue in ipairs(check.check(b,ctx) or {}) do
          if issue.safe then
            local joined=fix.apply(b,issue,ctx,1)
            if joined then b=joined;ctx.pit=geo.line(b.pit,false) end
          end
        end
        if #(check.check(b,ctx) or {})>0 then info.pit=false;info.pitPresent=true end
      end
    elseif not full then return nil,'few' else info.pit=false end
  end
  if task=='boxes' or (full and #row==0 and re and re.index and not re.partial) then
    local lane=b.pit and geo.line(b.pit,false)
    if lane then
      local list={}
      local n=math.min(256,math.floor(lane.total*0.55/7),math.max(1,starts))
      if n==1 and starts==0 then n=math.min(24,math.floor(lane.total*0.55/7)) end
      for i=1,n do
        local s=lane.total/2+(i-(n+1)/2)*7
        local q=sample(lane,s)
        local j=lane:locate(s)
        local nx,nz=lane:leftNormal(j)
        local tx,tz=lane:tangent(j)
        local side=line:project(q.x,q.z).lateral>=0 and 1 or -1
        q.x,q.z=q.x+nx*4.5*side,q.z+nz*4.5*side
        q.base,q.yaw=0,math.deg(math.atan2(tz,tx))%360
        list[i]=q
      end
      if #list>0 then
        count=#list
        local o=copy(b.objects);o.manual,o.rot,o.add,o.extraYaw,o.acceptClearance=list,nil,nil,nil,nil;b.objects=o
      end
    elseif not full then return nil,'few' end
  end
  if task=='grid' or (full and starts==0 and re and re.anchors and not re.partial) then
    local p=sample(line,-8)
    local first=require('src/core/start_grid').place(line,re,p.x,p.z)
    if first then
      local list=require('src/core/start_grid').resizeGrid({first},math.min(256,math.max(1,count)),line,re)
      if list then b.starts=list elseif not full then return nil,'grid.off' end
    elseif not full then return nil,'grid.off' end
  end
  if route and info.idealStamp then
    local ctx=copy(d.ctx)
    ctx.drs=b.drs and drs.read(hints.write(b.drs)) or {}
    info.idealStamp=tools.stamp(b.fast,a.margin or 1.1,re,a.category or 'gt3',ctx)
  end
  if full then
    if count==0 then info.boxes=false end
    if starts==0 and not b.starts then info.grid=false end
  end
  return b,nil,info
end
return M
