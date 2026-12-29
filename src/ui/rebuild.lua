local mapTools = require('src/ui/map_tools')
local core=require('src/core/rebuild')
local edges=require('src/core/plan_edges')
local wsOps=require('src/core/workspace')
local jobs=require('src/core/jobs')
local draw=require('src/ui/draw')
local wdg=require('src/ui/widgets')
local map=require('src/ui/map2d')
local views=require('src/core/view2d')
local layers=require('src/ui/aux_layers')
local spline=require('src/core/spline_io')
local limits=require('src/core/track_limits')
local brakes=require('src/core/brake_zones')
local F=spline.F
local c=require('src/ui/theme').c
local t=require('src/i18n/init').t
local M={}
local function tr(k,args) return t('rebuild.'..k,args) end
local copy = require('src/core/shallow_copy')
local function selectTool(a,k)
  a.tool=k;a.moving=nil;a.pick=nil;a.points={};a.confirm=nil
end
local function blank(a,ws)
  local draft=wsOps.new({layout=ws.layout,loaded=ws.loaded},ws.cats)
  draft.game,draft.prefs=ws.game,ws.prefs
  local base=ws.origin.fast or ws.bundle.fast
  local doc=spline.clone(base)
  for i=0,doc.n-1 do
    local v=doc.extra[i].v
    v[F.sideLeft],v[F.sideRight],v[F.brake]=0,0,0
  end
  draft.bundle.fast=doc
  draft.bundle.pit=nil
  local drs=require('src/core/drs_io')
  draft.bundle.drs=drs.update(ws.origin.drs,{}) or ws.origin.drs
  local _,_,raw=core.sections(draft.bundle)
  draft.bundle.hints=require('src/core/hints_io').read(raw)
  a.draft,a.baseVersion,a.refs,a.done=draft,ws.version,false,{}
  a.data,a.version,a.msg=nil,nil,tr('blank')
  a.side,a.physical,a.lastWs=1,false,nil
  selectTool(a,'sides')
end
local autosave=require('src/core/autosave')
function M.history(a,redo)
  if not a or not a.draft or a.job or a.writing then return end
  local cmd=(redo and wsOps.redo or wsOps.undo)(a.draft)
  if cmd then
    a.done=copy(redo and cmd.label.afterLayers or cmd.label.prior)
    if redo then a.draftStamp=cmd.label.outStamp else a.draftStamp=cmd.label.inStamp end
    a.points={};a.msg=tr(redo and 'draft' or 'undone')
    a.data,a.version,a.lastTask,a.finishVersion=nil,nil,nil,nil
  end
end

function M.checkpoint(app,force)
  local u=app.state().ui.editor
  local a=u and u.build
  if not a or not a.draft or not a.session or a.writing or a.session.savedVersion==a.draft.version then return end
  if not force and a.job then return end
  if not force and not autosave.due(a.session,require('src/core/platform').now(),a.draft) then return end
  local session,ws=a.session,a.draft
  if force then return autosave.save(session,ws) end
  local j=jobs.start('planCheckpoint',function() return autosave.save(session,ws) end)
  a.writing=j
  j.onDone=function(task)
    a.writing=nil
    if not task.ok or not task.result then
      session.lastSave=require('src/core/platform').now()
      a.msg=t('studio.noDraftBackup')
    end
  end
  app.run(j)
end

local function closeDraft(a)
  if a.session then autosave.clear(a.session.settingsDir,a.session.circuit,a.session.layout,a.session) end
  a.draftStamp,a.finishVersion=nil,nil
  a.draft,a.refs,a.done,a.data,a.version,a.lastWs=nil,nil,nil,nil,nil,nil
  selectTool(a,'sides')
end
local function data(a,ws,d)
  if not a.draft then return d end
  if not a.data or a.data.version~=ws.version then
    local ctx=wsOps.context(ws)
    a.data={line=ctx.fast,ctx=ctx,origin=d.origin or d.line,pit=ctx.pit,turns=ctx.turns,version=ws.version}
  end
  a.data.ctx.realEdges=ws.loaded.realEdges
  return a.data
end
local function update(a,ws,d,re)
  local line=d.line
  if a.version~=ws.version or a.model~=re then
    a.version,a.model=ws.version,re
    a.confirm=nil
    a.row,a.starts=core.inventory(ws,d,re)
    a.file=limits.file(line,true)
    a.original=limits.file(d.origin or line,true)
    d.zones=d.zones or brakes.index(line)
    a.brakes=#d.zones.list
    a.hi=math.min(a.hi,line.total);a.lo=math.min(a.lo,line.total)
    a.pieces={}
    local _,mask=core.sections(ws.bundle)
    local last,pts
    for i=0,line.n-1 do
      if mask[i] then
        if mask[i]~=last then
          pts={};table.insert(a.pieces,{pts=pts,color=mask[i]=='R' and c.realEdge or c.pit,width=4,stable=true})
        end
        local x,_,z=line:pos(i)
        pts[#pts+1]={x=x,z=z}
      end
      last=mask[i]
    end
    if a.draft then a.draftEdges=limits.file(line).estimatedBorders end
  end
end
local function mark(a,k,info)
  if not a.draft then return end
  local done=a.done
  if k=='all' or k=='path' or k=='ideal' then
    done.line=true;done.edges=true
    done.brake=k=='all' and info.brake~=false or nil
    if k=='all' then done.drs=info.drs~=false;done.pit=info.pitPresent or info.pit~=false end
  elseif k=='autoEdges' or k=='edges' or k=='side' or k=='trace' then done.edges=true
  elseif k=='pit' or k=='pitPath' then done.pit=true
  elseif k=='brake' or k=='manualBrake' then done.brake=true
  elseif k=='drs' or k=='manualDrs' then done.drs=true end
end
local function render(a,app,ws,d)
  local L={}
  local p=a
  if a.draft then
    local layer=copy(a.layers)
    local done=a.done
    for _,k in ipairs({'photo','surface','ghost','real'}) do layer[k]=a.refs and layer[k] end
    for _,k in ipairs({'line','pit','drs','brake'}) do layer[k]=done[k] and layer[k] end
    layer.marks=done.brake and layer.marks
    layer.edges=false
    p={view=a.view,layers=layer,photoMap=a.photoMap}
  end
  layers.apply(app,ws,d,p,'build',L)
  a.photoMap=p.photoMap
  if a.draft and a.done.edges and a.layers.edges then
    for _,pts in ipairs(a.draftEdges) do
      if #pts>1 then table.insert(L.polylines,{pts=pts,width=2,color=c.edgeLeft,stable=true}) end
    end
  end
  if a.draft and a.refs and not a.done.line and a.layers.ghost then L.ghost=d.origin end
  if a.tool=='sides' and (not a.draft or a.refs) and a.layers.edges then
    local ref=a.draft and d.origin or d.line
    if ref and (ref~=a.guideLine or a.guideSide~=a.side) then
      a.guideSide,a.guideLine=a.side,ref
      a.guidePieces=ref and require('src/core/course_tools').overlay(ref,a.side) or {}
    end
    for _,pts in ipairs(a.guidePieces or {}) do
      if #pts>1 then table.insert(L.polylines,{pts=pts,color=c.accentTop,width=2,stable=true}) end
    end
  end
  if (not a.draft or a.done.line) and a.layers.line then
    for _,q in ipairs(a.pieces) do if #q.pts>1 then table.insert(L.polylines,q) end end
  end
  return L
end
function M.draw(app,live,source,u,x,y,w,h,l,r,gap)
  local a=u.build
  if not a or a.ws~=live then
    a={ws=live,view=views.new(),points={},width=10,lo=0,hi=math.min(4000,source.line.total),
      tool='sides',side=1,snap=true,radius=2,physical=false}
    u.build=a
  end
  if not a.sessionChecked and not live.readOnly then
    a.sessionChecked=true
    local dir=app.state().settings.dir
    local layout=live.layout
    if dir and layout and layout.circuit then
      local key='@plan@'..(layout.layout or '')
      a.session=autosave.new(dir,layout.circuit,key)
      if a.session and autosave.peek(dir,layout.circuit,key,live) then
        app.dialog({title=tr('title'),body=t('studio.resumeDraft'),color=c.warn,
          buttons={{label=t('common.cancel'),style='dark'},
          {label=t('studio.resume'),style='gold',action=function()
            if app.state().ws~=live or live.readOnly then return end
            local fresh=wsOps.new({layout=live.layout,loaded=live.loaded},live.cats)
            fresh.game,fresh.prefs=live.game,live.prefs
            local sess=autosave.load(dir,l.circuit,key,fresh)
            if sess then
              a.session,a.draft,a.baseVersion,a.refs=sess,fresh,live.version,false
              a.data,a.version,a.lastWs=nil,nil,nil
              selectTool(a,'sides')
              local last=a.draft.stack:peek()
              a.done=copy(last and last.label.afterLayers)
              a.draftStamp=last and last.label.outStamp
              a.msg=tr('draft')
            else a.draft=nil;a.msg=t('studio.noDraftBackup') end
          end}}})
      end
    end
  end
  local ws=a.draft or live
  local d=data(a,ws,source)
  local rs=live.loaded.realEdges
  local re=rs and rs.state=='ready' and rs.result or nil
  local line=d.line
  line.measured,line.saved=re,ws.origin.fast or source.line.doc
  update(a,ws,d,re)
  local busy=a.job~=nil or a.writing~=nil
  local stale=a.draft and a.baseVersion~=live.version
  local locked=busy or live.readOnly or stale
  local v=a.view
  mapTools.frame(v,line,x+l+gap,y+5,w-l-r-2*gap,h-10,'plan')
  local function fit() v:fit(views.bounds(line),25);a.fit=true end
  if not a.fit then fit() end
  local function run(task)
    if locked or a.job then return end
    a.confirm=nil
    local ver=ws.version
    local category=require('src/core/settings').get(app.state().settings,'brakeCat')
    if (task=='all' or task=='ideal') and a.lastTask==task and a.lastWs==ws and a.lastVersion==ver
      and a.lastWidth==a.width and a.lastModel==re and a.lastCategory==category then
      a.msg=a.lastMessage;return
    end
    local options=copy(a)
    options.points=copy(a.points)
    options.category=category
    options.margin=require('src/core/settings').get(app.state().settings,'edgeMargin')
    local j=jobs.start('rebuild',function()
      local b,why,info
      if task=='S' or task=='R' or task=='L' then b,why=core.section(ws.bundle,options.lo,options.hi,task,options.both)
      else b,why,info=core.run(ws,d,options,task,re) end
      return {b=b,why=why,info=info or {}}
    end)
    a.job=j
    j.onDone=function(job)
      a.job=nil
      if app.state().ws~=live or ws.version~=ver or live.readOnly or (a.draft or live)~=ws then return end
      local res=job.ok and job.result
      if not res or not res.b then
        local reason=res and res.why or 'failed'
        a.msg=reason:find('%.') and t(reason) or tr(reason)
        return
      end
      if task=='routeAll' then task='all';a.fit=nil end
      local info=res.info
      local label={key='rebuild.title',prior=a.draft and copy(a.done) or nil,inStamp=a.draftStamp}
      local changed=wsOps.commit(ws,label,res.b)
      mark(a,task,info)
      if a.draft then label.afterLayers=copy(a.done) end
      if info.idealStamp then
        if a.draft then a.draftStamp=info.idealStamp
        elseif ws.prefs then
          ws.prefs.idealStamp=info.idealStamp
          require('src/ui/screens/diagnostic').savePrefs(app,ws)
        end
      end
      if a.draft then label.outStamp=a.draftStamp end
      a.points={}
      a.msg=tr(changed and (a.draft and 'draft' or 'done') or 'unchanged')
      if info.estimated then a.msg=tr('sources',{m=info.physical,f=info.retained,e=info.estimated}) end
      if task=='all' or (task=='pit' and info.pit==false) then
        local issues={}
        for _,k in ipairs({'ideal','brake','drs','pit','boxes','grid'}) do
          if info[k]==false then issues[#issues+1]=tr(k) end
        end
        if #issues>0 then a.msg=tr('partial')..' '..table.concat(issues,', ')..'. '..a.msg end
      end
      if info.pitReview then a.msg=t('studio.reviewPit')..' '..a.msg end
      a.lastCategory=category
      a.lastTask,a.lastWs,a.lastVersion,a.lastWidth,a.lastModel,a.lastMessage=task,ws,ws.version,a.width,re,a.msg
      if task=='path' then a.fit=nil end
      if task=='all' or task=='path' or task=='ideal' then a.layers.line=true end
      if task=='all' or task=='autoEdges' or task=='edges' or task=='side' or task=='trace' then a.layers.edges=true end
      if task=='all' or task=='pit' or task=='pitPath' then a.layers.pit=true end
      if task=='all' or task=='brake' or task=='manualBrake' then a.layers.brake=true;a.layers.marks=true end
      if task=='all' or task=='drs' or task=='manualDrs' then a.layers.drs=true end
      if task=='boxes' or task=='grid' then
        u.mode='grid';u.leftPage='tools';u.openGarage=task=='boxes';u.grid=nil
      end
    end
    app.run(j)
  end
  draw.rect(x,y,l,h,c.bgPanel);draw.rect(x+w-r,y,r,h,c.bgPanel)
  local px,cy,bw=x+14,y+14,l-28
  local function btn(k,style,disabled,label)
    local hit=wdg.button('##make'..k,label or tr(k),px,cy,bw,26,style or 'dark',busy or disabled,11)
    cy=cy+30;return hit
  end
  local function note(s,height,col)
    draw.textBox(s,'body',11.5,px,cy,bw,height,'start','center',true,col or c.text2)
    cy=cy+height+4
  end
  local function pair(keys,selected,disabled)
    local n=#keys
    local result
    for i,k in ipairs(keys) do
      if wdg.button('##pair'..k,tr(k),px+(i-1)*bw/n,cy,bw/n-3,26,selected==k
        and 'gold' or 'dark',busy or disabled,11) then
        result=k
      end
    end
    cy=cy+30
    return result
  end
  local panelOnly
  cy,panelOnly=layers.header(app,a,'build',px,cy,bw)
  local needLine=a.draft and not a.done.line
  if not panelOnly then
    if btn('all','gold',locked) then run('all') end
    if a.draft then
      if btn('finish','green',locked or needLine or a.file.unknown>0) then
        if a.finishVersion~=ws.version and (live.bundle.objects or live.bundle.starts
          or live.bundle.pit and not ws.bundle.pit) then
          a.finishVersion=ws.version;a.msg=t('studio.finishConfirm');return
        end
        local b=copy(ws.bundle)
        b.pit=b.pit or live.bundle.pit or live.origin.pit
        b.objects=b.objects or live.bundle.objects
        b.starts=b.starts or live.bundle.starts
        if a.draftStamp and live.prefs then
          live.prefs.idealStamp=a.draftStamp
          require('src/ui/screens/diagnostic').savePrefs(app,live)
        end
        wsOps.commit(live,{key='rebuild.title'},b,true)
        closeDraft(a);a.msg=tr('done')
        u.grid,u.pits,u.limitScan,u.drsDraft=nil,nil,nil,nil
        return
      end
      if btn('cancel','red') then closeDraft(a);a.msg=tr('cancelled');return end
      if btn('refs',a.refs and 'gold' or 'dark') then
        a.refs=not a.refs
        if a.refs then a.layers.surface=true;a.layers.ghost=true end
      end
      if btn('undo','dark',not ws.stack:canUndo()) then
        M.history(a,false)
        return
      end
    elseif btn('reset','red',locked,a.confirm and tr('confirm') or nil) then
      if a.confirm==live.version then blank(a,live);if a.session then a.session.savedVersion=nil end;return end
      a.confirm=live.version;a.msg=tr('warning')
    end
    local missing={sides=a.file.unknown>0,pitPath=not d.pit,manualBrake=a.brakes==0,
      manualDrs=#d.ctx.drs==0,path=needLine}
    for _,k in ipairs({'sides','path','pitPath','manualBrake','manualDrs','traffic'}) do
      local disabled=busy or (needLine and k~='sides' and k~='path')
      if layers.tool(k,tr(k)..(missing[k] and '  !' or ''),px,cy,bw,a.tool==k,nil,disabled) then
        selectTool(a,k);a.msg=nil
      end
      cy=cy+33
    end
    if not a.draft then
      for _,k in ipairs({'boxes','grid'}) do
        local empty=k=='boxes' and #a.row==0 or k=='grid' and a.starts==0
        if btn(k,'dark',false,tr(k)..(empty and '  !' or '')) then
          if empty and re and re.index and not re.partial and (k=='grid' or d.pit) and not locked then run(k)
          else u.mode='grid';u.grid=nil;u.openGarage=k=='boxes' end
        end
      end
      if btn('save','green',locked or not wsOps.dirty(ws),t('studio.review')) then app.go('verify') end
    end
    if btn('fit','dark') then fit() end
    note(busy and t('maj.working') or stale and tr('stale') or a.msg or tr(a.draft and 'draft'
      or 'audit'),math.max(34,math.min(130,h-(cy-y)-6)),c.warnText)
  end
  px,bw,cy=x+w-r+14,r-28,y+14
  note(tr(a.tool),21,c.accentText)
  local L=render(a,app,ws,d)
  local side=a.tool=='sides'
  local zone=a.tool=='manualBrake' or a.tool=='manualDrs'
  local traffic=a.tool=='traffic'
  if traffic then
    note(tr('segment'),42)
    for _,key in ipairs({'lo','hi'}) do
      if btn(key,a.pick==key and 'gold' or 'dark',false,tr(key)..('  %.0f m'):format(a[key])) then a.pick=key end
      a[key]=wdg.slider('##road'..key,a[key],0,line.total,1,px,cy,bw,18,busy);cy=cy+22
      local xx,_,zz=line:pointAt(a[key])
      L.dots[#L.dots+1]={x=xx,z=zz,color=key=='lo' and c.realEdge or c.brake,r=6}
    end
    if btn('both',a.both and 'gold' or 'dark',locked) then a.both=not a.both end
    if btn('R','green',locked or needLine) then run('R') end
    if btn('L','dark',locked or needLine) then run('L') end
    if btn('S','dark',locked or needLine) then run('S') end
    note(tr('returnInfo'),76,c.warnText)
  else
    if side then
      local dir=pair({'left','right'},a.side==1 and 'left' or 'right')
      if dir then a.side=dir=='left' and 1 or -1;a.points={};a.layers.edges=true end
      local kind=pair({'fileSide','meshSide'},a.physical and 'meshSide' or 'fileSide')
      if kind then a.physical=kind=='meshSide';a.points={} end
      note(tr('counts',{l=a.original.left,r=a.original.right,n=(d.origin or line).n}),36)
      if btn('autoEdges','gold',locked) then run('autoEdges') end
      if btn('side','dark',locked or (a.physical and not re),tr(a.physical and 'measure' or 'side')) then
        run('side')
      end
      if btn('edges','dark',locked) then run('edges') end
      local shape=pair({'curve','straight'},a.edgeStraight and 'straight' or 'curve')
      if shape then a.edgeStraight=shape=='straight' end
      if btn('snap',(not a.edgeStraight or a.snap) and 'green' or 'dark',locked or not a.edgeStraight) then
        a.snap=not a.snap
      end
      note(tr('radius')..('  %.1f m'):format(a.radius),17)
      a.radius=wdg.slider('##snapRadius',a.radius,0.25,6,0.25,px,cy,bw,18,busy);cy=cy+22
      if h>600 then note(tr(re and 'traceHelp' or 'fileHelp'),50,c.text2) end
      if btn('rescan','dark',rs and rs.state=='loading') then
        live.loaded.realEdges=nil
        require('src/ui/surface_map').reset()
        require('src/ui/screens/diagnostic').startRealEdges(app,app.state().session.current)
        a.model=nil;a.photoMap=nil;u.photoMap=nil;u.grid=nil;u.limitScan=nil
        return
      end
    else
      local task=({path='ideal',pitPath='pit',manualBrake='brake',manualDrs='drs'})[a.tool]
      if a.tool=='path' or a.tool=='pitPath' then
        local shape=pair({'curve','straight'},a.straight and 'straight' or 'curve')
        if shape then a.straight=shape=='straight' end
      end
      if a.tool=='path' and #a.points>=(line.closed and 4 or 2) then
        if btn('routeAll','gold',locked) then
          local selected,ver=ws,ws.version
          app.dialog({title=tr('routeAll'),body=t('studio.routeWarning'),color=c.warn,
            buttons={{label=t('common.cancel'),style='dark'},
              {label=tr('confirm'),style='gold',action=function()
                if app.state().ws==live and not live.readOnly and (a.draft or live)==selected
                    and selected.version==ver and not a.writing then run('routeAll') end
              end}}})
        end
      elseif btn(task,'gold',locked,tr('auto')..' · '..tr(task)) then run(task) end
      local loop=a.tool=='path' and line.closed
      note(zone and tr('zoneHelp') or tr(loop and 'draw' or 'drawOpen',{n=#a.points}),60)
    end
    local action=pair({'back','clear'},nil,#a.points==0)
    if action=='back' then table.remove(a.points)
    elseif action=='clear' then a.points={} end
    local minimum=a.tool=='path' and line.closed and 4 or 2
    if btn('apply','green',locked or #a.points<minimum,tr('apply')..' ('..#a.points..')') then
      run(side and 'trace' or a.tool)
    end
    if #a.points>1 then table.insert(L.polylines,{pts=a.points,color=c.accent,width=3}) end
    mapTools.preview(v,L,a.points,a.moving)
  end
  if side or a.tool=='path' then
    note(tr('width')..('  %.1f m'):format(a.width),18)
    a.width=wdg.slider('##buildWidth',a.width,5,30,0.5,px,cy,bw,20,busy);cy=cy+24
  end
  if cy-y+46<h then note(tr('file',{n=a.file.estimated,m=a.file.unknown}),40) end
  if a.draft and cy-y+56<h then note(tr('draft'),52,c.warnText) end
  if not needLine and cy-y+45<h then note(tr('derived',{v=#d.turns,b=a.brakes}),40,c.text) end
  map.draw(v,L)
  local ptr=map.pointer('##buildMap',v,fit,{drawing=not traffic})
  if ptr.released or not (ptr.down or ptr.pressed) then a.moving=nil end
  if locked or not ptr.hovered or not ptr.wx or ptr.doubleClicked then return end
  if not traffic and ptr.pressed then a.moving=mapTools.near(v,a.points,ptr) end
  if a.moving then
    if ptr.dragging then
      if side then
        local q=edges.point(line,ptr.wx,ptr.wz,a.side,re,(not a.edgeStraight or a.snap) and a.radius)
        if q then a.points[a.moving]=q end
      else
        local s=line:project(ptr.wx,ptr.wz).s
        local xx,height,zz=line:pointAt(s)
        a.points[a.moving]={x=zone and xx or ptr.wx,z=zone and zz or ptr.wz,y=height,s=s}
      end
    end
    return
  end
  if side and (ptr.pressed or (ptr.dragging and ptr.hovered)) then
    local q=edges.point(line,ptr.wx,ptr.wz,a.side,re,(not a.edgeStraight or a.snap) and a.radius)
    if q then
      local prev=a.points[#a.points]
      if not prev or q.i~=prev.i then a.points[#a.points+1]=q else a.points[#a.points]=q end
      a.msg=tr(q.source=='mesh' and 'meshSnap' or q.source=='file' and 'fileSnap' or 'freeSnap')
    elseif ptr.pressed then a.msg=tr('wrongSide') end
  elseif ptr.pressed then
    local s=line:project(ptr.wx,ptr.wz).s
    if traffic then
      local key=a.pick or 'lo';a[key]=s;a.pick=key=='lo' and 'hi' or 'lo'
    else
      local xx,height,zz=line:pointAt(s)
      if zone and #a.points>=2 then a.points={} end
      a.points[#a.points+1]={x=zone and xx or ptr.wx,z=zone and zz or ptr.wz,y=height,s=s}
    end
  end
end
return M
