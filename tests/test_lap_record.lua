-- Enregistrement d'une ligne en roulant (§12) : validité du tour, document construit, fusion d'un passage.
local t = require('tests/lib')
local synth = require('tests/synth')
local spline = require('src/core/spline_io')
local geometry = require('src/core/geometry')
local rec = require('src/core/lap_record')

local F = spline.F

-- Roule un tour sur la ligne (points décalés de dz), compteur de tours incrémenté au départ et à l'arrivée.
local function drive(line, opts)
  opts = opts or {}
  local r = rec.new()
  local frame = function(i, lap)
    local x, y, z = line:pos(i)
    return {
      x = x,
      y = y + 0.4,
      z = z + (opts.dz or 0),
      speed = opts.speed or 40,
      gas = 0.7,
      brake = 0,
      steer = opts.steer and opts.steer(i) or 0,
      lap = lap,
      outside = opts.outside and opts.outside(i) or 0,
      cuts = 0,
      valid = true,
      dt = 0.016,
    }
  end
  rec.feed(r, frame(line.n - 5, 0))
  for i = line.n - 4, line.n - 1 do
    rec.feed(r, frame(i, 0))
  end
  for i = 0, line.n - 1 do
    rec.feed(r, frame(i, 1))
  end
  rec.feed(r, frame(0, 2))
  return r
end

return function(test)
  test('ancrages éloignés, indices invalides et tracé démesuré rejetés avant rééchantillonnage',function()
    local line=geometry.line(synth.doc(synth.stadium(300,60,2.5)),true)
    local far=drive(line,{dz=1500})
    local doc=rec.toDoc(far.result.samples,line)
    local _,why=rec.mergeSpan(line,doc,100,200,10)
    t.eq(why,'ontrack.mergeFar')
    local replace=require('src/core/redraw').replaceSpan
    local points={{x=5,z=0},{x=1e9,z=0}}
    t.eq(select(2,replace(line,5,45,points)),'editor.draw.tooMany')
    t.eq(select(2,replace(line,-1,45,points)),'editor.draw.order')
    t.eq(select(2,replace(line,5,line.n,points)),'editor.draw.order')
    t.eq(select(2,replace(line,0,line.n-1,{{x=0,z=-60},{x=0,z=-60}})),'editor.draw.short')
  end)
  test('garder un tour en différé, annulation et refus des résultats périmés',function()
    local fake=require('tests/fakecsp')
    fake.install()
    local ok,err=xpcall(function()
      local screen=require('src/ui/screens/ontrack')
      local workspace=require('src/core/workspace')
      local doc=synth.doc(synth.stadium(300,60,2.5))
      local source={layout={circuit='ring',layout='gp'},loaded={fast=doc}}
      local ws,info=workspace.new(source),{isOnlineRace=false,isReplayActive=false}
      local st={ui={},session={inGame=source.layout,current=source},ws=ws,settings={values={pointStep=2.5}},
        sim={sim=function() return info end}}
      local nextJob
      local app={state=function() return st end,run=function(j) nextJob=j end}
      local function record()
        screen.globalShortcut(app,'record')
        return st.ui.ontrack.rec
      end
      info.isReplayActive=true
      t.eq(record(),nil)
      info.isReplayActive=nil
      t.eq(record(),nil)
      info.isReplayActive=false
      info.isAltOnlineRace=true
      t.eq(record(),nil)
      info.isAltOnlineRace=false
      st.session.online=true
      t.eq(record(),nil)
      st.session.online=false
      ws.readOnly=true
      t.eq(record(),nil)
      ws.readOnly=false
      doc.pointToPoint=true
      t.eq(record(),nil)
      doc.pointToPoint=nil
      local function queue()
        local r=record()
        r.result=drive(geometry.line(doc,true),{dz=1}).result
        r.phase='done'
        t.ok(screen.keepLap(app))
        t.ok(not screen.keepLap(app))
        t.eq(ws.bundle.fast,doc)
        return nextJob
      end
      local job=queue()
      screen.globalShortcut(app,'dropLap')
      t.ok(job.cancelled)
      t.eq(st.ui.ontrack.rec,nil)
      job=queue()
      ws.version=ws.version+1
      t.ok(job:finish())
      job.onDone(job)
      t.eq(ws.bundle.fast,doc)
      t.ok(st.ui.ontrack.lapFail)
      job=queue()
      st.session.current={}
      t.ok(job:finish())
      job.onDone(job)
      t.eq(ws.bundle.fast,doc)
      st.session.current=source
      job=queue()
      t.ok(job:finish())
      job.onDone(job)
      t.ok(ws.bundle.fast~=doc)
      t.eq(st.ui.ontrack.rec,nil)
      t.ok(workspace.undo(ws))
      t.eq(ws.bundle.fast,doc)
      local r=record()
      r.result=drive(geometry.line(doc,true),{dz=1}).result
      r.phase='done'
      t.ok(screen.keepLap(app,{sStart=100,name='V1'},{sEnd=200,name='V2'}))
      t.ok(nextJob:finish())
      nextJob.onDone(nextJob)
      t.ok(ws.bundle.fast~=doc)
      t.eq(st.ui.ontrack.rec,nil)
    end,debug.traceback)
    fake.uninstall()
    if not ok then error(err,0) end
  end)
  test('la frame de départ et les mesures de pédales impossibles sont contrôlées', function()
    local r = rec.new()
    local f = { x=0, y=0, z=0, speed=40, gas=1, brake=0, steer=0, lap=0, cuts=0, outside=0 }
    rec.feed(r,f)
    f.lap, f.outside, f.cuts, f.valid = 1,4,1,false
    rec.feed(r,f)
    t.ok(r.reasons.cut and r.reasons.off and r.reasons.invalid)
    f.gas=1.5
    t.eq(rec.feed(r,f),'done')
    t.ok(not r.result.valid)
  end)
  test('chaussées superposées, hauteur et marges du bon étage', function()
    local pts = {}
    for i=0,49 do pts[#pts+1]={ x=i*2, y=1, z=0 } end
    for i=49,0,-1 do pts[#pts+1]={ x=i*2, y=11, z=0 } end
    local source=synth.doc(pts)
    for i=0,99 do
      source.points[i].y = i < 50 and 1 or 11
      source.extra[i].v[F.sideLeft] = i < 50 and 2 or 6
      source.extra[i].v[F.sideRight] = i < 50 and 3 or 7
    end
    local ref=geometry.line(source,true)
    local edges=require('src/core/diagnostics').edgesFromSides(ref)
    local high=ref:project(40,0,nil,11.4)
    t.near(high.dist,0,1e-8)
    t.ok(high.i >= 50 and ref:project(40,0,nil,1.4).i < 50)
    local samples={}
    for i=0,49 do samples[i+1]={x=98-2*i,y=11.4,z=0,speed=40,gas=1,brake=0} end
    local doc=rec.toDoc(samples,ref,edges)
    t.near(doc.points[30].y,11,1e-6)
    t.near(doc.extra[30].v[F.sideLeft],6,1e-6)
    t.near(doc.extra[30].v[F.sideRight],7,1e-6)
  end)
  test('télémétrie non finie, téléportation et saut de tour rendent la capture invalide',function()
    for _,pair in ipairs({{4,20},{2,0/0},{2,5000},{0,10}}) do
      local capture=rec.new(0)
      t.ok(capture.step>0)
      local function frame(lap,x)
        rec.feed(capture,{lap=lap,x=x,y=10,z=0,speed=40,valid=true,cuts=0,outside=0,
          steer=0,brake=0,gas=1,dt=0.016})
      end
      frame(0,0)
      frame(1,1)
      frame(pair[1],pair[2])
      t.eq(capture.phase,'done')
      t.ok(capture.result.reasons.invalid and not capture.result.valid)
      t.eq(#capture.samples,1)
    end
  end)
  test('tour valide : échantillons au pas, document reconstruit', function()
    local doc = synth.doc(synth.stadium(300, 60, 1.0))
    local line = geometry.line(doc, true)
    local r = drive(line, { dz = 0.5 })
    t.eq(r.phase, 'done')
    t.ok(r.result.valid, 'valide')
    local n = #r.result.samples
    t.ok(math.abs(n - line.total / 2.5) < 5, 'pas de 2,5 m : ' .. n)
    local nd = rec.toDoc(r.result.samples, line)
    t.eq(nd.n, n)
    t.eq(nd.extra[3].v[F.speed], 40)
    t.near(nd.points[3].y, doc.points[0].y, 1e-6, 'hauteur de la ligne de référence')
    t.ok(spline.write(nd), 'écrivable')
    t.eq(spline.write(doc) ~= nil, true, 'référence intacte')
  end)

  test('tour invalide : sortie, arrêt, à-coup de volant', function()
    local line = geometry.line(synth.doc(synth.stadium(300, 60, 1.0)), true)
    local off = drive(line, {
      outside = function(i)
        return i == 100 and 4 or 0
      end,
    })
    t.eq(off.result.valid, false)
    t.ok(off.result.reasons.off)
    local stop = drive(line, { speed = 1 })
    t.ok(stop.result.reasons.stopped)
    local jolt = drive(line, {
      steer = function(i)
        return i == 200 and 0.9 or 0
      end,
    })
    t.ok(jolt.result.reasons.jolt)
  end)

  test('garder un passage seulement : le reste du tour intact', function()
    local doc = synth.doc(synth.stadium(300, 60, 2.5), { speed = 50 })
    local line = geometry.line(doc, true)
    local r = drive(line, { dz = 1.0, speed = 30 })
    local lapDoc = rec.toDoc(r.result.samples, line)
    local nd = assert(rec.mergeSpan(line, lapDoc, 100, 200, 10))
    local nl = geometry.line(nd, true)
    t.near(nl:extraAt(150 + (nl.total - line.total) / 2, F.speed), 30, 1e-3, 'vitesse mesurée sur le passage')
    for i = 0, 30 do
      t.eq(nd.points[i].x, doc.points[i].x)
    end
    local _, why = rec.mergeSpan(line, lapDoc, 200, 100, 10)
    t.eq(why, 'ontrack.mergeOrder')
  end)
end
