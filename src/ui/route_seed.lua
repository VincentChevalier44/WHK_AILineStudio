-- Build a first path directly on the KN5 surface without a fast_lane.
local paths=require('src/core/paths')
local te=require('src/core/track_edges')
local jobs=require('src/core/jobs')
local core=require('src/core/rebuild')
local geo=require('src/core/geometry')
local wdg=require('src/ui/widgets')
local draw=require('src/ui/draw')
local map=require('src/ui/map2d')
local tools=require('src/ui/map_tools')
local t=require('src/i18n/init').t
local c=require('src/ui/theme').c
local M={}
function M.open(app,ws,u)
  local a={ws=ws,version=ws.version,view=require('src/core/view2d').new(),points={}}
  u.seed=a
  local layout=ws.layout
  local dir=layout.layout=='' and layout.dir or paths.dirname(layout.dir)
  local task=jobs.start('roadMap',function(j)
    local result,err=te.compute({layout=layout.layout,circuit=layout.circuit,circuitDir=dir,layoutDir=layout.dir,
      acRoot=paths.dirname(paths.dirname(paths.dirname(dir)))},nil,nil,j)
    a.reason=err and err.key
    return result
  end)
  task.onDone=function(j)
    if u.seed~=a then return end
    if j.ok and j.result then a.re=j.result
    else u.seed=nil;u.majMsg=a.reason or 'maj.genUnavailable' end
  end
  app.run(task)
end
function M.draw(app,ws,u,x,y,w,h)
  local a=u.seed
  local points,v,re=a.points,a.view,a.re
  local width=math.min(250,w*0.32)
  local cy=y+15
  local function btn(k,label,disabled)
    local hit=wdg.button('##seed'..k,t(label),x+10,cy,width-20,29,k=='run' and 'gold' or 'dark',disabled,11)
    cy=cy+35
    return hit
  end
  if btn('exit','common.cancel',false) then u.seed=nil;return end
  if btn('back','rebuild.back',a.job or #points==0) then table.remove(points) end
  local open = ws.layout.ui and ws.layout.ui.pointToPoint
  if btn('run','rebuild.routeAll',a.job or #points<(open and 2 or 4) or ws.readOnly) then
    local job=jobs.start('firstRoute',function()
      local doc=core.path(points,true,10,re,false,open)
      if not doc then return end
      local line=geo.line(doc,true)
      local base={bundle={fast=doc,pit=ws.bundle.pit,hints=ws.bundle.hints,drs=ws.bundle.drs,
        objects=ws.bundle.objects,starts=ws.bundle.starts},origin=ws.origin,loaded=ws.loaded}
      local d={line=line,ctx={game=ws.game,drs={}}}
      local b,why,info=core.run(base,d,{seed=doc,points=points,width=10,
        category=require('src/core/settings').get(app.state().settings,'brakeCat')},'routeAll',re)
      return {bundle=b,why=why,info=info or {}}
    end)
    a.job=job
    job.onDone=function(j)
      a.job=nil
      if u.seed~=a or ws.version~=a.version or app.state().ws~=ws or ws.readOnly then return end
      if j.ok and j.result and j.result.bundle then
        local info=j.result.info
        require('src/core/workspace').commit(ws,{key='maj.genCommand'},j.result.bundle)
        if info.idealStamp and ws.prefs then
          ws.prefs.idealStamp=info.idealStamp
          require('src/ui/screens/diagnostic').savePrefs(app,ws)
        end
        local issues={}
        for _,k in ipairs({'ideal','brake','drs','pit','boxes','grid'}) do
          if info[k]==false then issues[#issues+1]=t('rebuild.'..k) end
        end
        if info.pitReview then issues[#issues+1]=t('studio.reviewPit') end
        if #issues>0 then
          app.dialog({title=t('rebuild.title'),body=t('rebuild.partial')..' '..table.concat(issues,', '),
            color=c.warn,buttons={{label=t('common.ok'),style='dark'}}})
        end
        u.seed=nil;u.mode='build';u.leftPage='tools';u.majMsg='maj.genReview'
        ws.loaded.realEdges=nil
        require('src/ui/surface_map').reset()
      else a.error='maj.genUnavailable' end
    end
    app.run(job)
  end
  local msg=(not re or a.job) and 'maj.working' or a.error or (open and 'studio.seedOpen' or 'studio.seedHelp')
  draw.textBox(t(msg)..'  ('..#points..')','body',12,x+12,cy,width-24,148,'start','start',true,c.text)
  if not re then return end
  v:frame(x+width,y+8,w-width-8,h-16)
  local function fit() v:fit(re.bounds,25);a.fit=true end
  if not a.fit then fit() end
  local L={surfaces=re,dots={},polylines={}}
  if not a.job then tools.preview(v,L,points,a.moving) end
  if #points>1 then L.polylines[1]={pts=points,width=3,color=c.accent} end
  map.draw(v,L)
  local ptr=map.pointer('##seedMap',v,fit,{drawing=true})
  if ptr.pressed then a.moving=tools.near(v,points,ptr) end
  if (ptr.pressed and not a.moving or a.moving and ptr.dragging) and ptr.hovered and ptr.wx and not a.job then
    local prev=points[a.moving or #points] or re.anchors.AC_START_0
    local key,height=te.surfaceAt(re.index,ptr.wx,prev and prev.y or 0,ptr.wz,math.huge)
    local surface=key and re.keys[key]
    if height and surface and (surface.valid or surface.friction>=0.85) then
      points[a.moving or #points+1]={x=ptr.wx,z=ptr.wz,y=height};a.error=nil
    else a.error='studio.seedOff' end
  end
  if ptr.released or not ptr.down then a.moving=nil end
end
return M
