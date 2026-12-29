local t = require('tests/lib')
local synth = require('tests/synth')
local spline = require('src/core/spline_io')
local geometry = require('src/core/geometry')
local view = require('src/core/view2d')
local json = require('src/core/json')
local i18n = require('src/i18n/init')

local function count(tab)
  local n = 0
  for _ in pairs(tab) do n = n+1 end
  return n
end

local function withBridge(test)
  local prev,clock = rawget(_G,'ac'),rawget(os,'preciseClock')
  local now,links = 0,0
  local h = {bridgeVersion=2,heartbeat=1}
  local d = {enabled=true,ready=true,serial=1,session=0,player=0,carCount=3,cars={[0]={},[1]={},
    [2]={valid=true,safety=true}},safetyCar=2,safetyPhase='out'}
  local sim = {currentSessionIndex=0,carsCount=3,isOnlineRace=false,isReplayActive=false}
  local car = {isAIControlled=true,pitTransform={position={x=10,y=4,z=3}}}
  local st = {session={inGame={circuit='ring',layout='gp'}}}
  local ws = {layout={circuit='ring',layout='gp'}}
  local item = {key=function(x) return x end,struct=function(x) return x end,
    array=function(x,n) return {type=x,n=n} end}
  for _,kind in ipairs({'uint32','int32','double','float','boolean','string'}) do
    item[kind] = function(size) return kind .. (size or '') end
  end
  -- Le contrat de l'éditeur installé est indépendant du lecteur de Studio.
  local readLayout = loadfile('D:/SteamLibrary/steamapps/common/assettocorsa/apps/lua/AdvancedIA/src/bridge_layout.lua')
  local layout = readLayout and readLayout()
  local function matches(actual, expected)
    local names = {uint='uint32',int='int32',bool='boolean'}
    for _,field in ipairs(expected) do
      t.eq(actual[field[1]],(names[field[2]] or field[2])..(field[3] or ''),field[1])
    end
  end
  local function connect(fields)
    links=links+1
    if layout then
      if fields.key==layout.helloKey then
        t.eq(count(fields),1+#layout.hello)
        matches(fields,layout.hello)
      else
        t.eq(fields.key,layout.dataKey)
        t.eq(count(fields),2+#layout.fields)
        t.eq(fields.cars.n,layout.maxCars)
        t.eq(count(fields.cars.type),#layout.car)
        matches(fields,layout.fields)
        matches(fields.cars.type,layout.car)
      end
    end
    if fields.key=='ACAdvancedIA.Bridge.Hello' then t.eq(count(fields),5);return h end
    t.eq(fields.key,'ACAdvancedIA.Bridge.Data.v2')
    t.eq(count(fields),139)
    t.eq(fields.cars.n,61)
    t.eq(count(fields.cars.type),35)
    return d
  end
  rawset(os,'preciseClock',function() return now end)
  rawset(_G,'ac',{connect=connect,StructItem=item,getSim=function() return sim end,
    getCar=function() return car end,getCarID=function() return 'safety' end})
  local ok,err=xpcall(function()
    local bridge = assert(loadfile('src/game/safety_bridge.lua'))()
    local function step(dt,freeze)
      now=now+(dt or 0.25)
      h.heartbeat=h.heartbeat+1
      if not freeze then d.serial=d.serial+1 end
      return bridge.current(st,ws)
    end
    t.eq(step().state,'waiting')
    t.eq(step().state,'live')
    test(bridge,step,h,d,st,ws,sim,car)
    t.eq(links,2)
  end,debug.traceback)
  rawset(_G,'ac',prev)
  rawset(os,'preciseClock',clock)
  if not ok then error(err,0) end
end

return function(test)
  test('deux clics sur le limiteur sans estimation, édition de ligne blanche point par point ou libre',function()
    local fake=require('tests/fakecsp')
    fake.install()
    local ok,err=xpcall(function()
      local pits=require('src/ui/screens/pits')
      local ws={version=1,loaded={},prefs={},bundle={}}
      local v=view.new()
      v:frame(0,0,500,200)
      v.cx,v.k=100,2
      local p={tool='limiter',view=v}
      local points={}
      for i=0,100 do points[i+1]={x=i*2,z=0} end
      local pd={pit=geometry.line(synth.doc(points),false)}
      local st={settings={}}
      local app={state=function() return st end}
      local function mouse(x,z,event)
        local a,b=v:toScreen(x,z)
        pits.editMap(app,ws,pd,p,{hovered=true,x=a,y=b,wx=x,wz=z,[event]=true})
      end
      local function click(x,z)
        mouse(x,z,'pressed')
        mouse(x,z,'released')
      end
      click(160,0)
      t.eq(ws.prefs.pitLimiter,nil)
      click(40,0)
      t.eq(ws.prefs.pitLimiter.sFrom,40)
      t.eq(ws.prefs.pitLimiter.sTo,160)
      pd.zone=ws.prefs.pitLimiter
      mouse(40,0,'pressed')
      mouse(47,0,'dragging')
      mouse(52,0,'released')
      t.eq(ws.prefs.pitLimiter.sFrom,52)
      click(100,0)
      ws.version=2
      mouse(80,0,'pressed')
      t.eq(p.stroke,nil)
      t.eq(ws.prefs.pitLimiter.sFrom,52)
      p.white='entry'
      click(80,10)
      click(100,15)
      click(110,25)
      t.eq(#p.stroke.nodes,3)
      mouse(100,15,'pressed')
      mouse(102,18,'dragging')
      mouse(102,18,'released')
      p.stroke.apply=true
      mouse(110,25,'hovered')
      t.eq(ws.prefs.whiteLines.entry[2].x,102)
      t.eq(ws.prefs.whiteLines.entry[2].z,18)
      t.eq(p.stroke,nil)
      p.white='exit'
      mouse(150,-10,'pressed')
      mouse(160,-5,'dragging')
      mouse(170,-5,'dragging')
      mouse(170,-5,'released')
      t.eq(#ws.prefs.whiteLines.exit,3)
      t.eq(p.white,nil)
    end,debug.traceback)
    fake.uninstall()
    if not ok then error(err,0) end
  end)
  test('AdvancedIA v2, cache borné, reprise après coupure et série figée',function()
    withBridge(function(b,step,h,d,st,ws)
      d.safetyCar=0
      t.eq(step(0.01).state,'live')
      t.eq(b.current(st,ws,true).state,'invalid')
      d.safetyCar=2
      t.eq(step().index,2)
      for _=1,8 do t.eq(step(nil,true).state,'live') end
      t.eq(step(nil,true).state,'waiting')
      t.eq(step().state,'live')
      h.closed=true
      t.eq(step().state,'lost')
    t.ok(b.uncertain(b.current(st,ws,true)))
      h.closed=false
      t.eq(step().state,'waiting')
      t.eq(step().state,'live')
      h.bridgeVersion=3
      t.eq(step().state,'version')
      h.bridgeVersion=2
      t.eq(step().state,'waiting')
      t.eq(step().state,'live')
      t.eq(step(5).state,'waiting')
    end)
  end)
  test('AdvancedIA, exclusion joueur, replay, réseau, autre tracé et créneau incohérent',function()
    withBridge(function(b,step,_,d,st,ws,sim,car)
      for _,k in ipairs({'online','paused','replay','panic'}) do
        d[k]=true
        t.ok(b.uncertain(step()))
        d[k]=false
      end
      sim.isAltOnlineRace=true
      t.eq(step().state,'paused')
      sim.isAltOnlineRace=nil
      setmetatable(sim,{__index=function(_,key)
        if key=='isAltOnlineRace' then error('absent du SDK 0.2.11') end
      end})
      t.eq(step().state,'live')
      sim.currentSessionIndex=1
      t.eq(step().state,'paused')
      sim.currentSessionIndex=0
      d.cars[1]={valid=true,safety=true}
      t.eq(step().state,'waiting')
      d.cars[1].safety=false
      d.player=3
      t.eq(step().state,'invalid')
      d.player=0
      car.isUserControlled=true
      t.eq(step().state,'invalid')
      car.isUserControlled=false
      car.isActive=false
      t.eq(step().state,'invalid')
      car.isActive=true
      car.isConnected=false
      t.eq(step().state,'invalid')
      car.isConnected=true
      car.physicsAvailable=false
      t.eq(step().state,'invalid')
      car.physicsAvailable=true
      sim.isPaused=true
      t.eq(step().simPaused,true)
      sim.isPaused=false
      d.player,d.safetyCar=1,0
      t.eq(step().state,'invalid')
      d.player,d.safetyCar=0,2
      car.isAIControlled=false
      t.eq(step().state,'invalid')
      car.isAIControlled=true
      for _,i in ipairs({-2,0,1.5,3,61,0/0}) do d.safetyCar=i;t.eq(step().state,'invalid') end
      d.safetyCar=-1
      t.eq(step().state,'waiting')
      d.cars[2].safety=false
      t.eq(step().state,'none')
      st.session.online=true
      t.eq(step().state,'track')
      st.session.online=false
      ws.layout.layout='short'
      t.eq(step().state,'track')
      ws.layout.layout='gp'
      t.eq(step().state,'waiting')
    end)
  end)
  test('AdvancedIA, position de box unique, hauteur et valeurs non finies',function()
    withBridge(function(b,step,_,d,_,_,_,car)
      local slots={{x=10,y=4,z=3},{x=10,y=9,z=3}}
      t.eq(b.box(step(),slots),1)
      slots[2].y=4
      t.eq(b.box(step(),slots),nil)
      slots[2]=nil
      d.safetyFailed=true
      t.eq(b.box(step(),slots),nil)
      d.safetyFailed=false
      car.pitTransform.position.y=0/0
      t.eq(b.box(step(),slots),nil)
    end)
  end)
  test('Réaffectation à la Safety Car pendant un auto-test, retrait de la copie',function()
    local fake=require('tests/fakecsp')
    fake.install()
    local key='src/game/safety_bridge'
    local old=package.loaded[key]
    local ok,err=xpcall(function()
      local screen=require('src/ui/screens/settings_autotest')
      withBridge(function(b,_,_,_,st,ws)
        package.loaded[key]=b
        local calls=0
        local u={target=2,loaded='T-10',driver='safety',source=ws}
        st.ui={autotest=u,settings={tab='autotest'}}
        st.screen='settings'
        st.session.current=ws
        st.sim={
          driver=function(i) return i==2 and 'safety' or 'driver' end,
          carsCount=function() return 3 end,
          ctrlAltPressed=function() return false end,
          setAISpline=function(i,file)
            t.eq(i,2)
            t.eq(file,nil)
            calls=calls+1
            return true
          end,
        }
        local app={state=function() return st end}
        screen.update(app,0.016)
        screen.update(app,0.016)
        t.eq(calls,1)
        t.eq(u.loaded,nil)
        t.eq(#u.drivers,1)
        t.eq(u.drivers[1].i,1)
      end)
    end,debug.traceback)
    package.loaded[key]=old
    fake.uninstall()
    assert(ok,err)
  end)
  test('Auto-test : clé partagée annoncée, copie chargée après 2 s hors pause, rendue ensuite',function()
    local fake=require('tests/fakecsp')
    fake.install()
    local key='src/game/safety_bridge'
    local old=package.loaded[key]
    local ok,err=xpcall(function()
      local screen=require('src/ui/screens/settings_autotest')
      local lk=require('src/core/lines_key')
      withBridge(function(b,_,_,_,st,ws)
        package.loaded[key]=b
        ws.layout.dir='D:\\AC\\ring\\gp'
        local store,loaded,paused={},{},false
        st.sim={
          driver=function(i) return 'driver'..i end,
          carsCount=function() return 3 end,
          ctrlAltPressed=function() return false end,
          paused=function() return paused end,
          storeText=function(k,v) store[k]=v;return true end,
          loadText=function(k) return store[k] end,
          setAISpline=function(i,file) loaded[i]=file;return true end,
        }
        st.screen='settings'
        st.session.current=ws
        local app={state=function() return st end}
        local function pending()
          local claim=lk.claim(st.sim,{track='ring',layout='gp'},1,{max=1.5,mean=1.5})
          return {id='T-10',car=1,driver='driver1',cur=ws,sc=2,path='copy.ai',claim=claim,
            wait=lk.CLAIM_WAIT_S}
        end
        local u={busy='T-10'}
        u.pending=pending()
        st.ui={autotest=u,settings={tab='autotest'}}
        t.ok(store[lk.KEY]:find('^v=1;key=ring__gp;active=1;ai=1;'))
        paused=true
        screen.update(app,5)
        t.eq(loaded[1],nil)
        paused=false
        screen.update(app,1)
        t.eq(loaded[1],nil)
        screen.update(app,1.1)
        t.eq(loaded[1],'copy.ai')
        t.eq(u.loaded,'T-10')
        t.ok(store[lk.KEY]:find('active=1',1,true))
        t.ok(screen.reset(app))
        t.eq(loaded[1],nil)
        t.ok(store[lk.KEY]:find('active=0',1,true))
        u.pending,u.busy=pending(),'T-10'
        local replacement=lk.activeText('ring__gp',1,nil,nil,1255)
        store[lk.KEY]=replacement
        screen.update(app,2.1)
        t.eq(loaded[1],nil)
        t.eq(u.msg.key,'ontrack.test.claimFailed')
        t.eq(store[lk.KEY],replacement)
        -- Onglet quitté pendant l'attente : rien de chargé, clé rendue.
        u.pending,u.busy=pending(),'T-10'
        st.ui.settings.tab='general'
        screen.update(app,0.1)
        t.eq(u.pending,nil)
        t.eq(loaded[1],nil)
        t.ok(store[lk.KEY]:find('active=0',1,true))
        -- Fermeture de l'app avec une copie encore annoncée.
        u.pending,u.busy=pending(),'T-10'
        screen.release(app)
        t.ok(store[lk.KEY]:find('active=0',1,true))
        t.eq(u.pending,nil)
      end)
    end,debug.traceback)
    package.loaded[key]=old
    fake.uninstall()
    assert(ok,err)
  end)
  test('Projection 3D, dernier segment, rotation, point fixe au zoom et retour en 2D',function()
    local doc=assert(spline.read(synth.ai({n=200,radius=100})))
    for i=0,199 do doc.points[i].y=5*math.sin(math.pi*i/50) end
    local line=geometry.line(doc,true)
    local v=view.new()
    v:frame(0,0,800,540)
    v:relief(line,50)
    v:fit(view.bounds(line),10)
    v:rotateAt(400,270,0.41)
    for i=0,199 do
      local p=doc.points[i]
      local u,w=v:toScreen(p.x,p.z,p.y)
      local x,z,y=v:toWorld(u,w)
      t.near(x,p.x,0.001)
      t.near(y,p.y,0.001)
      t.near(z,p.z,0.001)
    end
    local p=doc.points[15]
    local u,w=v:toScreen(p.x,p.z,p.y)
    v:zoomAt(u,w,2)
    local x,z=v:toWorld(u,w)
    t.near(x,p.x,0.001)
    t.near(z,p.z,0.001)
    v:relief(line,0)
    t.eq(v.road,nil)
    t.eq(v.blocks,nil)
  end)
  test('poignées du tracé, ancrage du départ, déplacement libre et relâchement',function()
    local fake=require('tests/fakecsp')
    fake.install()
    local ok,err=xpcall(function()
      local handles=require('src/ui/map_tools')
      local line=geometry.line(assert(spline.read(synth.ai({n=200,radius=100}))),true)
      local v=view.new()
      v:frame(0,0,800,500)
      v:fit(view.bounds(line),10)
      local nodes={}
      for _,i in ipairs({0,20,40}) do
        local x,y,z=line:pos(i)
        nodes[#nodes+1]={i=i,x=x,y=y,z=z}
      end
      local stroke={nodes=nodes,iA=0}
      local function drag(ptr,idx)
        return handles.drag(v,stroke,ptr,'straight',line,0,function() return idx end)
      end
      local function press(index)
        local p=nodes[index]
        local x,y=v:toScreen(p.x,p.z,p.y)
        t.ok(drag({pressed=true,x=x,y=y}))
        t.eq(stroke.moving,index)
      end
      local ptr={hovered=true,dragging=true,down=true,x=98,y=107,wx=12,wz=4,height=3}
      press(1)
      drag(ptr)
      t.eq(stroke.iA,0)
      drag(ptr,5)
      t.eq(stroke.iA,5)
      t.eq(nodes[1].i,5)
      drag({released=true})
      t.eq(stroke.moving,nil)
      press(2)
      drag(ptr,5)
      t.eq(nodes[2].i,nil)
      t.eq(nodes[2].x,12)
      t.eq(nodes[2].y,3)
      t.eq(nodes[2].z,4)
      t.eq(stroke.path[#stroke.path],nodes[3])
      drag({released=true})
      t.ok(not drag(ptr))
    end,debug.traceback)
    fake.uninstall()
    assert(ok,err)
  end)
  test('JSON, nombres incomplets et clés dupliquées',function()
    for _,s in ipairs({'01','-01','1.','1.e2','1e+','{"x":false,"\\u0078":1}','{"x":null,"x":2}'}) do
      t.eq(json.decode(s),nil,s)
    end
    t.eq(json.decode('-0.12E+3'),-120)
  end)
  test('JSON, paires de substitution Unicode valides et isolées',function()
    t.eq(json.decode([["\uD83C\uDFC1"]]),'🏁')
    t.eq(json.decode([["\uD83C"]]),nil)
    t.eq(json.decode([["\uDFC1"]]),nil)
    t.eq(json.decode([["\uD83C\u0041"]]),nil)
  end)
  test('Une langue sans traduction utilisable est refusée',function()
    for _,s in ipairs({'null','{}','[]','{"fake":"x"}'}) do
      local data='{"lang":"fr","name":"Français","version":"2.0.0","strings":'..s..'}'
      t.eq(i18n.parsePack(data,true),nil)
      t.eq(i18n.parsePack(data,false),nil)
    end
  end)

  test('AdvancedIA, aucune affectation sur un plateau hors limites ou après perte du pont',function()
    withBridge(function(b,step,h,d,st,ws,sim)
      d.carCount,sim.carsCount=62,62
      t.eq(step().state,'invalid')
      d.carCount,sim.carsCount=3,3
      d.sessionType,sim.raceSessionType=3,2
      t.ok(b.uncertain(step()))
      sim.raceSessionType=3
      t.eq(step().state,'live')
      h.closed=true
      t.eq(step().state,'lost')
      st.session={inGame={circuit='ring',layout='gp'}}
      t.eq(b.current(st,ws,true).state,'absent')
      st.suite={apps={AdvancedIA={}}}
      t.eq(b.current(st,ws,true).state,'lost')
    end)
  end)
  test('AdvancedIA, transition pendant une lecture sans Safety Car',function()
    withBridge(function(_,step,h,d)
      d.safetyCar=-1
      d.cars[2].safety=false
      t.eq(step().state,'none')
      d.cars[1]=setmetatable({},{__index=function()
        d.safetyCar=2
        return false
      end})
      t.eq(step().state,'waiting')
      d.safetyCar=-1
      d.cars[1]=setmetatable({},{__index=function()
        h.heartbeat=h.heartbeat+1
        return false
      end})
      t.eq(step().state,'waiting')
    end)
  end)
end
