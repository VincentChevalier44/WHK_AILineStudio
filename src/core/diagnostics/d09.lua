-- D09 Raccord stands (PDR §8) : les extrémités de pit_lane doivent rejoindre fast_lane.
-- Le premier point de pit_lane (entrée) et le dernier (sortie) sont projetés sur fast_lane ; l'écart est la
-- distance horizontale (plan XZ) au point projeté. La fenêtre signalée est celle que F09 ajuste.
local M = {}

M.GAP_MAX_M = 1.0 -- m, écart toléré entre une extrémité de pit_lane et fast_lane
M.JOIN_M = 30 -- m, longueur de pit_lane ajustée par F09 à chaque extrémité (PDR §9)

-- En cas de pont, comparer les candidats en trois dimensions.
local geo=require('src/core/geometry')
function M.measure(pit,fast,i)
  local x,y,z=pit:pos(i)
  local dx,dz=pit:tangent(i)
  local function score(pr)
    local _,h=fast:pointAt(pr.s)
    local tx,tz=fast:tangent(pr.i)
    pr.dy=math.abs(h-y)
    pr.angle=math.deg(math.acos(math.max(-1,math.min(1,dx*tx+dz*tz))))
    return pr.dist^2 + pr.dy^2 + math.min(4,pr.angle/25)^2
  end
  local pr=fast:project(x,z,nil,y)
  local best=score(pr)
  local radius2=pr.dist^2+9
  if pr.dy>0.6 or pr.angle>45 then
    for j=0,fast.n-(fast.closed and 1 or 2) do
      local ax,_,az=fast:pos(j)
      local bx,_,bz=fast:pos(j+1)
      local u,v=bx-ax,bz-az
      local t=math.max(0,math.min(1,((x-ax)*u+(z-az)*v)/math.max(1e-10,u*u+v*v)))
      local d2=(x-ax-u*t)^2+(z-az-v*t)^2
      if d2<=best and d2<=radius2 then
        local dist=math.sqrt(d2)
        local side=u*(z-az)-v*(x-ax)>=0 and 1 or -1
        local p={i=j,s=fast.s[j]+fast:segLen(j)*t,dist=dist,lateral=dist*geo.SIDE_SIGN*side}
        local s=score(p)
        if s<best then pr,best=p,s end
      end
    end
  end
  pr.max=M.GAP_MAX_M
  pr.manual=pr.angle>30 or pr.dy>0.6 or pr.dist>5
  pr.issue=pr.dist>pr.max or pr.angle>30 or pr.dy>0.6
  return pr
end

---Contrôle D09.
---@param bundle table
---@param ctx table
---@return table[]?, table?
function M.check(bundle, ctx)
  local pit, fast = ctx.pit, ctx.fast
  if not pit or not bundle.pit then
    return nil, { key = 'diag.common.noPit' }
  end
  if not fast or not bundle.fast then
    return nil, { key = 'diag.common.noFast' }
  end
  local length = pit.s[pit.n - 1]
  local ends = {
    { endpoint = 'entry', i = 0, sFrom = 0, sTo = math.min(M.JOIN_M, length) },
    { endpoint = 'exit', i = pit.n - 1, sFrom = math.max(0, length - M.JOIN_M), sTo = length },
  }
  local out = {}
  for _, e in ipairs(ends) do
    local pr=M.measure(pit,fast,e.i)
    if pr.issue then
      out[#out + 1] = {
        uid = 'D09:pit_lane:' .. e.endpoint,
        severity = 'review',
        file = 'pit_lane',
        where = { sFrom = e.sFrom, sTo = e.sTo, line = 'pit' },
        metrics = { gap = pr.dist, endpoint = e.endpoint, fastS = pr.s,
          angle=math.rad(pr.angle), height=pr.dy, tolerance=pr.max },
        fixId = 'F09',
        safe = not pr.manual or (pr.dy<=0.6 and pr.dist<=10 and pr.angle<=40 and length>=90),
        title = { key = 'diag.D09.title', params = {} },
        detail = { key = 'diag.D09.detail.' .. e.endpoint, params = { gap = pr.dist,
          max = pr.max, dy=pr.dy, angle=math.floor(pr.angle+0.5) } },
      }
    end
  end
  return out
end

return M
