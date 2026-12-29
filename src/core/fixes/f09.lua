-- Adaptive C1 joins for entry and exit, preserving sample indices.
local spline = require('src/core/spline_io')
local geometry = require('src/core/geometry')
local edit = require('src/core/edit')
local d09 = require('src/core/diagnostics/d09')
local d04 = require('src/core/diagnostics/d04')

local M = {}

-- Longueur ajustée à l'extrémité : celle de D09 (PDR §9 : 30 m), partagée pour rester cohérente avec le contrôle.
M.JOIN_M = d09.JOIN_M -- m

-- Vue géométrique d'un document : celle du contexte si elle décrit bien ce document, sinon une vue neuve.
local function lineOf(view, doc, closed)
  if view and view.doc == doc then
    return view
  end
  return geometry.line(doc, closed)
end

---Applique F09 à une copie du bundle.
---@param bundle table      -- { fast, pit, hints } ; jamais modifié
---@param problem table     -- problème D09 (metrics.endpoint = 'entry' | 'exit')
---@param ctx table?        -- contexte du diagnostic (vues fast/pit réutilisées si elles correspondent)
---@param intensity number? -- 0–1 (défaut 1) : part du décalage appliquée
---@return table? newBundle, table diffOrReason
function M.apply(bundle, problem, ctx, intensity)
  if not bundle or not bundle.pit then
    return nil, { key = 'fix.F09.noPit' }
  end
  if not bundle.fast then
    return nil, { key = 'fix.F09.noFast' }
  end
  local endpoint = problem and problem.metrics and problem.metrics.endpoint
  if endpoint ~= 'entry' and endpoint ~= 'exit' then
    return nil, { key = 'fix.F09.badProblem' }
  end
  intensity = math.max(0, math.min(1, tonumber(intensity) or 1))
  ctx = ctx or {}
  local pit = lineOf(ctx.pit, bundle.pit, false)
  local fast = lineOf(ctx.fast, bundle.fast, true)
  local n = pit.n
  local length = pit.s[n - 1]
  if n<6 or length<2*M.JOIN_M then
    return nil,{key='fix.F09.tooShort',params={len=length,min=2*M.JOIN_M}}
  end
  local dir=endpoint=='entry' and 1 or -1
  local iEnd=dir==1 and 0 or n-1
  local pr=d09.measure(pit,fast,iEnd)
  local maxLen=math.min(135,length*0.48)
  if pr.dy>3 or pr.dist>math.min(32,maxLen*0.48) then return nil,{key='fix.F09.manual'} end
  local rs=ctx.realEdges
  local re=rs and rs.state=='ready' and rs.result
  local function at(k) return iEnd+dir*k end
  local function dist(k) return math.abs(pit.s[at(k)]-pit.s[iEnd]) end
  if pr.dist>20 then return nil,{key='fix.F09.kink',params={gap=pr.dist,len=maxLen}} end
  local function attempt(k,lead,cosine)
    local s=pr.s-dir*lead
    local x,y,z=fast:pointAt(s)
    local ax,ay,az=fast:pointAt(s+dir*1.5)
    local bx,by,bz=pit:pos(at(k))
    local cx,cy,cz=pit:pos(at(k+1))
    local size=dist(k)
    local chord=math.sqrt((bx-x)^2+(bz-z)^2)
    if chord<0.55*size or chord>1.65*size or (ax-x)*(bx-x)+(az-z)*(bz-z)<0 then return end
    local scale=chord/math.max(0.01,pit:dist(at(k),at(k+1)))
    local function curve(a,b,c,d,t)
      return a+(c-a)*t*t*(3-2*t)+(b-a)*chord/1.5*t*(1-t)^2+(d-c)*scale*t*t*(t-1)
    end
    local doc=spline.clone(bundle.pit)
    local x0,y0,z0=pit:pos(iEnd)
    for j=0,k-1 do
      local t=dist(j)/size
      local p=doc.points[at(j)]
      local xx,yy,zz=curve(x,ax,bx,cx,t),curve(y,ay,by,cy,t),curve(z,az,bz,cz,t)
      if cosine then
        local w=0.5*(1+math.cos(math.pi*dist(j)/M.JOIN_M))
        xx,yy,zz=p.x+w*(x-x0),p.y+w*(y-y0),p.z+w*(z-z0)
      end
      if re and re.index then
        local key,h=require('src/core/track_edges').surfaceAt(re.index,xx,yy,zz)
        local prop=key and re.keys and re.keys[key]
        if prop and prop.declared and not prop.valid and not key:find('PIT') then return end
        if h and math.abs(h-yy)<0.6 and j>0 then yy=h end
      end
      p.x,p.y,p.z=p.x+(xx-p.x)*intensity,p.y+(yy-p.y)*intensity,p.z+(zz-p.z)*intensity
    end
    local i0,i1=math.min(iEnd,at(k)),math.max(iEnd,at(k))
    if cosine then i0,i1=math.min(iEnd,at(k-1)),math.max(iEnd,at(k-1)) end
    edit.refresh(doc,false,i0,i1)
    local after=geometry.line(doc,false)
    local join=d09.measure(after,fast,iEnd)
    if intensity>=0.999 and (join.issue or join.angle>12) then return end
    for j=0,k-1 do
      local a,b=at(j),at(j+1)
      local ds=after:dist(a,b)
      if ds<0.01 or ds>math.max(5,pit:dist(a,b)*1.8)
        or math.abs(doc.points[b].y-doc.points[a].y)>0.26*ds+0.12
        or math.abs(after:headingChange(b))>math.abs(pit:headingChange(b))+math.rad(3)
        or math.abs(after:headingChange(b))>math.max(d04.HEADING_MAX_RAD,
          math.abs(pit:headingChange(b)))+1e-5 then return end
    end
    local out={}
    for key,v in pairs(bundle) do out[key]=v end
    out.pit=doc
    return out,{files={'pit_lane'},sFrom=pit.s[i0],sTo=pit.s[i1],geometryChanged=true,pointCountChanged=false}
  end
  if pr.angle<=10 then
    local k=0
    while k<n-2 and dist(k)<M.JOIN_M do k=k+1 end
    if k>=4 then
      local out,diff=attempt(k,0,true)
      if out then return out,diff end
    end
  end
  local prev
  for _,len in ipairs({math.min(30,math.max(14,pr.dist*5)),30,45,65,90,135}) do
    local k=0
    while k<n-2 and dist(k+1)<=math.min(maxLen,len) do k=k+1 end
    if k>=3 and k~=prev and dist(k)>1 then
      prev=k
      for _,lead in ipairs({0,dist(k)*0.12,dist(k)*0.25}) do
        local out,diff=attempt(k,lead)
        if out then return out,diff end
      end
    end
  end
  return nil,{key='fix.F09.kink',params={gap=pr.dist,len=maxLen}}
end
return M
