-- Draft line generation: use a verified ideal spline, or the currently loaded CSP track coordinates.
-- Never overwrite an existing line, invent an off-track pit lane, or export directly.
local ffi = require('ffi')
local spline = require('src/core/spline_io')
local geometry = require('src/core/geometry')
local edit = require('src/core/edit')
local platform = require('src/core/platform')
local grid = require('src/core/grid')
local F = spline.F
local M = {}
local function finite(v) return type(v) == 'number' and v == v and math.abs(v) < 1e6 end
local function newDoc(n)
  return { version = spline.VERSION, n = n, lapTime = 0, sampleCount = 0, hasGrid = 0,
    points = ffi.new('whk_ai_point[?]', n), extra = ffi.new('whk_ai_extra[?]', n) }
end
local function initPoint(d, i, x, y, z, left, right)
  local p, v = d.points[i], d.extra[i].v
  p.x, p.y, p.z = x, y, z
  v[F.sideLeft], v[F.sideRight], v[F.normalY], v[F.direction], v[F.forwardX], v[F.radius] = left, right, 1, 1, 1, 1000
end
function M.fromSampler(length, sample, open)
  if not finite(length) or length < 100 or length > 100000 then return nil, 'maj.genUnavailable' end
  local segments=math.max(50,math.ceil(length/2.5))
  local n=segments+(open and 1 or 0)
  local d=newDoc(n)
  if open then d.pointToPoint=true end
  for i=0,n-1 do
    local ok,x,y,z,left,right=pcall(sample,i/segments)
    if not ok or not (finite(x) and finite(y) and finite(z) and finite(left) and finite(right))
      or left < 0.5 or right < 0.5 or left > 40 or right > 40 then return nil, 'maj.genUnavailable' end
    initPoint(d, i, x, y, z, left, right)
    if i % 200 == 0 then platform.yield() end
  end
  edit.refresh(d, true, 0, n - 1)
  local line = geometry.line(d, true)
  if line.total < length * 0.65 or line.total > length * 1.4 then return nil, 'maj.genUnavailable' end
  return M.prepare(d)
end
function M.prepare(source)
  if not source or source.n < 50 then return nil, 'maj.genUnavailable' end
  local d
  if source.legacy then
    d = newDoc(source.n)
    d.pointToPoint = source.pointToPoint
    for i = 0, d.n - 1 do
      local p = source.points[i]
      initPoint(d, i, p.x, p.y, p.z, 0, 0)
      d.points[i].id = i
    end
    edit.refresh(d, true, 0, d.n - 1)
  else
    d = spline.clone(source)
  end
  local line = geometry.line(d, true)
  if line.total < 100 or line.closed and line:segLen(line.n - 1) > 12 then return nil, 'maj.genUnavailable' end
  local targets = ffi.new('double[?]', line.n)
  for i = 0, line.n - 1 do
    local ds = line.s[i + 1] - line.s[i]
    if (line.closed or i < line.n - 1) and (ds < 0.001 or ds > 25) then return nil, 'maj.genUnavailable' end
    -- Cible prudente sans télémétrie, les largeurs inconnues restent à zéro.
    targets[i] = math.min(65^2, 8 / math.max(math.abs(line:curvature(i)), 0.0001))
  end
  local ax = require('src/core/speed_model').envelope(line, targets, 4, 7)
  for i = 0, line.n - 1 do
    local v = d.extra[i].v
    v[F.speed] = targets[i]
    v[F.gas], v[F.brake] = ax[i] < -0.5 and 0 or 1, math.max(0, math.min(1, -ax[i] / 7))
  end
  spline.clearGrid(d)
  local raw = grid.build(d)
  if raw then spline.setGrid(d, raw) end
  return d
end
-- Un tour enregistré donne le sens et l'ordre des points. La hauteur du châssis
-- n'est pas celle du sol : exiger un appui physique valide à chaque échantillon.
function M.fromLap(samples,layout,tracksDir,job)
  local err='maj.lapFailed'
  if not samples or #samples<50 or #samples>40000 or not tracksDir then return nil,err end
  local n=#samples
  for _,q in ipairs(samples) do
    if not (finite(q.x) and finite(q.y) and finite(q.z) and finite(q.speed) and finite(q.gas) and finite(q.brake))
      or q.speed<0 or q.speed>200 or q.gas<0 or q.gas>1 or q.brake<0 or q.brake>1 then return nil,err end
  end
  local a,b=samples[1],samples[n]
  if (a.x-b.x)^2+(a.z-b.z)^2<0.25 then n=n-1 end
  if n < spline.MIN_POINTS then return nil,err end
  local d = newDoc(n)
  for i = 0, n - 1 do
    local q, v = samples[i + 1], d.extra[i].v
    initPoint(d, i, q.x, q.y, q.z, 0, 0)
    v[F.speed], v[F.gas], v[F.brake] = q.speed, q.gas, q.brake
  end
  local l=geometry.line(d,true)
  if l.total<490 or l.total>100000 then return nil,err end
  for i=0,n-1 do if l:segLen(i)<0.05 or l:segLen(i)>12 then return nil,err end end
  local te=require('src/core/track_edges')
  local re=te.forLayout(layout,tracksDir,d,job).result
  if not re or not re.usable then return nil,err end
  for i=0,n-1 do
    local x,y,z=l:pos(i)
    local k,h=te.surfaceAt(re.index,x,y,z)
    if not (k and h and re.keys[k] and re.keys[k].valid and re.keys[k].declared~=false and math.abs(h-y)<1.5) then
      return nil,err
    end
    local left,right=re.left[i],re.right[i]
    if not (left and right and left>=0.25 and right>=0.25 and left+right>=2.5 and left<=25 and right<=25) then
      return nil,err
    end
    d.points[i].y=h
    d.extra[i].v[F.sideLeft],d.extra[i].v[F.sideRight]=left,right
    if i%256==0 then platform.yield() end
  end
  edit.refresh(d,true,0,n-1)
  local raw=grid.build(d)
  if raw then spline.setGrid(d,raw) end
  return d
end

return M
