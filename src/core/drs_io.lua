-- data/drs_zones.ini, édition transactionnelle. Positions en fraction du tour (0–1).
local ini = require('src/core/ini_io')

local M = {}

---@class drs.Zone
---@field index integer
---@field detection number?
---@field start number
---@field finish number

---Zones DRS valides, triées par numéro. Une zone aux valeurs illisibles ou hors 0–1 est ignorée.
---@param text string?
---@return drs.Zone[]
function M.read(text)
  local out = {}
  if not text then
    return out
  end
  local doc = ini.parse(text)
  -- Sections calculées une seule fois (ini.get les recalcule à chaque appel : quadratique sur un fichier de mod
  -- à milliers de sections, J9 B2). Même règle que ini.get : la première section d'un nom, la dernière clé.
  local secs = ini.sections(doc)
  local first = {}
  for _, sec in ipairs(secs) do
    local up = sec.name:upper()
    first[up] = first[up] or sec
  end
  for _, sec in ipairs(secs) do
    local idx = sec.name:upper():match('^ZONE_(%d+)$')
    if idx and first[sec.name:upper()] == sec then
      local own = first[sec.name:upper()]
      local function num(key)
        local i = ini.findKeyLine(doc, own, key)
        local v = tonumber(i and ini.lineValue(doc.lines[i]) or nil)
        if v and v == v and v >= 0 and v <= 1 then
          return v
        end
        return nil
      end
      local s, e = num('START'), num('END')
      if s and e then
        out[#out + 1] = { index = tonumber(idx), detection = num('DETECTION'), start = s, finish = e }
      end
    end
  end
  table.sort(out, function(a, b)
    return a.index < b.index
  end)
  return out
end

---Longueur d'une zone en fraction du tour (une zone peut passer la ligne : END < START).
---@param z drs.Zone
---@return number
-- À la lecture, conserver la partie située avant l'arrivée d'une zone cyclique
-- importée sur un tracé ouvert. D18 signale le défaut et l'éditeur exige sa correction.
function M.endpoint(z,closed)
  if closed==false and z.finish<z.start then return 1 end
  return z.finish
end

function M.span(z,closed)
  if closed==false then return math.max(0,M.endpoint(z,false)-z.start) end
  if z.start == 0 and z.finish == 1 then return 1 end
  return (z.finish - z.start) % 1
end

---La fraction p du tour est-elle dans la zone ?
---@param z drs.Zone
---@param p number
---@return boolean
function M.contains(z,p,closed)
  if closed==false then return p>=z.start and p<=M.endpoint(z,false) and M.span(z,false)>0 end
  return M.span(z) > 0 and (p - z.start) % 1 <= M.span(z)
end

-- A zero-length interval is empty; 0→1 covers the full lap (not valid for editing).
function M.valid(zones,closed)
  local parts = {}
  for _, z in ipairs(zones) do
    local a,b = z.start,z.finish
    if z.detection ~= nil and (type(z.detection)~='number' or z.detection~=z.detection
      or z.detection<0 or z.detection>1) then
      return false
    end
    if type(a) ~= 'number' or type(b) ~= 'number' or a ~= a or b ~= b or a < 0 or a >= 1 or b < 0 or b > 1 then
      return false
    end
    if closed==false and (b<=a or (z.detection and z.detection>a)) then return false end
    local span = (b-a)%1
    if span < 0.00001 or span > 0.95 then return false end
    if b > a then parts[#parts+1] = {a,b} else
      parts[#parts+1] = {a,1}; if b > 0 then parts[#parts+1] = {0,b} end
    end
  end
  table.sort(parts,function(a,b) return a[1]<b[1] end)
  for i=2,#parts do if parts[i][1] < parts[i-1][2]-1e-8 then return false end end
  return true
end
function M.copy(zones)
  local out={}
  for i,z in ipairs(zones) do out[i]={index=z.index,start=z.start,finish=z.finish,detection=z.detection} end
  return out
end
-- A malformed key must not disappear silently when another zone is edited.
function M.inspect(doc)
  local seen,n={},0
  for _,sec in ipairs(ini.sections(doc)) do
    local name=sec.name:upper()
    if name:match('^ZONE_') then
      local idx=tonumber(name:match('^ZONE_(%d+)$'))
      if not idx or idx>999999 or seen[idx] or name~='ZONE_'..idx then return 'format' end
      n=n+1
      if n>256 then return 'format' end
      seen[idx]=true
      local keys={}
      for _,entry in ipairs(ini.entries(doc,sec)) do
        local k=entry.key:upper()
        if k=='START' or k=='END' or k=='DETECTION' then
          local v=tonumber(entry.value)
          if keys[k] or not v or not (v>=0 and v<=1) then return 'format' end
          keys[k]=true
        end
      end
      if not keys.START or not keys.END then return 'format' end
    end
  end
end
function M.update(doc,zones,closed)
  if not M.valid(zones,closed) then return nil, 'maj.drsInvalid' end
  local hints = require('src/core/hints_io')
  local src = doc and hints.write(doc) or ''
  local d = ini.parse(src)
  -- Refuse ambiguous/malformed zone sections rather than silently discarding data.
  if M.inspect(d) or #zones>256 then return nil,'maj.drsInvalid' end
  local old = M.read(src)
  local keep,known={},{}
  for _,z in ipairs(old) do known[z.index]=true end
  for _,z in ipairs(zones) do if z.index ~= nil then
    if keep[z.index] or not known[z.index] then return nil,'maj.drsInvalid' end
    keep[z.index]=true
  end end
  -- Keep the original section and extra keys for retained zones; reindex contiguously for AC.
  for _,z in ipairs(old) do
    local name='ZONE_'..z.index
    if not ini.findSection(d,name) then return nil,'maj.drsInvalid' end
    if keep[z.index] then
      local tmp='WHK_TEMP_ZONE_'..z.index
      if ini.findSection(d,tmp) then return nil,'maj.drsInvalid' end
      ini.renameSection(d,name,tmp)
    else ini.removeSection(d,name) end
  end
  for i,z in ipairs(zones) do
    local name='ZONE_'..(i-1)
    local tmp=z.index and 'WHK_TEMP_ZONE_'..z.index
    if tmp and keep[z.index] and ini.findSection(d,tmp) then
      ini.renameSection(d,tmp,name)
    else
      ini.addSection(d,name)
    end
    ini.set(d,name,'START',('%.8f'):format(z.start))
    ini.set(d,name,'END',('%.8f'):format(z.finish))
    ini.set(d,name,'DETECTION',('%.8f'):format(z.detection or z.start))
  end
  local text=ini.serialize(d)
  local roundTrip=M.read(text)
  if #roundTrip~=#zones or not M.valid(roundTrip,closed) then return nil,'maj.drsInvalid' end
  return hints.read(text)
end
-- Sur une ligne ouverte, la dernière position vaut 1. Sur un tour, elle rejoint le départ.
function M.fraction(line,s)
  if line.total<=0 then return 0 end
  return line:wrapS(s)/line.total
end

M.DETECTION_BEFORE_M = 100 -- m, détection placée avant le début de la zone (au plus 5 % du tour)
M.DETECTION_SHARE = 0.05

function M.beforeStart(line,start)
  return M.fraction(line,start*line.total-math.min(M.DETECTION_BEFORE_M,line.total*M.DETECTION_SHARE))
end

-- Détection d'une nouvelle zone : avant son début, comme beforeStart, à partir de la seule longueur du tour.
-- Ligne ouverte : bornée au départ de la ligne.
local function detectionFor(start, total, closed)
  local s = start * total - math.min(M.DETECTION_BEFORE_M, total * M.DETECTION_SHARE)
  if closed == false then return math.max(0, s) / total end
  return (s % total) / total
end

-- Add a zone from two positions chosen on the map, in driving direction.
function M.addZone(zones, a, b, total, closed)
  if type(a)~='number' or type(b)~='number' or not (a>=0 and a<=1 and b>=0 and b<=1)
      or type(total)~='number' or not (total>0 and total<math.huge) then return nil,'maj.drsInvalid' end
  if closed == false then
    if b <= a then return nil,'maj.drsInvalid' end
  else
    a,b=a%1,b%1
  end
  if (b-a)%1*total<5 then return nil,'maj.drsInvalid' end
  local out=M.copy(zones)
  out[#out+1]={start=a,finish=b,detection=detectionFor(a,total,closed)}
  if #out>256 or not M.valid(out,closed) then return nil,'maj.drsInvalid' end
  return out
end

-- Static candidate zones; geometry comes first, independent of stored driving data.
-- Compare chords across a 24 m window on a uniform distance grid. This suppresses
-- tiny recording kinks and works with different densities of AI spline points.
function M.generate(line, opts)
  opts=opts or {}
  if not line or not (line.total>=100 and line.total<math.huge) then return {} end
  local F=require('src/core/spline_io').F
  local platform=require('src/core/platform')
  local length=line.total
  local n=math.min(100000,math.ceil(length/4))
  local ds=length/n
  local half=math.max(1,math.floor(12/ds+0.5))
  local pts,good={},{}
  for i=0,n-1 do
    local x,_,z=line:pointAt(i*ds)
    pts[i]={x,z}
    if i%1024==0 then platform.yield() end
  end
  local maxAngle=(opts.maxCurvature or 1/350)*half*ds
  for i=0,n-1 do
    local a,b,c=pts[(i-half)%n],pts[i],pts[(i+half)%n]
    local ux,uz=b[1]-a[1],b[2]-a[2]
    local vx,vz=c[1]-b[1],c[2]-b[2]
    local dot=ux*vx+uz*vz
    local cross=ux*vz-uz*vx
    local angle=math.abs(math.atan2(cross,dot))
    local ok=dot>0 and angle<=maxAngle and line:extraAt(i*ds,F.brake)<=0.05
    if opts.requireThrottle then
      local s=i*ds
      ok=ok and line:extraAt(s,F.gas)>=(opts.throttle or 0.8)
        and line:extraAt(s,F.brake)<=0.05 and line:extraAt(s,F.speed)>=15
    end
    good[i]=ok and (line.closed or (i>=half and i+half<n))
    if i%1024==0 then platform.yield() end
  end
  -- No isolated straight if the whole loop passes the geometric threshold.
  local anchor
  for i=0,n-1 do if not good[i] then anchor=i; break end end
  if not anchor then return {} end
  local out,first={},nil
  local minimum=math.max(5,opts.minLength or 60)
  for step=1,n do
    local i=(anchor+step)%n
    if good[i] then first=first or step
    elseif first then
      local span=(step-first)*ds
      local margin=math.min(5,span*0.05)
      if span-2*margin>=minimum and span<length*0.95 then
        local a=((anchor+first)*ds+margin)%length/length
        local b=((anchor+step)*ds-margin)%length/length
        out[#out+1]={start=a,finish=b,detection=detectionFor(a,length,line.closed)}
      end
      first=nil
    end
  end
  -- AC format has a finite number of editable sections. Keep longest if needed.
  if #out>256 then
    table.sort(out,function(a,b) return M.span(a)>M.span(b) end)
    for i=#out,257,-1 do out[i]=nil end
  end
  table.sort(out,function(a,b) return a.start<b.start end)
  return M.valid(out,line.closed) and out or {}
end
return M
