-- Strict limits based on IS_VALID_TRACK physical surfaces, separate from inferred AI widths.
local te=require('src/core/track_edges')
local spline=require('src/core/spline_io')
local geometry=require('src/core/geometry')
local platform=require('src/core/platform')
local edit=require('src/core/edit')
local F=spline.F
local M={}
local binio=require('src/core/binio')
local function side(v) return v and v>=0.09999 and v<=20.00001 end
local function usable(l,r) return side(l) and side(r) and l+r>=2.49999 end
M.validSide,M.usable=side,usable
local function mismatch(l,r,a,b)
  -- Widths are stored as floats. Exactly 50 cm is inside the tolerance.
  -- Seul un bord du fichier PLUS LARGE que la piste valide compte (22/12/2026) : un bord plus étroit est prudent.
  -- Les surfaces valides comprennent vibreurs et dégagements asphaltés (Spa, Bus Stop : 14 m ; Vallelunga Club :
  -- 18 m) ; y recaler les bords les élargissait, et les IA de la copie Spa WHK partaient en tête-à-queue sur ces
  -- passages (essai AdvancedIA du 22/12/2026).
  return l-a>0.50001 or r-b>0.50001
end
function M.available(re)
  if not (re and re.index and re.keys) then return false end
  for k,v in pairs(re.keys) do
    if v.valid and v.declared~=false and k~='WALL' then return true end
  end
  return false
end

-- Cache only physical observations. A width-only edit can reuse them but
-- neither the previous widths nor the previous issue counts are reused.
local function observations(line,re,prior)
  local cache=prior and prior.measurements
  if cache and cache.index==re.index and cache.keys==re.keys and cache.n==line.n
      and cache.sign==geometry.SIDE_SIGN and cache.closed==line.closed
      and (cache.points==line.doc.points or binio.memeq(cache.points,line.doc.points,line.n*spline.POINT_SIZE)) then
    return cache,true
  end
  return {points=line.doc.points,n=line.n,index=re.index,keys=re.keys,sign=geometry.SIDE_SIGN,
    closed=line.closed,left={},right={},state={}},false
end

function M.file(line,countsOnly)
  local r={points={},measured=0,estimated=0,unknown=0,outside=0,mismatch=0,groups={},
    estimatedBorders={},borders={},fileOnly=true,left=0,right=0}
  local pieces={}
  local gap=false
  for i=0,line.n-1 do
    local v=line.doc.extra[i].v
    local l,b=v[F.sideLeft],v[F.sideRight]
    local left,right=side(l),side(b)
    if left then r.left=r.left+1 end
    if right then r.right=r.right+1 end
    if usable(l,b) then r.estimated=r.estimated+1;gap=false
    else
      if not gap then r.groups[#r.groups+1]={i=i,kind='missing'} end
      gap=true;r.unknown=r.unknown+1
    end
    if not countsOnly then
      local x,_,z=line:pos(i)
      local nx,nz=line:leftNormal(i)
      for sign=-1,1,2 do
        if (sign==1 and left) or (sign==-1 and right) then
          local piece=pieces[sign]
          if not piece then piece={};pieces[sign]=piece;table.insert(r.estimatedBorders,piece) end
          local w=sign==1 and l or -b
          piece[#piece+1]={x=x+w*nx,z=z+w*nz}
        else pieces[sign]=nil end
      end
    end
  end
  return r
end
function M.analyse(line, re, correct, prior, scope)
  if not line or not re or not re.index or not re.keys then return nil,'maj.limitsUnavailable' end
  local valid={}
  for k,v in pairs(re.keys) do if v.valid and v.declared~=false and k~='WALL' then valid[k]=true end end
  if not next(valid) then return nil,'maj.limitsUnavailable' end
  local result={points={}, borders={}, outside=0, mismatch=0, unknown=0, corrected=0}
  local doc=correct and spline.clone(line.doc) or nil
  local moved={}
  local samples={}
  local cache,reuse=observations(line,re,prior)
  result.measurements=cache
  result.measured=0
  local function surface(x,y,z)
    local k,h=te.surfaceAt(re.index,x,y,z)
    if not k or not h or math.abs(h-y)>1.5 or not re.keys[k] or re.keys[k].declared==false then return nil end
    return valid[k]==true,h,k
  end
  local function isValid(x,y,z) return surface(x,y,z)==true end
  local function measure(x,y,z,nx,nz)
    for j=1,201 do
      local m=j*0.1
      local good=surface(x+nx*m,y,z+nz*m)
      if good==nil then return nil end
      if not good then
        -- Confirmer le bord sur un second point pour éviter les coutures du maillage.
        if surface(x+nx*(m+0.1),y,z+nz*(m+0.1))~=false then return nil end
        -- Resolve a confirmed transition to a few millimetres. Keep the
        -- valid side of the bracket, including at the 20 m storage limit.
        local lo,hi=m-0.1,m
        for _=1,5 do
          local d=(lo+hi)*0.5
          local hit=surface(x+nx*d,y,z+nz*d)
          if hit==nil then return nil end
          if hit then lo=d else hi=d end
        end
        if lo<=20.00001 then return math.min(20,lo) end
        return nil
      end
    end
  end
  for i=0,line.n-1 do
    local x,y,z=line:pos(i)
    local nx,nz=line:leftNormal(i)
    local ev=line.doc.extra[i].v
    local good=cache.state[i]
    if not reuse then
      good=surface(x,y,z)
      cache.state[i]=good
    end
    local q={outside=good==false,sl=ev[F.sideLeft],sr=ev[F.sideRight]}
    samples[i]=q
    if not good then
      if good==false then result.outside=result.outside+1 end
      if correct=='relocate' and good==false then
        local ax,ay,az=line:pos(i-1); local bx,by,bz=line:pos(i+1)
        if isValid(ax,ay,az) and isValid(bx,by,bz) then
          local function segment(px,py,pz,qx,qy,qz)
            local length=math.sqrt((qx-px)^2+(qz-pz)^2)
            if length>8 then return false end
            for j=0,math.max(1,math.ceil(length/0.25)) do
              local t=j/math.max(1,math.ceil(length/0.25))
              if not isValid(px+(qx-px)*t,py+(qy-py)*t,pz+(qz-pz)*t) then return false end
            end
            return true
          end
          local chosen
          for j=1,20 do
            for _,dir in ipairs({-1,1}) do
              local dx,dz=nx*dir*j*0.1,nz*dir*j*0.1
              local onTrack,height=surface(x+dx,y,z+dz)
              if onTrack and height and math.abs(height-y)<0.6
                 and isValid(x+dx+nx*dir*0.3,height,z+dz+nz*dir*0.3)
                 and isValid(x+dx-nx*dir*0.3,height,z+dz-nz*dir*0.3)
                 and segment(ax,ay,az,x+dx,height,z+dz) and segment(x+dx,height,z+dz,bx,by,bz) then
                chosen={x+dx,height,z+dz}; break
              end
            end
            if chosen then break end
          end
          if chosen then
            local pp=doc.points[i]; pp.x,pp.y,pp.z=chosen[1],chosen[2],chosen[3]
            moved[#moved+1]=i
          end
        end
      end
    else
      local l,r=cache.left[i],cache.right[i]
      if not reuse then
        l,r=measure(x,y,z,nx,nz),measure(x,y,z,-nx,-nz)
        cache.left[i],cache.right[i]=l,r
      end
      if side(l) then q.l=l end
      if side(r) then q.r=r end
      if q.l and q.r and not usable(q.l,q.r) then q.l,q.r=nil,nil end
      if q.l and q.r then result.measured=result.measured+1 end
    end
    if i%8==0 then platform.yield() end
  end
  if #moved>0 then
    edit.refresh(doc,true,0,doc.n-1)
    -- Relocation rotates the normals of both neighbours as well.
    local affected={}
    for _,i in ipairs(moved) do
      for j=-1,1 do
        if line.closed or i+j>=0 and i+j<line.n then affected[(i+j)%line.n]=true end
      end
    end
    local post,why,aligned=M.analyse(geometry.line(doc,true),re,'sync',nil,affected)
    if not post then return nil,why end
    for _,i in ipairs(moved) do
      local m=post.measurements
      if not m.state[i] or not usable(m.left[i],m.right[i]) then return nil,'maj.limitUnsafe' end
    end
    if post.outside>result.outside-#moved then return nil,'maj.limitUnsafe' end
    post.corrected=#moved
    return post,nil,aligned or doc
  end
  -- Keep measured and saved widths separate. Interpolate only a bounded gap
  -- between reliable neighbours, by arc length. Never cross an off-track point.
  local function estimate(i,k,field)
    local function find(step)
      local dist=0
      for j=1,math.min(256,line.n-1) do
        local ix=i+j*step
        if not line.closed and (ix<0 or ix>=line.n) then break end
        ix=ix%line.n
        local q=samples[ix]
        dist=dist+line:dist(ix-step,ix)
        if q.outside or dist>75 then break end
        local v=q[k] or (usable(q.sl,q.sr) and q[field])
        if v then return v,dist,ix end
      end
    end
    local left,a,ia=find(-1)
    local right,b,ib=find(1)
    if left and right and ia~=ib and a+b>0 and a+b<=100 then return (left*b+right*a)/(a+b) end
  end
  result.estimatedBorders={}
  result.estimated=0
  local function issue(i,kind)
    result.points[#result.points+1]={i=i,kind=kind}
  end
  for i=0,line.n-1 do
    local q=samples[i]
    if q.outside then issue(i,'outside')
    else
      local measured=usable(q.l,q.r)
      local stored=usable(q.sl,q.sr)
      local l,r=q.sl,q.sr
      local sync=correct=='sync' and (not scope or scope[i])
      local fill=(correct=='fill' or sync) and not stored
      local adjust=stored and measured and ((correct==true and mismatch(l,r,q.l,q.r)) or
          (sync and (l-q.l>0.00001 or r-q.r>0.00001)))
      if doc and (fill or adjust) then
        -- Recalage : jamais d'élargissement d'un bord déjà enregistré.
        local a=q.l and (adjust and math.min(l,q.l) or q.l) or (side(l) and l) or estimate(i,'l','sl')
        local b=q.r and (adjust and math.min(r,q.r) or q.r) or (side(r) and r) or estimate(i,'r','sr')
        -- Repli sur la largeur mesurée entière : seulement pour remplir un bord absent, jamais pour recaler.
        if not usable(a,b) and not adjust then
          a=q.l or estimate(i,'l','sl')
          b=q.r or estimate(i,'r','sr')
        end
        if usable(a,b) then
          local ev=doc.extra[i].v
          ev[F.sideLeft],ev[F.sideRight]=a,b
          l,r=ev[F.sideLeft],ev[F.sideRight]
          if usable(l,r) then
            result.corrected=result.corrected+1
            stored=true
          else
            l,r=q.sl,q.sr
            ev[F.sideLeft],ev[F.sideRight]=l,r
          end
        end
      end
      if not stored then
        result.unknown=result.unknown+1
        issue(i,'missing')
      elseif measured and mismatch(l,r,q.l,q.r) then
        result.mismatch=result.mismatch+1
        issue(i,'width')
      end
      if measured then q.drawL,q.drawR=q.l,q.r
      elseif stored then
        q.drawL,q.drawR,q.fallback=l,r,true
        result.estimated=result.estimated+1
      end
    end
    if i%128==0 then platform.yield() end
  end
  -- Join the last and first samples on a closed loop. Group contiguous
  -- segments of one quality instead of emitting two polylines per point.
  local lastL,lastR,lastFallback,groupL,groupR,kind
  for j=0,line.n-(line.closed and 0 or 1) do
    local i=j%line.n
    local q=samples[i]
    if q.drawL then
      local x,_,z=line:pos(i)
      local nx,nz=line:leftNormal(i)
      local a={x=x+nx*q.drawL,z=z+nz*q.drawL}
      local b={x=x-nx*q.drawR,z=z-nz*q.drawR}
      if lastL then
        local dest=(q.fallback or lastFallback) and result.estimatedBorders or result.borders
        if kind~=dest then
          groupL,groupR,kind={lastL},{lastR},dest
          dest[#dest+1]=groupL
          dest[#dest+1]=groupR
        end
        groupL[#groupL+1],groupR[#groupR+1]=a,b
      end
      lastL,lastR,lastFallback=a,b,q.fallback
    else lastL,lastR,kind=nil,nil,nil end
    if j%1024==0 then platform.yield() end
  end
  result.groups={}
  local last
  for _,q in ipairs(result.points) do
    if not last or q.i>last.i+1 or q.kind~=last.kind then result.groups[#result.groups+1]=q end
    last=q
  end
  if line.closed and #result.groups>1 and result.points[1].i==0 and last.i==line.n-1
    and last.kind==result.points[1].kind then
    table.remove(result.groups,1)
  end
  if result.corrected>0 then cache.points=doc.points end
  return result, nil, result.corrected>0 and doc or nil
end
return M
