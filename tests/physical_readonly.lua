-- Windows. Lecture des modèles des tracés installés, sans copie ni modification d'un fichier du jeu.
-- luajit tests/physical_readonly.lua "D:\...\assettocorsa\content\tracks" [premier] [dernier]
package.path = './?.lua;' .. package.path
local scan = require('src/core/track_scan')
local paths = require('src/core/paths')
local track = require('src/core/track_edges')
local geometry = require('src/core/geometry')
local d02 = require('src/core/diagnostics/d02')
local d11 = require('src/core/diagnostics/d11')
local d13 = require('src/core/diagnostics/d13')
local d17 = require('src/core/diagnostics/d17')
local realfs = require('tests/realfs')
realfs.install()
local root = assert(arg[1], 'content/tracks')
local layouts = scan.listAll(root)
local first, last = tonumber(arg[2]) or 1, tonumber(arg[3]) or #layouts
assert(#layouts>0 and first>=1 and last>=first and last<=#layouts)
local totals = {}
local function count(name,n)
  totals[name]=(totals[name] or 0)+(n or 1)
end

local function nodes(anchors,pattern)
  local out={}
  for k,v in pairs(anchors or {}) do
    if k:match(pattern) then out[#out+1]=v end
  end
  if #out>0 then return out end
end

local function inspect(l)
  local b=scan.load(l)
  local state
  if b.fast then
    count('fast')
    state=track.forLayout(l,root,b.fast)
  else
    local re,err=track.compute({circuitDir=paths.join(root,l.circuit),circuit=l.circuit,
      layout=l.layout,layoutDir=l.dir,acRoot=paths.dirname(paths.dirname(root))},nil)
    state={state=re and 'ready' or 'error',result=re,err=err}
  end
  if state.state~='ready' then
    local reason=state.err and state.err.key or 'unknown'
    count('skip.'..reason)
    return 'SKIP',reason
  end
  local re=state.result
  assert(re and re.index and re.index.n>0 and re.index.n==re.index.n,'modèle sans triangle')
  count('ready')
  count('triangles',re.index.n)
  if re.partial then
    count('partial')
    assert(not re.usable,'modèle incomplet utilisé pour corriger les bords')
    count('skippedFiles',#(re.skippedModels or {}))
    count('failedFiles',#(re.failedModels or {}))
  end
  if re.usable then count('usable') end
  local index=re.index
  count('references',index.references)
  count('excluded',index.excluded)
  local v=index.P
  for i=0,index.n-1,math.max(1,math.floor(index.n/251)) do
    local j=i*9
    local x,y,z=v[j],v[j+1],v[j+2]
    local area=(v[j+3]-x)*(v[j+8]-z)-(v[j+6]-x)*(v[j+5]-z)
    if math.abs(area)>1e-4 then
      x,y,z=(x+v[j+3]+v[j+6])/3,(y+v[j+4]+v[j+7])/3,(z+v[j+5]+v[j+8])/3
      local key,height=track.surfaceAt(index,x,y,z)
      assert(key and math.abs(height-y)<0.001,'triangle absent à son barycentre ou écart de hauteur > 1 mm')
      count('centroids')
    end
  end
  local fast=re.origin
  local pit=b.pit and geometry.line(b.pit,false)
  local game={pitboxesDeclared=l.ui and l.ui.pitboxes}
  if not re.partial then
    game.pits=nodes(re.anchors,'^AC_PIT_%d+$')
    game.starts=nodes(re.anchors,'^AC_START_%d+$')
  end
  local ctx={fast=fast,pit=pit,game=game,realEdges=state}
  local grid=d11.check(b,ctx)
  if grid then count('D11') end
  local edge=d17.check(b,ctx)
  if edge then count('D17') end
  local zones=pit and d13.surfaces(pit,state)
  local nz=zones and #zones or 0
  if nz>0 then
    count('D13.physical')
    count('ranges',nz)
    if nz>1 then count('multi') end
    local previous=-1
    for _,z in ipairs(zones) do
      assert(z.sFrom>=0 and z.sFrom>=previous and z.sTo>z.sFrom and z.sTo<=pit.total)
      assert(z.first<=z.last and z.estimated and z.source=='surface')
      previous=z.sTo
    end
  end
  local speeds=d13.check(b,ctx)
  if speeds then
    count('D13')
    for _,q in ipairs(speeds) do assert(q.safe==false and q.metrics.zoneEstimated) end
  end
  -- Essai de centre physique indépendant de la déclaration des marges du fichier.
  local offsets
  if fast and re.usable and not re.partial and re.left and re.right then
    ctx.centre=function(s)
      local i=fast:locate(s)
      local a,c=re.left[i],re.right[i]
      if a>0 and c>0 then
        local x,_,z=fast:pos(i)
        local dx,dz=fast:leftNormal(i)
        return x+dx*(a-c)/2,z+dz*(a-c)/2
      end
    end
    offsets=d02.check(b,ctx)
    if offsets then
      count('centre')
      count('D02.windows',#offsets)
    end
  end
  return 'OK',table.concat({re.index.n, re.partial and 'partial' or 'full', re.usable and 'usable' or 'check',
    re.basis or '-', grid and #grid or '-', edge and #edge or '-', nz, speeds and #speeds or '-',
    offsets and #offsets or '-', index.levels,index.references,index.excluded,
    #(re.failedModels or {}),#(re.skippedModels or {})},'\t')
end

local failed=0
for i=first,last do
  local l=layouts[i]
  local began=os.clock()
  local ok,kind,detail=xpcall(function() return inspect(l) end,debug.traceback)
  local id=l.circuit..'/'..l.layout
  if ok then
    print(kind,i,id,detail,('%.3f'):format(os.clock()-began))
  else
    failed=failed+1
    print('FAIL',i,id,kind)
  end
  io.flush()
  collectgarbage('collect')
end
local keys={}
for key in pairs(totals) do keys[#keys+1]=key end
table.sort(keys)
for _,key in ipairs(keys) do print('total',key,totals[key]) end
print('layouts',last-first+1,'failures',failed)
assert(failed==0)
