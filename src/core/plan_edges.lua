-- Transverse measurements in metres. Drawing changes AI widths only.
local spline=require('src/core/spline_io')
local te=require('src/core/track_edges')
local platform=require('src/core/platform')
local F=spline.F
local M={}
local function field(side) return side>0 and F.sideLeft or F.sideRight end
local limits=require('src/core/track_limits')
local valid=limits.validSide
local function original(line,i,side)
  local v=line.saved
  if not v or v.n~=line.n then return end
  local p=v.points[i]
  local x,y,z=line:pos(i)
  local nx,nz=line:leftNormal(i)
  if math.abs(p.y-y)>1.5 or math.abs((p.x-x)*nz-(p.z-z)*nx)>4 then return end
  local w=v.extra[i].v[field(side)]
  if valid(w) then
    w=w+side*((p.x-x)*nx+(p.z-z)*nz)
    if valid(w) then return w end
  end
end
function M.guide(line,i,side,re)
  local nx,nz=line:leftNormal(i)
  local x,y,z=line:pos(i)
  local uncertain=false
  if re and re.index then
    local defs=re.keys or {}
    local function on(t)
      local k,h=te.surfaceAt(re.index,x+side*nx*t,y,z+side*nz*t)
      if not k or not h or math.abs(h-y)>1.6 then return nil end
      local prop=defs[k]
      if not prop then return nil end
      if prop.declared or (prop.declared==nil and prop.valid~=nil) then return prop.valid end
      return (prop.friction or 0)>=0.85 and k~='WALL'
    end
    if on(0) then
      local last=0
      for j=1,80 do
        local t=j*0.25
        local sample=on(t)
        if sample==nil then uncertain=true;break end
        if not sample then
          local confirm=on(t+0.1)
          if confirm==nil then uncertain=true;break end
          if confirm==false then
            for _=1,5 do
              local m=(last+t)/2
              local hit=on(m)
              if hit==nil then uncertain=true;break end
              if hit then last=m else t=m end
            end
            if not uncertain and last>=0.1 then return last,'mesh' end
            break
          end
        else last=t end
      end
    end
  end
  -- Reuse measured widths only for the exact geometry to which they belong.
  if not uncertain and re and not re.index and re.usable and re.origin and re.origin.doc==line.doc then
    local values=side>0 and re.left or re.right
    if values and valid(values[i]) and values[i]<=20 then return values[i],'mesh' end
  end
  local w=original(line,i,side) or line.doc.extra[i].v[field(side)]
  if valid(w) then return w,'file' end
end

function M.point(line,x,z,side,re,snap)
  local pr=line:project(x,z)
  local i=(pr.i+(pr.t>0.5 and 1 or 0))%line.n
  local w=side*pr.lateral
  local source
  if w<=0 then return end
  if snap then
    local g,k=M.guide(line,i,side,re)
    if g and math.abs(g-w)<=snap then w,source=g,k end
  end
  if not valid(w) or w>20 then return end
  local px,py,pz=line:pos(i)
  local nx,nz=line:leftNormal(i)
  return {x=px+side*nx*w,y=py,z=pz+side*nz*w,i=i,w=w,source=source}
end

-- Follow the local normal along the road, including strokes across lap zero.
function M.stroke(line,points,side,re,snap,straight)
  local doc=spline.clone(line.doc)
  local k=field(side)
  local samples=0
  for j=2,#points do
    local a,b=points[j-1],points[j]
    local span=(b.i-a.i)%line.n
    local dir=1
    if not line.closed then
      dir=b.i<a.i and -1 or 1
      span=math.abs(b.i-a.i)
    elseif span>line.n/2 then dir=-1;span=line.n-span end
    if span>0 then
      local length=line:forward(line.s[a.i],line.s[b.i])
      if dir<0 then length=line.closed and line.total-length or -length end
      if length>math.max(100,4*((a.x-b.x)^2+(a.z-b.z)^2)^0.5) then return nil,'course.badStroke' end
      for m=0,span do
        local i=(a.i+dir*m)%line.n
        local t=m/span
        local w=a.w+(b.w-a.w)*t*t*(3-2*t)
        if straight then
          local x,_,z=line:pos(i)
          local nx,nz=line:leftNormal(i)
          local dx,dz=b.x-a.x,b.z-a.z
          local det=nx*dz-nz*dx
          if math.abs(det)<1e-6 then return nil,'course.badStroke' end
          w=side*((a.x-x)*dz-(a.z-z)*dx)/det
          if not valid(w) or w>20 then return nil,'course.badStroke' end
        end
        if snap then
          local g=M.guide(line,i,side,re)
          if g and g<=20 and (math.abs(w-g)<=snap or (a.source and b.source)) then w=g end
        end
        doc.extra[i].v[k]=w
        samples=samples+1
        if samples%256==0 then platform.yield() end
      end
    end
  end
  if samples<2 then return nil,'few' end
  return doc
end

function M.complete(line,re,width,side,align,restore,locked)
  width=math.max(3,math.min(40,tonumber(width) or 10))
  local doc=spline.clone(line.doc)
  local estimated,physical,retained=0,0,0
  local sources={[1]={},[-1]={}}
  for sign=-1,1,2 do
    if not side or sign==side then
      local f=field(sign)
      local missing={}
      for i=0,line.n-1 do
        local v=doc.extra[i].v
        local old=v[f]
        if locked and locked[i] then retained=retained+1
        elseif align or restore or not valid(old) or (not side and not limits.usable(v[F.sideLeft],
          v[F.sideRight]) and valid(v[field(-sign)])) then
          local w,src
          if not align then w=original(line,i,sign) end
          if w then src='original' else w,src=M.guide(line,i,sign,re) end
          if w and w<=20 and src=='mesh' then v[f]=w;physical=physical+1;sources[sign][i]='physical'
          elseif src=='original' then v[f]=w;retained=retained+1
          elseif valid(old) then retained=retained+1
          elseif valid(w) then v[f]=w;retained=retained+1
          else missing[#missing+1]=i end
        else retained=retained+1 end
        if i%256==0 then platform.yield() end
      end
      local fill={}
      for _,i in ipairs(missing) do
        local function find(dir)
          for j=1,math.min(80,line.n-1) do
            local q=(i+dir*j)%line.n
            local w=doc.extra[q].v[f]
            local gap=math.abs(line.s[q]-line.s[i])
            gap=math.min(gap,line.total-gap)
            if gap>60 then break end
            if valid(w) then return w,gap end
          end
        end
        local l,dl=find(-1)
        local r,dr=find(1)
        local other=doc.extra[i].v[field(-sign)]
        fill[i]=l and r and (dl+dr)>0 and (l*dr+r*dl)/(dl+dr) or l or r or
          (valid(other) and math.max(0.5,width-other) or width/2)
        estimated=estimated+1;sources[sign][i]="estimated"
      end
      for i,w in pairs(fill) do doc.extra[i].v[f]=math.min(20,w) end
    end
  end
  local info={estimated=estimated,physical=physical,retained=retained}
  if not side then
    for i=0,line.n-1 do
      local v,old=doc.extra[i].v,line.doc.extra[i].v
      if not (locked and locked[i]) and not limits.usable(v[F.sideLeft],v[F.sideRight]) then
        local keep=limits.usable(old[F.sideLeft],old[F.sideRight])
        for sign=-1,1,2 do
          local k=field(sign)
          local src=sources[sign][i] or 'retained'
          local dest=keep and 'retained' or 'estimated'
          info[src]=info[src]-1;info[dest]=info[dest]+1
          v[k]=keep and old[k] or width/2
        end
      end
    end
  end
  return doc,info
end

-- Reproject the corridor onto a manually drawn centreline rather than
-- assigning the default width everywhere.
function M.transfer(old,doc)
  local line=require('src/core/geometry').line(doc,true)
  for i=0,line.n-1 do
    local x,y,z=line:pos(i)
    local pr=old:project(x,z)
    local _,h=old:pointAt(pr.s)
    local ax,az=old:leftNormal(pr.i)
    local nx,nz=line:leftNormal(i)
    local dot=ax*nx+az*nz
    if pr.dist<22 and math.abs(y-h)<2 and math.abs(dot)>0.7 then
      for sign=-1,1,2 do
        local s=dot>0 and sign or -sign
        local w=old:extraAt(pr.s,field(s))
        local v=(w-s*pr.lateral)/math.abs(dot)
        if valid(w) and valid(v) and v<=20 then doc.extra[i].v[field(sign)]=v end
      end
    end
    if i%256==0 then platform.yield() end
  end
  return doc
end
return M
