-- Separating axes for the two oriented footprints in the local road plane.
local M={}
function M.hits(a,b,garage)
  if math.abs(a.y-b.y)>=2 then return false end
  local dx,dz=b.x-a.x,b.z-a.z
  local al,aw,bl,bw
  if garage then al,aw,bl,bw=2.45,1.05,2.45,1.05
  else al,aw,bl,bw=a.length/2,a.width/2,b.length/2,b.width/2 end
  if dx*dx+dz*dz>(al+aw+bl+bw)^2 then return false end
  local function basis(p)
    if garage then
      local x,z=p.matrix[9],p.matrix[11]
      local norm=math.sqrt(x*x+z*z)
      if norm>0.001 then return x/norm,z/norm end
      return 1,0
    end
    return math.cos(p.yaw),math.sin(p.yaw)
  end
  local ax,az=basis(a)
  local bx,bz=basis(b)
  local function gap(x,z)
    local reach=al*math.abs(ax*x+az*z)+aw*math.abs(ax*z-az*x)
               +bl*math.abs(bx*x+bz*z)+bw*math.abs(bx*z-bz*x)
    return math.abs(dx*x+dz*z)>=reach-0.001
  end
  return not (gap(ax,az) or gap(-az,ax) or gap(bx,bz) or gap(-bz,bx))
end
return M
