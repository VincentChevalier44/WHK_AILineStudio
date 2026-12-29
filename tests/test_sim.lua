-- Accès à la simulation (src/game/sim.lua) avec un « ac » simulé comme dans CSP : ac.getCar est une table
-- appelable (__call), pas une fonction. Essai en jeu du 18/12/2026 : l'app affichait « 0 IA » à cause de ce cas.
local t = require('tests/lib')
local fakecsp = require('tests/fakecsp')

local function withSim(version,fn)
  local ac0,physics0=rawget(_G,'ac'),rawget(_G,'physics')
  local state={carsCount=3,isOnlineRace=false,isReplayActive=false,pitsSpeedLimit=80,customAISplinesAllowed=true}
  local cars={[0]={isAIControlled=true}, {isAIControlled=true,previousLapTimeMs=60234},
    {isAIControlled=true,isUserControlled=true}}
  local calls={}
  rawset(_G,'ac',{getCar=function(i) return cars[i] end,getSim=function() return state end,
    getDriverName=function(i) return 'AI '..i end,getPatchVersion=function() return version end})
  rawset(_G,'physics',{setAISpline=function(...)
    calls[#calls+1]={n=select('#',...),...}
    return true
  end})
  fakecsp.install()
  local ok,err=xpcall(function()
    fn(assert(loadfile('src/game/sim.lua'))(),state,cars,calls)
  end,debug.traceback)
  fakecsp.uninstall()
  rawset(_G,'ac',ac0)
  rawset(_G,'physics',physics0)
  if not ok then error(err,0) end
end

return function(test)
  test('écriture du tracé réservée à une session hors ligne confirmée, API absente ou en échec comprise',function()
    withSim('0.2.11',function(_,state)
      local probe=assert(loadfile('src/game/probe.lua'))()
      local api=rawget(_G,'ac')
      t.ok(not probe.online())
      state.isOnlineRace=true
      t.ok(probe.online())
      state.isOnlineRace=nil
      t.ok(probe.online())
      setmetatable(state,{__index=function() error('cible perdue') end})
      t.ok(probe.online())
      api.getSim=function() error('lecture indisponible') end
      t.ok(probe.online())
      api.getSim=nil
      t.ok(probe.online())
    end)
  end)
  test('ruban 3D, segment courant, tour entier, limites en tracé ouvert et progression invalide',function()
    withSim('0.3.2-preview2',function(sim,_,cars)
      local geo=require('src/core/geometry')
      local pts={}
      for i=0,120,10 do
        pts[1+i/10]={x=i,z=0}
        pts[14+i/10]={x=130,z=i}
        pts[27+i/10]={x=130-i,z=130}
        pts[40+i/10]={x=0,z=130-i}
      end
      local doc=require('tests/synth').doc(pts)
      local loop,open=geo.line(doc,true),geo.line(doc,false)
      cars[0].splinePosition=0/0
      t.eq(sim.progress(),nil)
      cars[0].splinePosition=0.43
      t.eq(sim.progress(),0.43)
      local oldRender,oldVec=rawget(_G,'render'),rawget(_G,'vec3')
      local count=0
      rawset(_G,'render',{quad=function(_,_,_,_,color)
        t.near(color.mult,0.6,1e-5)
        count=count+1
      end})
      rawset(_G,'vec3',function() return {set=function() end} end)
      local function draw(line,s0,ahead,expected,edges)
        count=0
        sim.drawLine(line,{s0=s0,ahead=ahead,width=1,opacity=0.6,mode='speed',left=edges,right=edges})
        t.eq(count,expected)
      end
      local ok,err=xpcall(function()
        draw(loop,515,5,1)
        draw(loop,515,8,2)
        draw(loop,515,520,52)
        draw(loop,4,600,156,true)
        draw(loop,4,519,52)
        draw(loop,35,0,0)
        draw(loop,12,1,1)
        draw(open,10,10,1)
        draw(open,492,200,2)
        draw(open,510,9,0)
        draw(open,509,1,1)
      end,debug.traceback)
      rawset(_G,'render',oldRender)
      rawset(_G,'vec3',oldVec)
      if not ok then error(err,0) end
    end)
  end)
  test('télémétrie réutilisée sans conserver un champ du tour précédent',function()
    withSim('0.3.2-preview2',function(sim,_,cars)
      local stats = sim.carStats(1)
      t.eq(stats.previousLapMs,60234)
      cars[1].previousLapTimeMs=nil
      cars[1].isActive=false
      t.eq(sim.carStats(1,stats),stats)
      t.eq(stats.previousLapMs,nil)
      t.ok(not stats.ai)
    end)
  end)
  test('limite des stands de la session, valeur de secours et champs indisponibles', function()
    withSim('0.3.2-preview2', function(sim, state)
      local probe=require('src/game/probe')
      state.pitsSpeedLimit, state.speedLimitKmh = 60, 80
      t.eq(probe.game().pitLimiterForced,nil)
      for _,active in ipairs({true,false}) do
        state.isPitsSpeedLimiterForced=active
        t.eq(probe.game().pitLimiterForced,active)
        t.eq(sim.pitsSpeedLimit(),60)
      end
      t.eq(sim.pitsSpeedLimit(), 60)
      state.pitsSpeedLimit = 0/0
      t.eq(sim.pitsSpeedLimit(), 80)
      state.speedLimitKmh, state.pitsSpeedLimit = 0, nil
      setmetatable(state, { __index = function() error('champ absent') end })
      t.eq(sim.pitsSpeedLimit(), nil)
      state.speedLimitKmh = 55
      t.eq(sim.pitsSpeedLimit(), 55)
    end)
  end)
  test('CSP, autopilote du joueur, siège humain, relecture et réseau exclus',function()
    withSim('0.3.2-preview2',function(sim,state,cars,calls)
      t.eq(sim.aiCount(),1)
      t.eq(sim.carStats(1).previousLapMs,60234)
      t.ok(not sim.setAISpline(0,'file'))
      t.ok(not sim.setAISpline(2,'file'))
      for _,mode in ipairs({'isAltOnlineRace','isShowroomMode','isPreviewsGenerationMode'}) do
        state[mode]=true
        t.ok(not sim.live(state))
        t.ok(not sim.setAISpline(1,'file','hints'))
        t.ok(not sim.restartSession())
        if mode=='isAltOnlineRace' then t.ok(require('src/game/probe').online()) end
        state[mode]=false
      end
      t.ok(sim.setAISpline(1,'file','hints'))
      t.eq(calls[1].n,3)
      state.isOnlineRace=true
      t.ok(not sim.setAISpline(1,nil))
      state.isOnlineRace=false
      state.isReplayActive=true
      t.ok(not sim.setAISpline(1,'file'))
      state.isReplayActive=false
      state.customAISplinesAllowed=false
      t.ok(not sim.setAISpline(1,'file'))
      state.customAISplinesAllowed=nil
      t.ok(not sim.setAISpline(1,'file'))
      state.customAISplinesAllowed=true
      t.ok(sim.setAISpline(1,nil))
      t.eq(calls[2].n,2)
      t.eq(calls[2][2],nil)
      cars[1].isActive=false
      t.ok(not sim.setAISpline(1,'file'))
      cars[1].isActive=true
      rawget(_G,'ac').getDriverName=nil
      t.ok(not sim.setAISpline(1,'file'))
      t.eq(#calls,2)
    end)
  end)
  test('CSP public et version inconnue, aucun troisième argument avant le support des consignes',function()
    for _,v in ipairs({'0.2.11','v0.2.11','unknown'}) do
      withSim(v,function(sim,_,_,calls)
        t.eq(sim.splineSupport(true),'studio.hintsVersion')
        t.ok(not sim.setAISpline(1,'file','hints'))
        local mockfs=require('tests/mockfs')
        local fs=mockfs.new():install()
        local dir='D:\\AC\\content\\tracks\\example\\gp'
        local orig=dir..'\\ai\\fast_lane.ai'
        t.eq(sim.splineSupport(false,false),'studio.originalRequired')
        t.ok(not sim.setAISpline(1,'file',nil,dir))
        t.ok(not sim.setAISpline(1,nil))
        fs:put(orig,'original')
        t.ok(sim.setAISpline(1,'file',nil,dir))
        t.eq(calls[1].n,2)
        t.ok(sim.setAISpline(1,nil,nil,dir))
        t.eq(calls[2].n,2)
        t.eq(calls[2][2],orig)
        t.eq(#calls,2)
        mockfs.uninstall()
      end)
    end
  end)
  test('sim : ac.getCar table appelable, IA comptées, voiture lue', function()
    local hadAc = rawget(_G, 'ac')
    local cars = {
      [0] = { isAIControlled = false, lapCount = 2, speedKmh = 36, position = { x = 1, y = 2, z = 3 } },
      { isAIControlled = true, lapCount = 1 },
      { isAIControlled = true, lapCount = 0 },
    }
    local getCar = setmetatable({
      ordered = function(i)
        return cars[i]
      end,
    }, {
      __call = function(_, i)
        return cars[i]
      end,
    })
    rawset(_G, 'ac', {
      getSim = function()
        return { carsCount = 3 }
      end,
      getCar = getCar,
    })
    fakecsp.install()
    package.loaded['src/game/sim'] = nil
    local ok, err = pcall(function()
      local sim = require('src/game/sim')
      t.eq(sim.carsCount(), 3)
      t.eq(sim.aiCount(), 2)
      local st = sim.carStats(0)
      t.ok(st, 'voiture 0 lue')
      t.eq(st.ai, false)
      t.eq(st.lap, 2)
      t.near(st.speed, 10, 1e-9)
      local f = sim.frame(0, 0.016)
      t.ok(f, 'image de la voiture 0')
      t.eq(f.z, 3)
      t.eq(sim.carStats(7), nil, 'voiture absente')
    end)
    package.loaded['src/game/sim'] = nil
    fakecsp.uninstall()
    rawset(_G, 'ac', hadAc)
    assert(ok, err)
  end)
  test('Messages CSP, retour vide normal ou refus explicite',function()
    withSim('0.3.2',function(sim)
      local ac = rawget(_G, 'ac')
      ac.store = function() return false end
      ac.broadcastSharedEvent = ac.store
      t.ok(not sim.storeText('k','v'))
      t.ok(not sim.broadcastShared('k','v'))
      ac.store = function() end
      ac.broadcastSharedEvent = ac.store
      t.ok(sim.storeText('k','v'))
      t.ok(sim.broadcastShared('k','v'))
    end)
  end)

  test('FPS du jeu, valeur facultative en fonction du SDK et de la session',function()
    withSim('0.2.11',function(sim,state)
      t.eq(sim.fps(),nil)
      state.fps=59.94
      t.eq(sim.fps(),59.94)
      for _,f in ipairs({0,-1,'60',math.huge,0/0}) do
        state.fps=f
        t.eq(sim.fps(),nil)
      end
    end)
  end)
end
