-- Test en piste (§13) avec une simulation imitée : copie écrite sous ai/WHK_AILineStudio/test/, ligne chargée
-- pour chaque IA, mesures sur 3 tours, ligne du circuit remise à la fin.
local t = require('tests/lib')
local synth = require('tests/synth')
local mockfs = require('tests/mockfs')
local hints = require('src/core/hints_io')
local spline = require('src/core/spline_io')
local tt = require('src/core/track_test')

local function fakeSim()
  local s = { loaded = {}, cars = {} }
  for i = 0, 2 do
    s.cars[i] = {
      ai = i > 0,
      lap = 0,
      outside = 0,
      collidedWith = -1,
      cuts = 0,
      position = i + 1,
      lapMs = 0,
      speed = 30,
      inPit = false,
    }
  end
  s.carsCount = function()
    return 3
  end
  s.carStats = function(i)
    local c = s.cars[i]
    local out = {}
    for k, v in pairs(c) do
      out[k] = v
    end
    return out
  end
  s.setAISpline = function(i, path, h)
    s.loaded[i] = path and { path, h } or nil
    return true
  end
  return s
end

return function(test)
  test('trois tours par IA, départ partiel exclu, contacts symétriques et attente de la dernière voiture',function()
    local sim=fakeSim()
    local run=assert(tt.start(sim,{fast='line'}))
    local a,b=sim.cars[1],sim.cars[2]
    local function step() tt.tick(sim,run,0.1) end
    a.outside,a.inPit,b.collidedWith=4,true,2
    step()
    t.eq(tt.summary(run).offs,0)
    t.eq(tt.summary(run).contacts,0)
    t.eq(tt.summary(run).pitStops,0)
    a.outside,a.inPit,b.collidedWith=0,false,-1
    a.lap,b.lap=1,1
    step()
    a.collidedWith,b.collidedWith=3,2
    step()
    step()
    t.eq(tt.summary(run).contacts,1)
    a.collidedWith,b.collidedWith=-1,-1
    step()
    a.collidedWith,b.collidedWith=3,2
    step()
    t.eq(tt.summary(run).contacts,2)
    a.collidedWith,b.collidedWith=-1,-1
    for lap=2,4 do a.lap,a.previousLapMs=lap,60125;step() end
    t.ok(not run.done)
    a.lap,a.outside,a.cuts,a.previousLapMs=5,4,2,52000
    for lap=2,4 do b.lap,b.previousLapMs=lap,71000;step() end
    t.ok(run.done)
    t.eq(run.cars[1].laps,3)
    t.eq(tt.summary(run).bestMs,60125)
    t.eq(tt.summary(run).cuts,0)
    t.eq(tt.summary(run).offs,0)
  end)
  test('niveau affiché dans le nom (AdvancedIA) : même pilote, siège réattribué détecté',function()
    t.ok(tt.sameDriver('Kadokawa (100%)','Kadokawa (101%)'))
    t.ok(tt.sameDriver('Kadokawa (100%, 40%)','Kadokawa (97%)'))
    t.ok(tt.sameDriver(nil,nil))
    t.ok(not tt.sameDriver('Kadokawa (100%)','John Lopez (100%)'))
    t.ok(not tt.sameDriver('Kadokawa',nil))
    -- Essai du 29/12/2026 : le niveau de l'IA passe de 100 à 101 % pendant le test, qui continue et rend la ligne.
    local sim=fakeSim()
    sim.cars[1].driver,sim.cars[2].driver='Kadokawa (100%)','John Lopez (100%)'
    sim.driver=function(i) return sim.cars[i] and sim.cars[i].driver end
    local run=assert(tt.start(sim,{fast='line'}))
    t.ok(sim.loaded[1]~=nil)
    sim.cars[1].driver='Kadokawa (101%)'
    tt.tick(sim,run,0.1)
    t.ok(not run.interrupted)
    tt.stop(sim,run)
    t.eq(sim.loaded[1],nil)
    t.ok(not run.detached)
    -- Autre pilote sur le siège : jamais modifié.
    local run2=assert(tt.start(sim,{fast='line'}))
    sim.cars[2].driver='Rémi Haulle (100%)'
    tt.stop(sim,run2)
    t.ok(run2.detached)
    t.ok(sim.loaded[2]~=nil)
  end)

  test('une lacune rejette les mesures du tour inachevé et un tour invalide ne calibre pas',function()
    local sim=fakeSim()
    local run=assert(tt.start(sim,{fast='line'}))
    local a=sim.cars[1]
    local function step() tt.tick(sim,run,0.1) end
    a.lap=1
    step()
    a.outside=4
    step()
    a.outside=0
    a.ai=false
    step()
    a.ai=true
    step()
    t.eq(run.cars[1].offs,0)
    a.lap=2
    step()
    a.speed=31
    step()
    a.speed=32
    step()
    a.lap,a.lastLapValid=3,false
    step()
    t.eq(run.cars[1].laps,1)
    t.eq(tt.summary(run).calibAccel,nil)
    a.speed=33
    step()
    a.speed=34
    step()
    a.lap,a.lastLapValid=4,true
    step()
    t.ok(tt.summary(run).calibAccel>0)
  end)
  test('essais successifs, pas de réutilisation périmée par CSP ni de suppression étrangère',function()
    local fs=mockfs.new():install()
    local dir='C:\\AC\\content\\tracks\\test'
    local live=dir..'\\ai\\fast_lane.ai'
    fs:put(live,'original')
    local doc=synth.doc(synth.stadium(300,60,2.5))
    local bundle={fast=doc,hints=hints.read('[HINT_0]\nSTART=0.1\nEND=0.2\nVALUE=0.9\n')}
    local function prepare() return tt.writeCopy(dir,bundle,function() return false end) end
    local a=assert(prepare())
    local same=assert(prepare())
    t.eq(same.fast,a.fast)
    t.eq(same.hints,a.hints)
    fs:put(a.hints,'édition extérieure')
    local blocked,err=prepare()
    t.eq(blocked,nil)
    t.eq(err.key,'autotest.changed')
    bundle.hints=hints.read('[HINT_0]\nSTART=0.1\nEND=0.2\nVALUE=0.8\n')
    local b=assert(prepare())
    t.eq(b.fast,a.fast)
    t.ok(b.hints~=a.hints)
    doc.extra[0].v[0]=doc.extra[0].v[0]+1
    local c=assert(prepare())
    t.ok(c.fast~=b.fast)
    t.eq(c.hints,b.hints)
    t.eq(fs:get(b.fast),nil)
    t.eq(fs:get(a.hints),'édition extérieure')
    t.eq(fs:get(live),'original')
    t.eq(fs:get(c.fast),spline.write(doc))
    mockfs.uninstall()
  end)
  test('essai sans ligne, raison explicite sans accès disque',function()
    local result,err=tt.writeCopy('X:',{},function() return true end)
    t.eq(result,nil)
    t.eq(err.key,'diag.common.noFast')
  end)
  test('T-10 et T-02, copies isolées, extrémités ouvertes conservées et modifications tierces protégées',function()
    local auto=require('src/core/autotest')
    local fs=mockfs.new():install()
    local dir='C:\\AC\\content\\tracks\\sprint'
    local live=dir..'\\ai\\fast_lane.ai'
    fs:put(live,'original')
    local pts={}
    for i=0,64 do pts[i+1]={x=i*2,z=20} end
    local doc=synth.doc(pts)
    doc.pointToPoint=true
    local a=assert(auto.writeCopy(dir,doc,'t10'))
    local shifted=assert(spline.read(fs:get(a)))
    t.eq(shifted.hasGrid,1)
    t.eq(shifted.points[0].z,20)
    t.eq(shifted.points[64].z,20)
    t.ok(math.abs(shifted.points[32].z-20)>1.9)
    t.eq(doc.points[32].z,20)
    fs:put(a,'tiers')
    local missing,err=auto.writeCopy(dir,doc,'t10')
    t.eq(missing,nil)
    t.eq(err.key,'autotest.changed')
    local b=assert(auto.writeCopy(dir,doc,'t02'))
    t.ok(b~=a)
    t.eq(spline.read(fs:get(b)).hasGrid,0)
    t.eq(fs:get(a),'tiers')
    t.eq(fs:get(live),'original')
    mockfs.uninstall()
  end)
  test('temps officiel, dernier tour invalide et coupures à la ligne',function()
    local sim=fakeSim()
    sim.cars[0].ai=true
    local run=assert(tt.start(sim,{fast='line'}))
    t.eq(run.cars[0],nil)
    local car=sim.cars[1]
    car.lap,car.cuts=1,0
    tt.tick(sim,run,0.016)
    car.lapMs=90155
    tt.tick(sim,run,0.016)
    car.lap,car.lapMs,car.previousLapMs=2,23,90167
    tt.tick(sim,run,0.016)
    t.eq(run.cars[1].bestMs,90167)
    car.lapMs=82010
    tt.tick(sim,run,0.016)
    car.lap,car.lapMs,car.previousLapMs=3,7,82043
    car.lastLapValid,car.lastCuts,car.cuts=false,1,1
    tt.tick(sim,run,0.016)
    t.eq(run.cars[1].bestMs,90167)
    t.eq(run.cars[1].cuts,2)
  end)
  test('compatibilité de la copie sans consignes et suppression explicite des consignes',function()
    local none=hints.read(nil)
    t.eq(tt.needsHints({hints=none}),false)
    t.eq(tt.needsHints({hints=hints.read('')}),true)
    hints.setHints(none,{{start=0.1,finish=0.3,value=0.97}})
    t.eq(tt.needsHints({hints=none}),true)
  end)
  test('pas de calibration sur contact piste, vitesse invalide ou lacune de télémétrie',function()
    local sim=fakeSim()
    local run=assert(tt.start(sim,{fast='line'}))
    local c=run.cars[1]
    local st=sim.cars[1]
    st.collidedWith=0
    tt.measure(run,c,st,0.016)
    st.collidedWith,st.speed=-1,40
    tt.measure(run,c,st,0.21)
    t.eq(c.maxAccel,0)
    st.speed=0/0
    tt.measure(run,c,st,0.21)
    t.eq(c.win,nil)
  end)
  test('Safety Car non chargée et jamais réinitialisée',function()
    local sim=fakeSim()
    local change=sim.setAISpline
    sim.setAISpline=function(i,...)
      t.ok(i~=1,'la Safety Car reçoit une consigne')
      return change(i,...)
    end
    local run=assert(tt.start(sim,{fast='fast',hints='hints'},1))
    t.ok(sim.loaded[2] and not sim.loaded[1] and not run.cars[1])
    t.ok(tt.stop(sim,run))
    t.eq(next(sim.loaded),nil)
  end)

  test('copie de test écrite et relue, IA chargées, 3 tours mesurés, ligne remise', function()
    local fs = mockfs.new():install()
    local layout = 'C:\\AC\\content\\tracks\\x'
    fs:put(layout .. '\\ai\\fast_lane.ai', 'x')
    local doc = synth.doc(synth.stadium(300, 60, 2.5))
    local bundle = { fast = doc, hints = hints.read('[HINT_0]\nSTART=0.1\nEND=0.2\nVALUE=0.9\n') }
    local files = assert(tt.writeCopy(layout, bundle, function()
      return false
    end))
    t.eq(require('src/core/paths').dirname(files.fast),layout .. '\\ai\\WHK_AILineStudio\\test')
    t.ok(files.fast:match('whk_%x+%.ai$'))
    t.ok(files.hints:match('whk_%x+%.ini$'))
    t.eq(fs:get(files.fast), spline.write(doc))
    t.eq(fs:get(files.hints), hints.write(bundle.hints))
    local sim = fakeSim()
    local run = assert(tt.start(sim, files))
    t.eq(sim.loaded[0], nil, 'voiture du joueur non touchée')
    t.eq(sim.loaded[1][1], files.fast)
    -- Tour 1 : le premier passage ne compte pas ; une sortie, un contact, un dépassement.
    local function frame(f)
      for i = 1, 2 do
        f(sim.cars[i], i)
      end
      tt.tick(sim, run, 0.1)
    end
    frame(function(c)
      c.lapMs = 50000
    end)
    frame(function(c)
      c.lap = 1
      c.lapMs = 0
    end)
    frame(function(c, i)
      c.outside = i == 1 and 4 or 0
      c.collidedWith = i == 2 and 2 or -1
      c.speed = 31
    end)
    frame(function(c, i)
      c.outside = 0
      if i == 2 then
        c.position = 2
      end
    end)
    for lap = 2, 4 do
      frame(function(c)
        c.lapMs = 90000 - lap * 100
      end)
      frame(function(c)
        c.lap = lap
        c.lapMs = 0
      end)
    end
    t.ok(run.done, 'trois tours complets')
    t.eq(sim.loaded[1], nil, 'ligne du circuit remise')
    local s = tt.summary(run)
    t.eq(s.cars, 2)
    t.eq(s.offs, 1)
    t.eq(s.contacts, 1)
    t.eq(s.overtakes, 1)
    t.eq(s.minLaps, 3)
    t.eq(s.bestMs, 89600)
    t.eq(s.maxAccel, 0, 'fenêtre avec sortie ou contact écartée')
    mockfs.uninstall()
  end)

  test('accélérations : fenêtre de 0,2 s, fenêtre avec contact écartée, centile pour le modèle', function()
    local run = { cars = {}, elapsed = 0 }
    local c = { maxAccel = 0, maxDecel = 0, offs = 0, contacts = 0, cuts = 0, overtakes = 0, pitStops = 0, laps = 3 }
    c.bestMs = 0
    run.cars[1] = c
    local function st(v, col)
      return { speed = v, collidedWith = col or -1, outside = 0, inPitlane = false }
    end
    tt.measure(run, c, st(10), 0.016)
    for i = 1, 13 do
      tt.measure(run, c, st(10 + i * 0.016 * 5), 0.016)
    end
    t.near(c.maxAccel, 5, 1e-6)
    for i = 1, 13 do
      tt.measure(run, c, st(20 - i * 3, i == 5 and 2 or nil), 0.016)
    end
    t.eq(c.maxDecel, 0, 'choc écarté')
    local s = tt.summary(run)
    t.near(s.calibAccel, 5, 0.3)
    t.eq(s.calibDecel, nil)
  end)

  test('mesures gardées par tracé, validées, et réinjectées dans le modèle de vitesse', function()
    local prefs = require('src/core/track_prefs')
    local speed = require('src/core/speed_model')
    local raw = {
      schema = prefs.SCHEMA,
      calib = { gt3 = { aLong = 7, dMax = 14 }, f1 = { aLong = 99, dMax = 10 }, rally = { aLong = 5, dMax = 9 } },
    }
    local p = prefs.validate(raw)
    t.eq(p.calib.gt3.aLong, 7)
    t.eq(p.calib.f1, nil, 'hors bornes')
    t.eq(p.calib.rally, nil, 'catégorie inconnue')
    local g = speed.params('gt3', p.calib)
    t.eq(g.aLong, 7)
    t.eq(g.dMax, 14)
    t.eq(g.aLatG, speed.CATS.gt3.aLatG)
    t.eq(speed.params('touring', p.calib), speed.CATS.touring)
    t.eq(speed.CATS.gt3.aLong, 6.5, 'valeurs initiales intactes')
  end)

  test('aucune IA : refus', function()
    local sim = fakeSim()
    sim.cars[1].ai, sim.cars[2].ai = false, false
    local _, e = tt.start(sim, { fast = 'a', hints = 'b' })
    t.eq(e.key, 'ontrack.test.noAI')
  end)
  test('Clé du circuit partagée avec AdvancedIA : même règle que son src/trackfile.lua',function()
    local lk=require('src/core/lines_key')
    t.eq(lk.trackKey('monza',''),'monza')
    t.eq(lk.trackKey('monza',nil),'monza')
    t.eq(lk.trackKey('spa','layout_f1_2026'),'spa__layout_f1_2026')
    t.eq(lk.trackKey('ks_nordschleife','AE NordTouristBTG'),'ks_nordschleife__-sp-AE_sNordTouristBTG')
    t.eq(lk.trackKey('ks_nordschleife','AE Nord_X'),'ks_nordschleife__-sp-AE_sNord__X')
    t.eq(lk.trackKey('trk','-sp-a_b'),'trk__-sp--sp-a__b')
    t.eq(lk.trackKey('mon.za',''),nil)
    t.eq(lk.trackKey('spa','gp.v2'),nil)
    t.eq(lk.trackKey('spa',' gp'),nil)
    t.eq(lk.trackKey('spa','gp é'),nil)
    t.eq(lk.trackKey(string.rep('a',97),''),nil)
    t.eq(lk.trackKey(string.rep('a',60),string.rep('b',40)),nil)
  end)
  test('Test en piste : active=1 annoncé avant les lignes, chargées 2 s plus tard, active=0 au retour',function()
    local lk=require('src/core/lines_key')
    local sim=fakeSim()
    local store={}
    sim.storeText=function(k,v) store[k]=v; store.writes=(store.writes or 0)+1; return true end
    sim.loadText=function(k) return store[k] end
    local run=assert(tt.start(sim,{fast='line',dev={max=2.4,mean=0.6}},nil,{track='spa',layout='layout_f1_2026'}))
    local text=store[lk.KEY]
    local want='^v=1;key=spa__layout_f1_2026;active=1;ai=2;source=track%-test;maxdev=2%.40;meandev=0%.60;serial=%d+$'
    t.ok(text:match(want),text)
    -- Lecture d'AdvancedIA (src/ails.lua, M.lines) : mètres « ^%d+%.?%d*$ », ai sur 4 chiffres au plus.
    t.ok(text:match('maxdev=([^;]+)'):match('^%d+%.?%d*$'))
    t.eq(next(sim.loaded),nil,'aucune ligne avant le retrait d AdvancedIA')
    -- Pause : l'attente ne compte pas.
    sim.paused=function() return true end
    tt.tick(sim,run,5)
    t.eq(next(sim.loaded),nil)
    sim.paused=function() return false end
    tt.tick(sim,run,1.0)
    t.eq(next(sim.loaded),nil)
    tt.tick(sim,run,1.1)
    t.eq(sim.loaded[1][1],'line'); t.eq(sim.loaded[2][1],'line')
    local serial=tonumber(text:match('serial=(%d+)'))
    tt.stop(sim,run)
    t.ok(run.stopped)
    t.eq(store[lk.KEY],'v=1;key=spa__layout_f1_2026;active=0;serial='..(serial+1))
    local writes=store.writes
    tt.release(sim,run)
    t.eq(store.writes,writes,'active=0 écrit une seule fois')
  end)
  test('Test en piste : arrêt pendant l attente, IA bloquée et clé impossible',function()
    local lk=require('src/core/lines_key')
    local function withStore()
      local sim=fakeSim()
      local store={}
      sim.storeText=function(k,v) store[k]=v; return true end
      sim.loadText=function(k) return store[k] end
      return sim,store
    end
    -- Arrêt avant le chargement : aucune ligne donnée, main rendue.
    local sim,store=withStore()
    local run=assert(tt.start(sim,{fast='line'},nil,{track='monza',layout=''}))
    t.ok(store[lk.KEY]:find('active=1',1,true) and not store[lk.KEY]:find('maxdev',1,true))
    run.done=true; tt.stop(sim,run)
    t.eq(run.loadIn,nil)
    tt.tick(sim,run,3)
    t.eq(next(sim.loaded),nil)
    t.ok(store[lk.KEY]:find('active=0',1,true))
    -- Une IA garde la copie : active=1 tant que le test n'est pas rendu, active=0 à la fermeture de l'app.
    sim,store=withStore()
    run=assert(tt.start(sim,{fast='line'},nil,{track='monza',layout=''}))
    tt.tick(sim,run,lk.CLAIM_WAIT_S+0.1)
    local set=sim.setAISpline
    sim.setAISpline=function(i,p,h) if p==nil and i==2 then return false end return set(i,p,h) end
    run.done=true; tt.stop(sim,run)
    t.ok(not run.stopped)
    t.ok(store[lk.KEY]:find('active=1',1,true))
    tt.release(sim,run)
    t.ok(store[lk.KEY]:find('active=0',1,true))
    -- Point dans l'identifiant : aucune clé écrite, lignes chargées tout de suite.
    sim,store=withStore()
    t.ok(tt.start(sim,{fast='line'},nil,{track='mon.za',layout=''}))
    t.eq(store[lk.KEY],nil)
    t.eq(sim.loaded[1][1],'line')
  end)
  test('Écart annoncé : ligne de test décalée de 2 m de celle du circuit',function()
    local lk=require('src/core/lines_key')
    local circuit=assert(spline.read(synth.ai({n=400,radius=100})))
    local moved=assert(spline.read(synth.ai({n=400,radius=102})))
    local most,mean=lk.deviation(moved,circuit)
    t.near(most,2,0.05); t.near(mean,2,0.05)
    t.eq(lk.deviation(moved,nil),nil)
  end)

  test('Safety Car attribuée pendant le délai AdvancedIA, abandon avant la toute première écriture', function()
    local sim = fakeSim()
    local bridge = require('src/game/safety_bridge')
    local fake = require('tests/fakecsp')
    fake.install()
    local screen = require('src/ui/screens/ontrack')
    local lk = require('src/core/lines_key')
    local store, writes, forced = {}, 0, false
    sim.storeText = function(k, v) store[k] = v; return true end
    sim.loadText = function(k) return store[k] end
    sim.setAISpline = function() writes = writes + 1; return true end
    local run = assert(tt.start(sim, {fast='line'}, nil, {track='spa'}))
    local ws = {version=1}
    local cur = {layout={circuit='spa', layout=''}}
    run.owner, run.version, run.source = ws, ws.version, cur
    local st = {session={current=cur, inGame=cur.layout}, ws=ws, sim=sim, ui={ontrack={run=run}}}
    local old = bridge.current
    bridge.current = function(_, _, force)
      forced = force == true
      return forced and {state='live',index=2,model='sc'} or {state='none'}
    end
    local ok, err = pcall(screen.update, {state=function() return st end}, lk.CLAIM_WAIT_S + 0.01)
    bridge.current = old
    fake.uninstall()
    t.ok(ok, tostring(err))
    t.eq(writes, 0)
    t.ok(forced and run.stopped and run.interrupted)
    t.ok(store[lk.KEY]:find('active=0',1,true))
  end)
    test('Test en piste interrompu sans toucher aux voitures quand la réservation échoue ou change', function()
        local lk = require('src/core/lines_key')
        local sim, ids = fakeSim(), {track='spa'}
        local text
        sim.loadText = function() return text end
        sim.storeText = function() return false end
        local run, e = tt.start(sim,{fast='line'},nil,ids)
        t.eq(next(sim.loaded),nil)
        t.eq(run,nil)
        t.eq(e.key,'ontrack.test.claimFailed')
        sim.storeText = function(_,v) text=v; return true end
        run = assert(tt.start(sim,{fast='line'},nil,ids))
        local other = lk.activeText('spa', 1, nil, nil, 90001)
        text = other
        tt.tick(sim,run,lk.CLAIM_WAIT_S)
        t.eq(next(sim.loaded),nil)
        t.ok(run.interrupted and run.stopped)
        t.eq(run.error.key,'ontrack.test.claimFailed')
        t.eq(text,other,'la nouvelle annonce doit rester intacte')
    end)

    test('Un échec de libération est réessayé sans écraser un test plus récent',function()
        local lk = require('src/core/lines_key')
        local sim, text, count = fakeSim(), nil, 0
        sim.loadText = function() return text end
        sim.storeText = function(_,v)
            count = count+1
            if count == 2 or count == 5 then return false end
            text = v
            return true
        end
        local claim = assert(lk.claim(sim,{track='spa'},1))
        lk.release(sim,claim)
        t.ok(not claim.released)
        lk.retry(sim,0.2)
        t.eq(count,2)
        lk.retry(sim,0.9)
        t.eq(count,3)
        t.ok(claim.released and text:find('active=0',1,true))
        claim = assert(lk.claim(sim,{track='spa'},1))
        lk.release(sim,claim)
        local new = assert(lk.claim(sim,{track='spa'},1))
        local expected = text
        lk.retry(sim,1.1)
        lk.release(sim,claim)
        t.eq(text,expected)
        t.eq(count,6)
        lk.release(sim,new)
    end)
  test('Plateau modifié pendant la réservation, aucun concurrent ne reçoit la copie',function()
    local lk = require('src/core/lines_key')
    for _,change in ipairs({'driver','missing'}) do
      local sim, text, writes = fakeSim(), nil, 0
      sim.loadText = function() return text end
      sim.storeText = function(_,v) text=v;return true end
      sim.driver = function(i) return sim.cars[i].driver end
      sim.setAISpline = function() writes=writes+1;return true end
      sim.cars[1].driver,sim.cars[2].driver = 'A','B'
      local run = assert(tt.start(sim,{fast='line'},nil,{track='spa'}))
      if change=='driver' then sim.cars[2].driver = 'C' else sim.cars[2].ai = false end
      tt.tick(sim,run,lk.CLAIM_WAIT_S)
      t.eq(writes,0)
      t.ok(run.done and run.interrupted and run.stopped)
      t.eq(run.error.key,'autotest.changed')
      t.ok(text:find('active=0',1,true))
    end
  end)
end
