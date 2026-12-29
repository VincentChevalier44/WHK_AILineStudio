local t = require('tests/lib')
local edges = require('src/core/track_edges')

local function triangle(a,b,c)
  return {mesh={n=3,nIdx=3,v={[0]=a,b,c},idx={[0]=0,1,2}},key='ROAD'}
end

local function p(x,z,y)
  return {x=x,y=y or (x*0.125-z*0.0625),z=z}
end

return function(test)
  test('limiteur issu de IS_PITLANE, coupures distinctes, altitude et priorité au réglage manuel',function()
    local d13=require('src/core/diagnostics/d13')
    local ops=require('src/core/pit_ops')
    local keys=edges.surfaceKeys({'[SURFACE_0]\nKEY=STAND\nIS_PITLANE=1\n[SURFACE_1]\nKEY=ROAD\nIS_PITLANE=0'})
    local meshes={}
    local function floor(a,b,h,key)
      local l=triangle(p(a,-5,h),p(b,-5,h),p(b,5,h))
      local r=triangle(p(a,-5,h),p(b,5,h),p(a,5,h))
      l.key,r.key=key,key
      meshes[#meshes+1],meshes[#meshes+2]=l,r
    end
    floor(11,51,0,'STAND')
    floor(55,99,0,'STAND')
    floor(100,160,6,'STAND')
    floor(105,151,0,'ROAD')
    local re={state='ready',result={index=edges.buildIndex(meshes),keys=keys,usable=false}}
    local pts={}
    for i=0,100 do pts[i+1]={x=i*2,y=0,z=0,speed=30} end
    local pit=require('src/core/geometry').line(require('tests/synth').doc(pts),false)
    local ctx={pit=pit,realEdges=re,game={pitSpeedKmh=70,pitSpeedKnown=true}}
    local single,zones=ops.zone(pit,nil,nil,re)
    t.eq(single,nil)
    t.eq(#zones,2)
    t.near(zones[1].sFrom,11,0.1)
    t.near(zones[1].sTo,51,0.1)
    t.near(zones[2].sFrom,55,0.1)
    t.near(zones[2].sTo,99,0.1)
    local bad=assert(d13.check({pit=pit.doc},ctx))
    t.eq(#bad,2)
    t.eq(bad[1].metrics.zoneSource,'surface')
    t.eq(bad[1].safe,false)
    t.eq(bad[2].detail.key,'diag.D13.detailSurface')
    t.eq(bad[1].where.sTo,50)
    t.eq(bad[2].where.sFrom,56)
    ctx.game.pitSpeedKnown=false
    t.eq(d13.check({pit=pit.doc},ctx)[1].detail.key,'diag.D13.detailSurfaceLimit')
    ctx.game.pitSpeedKnown=true
    ctx.game.pitLimiter={sFrom=45,sTo=60}
    local manual=d13.check({pit=pit.doc},ctx)
    t.eq(#manual,1)
    t.eq(manual[1].safe,true)
    t.eq(manual[1].metrics.zoneSource,'manual')
    re.result.partial=true
    t.eq(ops.zone(pit,nil,nil,re),nil)
    t.eq(ops.zone(pit,nil,{sFrom=0/0,sTo=50},re),nil)
  end)
  test('temps perdu sur la dernière portion incluse dans un tour fermé',function()
    local synth=require('tests/synth')
    local geom=require('src/core/geometry')
    local spline=require('src/core/spline_io')
    local points,pits={},{}
    for i=0,49 do
      points[i+1]={x=i,z=0}
      pits[i+1]={x=24.5*(1-i/49),z=5*(1-i/49)}
    end
    points[50]={x=49,z=10}
    local fast,pit=geom.line(synth.doc(points),true),geom.line(synth.doc(pits),false)
    for _,line in ipairs({fast,pit}) do
      for i=0,line.n-1 do line.doc.extra[i].v[spline.F.speed]=20 end
    end
    t.near(require('src/core/pit_ops').timeLost(pit,fast),0,1e-5)
  end)
  test('projection bornée, points dans et hors du rayon, frontière de la grille',function()
    local pts={}
    for x=-100,150,5 do pts[#pts+1]={x=x,z=0} end
    local doc=require('tests/synth').doc(pts)
    local line=require('src/core/geometry').line(doc,false)
    t.eq(line:project(0,0,-1),nil)
    t.eq(line:project(0,0,0/0),nil)
    t.near(line:project(0,0,0).dist,0,0)
    for _,q in ipairs({{0,0},{0,60},{99.1,59.9},{150,60},{-136,-48},{0,60.1},{-200,4},{4000,4000}}) do
      local full=line:project(q[1],q[2])
      local nearby=line:project(q[1],q[2],60)
      if full.dist<=60 then
        t.near(nearby.s,full.s,1e-8)
        t.near(nearby.dist,full.dist,1e-8)
      else t.eq(nearby,nil) end
    end
    for i=0,line.n-1 do doc.points[i].z=70 end
    line:update()
    t.eq(line:project(0,0,60),nil)
    t.near(line:project(0,0).dist,70,1e-8)
  end)
  test('un triangle diagonal de 700 m ne réserve pas son rectangle entier',function()
    local index = edges.buildIndex({triangle(p(-240,-240),p(240,240),p(240,242))})
    local refs = 0
    for _,n in pairs(index.count) do refs=refs+n end
    t.ok(refs<500,'trop de cellules '..refs)
    for x=-240,240,0.5 do
      local z=x+(x+240)/480
      local target=p(x,z)
      local key,y=edges.surfaceAt(index,x,target.y,z)
      t.eq(key,'ROAD')
      t.near(y,target.y,1e-5)
    end
  end)

  test('projection par bandes, permutations, strates et arêtes sur grille',function()
    for _,abc in ipairs({
      {p(-120,-64),p(116,40),p(-12,-64)},
      {p(-32,14),p(-32,-316),p(64,320)},
      {p(0,0),p(80,0),p(0,120)},
      {p(-72,80),p(120,-80),p(-80,84)},
    }) do
      for _,order in ipairs({{1,2,3},{1,3,2},{2,3,1},{2,1,3},{3,1,2},{3,2,1}}) do
        local a,b,c=abc[order[1]],abc[order[2]],abc[order[3]]
        local other=triangle(p(a.x,a.z,a.y+10),p(b.x,b.z,b.y+10),p(c.x,c.z,c.y+10))
        other.key='BRIDGE'
        local index=edges.buildIndex({triangle(a,b,c),other})
        for i=0,32 do
          for j=0,32-i do
            local k=32-i-j
            local x,z=(i*a.x+j*b.x+k*c.x)/32,(i*a.z+j*b.z+k*c.z)/32
            local expected=p(x,z).y
            for _,dy in ipairs({0,10}) do
              local key,y=edges.surfaceAt(index,x,expected+dy,z)
              t.eq(key,dy==0 and 'ROAD' or 'BRIDGE')
              t.near(y,expected+dy,1e-5)
            end
          end
        end
      end
    end
  end)
  test('relief étendu et ponts : aucune perte de hauteur ou de priorité entre les grilles',function()
    local t0=triangle(p(-2400,-1600,0),p(2400,-1600,0),p(0,2000,0))
    local t1=triangle(p(-10,-10,0),p(10,-10,0),p(0,10,0))
    local t2=triangle(p(-100,-100,9),p(100,-100,9),p(0,100,9))
    t0.key,t1.key,t2.key='PLAIN','ROAD','BRIDGE'
    local index=edges.buildIndex({t0,t1,t2})
    t.ok(index.levels>=2 and index.references<=3*64)
    t.eq(edges.surfaceAt(index,0,0,0),'PLAIN')
    t.eq(edges.surfaceAt(index,0,9,0),'BRIDGE')
    t.eq(edges.surfaceAt(index,0,4.5,0,5),'PLAIN')
    t.eq(edges.surfaceAt(index,0,4.5,0,4.5),nil)
    t.eq(edges.surfaceAt(index,-2349,0,-1550),'PLAIN')
    t.eq(edges.surfaceAt(index,-2401,0,-1600),nil)
    local rev=edges.buildIndex({t1,t0,t2})
    t.eq(edges.surfaceAt(rev,0,0,0),'ROAD')
    for x=-2400,2400,32 do
      for z=-1600,2000,32 do
        t.eq(edges.surfaceAt(index,x,0,z),3*math.abs(x)<=2*(2000-z) and 'PLAIN' or nil)
      end
    end
  end)
  test('sondage par case identique aux points indépendants, strates, limites de cases et bords obliques',function()
    local faces={}
    local function add(a,b,c,key)
      local f=triangle(a,b,c)
      f.key=key
      faces[#faces+1]=f
    end
    add(p(-200,-20,0),p(200,-20,0),p(0,20,0),'ROAD')
    add(p(-7,-3,5),p(10,6,6),p(-1,20,5),'BRIDGE')
    add(p(-16,4,0),p(17,-4,0),p(2,8,1),'KERB')
    local re={index=edges.buildIndex(faces),broad={ROAD=true,BRIDGE=true,KERB=true}}
    local function reference(x,y,z,dx,dz)
      local first
      for j=0,math.floor(edges.RANGE_M/edges.STEP_M)-1 do
        local d=j*edges.STEP_M
        local k=edges.surfaceAt(re.index,x+d*dx,y,z+d*dz)
        if not k or not re.broad[k] then return j>0 and d or nil end
        first=first or k
        if not re.set[k] and first~=k then return d end
      end
    end
    for _,allowed in ipairs({{ROAD=true},{KERB=true,BRIDGE=true},re.broad}) do
      re.set=allowed
      for i=0,223 do
        local x,y,z=i%24-12,(i%7)-1,4*(i%6-3)
        local nx,nz=math.cos(i*math.pi/37),math.sin(i*math.pi/37)
        local a,b=edges.measureAt(re,x,y,z,nx,nz)
        t.eq(a,reference(x,y,z,nx,nz))
        t.eq(b,reference(x,y,z,-nx,-nz))
      end
    end
  end)
  test('géométrie démesurée ou invalide, arrêt borné avant la boucle de remplissage',function()
    local res,err=edges.buildIndex({triangle(p(-1e6,-1e6),p(1,1),p(1,2))})
    t.eq(res,nil)
    t.eq(err.key,'edges.err.indexLimit')
    local limit=edges.MAX_REFERENCES
    edges.MAX_REFERENCES=3
    res,err=edges.buildIndex({triangle(p(0,0),p(5,0),p(0,5))})
    edges.MAX_REFERENCES=limit
    t.eq(res,nil)
    t.eq(err.key,'edges.err.indexLimit')
    local stacked=triangle(p(0,0),p(6,0),p(0,6))
    stacked.mesh.nIdx=1200
    for i=0,1199 do stacked.mesh.idx[i]=i%3 end
    res,err=edges.buildIndex({stacked})
    t.eq(res,nil)
    t.eq(err.key,'edges.err.overlap')
    local index=edges.buildIndex({triangle(p(0,1),p(0/0,3),p(1,2)),triangle(p(1,0),p(3,0),p(1,3))})
    t.eq(index.n,1)
    t.eq(index.excluded,1)
    t.eq(edges.surfaceAt(index,1,0,1),'ROAD')
  end)
end
