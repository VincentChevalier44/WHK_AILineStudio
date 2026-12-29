-- Only normalize out-of-range controls. Do not infer missing speeds.
local spline=require('src/core/spline_io')
local platform=require('src/core/platform')
local M={}
function M.apply(bundle,p)
  local key=p.file=='pit_lane' and 'pit' or 'fast'
  if not bundle[key] then return nil end
  local doc=spline.clone(bundle[key])
  local F=spline.F
  local n=0
  for i=0,doc.n-1 do
    local v=doc.extra[i].v
    if v[F.gas]<0 or v[F.gas]>1 or v[F.brake]<0 or v[F.brake]>1 or v[F.speed]<0 then
      v[F.gas]=math.max(0,math.min(1,v[F.gas]))
      v[F.brake]=math.max(0,math.min(1,v[F.brake]))
      v[F.speed]=math.max(0,v[F.speed])
      n=n+1
    end
    if i%2048==0 then platform.yield() end
  end
  if n==0 then return nil end
  local out=require('src/core/fixes/hints_edit').shallow(bundle)
  out[key]=doc
  return out,{files={p.file},count=n,geometryChanged=false,pointCountChanged=false}
end
return M
