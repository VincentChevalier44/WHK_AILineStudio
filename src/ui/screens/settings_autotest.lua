-- Réglages › Auto-test (PDR §22-8) : les vérifications en jeu dont dépendent les fonctions de l'app. Chacune
-- dit ce qu'elle débloque, ce qu'il faut faire, et garde son résultat (lié à la version de CSP). T-01 est
-- exécuté par l'app ; T-10 et T-02 chargent une copie de la ligne sur l’IA choisie et l'utilisateur dit ce qu'il voit ;
-- T-11, T-15 et T-16 sont des observations. Mesures de performance (§3) affichées en bas.
local autotest = require('src/core/autotest')
local draw = require('src/ui/draw')
local linesKey = require('src/core/lines_key')
local i18n = require('src/i18n/init')
local jobs = require('src/core/jobs')
local selftest = require('src/core/selftest')
local trackTest = require('src/core/track_test')
local theme = require('src/ui/theme')
local widgets = require('src/ui/widgets')

local M = {}
local c = theme.c
local t = i18n.t

M.PAD = 28 -- px logiques
M.ROW_H = 118 -- px logiques par vérification
local function passed(st, id)
  return selftest.passed(st.selftest, id, st.env)
end

local function record(app, id, ok, detail)
  local st = app.state()
  local done, e = selftest.record(st.selftest, id, ok, st.env, detail)
  if not done then
    st.ui.autotest.msg = { key = 'autotest.err.record', params = { message = tostring(e) } }
  end
end

-- Lance T-01 sur le tracé importé (dossier de test retiré à la fin).
local function runT01(app, u)
  local st = app.state()
  local layout = st.session.current and st.session.current.layout
  if not layout then
    return
  end
  u.busy = 'T-01'
  local job = jobs.start('autotestT01', function()
    return { selftest.t01(layout.dir,not layout.hasLine) }
  end)
  job.onDone = function(j)
    u.busy = nil
    local ok, steps = j.ok and j.result[1], j.ok and j.result[2] or {}
    local failed
    for _, s in ipairs(steps) do
      if not s.ok then
        failed = s
        break
      end
    end
    local detail = failed and (failed.name .. (failed.detail and (' — ' .. failed.detail) or '')) or nil
    record(app, 'T-01', ok == true, detail or (not j.ok and tostring(j.error) or nil))
  end
  app.run(job)
end

-- Écrit la copie (T-10 : décalée, T-02 : sans grille) puis la charge sur l'IA de démonstration.
local function reserved(st,cur,force)
  if not cur or not cur.layout then return end
  local bridge=require('src/game/safety_bridge')
  local sc=bridge.current(st,cur,force)
  if bridge.uncertain(sc) then return -1, sc.simPaused end
  return sc.index
end

-- La copie peut-elle encore être chargée (même tracé en jeu, même IA, onglet ouvert) ?
local function unchanged(st,p,force)
  return st.session.current==p.cur and not st.session.online and st.screen=='settings'
    and st.ui.settings.tab=='autotest' and require('src/core/session').isInGame(st.session,p.cur.layout)
    and reserved(st,p.cur,force)==p.sc and trackTest.sameDriver(st.sim.driver(p.car),p.driver)
end

-- Charge la copie annoncée sur l'IA choisie ; échec : clé rendue.
local function loadPending(st,u,p)
  u.busy,u.pending=nil,nil
  if not linesKey.owns(st.sim,p.claim) then
    u.msg={key='ontrack.test.claimFailed'}
    linesKey.release(st.sim,p.claim)
    return
  end
  local ok,loaded=pcall(st.sim.setAISpline,p.car,p.path,nil,p.cur.layout.dir)
  if ok and loaded then
    u.loaded,u.target,u.driver,u.source,u.claim=p.id,p.car,p.driver,p.cur,p.claim
    u.retryIn,u.retries=nil,0
    if st.suite then require('src/core/suite').lineGiven(st.suite,st.sim,st.sim.trackIds and st.sim.trackIds()) end
  else
    u.msg={key='autotest.err.load'}
    linesKey.release(st.sim,p.claim)
  end
end
local function loadCopy(app, u, id)
  local st = app.state()
  local cur = st.session.current
  local doc = cur and cur.loaded and cur.loaded.fast
  if not (doc and st.sim) then
    return
  end
  if not u.car or u.busy or u.loaded then return end
  local car,driver=u.car,st.sim.driver(u.car)
  if not driver or st.session.online then return end
  local sc=reserved(st,cur)
  if sc==-1 then u.msg={key='sc.link.waiting'};return end
  if sc==car then u.msg={key='sc.excluded',params={n=car}};return end
  local reason=st.sim.splineSupport and st.sim.splineSupport(false)
  if reason then u.msg={key=reason};return end
  u.busy,u.msg=id,nil
  local kind=id=='T-10' and 't10' or 't02'
  local job=jobs.start('autotestCopy',function()
    local path,e,copy=autotest.writeCopy(cur.layout.dir,doc,kind)
    local most,mean=linesKey.deviation(copy,doc)
    return {path,e,most and {max=most,mean=mean}}
  end)
  job.onDone=function(j)
    if not j.ok then u.busy=nil;u.msg={key='autotest.err.write',params={message=tostring(j.error)}};return end
    if not j.result[1] then u.busy=nil;u.msg=j.result[2];return end
    local p={id=id,car=car,driver=driver,cur=cur,sc=sc,path=j.result[1]}
    if not unchanged(st,p,true) then u.busy=nil;u.msg={key='autotest.changed'};return end
    -- Clé partagée avec AdvancedIA (src/core/lines_key.lua) : annoncée d'abord, copie chargée après son retrait.
    local err
    p.claim,err=linesKey.claim(st.sim,st.sim.trackIds and st.sim.trackIds(),1,j.result[3])
    if err then u.busy,u.msg=nil,err;return end
    if p.claim then
      p.wait,u.pending=linesKey.CLAIM_WAIT_S,p
    else
      loadPending(st,u,p)
    end
  end
  app.run(job)
end

function M.reset(app)
  local st=app.state()
  local u=st.ui.autotest
  if not u or not u.loaded then return true end
  local name=st.sim and st.sim.driver(u.target)
  if st.session.online or not require('src/core/session').isInGame(st.session,u.source.layout)
      or (name and not trackTest.sameDriver(name,u.driver)) then
    u.loaded,u.target,u.source,u.retryIn=nil,nil,nil,nil
    u.msg={key='studio.testDetached'}
    linesKey.release(st.sim,u.claim);u.claim=nil
    return false
  end
  local ok,restored=false,false
  if name then ok,restored=pcall(st.sim.setAISpline,u.target,nil,nil,u.source.layout.dir) end
  if not ok or not restored then
    u.retryIn=1
    u.msg={key='autotest.resetFailed'}
    return false
  end
  u.loaded,u.target,u.source,u.msg,u.retryIn=nil,nil,nil,nil,nil
  linesKey.release(st.sim,u.claim);u.claim=nil
  return true
end

---Fermeture de l'app : clé partagée rendue, même si l'IA garde encore la copie (demande d'AdvancedIA, 22/12/2026).
function M.release(app)
  local st=app.state()
  local u=st.ui.autotest
  if not u or not st.sim then return end
  linesKey.release(st.sim,u.claim);u.claim=nil
  if u.pending then linesKey.release(st.sim,u.pending.claim);u.pending,u.busy=nil,nil end
end

function M.update(app,dt)
  local st=app.state()
  local u=st.ui.autotest
  if not u then return end
  local p=u.pending
  if p then
    -- Lecture forcée du pont seulement au moment de charger.
    local due=p.wait<=dt
    if not st.sim or not unchanged(st,p,due) then
      u.pending,u.busy,u.msg=nil,nil,{key='autotest.changed'}
      if st.sim then linesKey.release(st.sim,p.claim) end
    else
      -- Temps de jeu hors pause : la relecture d'AdvancedIA s'arrête avec la partie.
      if not (st.sim.paused and st.sim.paused()) then p.wait=p.wait-dt end
      if p.wait<=0 then loadPending(st,u,p) end
    end
  end
  local shown=st.screen=='settings' and st.ui.settings.tab=='autotest'
  local scIndex,simPaused
  if u.loaded then scIndex,simPaused=reserved(st,u.source) end
  if u.loaded and (u.retryIn or not shown or st.session.current~=u.source or st.session.online
    or not st.sim or not trackTest.sameDriver(st.sim.driver(u.target),u.driver) or scIndex==u.target
      or (scIndex==-1 and not simPaused)) then
    u.retryIn=(u.retryIn or 0)-dt
    if u.retryIn<=0 and (u.retries or 0)<4 then
      u.retries=(u.retries or 0)+1
      M.reset(app)
    end
  end
  if not shown or not st.sim then return end
  if st.sim.ctrlAltPressed(87) then u.w=true end
  if st.sim.ctrlAltPressed(90) then u.z=true end
  u.refresh=(u.refresh or 0)-dt
  if u.refresh<=0 then
    local list={}
    local sc=reserved(st,st.session.current)
    for i=1,st.sim.carsCount()-1 do
      local name=st.sim.driver(i)
      if name and sc~=-1 and i~=sc then list[#list+1]={i=i,name=name} end
    end
    u.drivers=list;u.refresh=0.6
  end
end

function M.draw(app,x,y,w,h)
  local st=app.state()
  st.ui.autotest=st.ui.autotest or {}
  local u=st.ui.autotest
  local cur=st.session.current
  local live=st.sim and not st.session.online and st.sim.sim()
  local ready=live and cur and cur.layout and cur.loaded and cur.loaded.fast
    and require('src/core/session').isInGame(st.session,cur.layout)
  local ot=st.ui.ontrack
  local locked=u.busy or u.loaded or (ot and (ot.testJob or (ot.run and not ot.run.stopped)))
  x,w=x+18,w-36
  local function text(s,xx,yy,ww,hh,col,size,align)
    draw.textBox(s,'body',size or 12,xx,yy,ww,hh,align or 'start','center',true,col or c.text2)
  end
  text(t('autotest.title')..'   ·   '..tostring(st.env or '?'),x,y+4,w-130,28,c.accentText,16)
  local list=u.drivers or {}
  local pos=1
  for k,v in ipairs(list) do if v.i==u.car then pos=k end end
  if #list>0 then
    for j,step in ipairs({-1,1}) do
      if widgets.button('##pilot'..j,step<0 and '‹' or '›',x+(j-1)*38,y+36,34,26,'dark',locked or #list<2,16) then
        pos=(pos-1+step)%#list+1;u.msg=nil
      end
    end
    local car=list[pos]
    if not locked then u.car=car.i end
    text('T-10 / T-02   ·   #'..(u.target or car.i)..'   '..(u.loaded and u.driver
      or car.name),x+82,y+32,w-90,32,c.text,13)
  else
    u.car=nil
    text(t(live and 'autotest.noAI' or 'autotest.needGame'),x,y+32,w,32,c.warnText)
  end
  local notice=u.msg and t(u.msg.key,u.msg.params) or (u.loaded and t('autotest.active') or '')
  if notice~='' then text(notice,x,y+65,w,36,c.warnText) end
  local top=y+(notice~='' and 105 or 70)
  local per=math.max(1,math.min(#autotest.CHECKS,math.floor((y+h-top-30)/130)))
  local pages=math.ceil(#autotest.CHECKS/per)
  if u.loaded then u.page=math.floor((u.loaded=='T-10' and 1 or 2)/per)+1 end
  u.page=math.min(pages,u.page or 1)
  if pages>1 and not u.loaded then
    if not draw.inert and draw.hovered(x,top,w,y+h-top) and ui.mouseWheel()~=0 then
      u.page=math.max(1,math.min(pages,u.page+(ui.mouseWheel()<0 and 1 or -1)))
    end
    for k,step in ipairs({-1,1}) do
      if widgets.button('##page'..k,step<0 and '‹' or '›',x+w-120+(k-1)*88,y+5,32,24,'dark',false,15) then
        u.page=(u.page-1+step)%pages+1
      end
    end
    text(u.page..' / '..pages,x+w-88,y+4,56,26,c.text,12,'center')
  end
  for k=1,per do
    local check=autotest.CHECKS[(u.page-1)*per+k]
    if not check then break end
    local id=check.id
    local row=top+(k-1)*130
    local ok=passed(st,id)
    local r=st.selftest.results[id]
    local status=not r and 'todo' or r.env~=st.env and 'otherCsp' or ok and 'ok' or 'failed'
    draw.rect(x,row,w,124,c.bgField)
    draw.rect(x,row,3,124,ok and c.ok or c.line2)
    text(id..'   '..t('autotest.'..id..'.title'),x+12,row+2,w-215,23,c.text,13)
    text(t('autotest.status.'..status),x+w-202,row+2,190,23,ok and c.ok or c.warnText,11,'end')
    text(t('autotest.'..id..'.unlocks'),x+12,row+25,w-24,16,c.text3,11)
    text(t('autotest.'..id..'.how'),x+12,row+42,w-24,40,c.text2,11.5)
    local bx=x+w-12
    local function btn(tag,label,style,disabled)
      local str=t('autotest.'..label)
      local bw=widgets.buttonWidth(str,11.5,24)
      bx=bx-bw
      local fire=widgets.button('##'..tag..id,str,bx,row+87,bw,28,style,disabled,11.5)
      bx=bx-6
      return fire
    end
    local function verdict(allow)
      local hit=btn('ko','fails','red',not live) and 'fail' or nil
      if btn('ok','works','green',not live or not allow) then hit='ok' end
      if hit then
        local detail=u.loaded and ('#'..u.target..' '..u.driver) or nil
        if not u.loaded or M.reset(app) then
          u.msg=nil
          record(app,id,hit=='ok',detail)
          if id=='T-11' then u.restarted=nil end
          if id=='T-16' then u.w,u.z=nil,nil end
          if id=='T-15' then u.seen=nil end
        end
      end
    end
    local missing=autotest.missing(check,function(i) return passed(st,i) end)
    local note
    if u.loaded==id then
      if btn('rst','reset','amber',false) then M.reset(app) else verdict(true) end
    elseif #missing>0 then note=t('autotest.needs',{list=table.concat(missing,', ')})
    elseif check.kind=='auto' then
      if btn('run',u.busy==id and 'running' or 'run','gold',locked
        or st.session.online or not (cur and cur.layout)) then
        u.msg=nil;runT01(app,u)
      end
      if not cur then note=t('autotest.needTrack') elseif r and not ok then note=r.detail end
    elseif check.kind=='load' then
      if btn('load',u.busy==id and 'running' or 'load','gold',locked or not ready or not u.car) then
        loadCopy(app,u,id)
      end
      if not ready then note=t(live and 'autotest.needTrack' or 'autotest.needGame') end
    elseif check.kind=='restart' then
      if btn('rs','restart','gold',locked or not live) then
        u.restarted=st.sim.restartSession()
        u.msg=not u.restarted and {key='autotest.restartFail'} or nil
      end
      if u.restarted and not locked then verdict(true) end
    elseif not locked then
      if id=='T-16' then
        note='Ctrl+Alt+W '..(u.w and '✓' or '–')..'    Ctrl+Alt+Z '..(u.z and '✓' or '–')
        verdict(u.w and u.z)
      else
        local keys={'V','D','S','B','T','M'}
        u.seen=u.seen or {}
        local count=0
        note=''
        for _,key in ipairs(keys) do
          if ui.windowFocused() and not draw.inert and ui.keyboardButtonPressed(ui.KeyIndex[key]
            or key:byte(),false) then
            u.seen[key]=true
          end
          if u.seen[key] then count=count+1 end
          note=note..key..(u.seen[key] and '✓  ' or '–  ')
        end
        verdict(count==#keys)
      end
    end
    if note then text(note,x+12,row+84,bx-x-16,34,c.warnText,11) end
  end
  if st.perf then
    local function ms(v) return ('%.2f'):format(v or 0) end
    text(t('autotest.perf',{update=ms(st.perf.update),draw=ms(st.perf.draw),
      draw3D=ms(st.perf.draw3D)}),x,y+h-26,w,24,c.text3,11)
  end
end
return M
