local calc=require('src/core/garage_capacity')
local jobs=require('src/core/jobs')
local M={}
function M.ensure(app,d,ws,source)
  local rs=d.ctx.realEdges
  local re=rs and rs.state=='ready' and rs.result
  if not re or re.partial or not re.index or not re.anchors or (re.capacity and re.capacity.failed) or
      (#(ws.game.pits or {})>0 and not re.anchors.AC_PIT_0) then
    if not source then return end
    -- Positions can be edited without road triangles. Keep this cache
    -- separate from the measured model used for automatic proposals.
    if not source.fallback or source.model~=re then
      local anchors={}
      for k,p in pairs(source.anchors or {}) do anchors[k]=p end
      if #calc.row(anchors)==0 then
        local lane=d.pit or d.line
        for i,p in ipairs(ws.game.pits or {}) do
          local pr=lane:project(p.x,p.z)
          local x,z=lane:tangent(pr.i)
          local y=p.y or select(2,lane:pointAt(pr.s))
          local m=p.matrix or {z,0,-x,0,0,1,0,0,x,0,z,0,p.x,y,p.z,1}
          anchors['AC_PIT_'..(i-1)]={x=p.x,y=y,z=p.z,fx=m[9],fz=m[11],matrix=m}
        end
      end
      source.model=re
      source.fallback={anchors=anchors,partial=true}
      if re and re.index and not (re.capacity and re.capacity.failed) then
        source.fallback.index,source.fallback.walls=re.index,re.walls
      end
    end
    re=source.fallback
    ws.loaded.gridFallback=re
    local o=ws.bundle.objects
    local c=re.capacity
    if not c or c.owner~=o then
      local ok,result=pcall(calc.plan,re,o)
      if not ok then
        re.index=nil
        result=calc.plan(re,o)
      end
      c=result
      c.owner=o
      re.capacity=c
    end
    return c
  end
  ws.loaded.gridFallback=nil
  local o=ws and ws.bundle.objects
  local cap=re.capacity
  if cap and (cap.manual~=(o and o.manual) or cap.rot~=(o and o.rot) or cap.extraYaw~=(o
    and o.extraYaw) or cap.add~=(o and o.add or 0)) then
    re.lastCapacity=cap;re.capacity=nil
    if o and o.manual then
      local preview={}
      for k,v in pairs(cap) do preview[k]=v end
      preview.row={};preview.add=0;preview.conflict=nil
      local originals=calc.row(re.anchors)
      for i,p in ipairs(o.manual) do
        local ref=originals[p.base] or {matrix={0,0,-1,0,0,1,0,0,1,0,0,0,p.x,p.y,p.z,1}}
        local q=calc.rotate(ref,p.yaw)
        q.x,q.y,q.z,q.base,q.sc=p.x,p.y,p.z,p.base,p.sc
        preview.row[i]=q
      end
      re.lastCapacity=preview
    end
  end
  if not re.capacity and not re.garageJob then
    local job=jobs.start('garageCapacity',function() return calc.plan(re,o) end)
    re.garageJob=job
    job.onDone=function(j)
      re.capacity=j.ok and j.result or {row=calc.row(re.anchors),slots={},manual=o and o.manual,
        rot=o and o.rot,extraYaw=o and o.extraYaw,add=o and o.add or 0,failed=true}
      re.garageJob=nil;re.lastCapacity=nil
      if ws and ws.bundle.objects==o then
        ws.resultVersion=-1
        local ui=app.state().ui
        if ui and ui.editor then
          ui.editor.cache=nil
          if ui.editor.pits then ui.editor.pits.cache=nil end
        end
      end
    end
    app.run(job)
  end
  return re.capacity or re.lastCapacity,re.garageJob
end
return M
