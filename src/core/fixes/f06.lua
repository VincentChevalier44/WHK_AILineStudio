-- Limit the speed samples of the affected passages directly in fast_lane.ai.
-- One cleaned profile and a single clone for an entire automatic batch.
local speed = require('src/core/speed_model')
local d06 = require('src/core/diagnostics/d06')
local platform = require('src/core/platform')
local hedit = require('src/core/fixes/hints_edit')

local M = {}

M.EXTEND_M = 140 -- m, prolongation de la fenêtre au-delà de la fin du passage (PDR §9)
M.REDUCE_RATIO_EPS = 1e-4 -- sans unité : un point dont le rapport v' / v dépasse 1 − ε n'est pas ralenti
M.YIELD_EVERY = 2000 -- itérations entre deux points de reprise

---Catégories du problème connues du modèle (repli : la catégorie de metrics), ou nil.
---@param p table
---@return string[]?
function M.categories(p)
  local out = {}
  for _, c in ipairs(p.cats or { p.metrics and p.metrics.cat }) do
    if speed.CATS[c] then
      out[#out + 1] = c
    end
  end
  return #out > 0 and out or nil
end

---Indices de la fenêtre [sFrom, sTo + extra] dans le sens de marche (tour entier au plus).
---@param line geometry.Line
---@param sFrom number
---@param sTo number
---@param extra number
---@return integer[]
function M.span(line, sFrom, sTo, extra)
  local len = line:forward(sFrom, sTo) + extra
  if line.closed and len >= line.total then
    local i0 = line:locate(sFrom)
    local all = {}
    for j = 0, line.n - 1 do
      all[#all + 1] = (i0 + j) % line.n
    end
    return all
  end
  return line:indicesBetween(sFrom, line:wrapS(sFrom + len))
end

---Profil visé sur une suite d'indices (passe avant puis arrière, voir l'en-tête).
---@param line geometry.Line
---@param idx integer[]
---@param v ffi.cdata*   -- vitesses nettoyées (m/s)
---@param aLong number   -- m/s²
---@param dMax number    -- m/s²
---@return number[]      -- vitesse visée par position dans idx (m/s)
function M.target(line, idx, v, aLong, dMax)
  local vt = { v[idx[1]] }
  for k = 2, #idx do
    local ds = line:dist(idx[k - 1], idx[k])
    vt[k] = math.min(v[idx[k]], math.sqrt(vt[k - 1] * vt[k - 1] + 2 * aLong * ds))
    if k % M.YIELD_EVERY == 0 then
      platform.yield()
    end
  end
  for k = #idx - 1, 1, -1 do
    local ds = line:dist(idx[k], idx[k + 1])
    vt[k] = math.min(vt[k], math.sqrt(vt[k + 1] * vt[k + 1] + 2 * dMax * ds))
  end
  return vt
end

function M.batch(bundle,problems,ctx,intensity)
  local line=ctx.fast
  if not bundle.fast or not line or line.total<=0 or line.doc~=bundle.fast then
    return nil,{key='fix.F06.noFast'}
  end
  local v=d06.cleanSpeeds(line)
  if not v then return nil,{key='fix.F06.noSpeed'} end
  local spline=require('src/core/spline_io')
  local field=spline.F.speed
  local doc=spline.clone(bundle.fast)
  local k=math.max(0,math.min(1,intensity or 1))
  local first,last,done=nil,nil,{}
  local acc,dec=math.huge,math.huge
  if k<=0 then return nil,{key='fix.F06.nothing'} end
  for _,p in ipairs(problems) do
    local cats=M.categories(p)
    if cats and p.where and p.where.sFrom and p.where.sTo then
      local aLong,dMax=math.huge,math.huge
      for _,c in ipairs(cats) do
        local params=speed.params(c,ctx.calib)
        aLong,dMax=math.min(aLong,params.aLong),math.min(dMax,params.dMax)
      end
      local idx=M.span(line,p.where.sFrom,p.where.sTo,M.EXTEND_M)
      if #idx>=2 then
        local target=M.target(line,idx,v,aLong,dMax)
        local changed=false
        for j,i in ipairs(idx) do
          local raw=bundle.fast.extra[i].v[field]
          local limit=target[j]
          if raw>0 and limit<raw and limit<v[i]*(1-M.REDUCE_RATIO_EPS) then
            local dest=doc.extra[i].v
            local before=dest[field]
            dest[field]=math.min(before,raw+k*(limit-raw))
            if dest[field]<before then
              changed=true
              first,last=first or i,i
            end
          end
        end
        if changed then
          done[#done+1]=p
          acc,dec=math.min(acc,aLong),math.min(dec,dMax)
        end
      end
    end
    platform.yield()
  end
  if not first then return nil,{key='fix.F06.nothing'} end
  -- Propagate the reduced speed through the join until it meets the old
  -- profile. A fixed end causes a new spike when the straight continues.
  local n=line.n
  for dir=-1,1,2 do
    local maxA=dir==1 and acc or dec
    local bound,start=nil,first
    if not line.closed then start = dir == 1 and 0 or n - 1 end
    for j=0,(line.closed and 2*n or n)-1 do
      local i=(start+dir*j)%n
      local value=doc.extra[i].v
      local raw=bundle.fast.extra[i].v[field]
      if bound and v[i]>bound+0.0001 and raw>bound then
        local dest=raw+k*(bound-raw)
        if dest<value[field] then
          value[field]=dest
          if dir==1 then last=i else first=i end
        end
      end
      if value[field]<raw and value[field]<v[i] then
        bound=math.sqrt(value[field]^2+2*maxA*line:dist(i,i+dir))
      else bound=nil end
      if j%M.YIELD_EVERY==0 then platform.yield() end
    end
  end
  local out=hedit.shallow(bundle)
  out.fast=doc
  return out,{files={'fast_lane'},sFrom=line.s[first],sTo=line.s[last],
    geometryChanged=false,pointCountChanged=false},done
end

function M.apply(bundle,p,ctx,intensity)
  return M.batch(bundle,{p},ctx,intensity)
end
return M
