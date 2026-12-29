local t=require('tests/lib')
local drs=require('src/core/drs_io')
local hints=require('src/core/hints_io')
local spline=require('src/core/spline_io')
local synth=require('tests/synth')
local geometry=require('src/core/geometry')
local wsCore=require('src/core/workspace')
local mockfs=require('tests/mockfs')
local backup=require('src/core/backup')
local versions=require('src/core/versions')
local autosave=require('src/core/autosave')
local F=spline.F
return function(test)
  test('DRS: overlap, wrap, delete, extra keys, immutability',function()
    local orig=hints.read('[OTHER]\nX=1\n[ZONE_0]\nSTART=0.9\nEND=0.1\nDETECTION=0.8\nEXTRA=2\n')
    local zones=drs.read(hints.write(orig))
    t.eq(#zones,1); t.ok(drs.contains(zones[1],0.01))
    local z=drs.copy(zones); z[1].finish=0.15
    local changed=assert(drs.update(orig,z))
    t.ok(hints.write(changed):find('EXTRA=2',1,true))
    t.near(drs.read(hints.write(changed))[1].finish,0.15)
    t.near(drs.read(hints.write(orig))[1].finish,0.1)
    z[2]={start=0.12,finish=0.22}
    t.eq(drs.update(orig,z),nil)
    local empty=assert(drs.update(orig,{}))
    t.eq(#drs.read(hints.write(empty)),0)
    t.ok(hints.write(empty):find('X=1',1,true))
  end)
  test('DRS 2026 using two straight sections; braking excluded',function()
    local line=geometry.line(synth.doc(synth.stadium(400,60,2)),true)
    local zones=drs.generate(line)
    t.ok(#zones>=1); t.ok(drs.valid(zones))
    for i=0,line.n-1 do line.doc.extra[i].v[F.brake]=0.5 end
    t.eq(#drs.generate(line),0)
  end)
  test('génération A vers B : inclure les deux extrémités sans inventer une boucle',function()
    local gen=require('src/core/line_generate')
    local function sample(f) return f*1000,0,0,4,5 end
    local doc=assert(gen.fromSampler(1000,sample,true))
    t.ok(doc.pointToPoint)
    t.eq(doc.n,401)
    t.eq(doc.points[400].x,1000)
    t.eq(geometry.line(doc,true).total,1000)
    t.eq(gen.fromSampler(1000,sample),nil)
  end)
  test('DRS et grille A vers B : aucun franchissement de la ligne ou recyclage du premier point',function()
    local gen=require('src/core/line_generate')
    local doc=assert(gen.fromSampler(1000,function(f) return f*1000,0,0,5,5 end,true))
    local line=geometry.line(doc,true)
    t.eq(drs.fraction(line,1000),1)
    t.eq(drs.beforeStart(line,0.01),0)
    t.near(drs.beforeStart(line,0.65),0.60,1e-8)
    local zones=assert(drs.addZone({},0.8,1,line.total,false))
    -- Détection avant le début de la zone (Spa WHK, 19/12/2026 : détection = début).
    t.ok(zones[1].detection<zones[1].start)
    t.near(assert(drs.addZone({},0.01,0.2,1000,true))[1].detection,0.96,1e-9)
    t.ok(drs.contains(zones[1],1,false))
    t.ok(not drs.contains(zones[1],0,false))
    t.eq(drs.addZone(zones,0.75,0.25,line.total,false),nil)
    local file=assert(drs.update(nil,zones,false))
    t.eq(drs.read(hints.write(file))[1].finish,1)
    local wraps={{start=0.95,finish=0.1,detection=0.8}}
    t.ok(drs.valid(wraps,true))
    t.ok(not drs.valid(wraps,false))
    t.eq(drs.update(nil,wraps,false),nil)
    t.ok(not drs.valid({{start=0.1,finish=0.2,detection=0.95}},false))
    local grid=require('src/core/start_grid')
    t.eq(grid.resizeGrid({},-1,line),nil)
    t.eq(grid.resizeGrid({},257,line),nil)
    t.eq(grid.resizeGrid({},2,line),nil)
    local slots=assert(grid.resizeGrid({{x=30,y=0,z=0,ground=0,yaw=0,width=2.6,length=5.2}},3,line))
    t.near(slots[3].x,14,0.01)
    t.eq(grid.resizeGrid(slots,5,line),nil)
  end)
  test('Generation from valid geometry, rejects degenerate sampling and supports undo to absent',function()
    local gen=require('src/core/line_generate')
    local doc=assert(gen.fromSampler(2*math.pi*100,function(f) local a=f*math.pi*2
    return 100*math.cos(a),0,100*math.sin(a),5,5 end))
    t.ok(spline.read(assert(spline.write(doc))))
    t.eq(gen.fromSampler(1000,function() return 0,0,0,5,5 end),nil)
    local ws=wsCore.new({layout={},loaded={hints=hints.read(nil)}})
    t.ok(wsCore.commit(ws,{key='maj.genCommand'},{fast=doc,hints=ws.bundle.hints}))
    t.ok(wsCore.undo(ws)); t.eq(ws.bundle.fast,nil)
    t.ok(wsCore.redo(ws)); t.eq(ws.bundle.fast,doc)
  end)
  test('Rotation pivot/inverse round trip',function()
    local v=require('src/core/view2d').new()
    v:frame(20,30,500,300)
    local x,z=v:toWorld(53,99)
    v:rotateAt(53,99,1.3)
    local px,py=v:toScreen(x,z); t.near(px,53); t.near(py,99)
    v:zoomAt(53,99,2); px,py=v:toScreen(x,z); t.near(px,53); t.near(py,99)
  end)
  test('DRS save/rollback, old backup migration and original preservation',function()
    local fs=mockfs.new():install()
    local root='D:\\AC\\content\\tracks\\test'
    local file=root..'\\data\\drs_zones.ini'
    local old='[ZONE_0]\nSTART=0.2\nEND=0.4\nDETECTION=0.1\n'
    fs:put(file,old); fs:put(root..'\\ai\\fast_lane.ai',synth.ai())
    local st=assert(backup.open(root))
    local j=require('src/core/json')
    local mf=st.ctx.manifest
    local legacy=j.decode(fs:get(mf)); legacy.files.drs_zones=nil; fs:put(mf,j.encode(legacy))
    st=assert(backup.open(root)); t.ok(st.manifest.files.drs_zones)
    local result=versions.save(st,{drs_zones='[ZONE_0]\nSTART=0.3\nEND=0.4\n'},{mode='version',name='DRS'})
    t.ok(result.ok,result.error); t.ok(fs:get(file)~=old)
    t.ok(versions.restore(st,{origin='first'}).ok); t.eq(fs:get(file),old)
  end)
  test('DRS transaction and unrelated edits preserve undo/redo',function()
    local before=hints.read(nil)
    local ws=wsCore.new({layout={},loaded={hints=hints.read(nil),drsDoc=before}})
    local after=assert(drs.update(before,{{start=0.2,finish=0.4}}))
    t.ok(wsCore.commit(ws,{key='maj.drsCommand'},{hints=ws.bundle.hints,drs=after}))
    t.ok(wsCore.dirty(ws)); t.ok(wsCore.undo(ws)); t.eq(ws.bundle.drs,before)
    t.ok(wsCore.redo(ws)); t.eq(ws.bundle.drs,after)
    local plan=require('src/core/save_plan').plan(ws,{passed=function() return true end})
    t.eq(plan.contents.drs_zones,hints.write(after))
  end)
  test('DRS autosave roundtrip with undo',function()
    local fs=mockfs.new():install()
    local settings='D:\\cfg'
    fs:put(settings..'\\settings.ini','')
    local function newWs() return wsCore.new({layout={},loaded={hints=hints.read(nil),drsDoc=hints.read(nil)}}) end
    local ws=newWs()
    local after=assert(drs.update(ws.bundle.drs,{{start=0.2,finish=0.4}}))
    wsCore.commit(ws,{key='maj.drsCommand'},{hints=ws.bundle.hints,drs=after})
    local sess=assert(autosave.new(settings,'test',''))
    local ok,err=autosave.save(sess,ws); t.ok(ok,err)
    local restored=newWs()
    local r,reason=autosave.load(settings,'test','',restored); t.ok(r,reason)
    t.eq(hints.write(restored.bundle.drs),hints.write(after))
    t.ok(wsCore.undo(restored)); t.eq(hints.write(restored.bundle.drs),'')
    t.ok(wsCore.redo(restored)); t.eq(hints.write(restored.bundle.drs),hints.write(after))
  end)
  test('Start seam speed dip corrected but genuine corner is not blanket ignored',function()
    local pts=synth.stadium(400,60,2); local rotated={}
    for i=1,#pts do rotated[i]=pts[(i+99)%#pts+1] end
    local l=geometry.line(synth.doc(rotated),true)
    for i=0,l.n-1 do l.doc.extra[i].v[F.speed]=50 end
    for i=0,4 do l.doc.extra[i].v[F.speed]=15 end
    local speeds,_,seam=require('src/core/diagnostics/d06').cleanSpeeds(l)
    t.ok(seam[0]); t.near(speeds[0],50)
    local circle=geometry.line(assert(spline.read(synth.ai({n=200,radius=100}))),true)
    circle.doc.extra[0].v[F.speed]=15
    local _,_,marks=require('src/core/diagnostics/d06').cleanSpeeds(circle)
    t.eq(marks[0],nil)
  end)
  test('Fake CSP: editor tabs and resize layout at several sizes',function()
    local fake=require('tests/fakecsp'); fake.install()
    for name in pairs(package.loaded) do if name:match('^src/ui/') then package.loaded[name]=nil end end
    local fs=mockfs.new():install()
    local tracks='D:\\AC\\content\\tracks'
    fs:put(tracks..'\\test\\ai\\fast_lane.ai',synth.ai())
    local app=require('src/ui/app'); local st=app.init({tracksDir=tracks,env='test'})
    local lay={circuit='test',layout='',name='Test',dir=tracks..'\\test'}
    st.session.current={layout=lay,loaded={fast=assert(spline.read(synth.ai())),hints=hints.read(nil),
      drsDoc=hints.read('[ZONE_0]\nSTART=0.2\nEND=0.4\n'),realEdges={state='error'}},readOnly=false}
    app.go('editor')
    app.draw(1440,900); t.eq(st.ui.crash,nil)
    for _,tab in ipairs({'corner','hints','drs','limits'}) do
      st.ui.editor.panel=tab
      for _,size in ipairs({{1008,630},{1440,900},{2304,1440}}) do
        app.draw(size[1],size[2])
        t.eq(st.ui.crash,nil,tab)
      end
    end
    st.session.current={layout=lay,loaded={fastError={code='E_ABSENT'},hints=hints.read(nil)},readOnly=false}
    app.draw(1440,900); t.eq(st.ui.crash,nil)
    fake.uninstall()
  end)

  test('Offline generation from a closed KN5 road mesh; ambiguous anchors refused',function()
    local ffi=require('ffi'); require('src/core/kn5_io')
    local n=160
    local v=ffi.new('whk_kn5_v3[?]',n*2); local idx=ffi.new('uint16_t[?]',n*6)
    for i=0,n-1 do
      local angle=i*math.pi*2/n
      for k=0,1 do
        local p=v[i*2+k]
        local r=100+(k==0 and -5 or 5)
        p.x,p.y,p.z=r*math.cos(angle),0,r*math.sin(angle)
      end
      local a,b,c,d=i*2,i*2+1,((i+1)%n)*2,((i+1)%n)*2+1
      for j,k in ipairs({a,b,c,b,d,c}) do idx[i*6+j-1]=k end
    end
    local meshes={{key='ROAD',mesh={n=n*2,v=v,nIdx=n*6,idx=idx}}}
    local mesh=require('src/core/mesh_line')
    t.eq(mesh.fromMeshes(meshes,{}),nil)
    local doc,err=mesh.fromMeshes(meshes,{AC_START_0={x=100,y=0,z=0,fx=0,fz=1}})
    t.ok(doc,err); t.ok(spline.read(assert(spline.write(doc))))
    t.ok(doc.points[1].z>doc.points[0].z)
  end)

  test('Physical limits: width discrepancy, unknown surface, isolated correction',function()
    local te=require('src/core/track_edges')
    local old=te.surfaceAt
    te.surfaceAt=function(_,x,_,z)
      local r=math.sqrt(x*x+z*z)
      if r>=95 and r<=105 then return 'ROAD',0 end
      if r>=90 and r<=110 then return 'GRASS',0 end
      return nil
    end
    local ok,err=pcall(function()
      local l=geometry.line(assert(spline.read(synth.ai({n=200,radius=100}))),true)
      for i=0,l.n-1 do l.doc.extra[i].v[F.sideLeft]=8; l.doc.extra[i].v[F.sideRight]=8 end
      local re={index={},keys={ROAD={valid=true},GRASS={valid=false}}}
      local limits=require('src/core/track_limits')
      local result,_,doc=limits.analyse(l,re,true)
      t.eq(limits.analyse(l,re,false).mismatch,200)
      t.eq(result.mismatch,0)
      t.eq(result.corrected,200)
      t.near(doc.extra[0].v[F.sideLeft],5,0.01)
      t.eq(l.doc.extra[0].v[F.sideLeft],8)
      local p=l.doc.points[0];p.x=105.2;l:update()
      result,_,doc=limits.analyse(l,re,'relocate')
      t.eq(limits.analyse(l,re,false).outside,1)
      t.eq(result.outside,0)
      t.eq(result.corrected,1)
      t.ok(doc.points[0].x<105)
      -- Bords plus étroits que la piste valide (3 m pour 5 m) : prudents, ni écart ni élargissement (22/12/2026).
      local narrow=geometry.line(assert(spline.read(synth.ai({n=200,radius=100}))),true)
      for i=0,narrow.n-1 do narrow.doc.extra[i].v[F.sideLeft]=3; narrow.doc.extra[i].v[F.sideRight]=3 end
      t.eq(limits.analyse(narrow,re,false).mismatch,0)
      local _,_,synced=limits.analyse(narrow,re,'sync')
      t.eq(synced,nil)
      -- Ligne décalée (rayon 103,5 m : bords valides à 1,5 et 8,5 m), bords enregistrés 0,5 / 8 m dans les deux sens :
      -- d'un côté le recalage (0,5 / 1,5 m) est trop étroit pour une piste, et la largeur mesurée entière élargirait
      -- le côté de 0,5 m. Aucun bord ne doit dépasser sa valeur enregistrée.
      for _,pair in ipairs({{0.5,8},{8,0.5}}) do
        local off=geometry.line(assert(spline.read(synth.ai({n=200,radius=103.5}))),true)
        for i=0,off.n-1 do off.doc.extra[i].v[F.sideLeft]=pair[1]; off.doc.extra[i].v[F.sideRight]=pair[2] end
        local _,_,kept=limits.analyse(off,re,'sync')
        for i=0,off.n-1 do
          local v=(kept or off.doc).extra[i].v
          t.ok(v[F.sideLeft]<=pair[1]+1e-6 and v[F.sideRight]<=pair[2]+1e-6,'bord jamais élargi')
        end
      end
    end)
    te.surfaceAt=old
    if not ok then error(err) end
  end)
  test('Restoring an archive predating DRS does not remove DRS',function()
    local fs=mockfs.new():install()
    local base='D:\\AC\\content\\tracks\\legacy'
    local file=base..'\\data\\drs_zones.ini'
    fs:put(file,'old');fs:put(base..'\\ai\\fast_lane.ai','A')
    local st=assert(backup.open(base))
    local a=assert(versions.archive(st,'legacy','save'))
    a.files.drs_zones=nil
    local saved=versions.save(st,{drs_zones='new'},{mode='version',name='DRS'})
    t.ok(saved.ok,saved.error)
    t.ok(versions.restore(st,{id=a.id}).ok)
    t.eq(fs:get(file),'new')
  end)

end
