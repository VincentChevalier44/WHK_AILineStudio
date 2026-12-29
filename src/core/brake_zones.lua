-- Runs of actual brake samples, independent from inferred corners. End is inclusive.
local spline=require('src/core/spline_io')
local F=spline.F
local threshold=require('src/core/corner_ops').BRAKE_ON
local M={}

function M.index(line)
  local n,e=line.n,line.doc.extra
  local zones,owner={},{}
  local function on(i) return e[i%n].v[F.brake]>threshold end
  local base=line.closed and 0 or -1
  while line.closed and base<n and on(base) do base=base+1 end
  local z
  for k=1,n do
    local i=(base+k)%n
    if on(i) then
      if not z then
        z={a=i,peak=0,count=0}
        zones[#zones+1]=z
      end
      z.b,z.count,z.peak=i,z.count+1,math.max(z.peak,e[i].v[F.brake])
      owner[i]=z
    else z=nil end
  end
  return {list=zones,owner=owner}
end

function M.nearest(line,s)
  local i,t=line:locate(s)
  return (i+(t>0.5 and 1 or 0))%line.n
end

-- Keep an unbraked sample between two different zones. Never wrap an inverted
-- handle into a full lap, or overwrite the next brake event.
function M.plan(line,index,z,a,b)
  local n=line.n
  if type(a) ~= 'number' or type(b) ~= 'number' or a%1~=0 or b%1~=0 or a<0 or b<0 or a>=n or b>=n
    or (not line.closed and b<a) then return nil,'brake.invalid' end
  local count=(b-a)%n+1
  local len=line:forward(line.s[a],line.s[b])
  local old=z and line:forward(line.s[z.a],line.s[z.b]) or 0
  if count>=n or len>math.max(old,math.min(600,line.total*0.49)) then
    return nil,'brake.invalid'
  end
  for k=-1,count do
    local i=a+k
    local other=(line.closed or (i>=0 and i<n)) and index.owner[i%n]
    if other and other~=z then return nil,'brake.overlap' end
  end
  return {a=a,b=b,count=count,len=len,old=z}
end

function M.create(line,index,a,cat,calib)
  local v=line.doc.extra[a].v[F.speed]
  local decel=require('src/core/speed_model').params(cat,calib).dMax
  local length=math.min(65,line.total*0.1,math.max(10,0.22*v*v/math.max(1,decel)))
  local b=a
  for k=1,line.n-2 do
    if not line.closed and a+k>=line.n then break end
    local i=(a+k)%line.n
    local occupied=(line.closed or i+1<line.n) and index.owner[(i+1)%line.n]
    if index.owner[i] or occupied or line:forward(line.s[a],line.s[i])>length then break end
    b=i
  end
  return M.plan(line,index,nil,a,b)
end

-- Only allocate a spline on release. The original speed and unrelated hints
-- stay intact. Released samples coast, never invent a throttle application.
function M.write(line,z,plan,peak)
  local doc=spline.clone(line.doc)
  if z then
    for k=0,z.count-1 do doc.extra[(z.a+k)%line.n].v[F.brake]=0 end
  end
  if not plan then return doc end
  local oldLen=z and line:forward(line.s[z.a],line.s[z.b]) or 0
  local top=math.max(0.1,math.min(1,peak or (z and z.peak) or 0.6))
  local maxV=0
  for k=0,plan.count-1 do
    local i=(plan.a+k)%line.n
    local f=plan.len>0 and line:forward(line.s[plan.a],line.s[i])/plan.len or 0
    local v
    if z then
      v=oldLen>0 and line:extraAt(line.s[z.a]+f*oldLen,F.brake) or z.peak
    else
      v=math.min(1,0.5+f*4,0.22+(1-f)*1.5)
    end
    maxV=math.max(maxV,v)
    doc.extra[i].v[F.brake]=v
  end
  for k=0,plan.count-1 do
    local ev=doc.extra[(plan.a+k)%line.n].v
    ev[F.brake]=math.max(0.06,math.min(top,ev[F.brake]*top/math.max(0.001,maxV)))
    ev[F.gas]=0
  end
  return doc
end
return M
