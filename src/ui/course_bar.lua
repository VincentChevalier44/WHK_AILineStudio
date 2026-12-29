local draw=require('src/ui/draw')
local widgets=require('src/ui/widgets')
local t=require('src/i18n/init').t
local settings=require('src/core/settings')
local jobs=require('src/core/jobs')
local course=require('src/core/course_tools')
local workspace=require('src/core/workspace')
local M={}

function M.side(u)
  if u.tool=='speed' or u.tool=='brake' then return 0 end
  if u.tool=='width' then return u.widthSide or 0 end
  return u.side or 0
end

function M.choose(u,tool)
  u.tool,u.panel,u.stroke,u.msg,u.points=tool,'corner',nil,nil,{}
  u.deleteB,u.drsDrag,u.drsCreate,u.drsDraft=nil,nil,nil,nil
  if tool=='brake' then require('src/ui/brake_editor').activate(u) end
  if math.abs(M.side(u))==2 then u.layers.real=true end
  if tool=='width' or M.side(u)~=0 then u.layers.edges=true else u.layers.line=true end
end

local function auto(app,ws,d,u,brakes)
  if ws.readOnly or d.version~=ws.version or (u.courseJob and not u.courseJob.done) then return end
  local version=ws.version
  local store=app.state().settings
  local cat=settings.get(store,'brakeCat')
  local margin=settings.get(store,'edgeMargin')
  local rs=d.ctx.realEdges
  local physical=rs and rs.state=='ready' and rs.result or nil
  if not brakes and rs and rs.state=='loading' then u.msg={key='limits.wait'};return end
  local previous=u.limitScan
  local modelKey=not brakes and course.modelKey(margin,physical,cat,d.ctx,d.line.closed)
  u.stroke,u.msg,u.points=nil,nil,{}
  if not brakes then u.majMsg=nil end
  local job=jobs.start('courseAuto',function()
    local doc,reason,n,post,stamp
    if brakes then doc,reason,n=course.brakes(d.line,d.ctx,cat)
    else
      local prior=ws.idealSolution
      if prior and prior.modelKey==modelKey and prior.physical==physical and course.sameShape(d.line.doc,prior.doc) then
        return {reason='course.unchanged',post=prior.post}
      end
      doc,reason,post,stamp=course.ideal(d.line,d.turns,margin,physical,cat,d.ctx,previous)
    end
    return {doc=doc,reason=reason,count=n,post=post,stamp=stamp}
  end)
  u.courseJob=job
  job.onDone=function(j)
    if u.courseJob~=j or app.state().ws~=ws then return end
    u.courseJob=nil
    if ws.readOnly or ws.version~=version or ws.bundle.fast~=d.line.doc or u.stroke then
      u.msg={key='course.changed'};return
    end
    if not j.ok then u.msg={key='diag.common.error',params={message=tostring(j.error)}};return end
    local result=j.result
    if brakes and not result.doc and (result.reason=='course.noBrake' or result.reason=='studio.brakesCovered') then
      u.layers.brake,u.layers.marks=true,true
    end
    if not result.doc then
      if result.post then u.limitScan,u.limitVersion,u.group=result.post,ws.version,nil end
      u.msg={key=result.reason};return
    end
    local b=ws.bundle
    local key=brakes and 'course.autoB' or 'course.ideal'
    local changed=workspace.commit(ws,{key=key},{fast=result.doc,pit=b.pit,hints=b.hints,drs=b.drs})
    if not brakes then
      if ws.prefs and result.stamp then
        ws.prefs.idealStamp=result.stamp
        require('src/ui/screens/diagnostic').savePrefs(app,ws)
      end
      ws.idealSolution={doc=result.doc,modelKey=modelKey,physical=physical,post=result.post}
      u.limitScan,u.limitVersion,u.group=result.post,ws.version,nil
    end
    if not changed then u.msg={key='course.unchanged'};return end
    u.layers.line=true
    if brakes then
      u.layers.brake,u.layers.marks=true,true
      u.msg={key='course.added',params={n=result.count}}
    else
      u.layers.ghost=true
      local post=result.post
      u.msg=post and {key='limits.synced',params={n=post.measured,total=result.doc.n}}
        or {key='limits.noPhysics'}
    end
  end
  app.run(job)
end

function M.autoButton(app,ws,d,u,brakes,x,y,w,h)
  local busy=u.courseJob and not u.courseJob.done
  local key=brakes and 'course.autoB' or 'course.ideal'
  if widgets.button('##'..key,t(busy and 'maj.working' or key),x,y,w,h,brakes and 'gold' or 'green',
      ws.readOnly or busy or (u.majJob and not u.majJob.done) or u.stroke~=nil,12) then
    auto(app,ws,d,u,brakes)
  end
  if not draw.inert and draw.hovered(x,y,w,h) and ui.setTooltip then
    ui.setTooltip(t(key..'Tip'))
  end
end

function M.actions(u,x,y,w,id)
  local st=u.stroke
  local n=st and st.nodes and #st.nodes or 0
  local bw=math.floor(w*0.28)
  if widgets.button('##pointBack'..id,'− 1',x,y,bw,26,'dark',n==0,11) then
    if n==1 then u.stroke=nil else table.remove(st.nodes);st.path=course.trace(st.nodes,u.drawMode) end
  end
  if widgets.button('##pointApply'..id,t('studio.applyN',{n=n}),x+bw+4,y,w-bw-4,26,'green',n<2
    or not st.nodes[n].i or st.iA==st.nodes[n].i,11) and u.stroke then
    st.apply=true
  end
  return y+30
end

function M.draw(app,ws,d,u,x,y,w)
  local target=M.side(u)
  local width=u.tool=='width'
  local fixed=u.tool=='brake' or u.tool=='speed'
  local re=d.line.measured
  local physical=re and re.usable and re.left and re.right
  local count=(width or fixed) and 3 or 5
  local narrow=w<155+count*98
  local area=narrow and w or w-155
  local bw=(area-4*(count-1))/count
  local labels={width and 'course.both' or 'course.line','course.left',
    'course.right','course.realLeft','course.realRight'}
  local short={'course.short','course.l','course.r','course.rl','course.rr'}
  for k=1,count do
    local side=({0,1,-1,2,-2})[k]
    local bx=x+(k-1)*(bw+4)
    local blocked=(fixed and side~=0) or (k>3 and not physical)
    if widgets.button('##target'..k,t((bw<94 and not width) and short[k] or labels[k]),
      bx,y,bw,26,target==side and 'gold' or 'dark',
        blocked,12) then
      if width then u.widthSide=side else u.side=side end
      u.stroke,u.points,u.msg,u.panel=nil,{},nil,'corner'
      u.drsDrag,u.drsCreate,u.drsDraft=nil,nil,nil
      if width or side~=0 then u.layers.edges=true else u.layers.line=true end
      if k>3 then u.layers.real=true;u.msg={key='course.realHelp'} end
    end
    if draw.hovered(bx,y,bw,26) and ui.setTooltip then
      ui.setTooltip(t(labels[k])..(k>3 and (' · '..t(physical and 'course.realHelp' or 'course.noMeasure')) or ''))
    end
  end
  M.autoButton(app,ws,d,u,false,narrow and x or x+w-148,narrow and y+30 or y,narrow and w or 148,26)
  local h=narrow and 60 or 30
  if u.tool=='draw' then
    local mode=u.drawMode or 'curve'
    local span=(w-12)/4
    for k,key in ipairs({'free','straight','curve','magnet'}) do
      local bx=x+(k-1)*(span+4)
      local active=key==mode or (k==4 and (u.magnet~=false) and target~=0)
      if widgets.button('##draw'..key,t('course.'..key),bx,y+h,span,24,active and 'gold' or 'dark',
          k==4 and target==0,11) then
        if k==4 then u.magnet=u.magnet==false else
          if key=='free' or mode=='free' then u.stroke=nil end
          u.drawMode=key;u.msg=nil
          if u.stroke and u.stroke.nodes then u.stroke.path=course.trace(u.stroke.nodes,key) end
        end
      end
      if draw.hovered(bx,y+h,span,24) and ui.setTooltip then ui.setTooltip(t('course.'..key..'Help')) end
    end
    h=h+28
  end
  return h
end
return M
