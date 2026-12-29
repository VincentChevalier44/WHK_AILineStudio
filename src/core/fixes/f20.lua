-- Only interpolate bounded gaps between existing pit stations. Never close the pit spline.
local f03=require('src/core/fixes/f03')
local geo=require('src/core/geometry')
local edit=require('src/core/edit')
local te=require('src/core/track_edges')
local M={}
function M.apply(bundle,_,ctx)
  local src=bundle.pit
  if not src then return nil,{key='diag.common.noPit'} end
  local pit=geo.line(src,false)
  local function refuse() return nil,{key='fix.F20.unsafe'} end
  local step=math.max(1,math.min(3,pit.total/(src.n-1)))
  local threshold=math.max(15,6*pit.total/(src.n-1))
  local ids,counts,n={0},{},1
  for i=1,src.n-1 do
    local prev=ids[#ids]
    local ds=pit:dist(prev,i)
    if ds>=0.001 then
      if ds>60 then return refuse() end
      counts[#ids]=ds>threshold and math.ceil(ds/step) or 1
      n=n+counts[#ids]
      ids[#ids+1]=i
    elseif i==src.n-1 then ids[#ids]=i end
  end
  if not f03.countOk(n) then return refuse() end
  local doc=f03.alloc(src,n)
  local rs=ctx and ctx.realEdges
  local re=rs and rs.state=='ready' and rs.result
  local k=0
  for j,i in ipairs(ids) do
    doc.points[k],doc.extra[k]=src.points[i],src.extra[i]
    k=k+1
    local cnt=counts[j] or 1
    if cnt>1 then
      local b=ids[j+1]
      local p,q=src.points[i],src.points[b]
      for m=1,cnt-1 do
        local u=m/cnt
        local x,y,z=f03.catmullRom(src.points[ids[j-1] or i],p,q,src.points[ids[j+2] or b],u)
        if re and re.index then
          local key,h=te.surfaceAt(re.index,x,y,z)
          local props=key and re.keys and re.keys[key]
          if not h or math.abs(h-y)>0.6 or (props and props.declared and not props.valid and not key:find('PIT')) then
            return refuse()
          end
          y=h
        end
        local a=doc.points[k]
        a.x,a.y,a.z=x,y,z
        f03.fillExtra(doc.extra[k],src.extra[i],src.extra[b],u)
        k=k+1
      end
    end
  end
  if k~=n then return refuse() end
  edit.refresh(doc,false,0,n-1)
  local after=geo.line(doc,false)
  local out={}
  for key,val in pairs(bundle) do out[key]=val end
  out.pit=doc
  local remaining=require('src/core/diagnostics/d20').check(out,{pit=after})
  if not remaining or #remaining>0 then return refuse() end
  return out,{files={'pit_lane'},sFrom=0,sTo=pit.total,geometryChanged=true,pointCountChanged=n~=src.n}
end
return M
