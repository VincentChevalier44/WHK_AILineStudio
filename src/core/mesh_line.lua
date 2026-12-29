-- Offline draft from a clean, closed road mesh. Deliberately rejects branching/ambiguous layouts.
-- Vertices are welded in 3D so bridges do not join. Two road boundary loops are required.
local te=require('src/core/track_edges')
local paths=require('src/core/paths')
local platform=require('src/core/platform')
local kn5=require('src/core/kn5_io')
local M={}
local function distance(a,b)
  return math.sqrt((a.x-b.x)^2+(a.y-b.y)^2+(a.z-b.z)^2)
end
local function fail() return nil,'maj.genUnavailable' end
local function metric(loop)
  local s={0}
  local length=0
  for i=1,#loop do length=length+distance(loop[i],loop[i%#loop+1]); s[i+1]=length end
  return s,length
end
local function sample(loop,s,length,d)
  d=d%length
  local lo,hi=1,#loop
  while lo<hi do local mid=math.floor((lo+hi+1)/2); if s[mid]<=d then lo=mid else hi=mid-1 end end
  local a,b=loop[lo],loop[lo%#loop+1]
  local t=(d-s[lo])/math.max(1e-8,s[lo+1]-s[lo])
  return {x=a.x+(b.x-a.x)*t,y=a.y+(b.y-a.y)*t,z=a.z+(b.z-a.z)*t}
end
function M.boundaries(meshes)
  local verts,ids,edges,adj={},{},{},{}
  local ntri=0
  local function vertex(p)
    local key=('%d:%d:%d'):format(math.floor(p.x*50+0.5),math.floor(p.y*50+0.5),math.floor(p.z*50+0.5))
    local id=ids[key]
    if not id then id=#verts+1;ids[key]=id;verts[id]={x=p.x,y=p.y,z=p.z} end
    return id
  end
  local function edge(a,b)
    if a==b then return end
    if a>b then a,b=b,a end
    local k=a*1000000+b
    local e=edges[k]
    if e then e.n=e.n+1 else edges[k]={a=a,b=b,n=1} end
  end
  for _,m in ipairs(meshes) do
    local mesh=m.mesh
    ntri=ntri+math.floor(mesh.nIdx/3)
    if ntri>300000 then return fail() end
    local map={}
    for i=0,mesh.n-1 do map[i]=vertex(mesh.v[i]); if #verts>=1000000 then return fail() end end
    for i=0,mesh.nIdx-3,3 do
      local a,b,c=map[mesh.idx[i]],map[mesh.idx[i+1]],map[mesh.idx[i+2]]
      if a~=b and b~=c and a~=c then edge(a,b);edge(b,c);edge(c,a) end
      if i%15000==0 then platform.yield() end
    end
  end
  local function connect(a,b) adj[a]=adj[a] or {}; adj[a][#adj[a]+1]=b end
  for _,e in pairs(edges) do
    if e.n==1 then connect(e.a,e.b);connect(e.b,e.a)
    elseif e.n>2 then return fail() end
  end
  local loops,seen={},{}
  for id,neighbors in pairs(adj) do
    if #neighbors~=2 then return fail() end
    if not seen[id] then
      local loop,cur,prev={},id,nil
      repeat
        if seen[cur] or not adj[cur] or #adj[cur]~=2 then return fail() end
        seen[cur]=true;loop[#loop+1]=verts[cur]
        local nextId=adj[cur][1]==prev and adj[cur][2] or adj[cur][1]
        prev,cur=cur,nextId
      until cur==id
      local _,len=metric(loop)
      if len>100 then loops[#loops+1]={pts=loop,len=len} end
    end
  end
  table.sort(loops,function(a,b)return a.len>b.len end)
  if #loops~=2 or loops[2].len/loops[1].len<0.7 then return fail() end
  return loops
end
function M.fromMeshes(meshes, anchors)
  local start=anchors.AC_START_0 or anchors.AC_START_1
  if not start or math.abs(start.fx)+math.abs(start.fz)<0.5 then return fail() end
  local gate=start
  if anchors.AC_TIME_0_L and anchors.AC_TIME_0_R then
    local a,b=anchors.AC_TIME_0_L,anchors.AC_TIME_0_R
    gate={x=(a.x+b.x)/2,y=(a.y+b.y)/2,z=(a.z+b.z)/2}
  end
  local loops=M.boundaries(meshes)
  if not loops then return fail() end
  local a,b=loops[1].pts,loops[2].pts
  local sa,la=metric(a); local sb,lb=metric(b)
  if la>100000 then return fail() end
  local cell=12
  local bins={}
  local function key(x,z) return math.floor(x/cell)..':'..math.floor(z/cell) end
  local bn=math.ceil(lb/1.5)
  for i=0,bn-1 do
    local p=sample(b,sb,lb,i*lb/bn);p.i=i
    local k=key(p.x,p.z); bins[k]=bins[k] or {};bins[k][#bins[k]+1]=p
  end
  local index=te.buildIndex(meshes)
  if not index or index.n==0 or index.excluded>0 then return fail() end
  local center,n={},math.ceil(la/2)
  local last,dir,totalAdvance
  for i=0,n-1 do
    local p=sample(a,sa,la,i*la/n)
    local q,dist
    for dx=-3,3 do for dz=-3,3 do
      for _,v in ipairs(bins[key(p.x+dx*cell,p.z+dz*cell)] or {}) do
        local d=distance(p,v)
        if not dist or d<dist then q,dist=v,d end
      end
    end end
    if not q or dist<2 or dist>28 or math.abs(p.y-q.y)>3 then return fail() end
    if last then
      local jump=(q.i-last+bn/2)%bn-bn/2
      if math.abs(jump)>12 then return fail() end
      totalAdvance=(totalAdvance or 0)+jump
    end
    last=q.i
    local c={x=(p.x+q.x)/2,y=(p.y+q.y)/2,z=(p.z+q.z)/2,width=dist/2}
    local surface,h=te.surfaceAt(index,c.x,c.y,c.z)
    if not surface or math.abs(h-c.y)>1.5 then return fail() end
    c.y=h;center[#center+1]=c
    if i%100==0 then platform.yield() end
  end
  if math.abs(totalAdvance or 0)<bn*0.85 then return fail() end
  local best,bd
  for i,p in ipairs(center) do local d=distance(p,gate);if not bd or d<bd then best,bd=i,d end end
  if bd>25 then return fail() end
  local p,q=center[best],center[best%#center+1]
  local dot=(q.x-p.x)*start.fx+(q.z-p.z)*start.fz
  if math.abs(dot)<0.4*distance(p,q) then return fail() end
  dir=dot>0 and 1 or -1
  local track={}
  for i=0,#center-1 do track[i+1]=center[(best-1+i*dir)%#center+1] end
  local st,lt=metric(track)
  -- uniform sample in actual travel direction, verify physical surface and width at every sample.
  return require('src/core/line_generate').fromSampler(lt,function(f)
    local point=sample(track,st,lt,f*lt)
    local prev=sample(track,st,lt,f*lt-1);local after=sample(track,st,lt,f*lt+1)
    local tx,tz=after.x-prev.x,after.z-prev.z; local d=math.sqrt(tx*tx+tz*tz)
    if d<0.001 then return nil end
    local sign=require('src/core/geometry').SIDE_SIGN
    local nx,nz=sign*(-tz/d),sign*(tx/d)
    local k,h=te.surfaceAt(index,point.x,point.y,point.z)
    if not k or math.abs(h-point.y)>1 then return nil end
    local function width(s)
      for j=1,160 do
        local m=j*0.15
        local surface,hy=te.surfaceAt(index,point.x+nx*m*s,h,point.z+nz*m*s)
        if not surface or math.abs(hy-h)>2 then return (j-1)*0.15 end
      end
    end
    return point.x,h,point.z,width(1),width(-1)
  end)
end
function M.forLayout(layout,tracksDir)
  local circuitDir=layout.dir and ((layout.layout or '')=='' and layout.dir or paths.dirname(layout.dir))
    or paths.join(tracksDir,layout.circuit)
  if not circuitDir then return fail() end
  local root=paths.dirname(paths.dirname(tracksDir))
  local keys=te.layoutKeys(root,circuitDir,layout.dir)
  local match=te.keyMatcher(keys)
  local function want(name)
    local k=match(name)
    return k and keys[k].valid and k~='WALL'
  end
  local files,skipped=te.modelFiles(circuitDir,layout.circuit,layout.layout,want)
  if #skipped>0 then return fail() end
  local meshes,anchors={},{}
  for _,file in ipairs(files) do
    local res=kn5.load(file,want)
    if not res or res.partial then return fail() end
    for _,m in ipairs(res.meshes) do meshes[#meshes+1]={mesh=m,key=match(m.name)} end
    for k,v in pairs(res.anchors or {}) do if anchors[k] then return fail() end;anchors[k]=v end
  end
  if #meshes==0 then return fail() end
  return M.fromMeshes(meshes,anchors)
end
return M
