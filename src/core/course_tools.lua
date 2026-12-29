-- Course geometry. The sample order, point count and driving channels stay
-- attached to the same stations for all geometry edits.
local spline=require('src/core/spline_io')
local geometry=require('src/core/geometry')
local edit=require('src/core/edit')
local speed=require('src/core/speed_model')
local limits=require('src/core/track_limits')
local platform=require('src/core/platform')
local ffi=require('ffi')
local F=spline.F
local M={}
local function clamp(v,a,b) return math.max(a,math.min(b,v)) end
local function ease(t) t=clamp(t,0,1);return t*t*(3-2*t) end
local function field(side) return side>0 and F.sideLeft or F.sideRight end
-- Physical boundaries stay read-only. Work on a measured reference, then
-- transfer only edited samples to the AI corridor, never to the model.
function M.measured(line,i,side)
  local re=line.measured
  if not re or not re.usable or not re.origin or not re.left or not re.right then return end
  local o=re.origin
  local j=o.n==line.n and i or o:locate(line.s[i]*o.total/line.total)
  local w=side>0 and re.left[j] or re.right[j]
  if not w or w~=w or w<=0 then return end
  local x,y,z=line:pos(i)
  local ax,ay,az=o:pos(j)
  local nx,nz=line:leftNormal(i)
  local ox,oz=o:leftNormal(j)
  local dot=ox*nx+oz*nz
  if math.abs(y-ay)>1.5 or dot<0.7 or math.abs((x-ax)*oz-(z-az)*ox)>5 then return end
  local sign=side>0 and 1 or -1
  local v=(w-sign*((x-ax)*ox+(z-az)*oz))/dot
  if v>=0.1 and v<=20 then return v end
end

local function width(line,i,side)
  local f=field(side)
  if math.abs(side)==2 then
    local ref=line.editBase or line
    local measure=M.measured(ref,i,side)
    if not measure then return end
    if line.editBase and ref.doc.extra[i].v[f]~=line.doc.extra[i].v[f] then return line.doc.extra[i].v[f] end
    if ref.saved and ref.saved.n==line.n and ref.saved.extra[i].v[f]~=ref.doc.extra[i].v[f] then
      return ref.doc.extra[i].v[f]
    end
    return measure
  end
  return line.doc.extra[i].v[f]
end

function M.pos(line,i,side)
  local x,y,z=line:pos(i)
  if side==0 then return x,y,z end
  local nx,nz=line:leftNormal(i)
  local v=width(line,i,side)
  local off=(side>0 and 1 or -1)*(v or line.doc.extra[i].v[field(side)])
  return x+off*nx,y,z+off*nz,v~=nil
end

function M.overlay(line,side)
  if line.overlaySide==side then return line.overlayPieces end
  local out,piece={},nil
  for k=0,line.n-(line.closed and 0 or 1) do
    local x,_,z,valid=M.pos(line,k%line.n,side)
    if valid then
      if not piece then piece={};out[#out+1]=piece end
      piece[#piece+1]={x=x,z=z}
    else piece=nil end
  end
  line.overlaySide,line.overlayPieces=side,out
  return out
end

-- Pick the actual target polyline, even where an edge is far from the AI line.
function M.pick(d,side,x,z,k,r)
  local l=d.line
  if side~=0 then
    d.sides=d.sides or {}
    if not d.sides[side] then
      local points=ffi.new('whk_ai_point[?]',l.n)
      for i=0,l.n-1 do
        points[i].x,points[i].y,points[i].z=M.pos(l,i,side)
      end
      d.sides[side]=geometry.line({points=points,n=l.n},l.closed)
    end
    l=d.sides[side]
  end
  local p=l:project(x,z)
  if not p or p.dist*k>r then return nil end
  local i=(p.i+(p.t>0.5 and 1 or 0))%l.n
  if math.abs(side)==2 and not M.measured(d.line,i,side) then return nil end
  return i
end

local function apply(doc,line,i,side,delta,guard,re)
  local v=doc.extra[i].v
  if side~=0 then
    local f=field(side)
    local old=width(line,i,side)
    if old and math.abs(delta)>0.00001 then v[f]=clamp(old+(side>0 and delta or -delta),0.1,20) end
    return
  end
  local l,r=v[F.sideLeft],v[F.sideRight]
  local known=l>0 and r>0 and l+r>=2.5
  if known then
    local keep=math.max(0.1,guard or 0)
    delta=clamp(delta,math.min(0,keep-r),math.max(0,l-keep))
  end
  if math.abs(delta)<1e-5 then return end
  re=re or line.measured
  local p=doc.points[i]
  local nx,nz=line:leftNormal(i)
  local x,z=p.x+nx*delta,p.z+nz*delta
  if re and re.index then
    local key,height=require('src/core/track_edges').surfaceAt(re.index,x,p.y,z)
    local props=key and re.keys and re.keys[key]
    if (props and props.declared and not props.valid) or (height and math.abs(height-p.y)>=1.5) then return end
    if height then p.y=height end
  end
  p.x,p.z=x,z
  if known then v[F.sideLeft],v[F.sideRight]=l-delta,r+delta end
end

function M.move(line,side,anchors,dx,dz,radius,mode,guard)
  local doc=spline.clone(line.doc)
  local weights={}
  for _,a in ipairs(anchors) do
    if a<line.n then
      local s=line.s[a]
      for _,i in ipairs(edit.window(line,s,s,radius)) do
        local dist=line:separation(s, line.s[i])
        local w=mode=='linear' and 1-dist/radius or edit.falloff(dist,radius)
        weights[i]=math.max(weights[i] or 0,w)
      end
    end
  end
  for i,w in pairs(weights) do
    local nx,nz=line:leftNormal(i)
    apply(doc,line,i,side,(dx*nx+dz*nz)*w,guard)
  end
  return doc
end

-- Arc-length parameterized cubic Hermite interpolation with a tapered join
-- on both ends. The shortest span works in either direction across sample 0.
-- Interpolate the same control points for race and pit edits. Tangent
-- length is constrained by adjacent chords to avoid loops at short spans.
function M.trace(points,mode)
  local path={}
  for i=1,#points-1 do
    local a,b,c,d=points[i-1] or points[i],points[i],points[i+1],points[i+2] or points[i+1]
    local function len(p,q) return math.sqrt((p.x-q.x)^2+(p.z-q.z)^2) end
    local s=len(b,c)
    if s>0.01 then
      local m,n=s/(s+len(a,b)),s/(s+len(c,d))
      local steps=math.min(96,math.max(8,math.ceil(s)))
      for j=0,steps-1 do
        local u=j/steps
        local function at(k)
          if mode=='straight' then return b[k]+(c[k]-b[k])*u end
          return b[k]+(c[k]-b[k])*u*u*(3-2*u)+(c[k]-a[k])*m*u*(1-u)^2+(d[k]-b[k])*n*u*u*(u-1)
        end
        path[#path+1]={x=at('x'),z=at('z'),y=b.y and c.y and (b.y+(c.y-b.y)*u) or nil}
      end
    end
  end
  path[#path+1]=points[#points]
  return path
end
function M.draw(line,side,a,b,raw,smooth,join,guard,mode,magnet)
  local length=line:forward(line.s[a],line.s[b])
  local reverse=length<0 or (line.closed and length>line.total*0.5)
  if reverse then a,b=b,a; length=line.closed and line.total-length or -length end
  local n=(b-a)%line.n
  if n<3 or length<1 then return nil,'editor.draw.short' end
  if math.abs(side)==2 then
    for j=0,n do if not M.measured(line,(a+j)%line.n,side) then return nil,'course.noMeasure' end end
  end
  local guided=mode=='straight' or mode=='curve'
  if guided then smooth=0 end
  local path={}
  local function add(x,z)
    local prev=path[#path]
    local ds=prev and math.sqrt((x-prev.x)^2+(z-prev.z)^2) or 0
    if not prev or ds>0.015 then path[#path+1]={x=x,z=z,s=prev and prev.s+ds or 0} end
  end
  local x,_,z=M.pos(line,a,side)
  add(x,z)
  for j=1,#raw do
    local q=raw[reverse and (#raw-j+1) or j]
    add(q.x,q.z)
  end
  local ex,_,ez=M.pos(line,b,side)
  add(ex,ez)
  local size=path[#path].s
  if size<0.25 or size>length*3+10 then return nil,'course.badStroke' end
  -- Regular spacing makes the shape independent of mouse polling frequency.
  local count=math.min(4096,math.max(3,math.ceil(size/(1.2+smooth*4))))
  local knots={}
  local j=2
  for k=0,count do
    local s=size*k/count
    while j<#path and path[j].s<s do j=j+1 end
    local p,q=path[j-1],path[j]
    local f=(s-p.s)/(q.s-p.s)
    knots[k]={x=p.x+(q.x-p.x)*f,z=p.z+(q.z-p.z)*f}
  end
  for _=1,4 do
    local out={[0]=knots[0],[count]=knots[count]}
    for k=1,count-1 do
      local p,q,r=knots[k-1],knots[k],knots[k+1]
      local w=0.36*smooth
      out[k]={x=q.x+w*(p.x+r.x-2*q.x),z=q.z+w*(p.z+r.z-2*q.z)}
    end
    knots=out
  end
  local function curve(t)
    local k=math.min(count-1,math.floor(t))
    local u=t-k
    local p,q,r,s=knots[math.max(0,k-1)],knots[k],knots[k+1],knots[math.min(count,k+2)]
    local f=u*u*(3-2*u)
    local g,h=0.5*u*(1-u)^2,0.5*u*u*(u-1)
    return q.x+f*(r.x-q.x)+g*(r.x-p.x)+h*(s.x-q.x),
           q.z+f*(r.z-q.z)+g*(r.z-p.z)+h*(s.z-q.z)
  end
  local doc=spline.clone(line.doc)
  local blend=math.min(join,length*0.33)
  local segment=2
  for k=1,n-1 do
    local i=(a+k)%line.n
    local dist=line:forward(line.s[a],line.s[i])
    local px,_,pz=M.pos(line,i,side)
    local cx,cz=curve(count*dist/length)
    local nx,nz=line:leftNormal(i)
    local d=(cx-px)*nx+(cz-pz)*nz
    if guided then
      -- Intersect the actual guide with the normal at this station.
      local nearest,err=nil,math.huge
      local goal=size*dist/length
      while segment<#path and path[segment].s<goal do segment=segment+1 end
      -- Segment lengths are ordered. Once their whole interval is farther
      -- away than our best intersection, no later segment can beat it.
      for dir=-1,1,2 do
        local m=dir<0 and segment or segment+1
        while m>=2 and m<=#path do
          local p,q=path[m-1],path[m]
          if goal-q.s>err or p.s-goal>err then break end
          local dx,dz=q.x-p.x,q.z-p.z
          local det=nx*dz-nz*dx
          if math.abs(det)>1e-8 then
            local t=((p.x-px)*nz-(p.z-pz)*nx)/det
            if t>=-1e-6 and t<=1.000001 then
              local diff=math.abs(p.s+t*(q.s-p.s)-goal)
              if diff<err then nearest,err=(p.x+dx*t-px)*nx+(p.z+dz*t-pz)*nz,diff end
            end
          end
          m=m+dir
          if m%2048==0 then platform.yield() end
        end
      end
      if k%128==0 then platform.yield() end
      if not nearest then return nil,'course.badStroke' end
      d=nearest
    end
    if magnet~=false and side~=0 then
      local m=M.measured(line,i,side)
      if not m and line.measured and line.measured.index then
        local w,src=require('src/core/plan_edges').guide(line,i,side>0 and 1 or -1,line.measured)
        if src=='mesh' then m=w end
      end
      local current=width(line,i,side)
      if m and current then
        local snap=(m-current)*(side>0 and 1 or -1)
        local gap=math.abs(snap-d)
        d=d+(snap-d)*ease((1.5-gap)/0.7)
      end
    end
    local w=guided and 1 or ease(math.min(dist,length-dist)/math.max(0.1,blend))
    apply(doc,line,i,side,d*w,guard)
  end
  if side==0 then edit.refresh(doc,true,a,b) end
  return doc
end

-- One distance-weighted brush pass. Only the chosen border is written.
function M.brush(doc,line,side,i,size,strength,locked)
  local radius=size/2
  local idx=edit.window(line,line.s[i],line.s[i],radius)
  local change={}
  for k=2,#idx-1 do
    local j=idx[k]
    if not locked[j] then
      local a,b=idx[k-1],idx[k+1]
      local x,_,z=M.pos(line,j,side)
      local ax,_,az=M.pos(line,a,side)
      local bx,_,bz=M.pos(line,b,side)
      local da,db=line:dist(a,j),line:dist(b,j)
      local t=da/math.max(1e-6,da+db)
      local nx,nz=line:leftNormal(j)
      local dist=line:separation(line.s[i], line.s[j])
      if math.abs(side)~=2 or (M.measured(line,a,side) and M.measured(line,b,side) and M.measured(line,j,side)) then
      change[j]=((ax+(bx-ax)*t-x)*nx+(az+(bz-az)*t-z)*nz)*strength*edit.falloff(dist,radius)
      end
    end
  end
  for j,v in pairs(change) do apply(doc,line,j,side,v,0.2) end
  return next(change)~=nil
end

-- Estimate a racing line within the saved road corridor. Seed the turn entry,
-- apex and exit. Relax bending energy at coarse to fine scales on a cyclic path.
-- A cached solution is tied only to geometry, margins and model parameters.
-- Speed, pedal and hint edits do not turn the previous solution into a new seed.
function M.sameShape(doc,ref)
  if not ref or ref.n~=doc.n or (not ref.pointToPoint)~=(not doc.pointToPoint) then return false end
  if doc==ref then return true end
  for i=0,doc.n-1 do
    local p,q=doc.points[i],ref.points[i]
    local a,b=doc.extra[i].v,ref.extra[i].v
    if p.x~=q.x or p.z~=q.z or p.y~=q.y or a[F.sideLeft]~=b[F.sideLeft] or a[F.sideRight]~=b[F.sideRight] then
      return false
    end
  end
  return true
end

-- The centreline is final before its widths are measured. Keep the candidate
-- and its aligned widths in a single document for undo, saving and reanalysis.
local function finishIdeal(line,doc,re,baseline,unchanged)
  if not unchanged then edit.refresh(doc,line.closed,0,doc.n-1) end
  local final=unchanged and line or geometry.line(doc,line.closed)
  local d04=require('src/core/diagnostics/d04')
  local d01=require('src/core/diagnostics/d01')
  local h,initial=d04.headings(final),nil
  local open=d01.isOpen(final)
  for i=0,line.n-1 do
    if not (open and (i==0 or i==line.n-1)) and math.abs(h[i])>d04.HEADING_MAX_RAD
      and math.abs(d04.deviation(final,h,i))>d04.DEVIATION_MAX_RAD then
      initial=initial or d04.headings(line)
      if math.abs(initial[i])<=d04.HEADING_MAX_RAD or math.abs(d04.deviation(line,initial,i))<=d04.DEVIATION_MAX_RAD
        or math.abs(d04.deviation(final,h,i))>math.abs(d04.deviation(line,initial,i))+1e-5 then
        return nil,'garage.kink'
      end
    end
  end
  if not baseline then return doc end
  local post,why,aligned=limits.analyse(final,re,'sync')
  if not post then return nil,why end
  local before,after=baseline.measurements,post.measurements
  if post.mismatch>0 or post.unknown>baseline.unknown then return nil,'limits.rejected' end
  for i=0,line.n-1 do
    -- Do not let an improvement elsewhere conceal a new off-track sample
    -- or an unverified jump to another level of the circuit.
    if (after.state[i]==false and before.state[i]~=false)
        or (before.state[i]==true and after.state[i]~=true) then
      return nil,'limits.rejected'
    end
    if i%1024==0 then platform.yield() end
  end
  return aligned or doc,nil,post
end

-- Stored per layout. Only geometry and inputs affecting the solver matter.
-- The output signature survives serialization and ignores pedal edits.
local recent={}
function M.modelKey(guard,re,cat,ctx,closed)
  ctx=ctx or {};cat=cat or 'gt3'
  local cfg=speed.params(cat,ctx.calib)
  local kind=closed and 'loop' or 'open'
  local key={'ideal4',cat,kind,math.max(1.05,guard or 0),cfg.aLong,cfg.dMax,cfg.aLatG,cfg.drsBonusKmh,
    geometry.SIDE_SIGN or 1,
    limits.available(re) and 'mesh' or 'file'}
  if cfg.drsBonusKmh>0 then
    for _,z in ipairs(ctx.drs or {}) do key[#key+1]=z.start..'-'..z.finish end
  end
  return table.concat(key,'|')
end

function M.stamp(doc,guard,re,cat,ctx,closed)
  local key=M.modelKey(guard,re,cat,ctx,closed~=false and not doc.pointToPoint)
  local packed=ffi.new('float[?]',doc.n*5)
  for i=0,doc.n-1 do
    local p,v=doc.points[i],doc.extra[i].v
    local j=i*5
    packed[j],packed[j+1],packed[j+2]=p.x,p.y,p.z
    packed[j+3],packed[j+4]=v[F.sideLeft],v[F.sideRight]
    if i%4096==0 then platform.yield() end
  end
  return platform.sha256(key..ffi.string(packed,doc.n*20))
end

function M.ideal(line,turns,guard,re,cat,ctx,priorScan)
  local hash=M.stamp(line.doc,guard,re,cat,ctx,line.closed)
  local known=ctx and ctx.idealStamp==hash
  for _,item in ipairs(recent) do
    if item.hash==hash and item.mesh==(re~=nil) and item.model[1]==re then known=true;break end
  end
  if known then
    local scan
    if limits.available(re) then scan=limits.analyse(line,re,false,priorScan) end
    if not limits.available(re) or (scan and scan.mismatch==0 and scan.outside==0) then
      return line.doc,nil,scan,hash
    end
  end
  local n=line.n
  if n<8 or line.total<30 then return nil,'course.noEdges' end
  local baseline
  if limits.available(re) then
    local why,filled
    baseline,why,filled=limits.analyse(line,re,'fill',priorScan)
    if not baseline then return nil,why end
    if filled then line=geometry.line(filled,line.closed) end
  end
  local function buf() return ffi.new('double[?]',n) end
  local nx,nz,lo,hi,base=buf(),buf(),buf(),buf(),buf()
  local good=0
  cat=cat or 'gt3'
  ctx=ctx or {}
  local clearance=math.max(1.05,guard or 0)
  local model=speed.params(cat,ctx.calib)
  local approach=speed.profile(line,cat,{calib=ctx.calib,drs=ctx.drs})
  local p=line.doc.points
  for i=0,n-1 do
    nx[i],nz[i]=line:leftNormal(i)
    local v=line.doc.extra[i].v
    local l,r=v[F.sideLeft],v[F.sideRight]
    local storedL,storedR=l,r
    if l>=0.09999 and r>=0.09999 and l<=20 and r<=20 and l+r>=math.max(2.49999,2*clearance+0.25) then
      -- Intersect reliable physical measurements with the edited AI corridor.
      local m=baseline and baseline.measurements
      if m and m.state[i] and m.left[i] and m.right[i] and m.left[i]+m.right[i]>=2.49999 then
        l,r=math.min(l,m.left[i]),math.min(r,m.right[i])
      elseif re and re.usable and re.origin and re.origin.n==n and re.left and re.right then
        local x,y,z=re.origin:pos(i)
        local ox,oz=re.origin:leftNormal(i)
        local dot=ox*nx[i]+oz*nz[i]
        local d=(p[i].x-x)*ox+(p[i].z-z)*oz
        local a,b=re.left[i],re.right[i]
        if dot>0.94 and math.abs(y-p[i].y)<1.5 and math.abs((p[i].x-x)*oz-(p[i].z-z)*ox)<2
           and a>0 and b>0 and a+b>2*clearance+0.25 and a>d and b> -d then
          local ll,rr=math.min(l,(a-d)/dot),math.min(r,(b+d)/dot)
          if ll+rr>2*clearance+0.25 then l,r=ll,rr end
        end
      end
      local lower=math.max(clearance-r,storedL-20)
      local upper=math.min(l-clearance,20-storedR)
      if lower<=upper then
        lo[i],hi[i]=lower,upper
        base[i]=(lower+upper)*0.5
        good=good+1
      end
    end
    if i%1024==0 then platform.yield() end
  end
  if good<n*0.95 then return nil,'course.noEdges' end
  -- Surfaces déclarées interdites : les bornes s'arrêtent avant elles dès le départ, pour que le calcul reste
  -- lisse (les ramener à zéro après coup laissait des marches à réparer).
  if re and re.index then
    local surface=require('src/core/track_edges').surfaceAt
    for i=0,n-1 do
      if lo[i]<hi[i] then
        local x,y,z=line:pos(i)
        local function reach(sign,limit)
          local last=0
          for k=1,math.ceil(limit) do
            local w=math.min(k,limit)
            local key=surface(re.index,x+nx[i]*w*sign,y,z+nz[i]*w*sign)
            local props=key and re.keys and re.keys[key]
            if props and props.declared and not props.valid then return last end
            last=w
          end
          return limit
        end
        if hi[i]>0 then hi[i]=math.max(lo[i],reach(1,hi[i])) end
        if lo[i]<0 then lo[i]=math.min(hi[i],-reach(-1,-lo[i])) end
      end
      if i%128==0 then platform.yield() end
    end
  end
  -- Une ligne déjà admissible doit concourir à égalité avec les propositions.
  -- Une marge insuffisante ou un point hors de la chaussée impose un déplacement.
  local originalTime
  if good==n and (not baseline or baseline.outside==0) then
    originalTime=speed.lapTime(line,approach)
    for i=0,n-1 do
      if lo[i]>0 or hi[i]<0 then originalTime=nil;break end
    end
  end
  -- Ancienne méthode (forme visée virage par virage, puis lissage) : gardée en secours si les protections
  -- refusent toutes les variantes du nouveau calcul.
  local function legacy()
  local aim,off,tmp=buf(),buf(),buf()
  for _,tr in ipairs(turns) do
    local pre=line:forward(tr.sStart,tr.sApex)
    local post=line:forward(tr.sApex,tr.sEnd)
    local apexSpeed=approach.v[tr.apex]
    local lead=clamp(0.25*tr.radius+apexSpeed*0.8,16,85)
    local bias=clamp((model.dMax-model.aLong)/math.max(1,model.dMax),0,1)
    local shift=math.min(post*0.22,apexSpeed*0.24)*bias
    local extent=lead+shift
    for _,i in ipairs(edit.window(line,tr.sStart,tr.sEnd,extent)) do
      local d=line:forward(tr.sApex,line.s[i])
      if line.closed and d>line.total/2 then d=d-line.total end
      d=d-shift
      local span=(d<0 and pre+shift or post-shift)+lead*0.5
      local f=math.abs(d)/span
      local w=f<=1 and math.cos(math.pi*f) or -edit.falloff(math.abs(d)-span,lead*0.5)
      aim[i]=aim[i]+tr.dir*w*clamp(tr.angle/1.1,0.2,1)
    end
    platform.yield()
  end
  for i=0,n-1 do
    aim[i]=base[i]+clamp(aim[i],-1,1)*(hi[i]-lo[i])*0.42
    off[i]=aim[i]
  end
  local function pos(i)
    i=line:wrap(i)
    return p[i].x+nx[i]*off[i],p[i].z+nz[i]*off[i]
  end
  for _,meters in ipairs({32,20,12,7,4,2,0}) do
    local stride=math.max(1,math.min(math.floor(n/8),math.floor(meters*n/line.total+0.5)))
    for _=1,18 do
      local change=0
      for i=0,n-1 do
        local ax,az=pos(i-2*stride)
        local bx,bz=pos(i-stride)
        local cx,cz=pos(i)
        local dx,dz=pos(i+stride)
        local ex,ez=pos(i+2*stride)
        local grad=(ax-4*bx+6*cx-4*dx+ex)*nx[i]+(az-4*bz+6*cz-4*dz+ez)*nz[i]
        local pull=meters>=20 and 0.032 or meters>=7 and 0.002 or 0.00005
        tmp[i]=clamp(off[i]-0.054*grad+pull*(aim[i]-off[i]),lo[i],hi[i])
        change=math.max(change,math.abs(tmp[i]-off[i]))
        if i%1024==0 then platform.yield() end
      end
      off,tmp=tmp,off
      if change<0.00025 then break end
    end
  end
  return off
  end
  -- Protections communes aux deux méthodes, puis choix de l'amplitude au temps au tour.
  local function finish(off)
  -- Limit abrupt lateral shifts at width discontinuities or missing samples.
  for _=1,2 do
    for _,dir in ipairs({1,-1}) do
      for k=line.closed and 0 or 1,n-1 do
        local i=line.closed and (dir*k)%n or (dir==1 and k or n-1-k)
        local j=(i-dir)%n
        local span=0.22*line:dist(i,j)
        off[i]=clamp(clamp(off[i],off[j]-span,off[j]+span),lo[i],hi[i])
      end
      platform.yield()
    end
  end
  -- Fade to the current trajectory near invalid physical surfaces. Reduce
  -- the displacement locally at tight joins instead of losing the entire lap.
  if re and re.index then
    local surface=require('src/core/track_edges').surfaceAt
    for i=0,n-1 do
      local x,y,z=line:pos(i)
      local d=off[i]
      for k=1,math.ceil(math.abs(d)) do
        local w=d*k/math.ceil(math.abs(d))
        local key=surface(re.index,x+nx[i]*w,y,z+nz[i]*w)
        local props=key and re.keys and re.keys[key]
        if props and props.declared and not props.valid then off[i]=0;break end
      end
      if i%128==0 then platform.yield() end
    end
  end
  for _=1,5 do
    for _,dir in ipairs({1,-1}) do
      for k=line.closed and 0 or 1,n-1 do
        local i=line.closed and (dir*k)%n or (dir==1 and k or n-1-k)
        local j=(i-dir)%n
        local span=0.2*line:dist(i,j)
        if off[i]>0 then off[i]=math.min(off[i],math.max(0,off[j]+span))
        else off[i]=math.max(off[i],math.min(0,off[j]-span)) end
      end
      platform.yield()
    end
    local reduced=false
    for i=0,n-(line.closed and 1 or 2) do
      local j=(i+1)%n
      local dx,dz=p[j].x-p[i].x,p[j].z-p[i].z
      local ux=dx+nx[j]*off[j]-nx[i]*off[i]
      local uz=dz+nz[j]*off[j]-nz[i]*off[i]
      if dx*ux+dz*uz<0.25*(dx*dx+dz*dz) or ux*ux+uz*uz>3*(dx*dx+dz*dz)+0.04 then
        reduced=true
        off[i],off[j]=off[i]*0.4,off[j]*0.4
      end
    end
    if not reduced then break end
  end
  -- Evaluate several amplitudes on the full lap with the same car and DRS.
  -- Smaller amplitudes can be faster on closely spaced alternating turns.
  local candidates={}
  if originalTime and originalTime>0 and originalTime<math.huge then
    candidates[1]={lap=originalTime,factor=0}
  end
  for _,factor in ipairs({1,0.82,0.60,0.38,0.18}) do
  local doc=spline.clone(line.doc)
  local ok=true
  for i=0,n-1 do
    apply(doc,line,i,0,clamp(off[i]*factor,lo[i],hi[i]),clearance,re)
    if i%128==0 then platform.yield() end
  end
  for i=0,n-(line.closed and 1 or 2) do
    local j=(i+1)%n
    local a,b=doc.points[i],doc.points[j]
    local dx,dz=p[j].x-p[i].x,p[j].z-p[i].z
    local ux,uz=b.x-a.x,b.z-a.z
    if dx*ux+dz*uz<0 or ux*ux+uz*uz>4*(dx*dx+dz*dz)+0.25 then
      ok=false;break
    end
  end
  if ok then
    local candidate=geometry.line(doc,line.closed)
    local prof=speed.profile(candidate,cat,{calib=ctx.calib,drs=ctx.drs})
    local lap=speed.lapTime(candidate,prof)
    if lap>0 and lap<math.huge then candidates[#candidates+1]={lap=lap,factor=factor} end
  end
  platform.yield()
  end
  table.sort(candidates,function(a,b)
    if a.lap==b.lap then return a.factor<b.factor end
    return a.lap<b.lap
  end)
  local reason='course.unsafe'
  for _,choice in ipairs(candidates) do
    local doc=choice.factor==0 and line.doc or spline.clone(line.doc)
    if choice.factor~=0 then
      for i=0,n-1 do
        apply(doc,line,i,0,clamp(off[i]*choice.factor,lo[i],hi[i]),clearance,re)
        if i%128==0 then platform.yield() end
      end
    end
    local ready,why,post=finishIdeal(line,doc,re,baseline,choice.factor==0)
    if ready then
      if choice.factor==0 and M.sameShape(ready,line.doc) then ready=line.doc end
      local stamp=M.stamp(ready,guard,re,cat,ctx,line.closed)
      recent[#recent+1]={hash=stamp,mesh=re~=nil,model=setmetatable({re},{__mode='v'})}
      if #recent>12 then table.remove(recent,1) end
      return ready,nil,post,stamp
    end
    reason=why or reason
  end
  return nil,reason
  end
  -- Nouveau calcul : courbure minimale entre les bornes, lignes droites et freinage, réglage fin au temps au tour
  -- (src/core/ideal_solver, d'après Track Line Editor). Les points du fichier restent les mêmes.
  local xs,zs=buf(),buf()
  for i=0,n-1 do xs[i],zs[i]=p[i].x,p[i].z end
  -- Une ligne dont l'arrivée est loin du départ est résolue ouverte, même si le tracé n'est pas marqué A2B.
  local loop=line.closed and not require('src/core/diagnostics/d01').isOpen(line)
  local solved,detail=pcall(require('src/core/ideal_solver').solve,{n=n,closed=loop,x=xs,z=zs,nx=nx,nz=nz,
    s=line.s,total=loop and line.total or line.s[n-1],lo=lo,hi=hi,params=model})
  local refused
  if solved then
    local ready,why,post,stamp=finish(detail)
    if ready then return ready,why,post,stamp end
    refused=why
  else
    require('src/core/log').warn('ideal.solver',{error=tostring(detail)})
  end
  local ready,why,post,stamp=finish(legacy())
  if ready then return ready,why,post,stamp end
  return nil,refused or why
end

-- Hysteresis with distance-based merging, including across the lap seam.
-- Build the same candidates for the overlay and the write operation.
function M.predicted(line,ctx,cat)
  local n=line.n
  local cfg=speed.params(cat,ctx.calib)
  local prof=speed.profile(line,cat,{calib=ctx.calib,drs=ctx.drs})
  local active,base={},nil
  local limit=math.max(1,cfg.dMax)
  for i=0,n-1 do
    active[i]=prof.ax[i]<-0.09*limit
    if active[i] then base=i end
  end
  local out={}
  if not base then return out end
  local prev=base
  if not line.closed then base,prev=-1,nil end
  for k=1,n do
    local i=(base+k)%n
    if active[i] then
      local a=prev and (prev+1)%n or i
      local gap=line:forward(line.s[a],line.s[i])
      if a~=i and gap<math.min(10,prof.v[i]*0.22) and prof.v[i]-prof.v[a]<0.6 then
        for j=0,(i-a)%n-1 do active[(a+j)%n]=true end
      end
      prev=i
    end
  end
  base=nil
  for i=0,n-1 do if not active[i] then base=i;break end end
  if not base then return out end
  if not line.closed then base=-1 end
  local start,peak
  for k=1,n do
    local i=(base+k)%n
    if active[i] then
      if not start then start,peak=k,0 end
      peak=math.max(peak,-prof.ax[i]/limit)
    elseif start then
      local a=(base+start)%n
      local len=line:forward(line.s[a],line.s[i])
      local loss=prof.v[a]-prof.v[i]
      if len>=4 and len<line.total*0.49 and loss>=1.8 and peak>=0.18 and loss>=0.04*prof.v[a] then
        out[#out+1]={a=a,b=(i-1)%n,count=k-start,len=len}
      end
      start=nil
    end
    if k%1024==0 then platform.yield() end
  end
  return out,prof,limit
end

function M.brakes(line,ctx,cat)
  local zones,prof,limit=M.predicted(line,ctx,cat)
  local index=require('src/core/brake_zones').index(line)
  local n=line.n
  local doc,added=nil,0
  for _,z in ipairs(zones) do
    local free=true
    for j=-1,z.count do
      local i=z.a+j
      if (line.closed or (i>=0 and i<n)) and index.owner[i%n] then free=false;break end
    end
    if free then
      for _,dir in ipairs({1,-1}) do
        for j=1,n-1 do
          if not line.closed and (z.a+dir*j<0 or z.a+dir*j>=n) then break end
          local ix=(z.a+dir*j)%n
          local span=dir==1 and line:forward(line.s[z.a],line.s[ix]) or line:forward(line.s[ix],line.s[z.a])
          if span>=8 then break end
          if index.owner[ix] then free=false;break end
        end
      end
    end
    if free then
      doc=doc or spline.clone(line.doc)
      for j=0,z.count-1 do
        local i=(z.a+j)%n
        local d=line:forward(line.s[z.a],line.s[i])
        local ramp=math.min(1,0.55+d/math.max(2,prof.v[i]*0.18),0.18+(z.len-d)/math.max(3,prof.v[i]*0.35))
        local v=doc.extra[i].v
        v[F.brake]=clamp(-prof.ax[i]/limit*ramp,0.08,1)
        v[F.gas]=0
      end
      added=added+1
    end
  end
  if not doc then return nil,#zones>0 and 'studio.brakesCovered' or 'course.noBrake' end
  return doc,nil,added
end
return M
