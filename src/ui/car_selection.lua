-- Indexed selection, local to either the grid or the pits. A rectangle is
-- evaluated in screen space, including after rotating the map.
local draw=require('src/ui/draw')
local c=require('src/ui/theme').c
local M={}
function M.has(a,i,focus)
  return i==focus or (a.set and a.set[i])
end
function M.clear(a)
  a.set,a.box=nil,nil
end
function M.count(a)
  local n=0
  for _ in pairs(a.set or {}) do n=n+1 end
  return math.max(1,n)
end
function M.pick(a,ptr,hit,n,at,key,all,skip)
  local focus=a[key]
  if ptr.pressed and ptr.x then
    a.box=nil;a.previewYaw=nil
    if hit then
      if ptr.ctrl and hit~=skip then
        local set=a.set or {}
        if focus and focus~=skip and focus<=n then set[focus]=true end
        if set[hit] and M.count({set=set})>1 then
          set[hit]=nil;hit=next(set)
        else set[hit]=true end
        a.set,a[all],a[key],a.deg=set,false,hit,nil
        return true
      end
      if not (a.set and a.set[hit]) then a.set=nil end
      if hit==skip then a[all]=false end
    else
      a.box={x=ptr.x,y=ptr.y,add=ptr.ctrl}
    end
  end
  local b=a.box
  if not b then return false end
  if ptr.x then
    local x,y=math.min(b.x,ptr.x),math.min(b.y,ptr.y)
    local w,h=math.abs(ptr.x-b.x),math.abs(ptr.y-b.y)
    draw.frame(x,y,w,h,c.accent,1.5)
    if ptr.released then
      local set={}
      if b.add then
        for i in pairs(a.set or {}) do set[i]=true end
        if focus and focus<=n and focus~=skip then set[focus]=true end
      end
      for i=1,n do
        local p=at(i)
        if p and i~=skip then
          local sx,sy=a.view:toScreen(p.x,p.z)
          if sx>=x and sx<=x+w and sy>=y and sy<=y+h then set[i]=true end
        end
      end
      a.set,a[all],a.deg=set,false,nil
      for i=1,n do if set[i] then a[key]=i;break end end
    end
  end
  if ptr.released or not ptr.down then a.box=nil end
  return true
end
return M
