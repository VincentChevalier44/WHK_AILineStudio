-- Vue réelle (src/ui/real_view.lua, PDR §10.2c) avec une fausse prise de vue CSP : tuiles photographiées
-- seulement où le modèle physique a des surfaces, image replacée d'après les matrices de la prise (ici en miroir,
-- pour vérifier qu'aucun sens n'est supposé), arbres retirés par défaut, coupe au-dessus de la piste, textures
-- libérées ; sans ac.GeometryShot, calque indisponible.
local t = require('tests/lib')
local fakecsp = require('tests/fakecsp')
local synth = require('tests/synth')
local geometry = require('src/core/geometry')
local te = require('src/core/track_edges')
local ts = require('src/core/track_surfaces')
local view2d = require('src/core/view2d')

local function mesh(rects, y)
  local v, idx = {}, {}
  for k, r in ipairs(rects) do
    local b = (k - 1) * 4
    for j, p in ipairs({ { r[1], r[2] }, { r[3], r[2] }, { r[1], r[4] }, { r[3], r[4] } }) do
      v[b + j - 1] = { x = p[1], y = y or 0, z = p[2] }
    end
    for j, q in ipairs({ 0, 1, 2, 1, 3, 2 }) do
      idx[(k - 1) * 6 + j - 1] = b + q
    end
  end
  return { v = v, idx = idx, nIdx = #rects * 6 }
end

local function buildMap()
  local pts = {}
  for i = 0, 50 do
    pts[#pts + 1] = { x = i * 4, z = 0 }
  end
  for i = 49, 1, -1 do
    pts[#pts + 1] = { x = i * 4, z = 60 }
  end
  local line = geometry.line(synth.doc(pts), true)
  local index = te.buildIndex({
    { name = '1ASPH', key = 'ASPH', mesh = mesh({ { 0, -5, 200, 5 }, { 0, 55, 200, 65 } }, 10) },
  })
  return ts.build(index, { ASPH = { friction = 0.98 } }, line)
end

local vec3 = function(x, y, z)
  return { x = x or 0, y = y or 0, z = z or 0 }
end

-- Fausse prise : caméra orthogonale en miroir (x caméra = −x monde), « side » mètres de côté.
local function install(rec)
  fakecsp.install()
  local uiT = rawget(_G, 'ui')
  rawset(_G, 'vec3', vec3)
  rawset(uiT, 'ExtraCanvas', function(size)
    local cv = { size = size, disposed = false }
    function cv.update(self, fn)
      fn(0)
      return self
    end
    function cv.clear(self)
      return self
    end
    function cv.dispose(self)
      self.disposed = true
    end
    rec.canvases[#rec.canvases + 1] = cv
    return cv
  end)
  rawset(uiT, 'drawImageQuad', function(img, p1, p2, p3, p4, _, uv1, uv2, uv3, uv4)
    rec.quads[#rec.quads + 1] = { img = img, p = { p1, p2, p3, p4 }, uv = { uv1, uv2, uv3, uv4 } }
  end)
  local root = { name = 'root' }
  function root.findMeshes(_, f)
    local ref = { filter = f, n = f == '?' and 100 or 7, subtracted = {} }
    function ref.size(self)
      return self.n
    end
    function ref.subtract(self, other)
      self.subtracted[#self.subtracted + 1] = other.filter
      self.n = self.n - other.n
      return self
    end
    rec.refs[#rec.refs + 1] = ref
    return ref
  end
  rawset(_G, 'ac', {
    findNodes = function()
      return root
    end,
    GeometryShot = function(ref, size)
      local sh = { ref = ref, size = size, updates = 0 }
      function sh.setClippingPlanes(self, near, far)
        self.near, self.far = near, far
      end
      function sh.setOrthogonalParams(self, s, depth)
        self.side, self.depth = s.x, depth
      end
      function sh.update(self, pos, look, up, fov)
        self.pos, self.updates = pos, self.updates + 1
        rec.shots[#rec.shots + 1] =
          { pos = pos, near = self.near, far = self.far, side = self.side, look = look, up = up, fov = fov }
      end
      function sh.viewMatrix(self)
        local pos = self.pos
        return {
          transformPoint = function(_, v)
            return vec3(-(v.x - pos.x), v.z - pos.z, pos.y - v.y)
          end,
        }
      end
      function sh.projectionMatrix(self)
        local h = self.side / 2
        return {
          transformPoint = function(_, v)
            return vec3(v.x / h, v.y / h, 0)
          end,
        }
      end
      function sh.dispose(self)
        self.disposed = true
      end
      rec.shotObjs[#rec.shotObjs + 1] = sh
      return sh
    end,
  })
end

local function uninstall()
  rawset(_G, 'ac', nil)
  rawset(_G, 'vec3', nil)
  fakecsp.uninstall()
end

return function(test)
  test('grande carte clairsemée, hauteurs et bordures identiques à un parcours intégral',function()
    local surface=require('src/core/track_surfaces')
    fakecsp.install()
    local rv=require('src/ui/real_view')
    fakecsp.uninstall()
    package.loaded['src/ui/real_view']=nil
    local h={cell=32,any={},lo={},hi={}}
    local map={n=1,heights=h}
    for i=-250,250 do
      local k=surface.cellKey(i,(83*i)%317-158)
      h.any[k],h.lo[k]=2*i+6,2*i-1
      if i%5~=0 then h.hi[k]=2*i+2 end
    end
    for _,mpp in ipairs({4.125,8,19.7}) do
      local x,z=-4200,-3333
      local tiles=rv.tiles(map,x,z,2029,1647,mpp,200)
      t.eq(#tiles,11*9)
      for _,tile in ipairs(tiles) do
        local a,b=x+tile.tx*mpp,z+tile.ty*mpp
        local top,low=surface.heightRange(map,a,b,a+tile.tw*mpp,b+tile.th*mpp)
        t.eq(tile.surf,top~=nil)
        t.eq(tile.top,top or map.range[2])
        t.eq(tile.bot,low or map.range[1])
      end
    end
    local huge=rv.tiles(map,-999936,-999936,2048,2048,976.5,80)
    t.eq(#huge,26*26)
    t.eq(huge[1].surf,false)
    t.ok(huge[12*26+13].surf)
  end)
  for _, vectors in ipairs({false, true}) do
  test('projection orthographique avec origine décalée, vecteurs disponibles='..tostring(vectors),function()
    local rec={canvases={},quads={},refs={},shots={},shotObjs={}}
    install(rec)
    local api=rawget(_G,'ac')
    local make=api.GeometryShot
    api.GeometryShot=function(...)
      local shot=make(...)
      if vectors then
        local projection=shot.projectionMatrix
        function shot:projectionMatrix()
          local m=projection(self)
          m.transformVector=m.transformPoint
          return m
        end
      end
      local original=shot.viewMatrix
      function shot:viewMatrix()
        local m=original(self)
        if vectors then
          function m.transformVector(_, v) return vec3(-v.x, v.z, -v.y) end
        end
        local project=m.transformPoint
        function m.transformPoint(matrix,v)
          local w=project(matrix,v)
          w.x,w.y=w.x+2800,w.y-3200
          return w
        end
        return m
      end
      return shot
    end
    package.loaded['src/ui/real_view']=nil
    local rv=require('src/ui/real_view')
    local ok,err=xpcall(function()
      local map=buildMap()
      local v=view2d.new()
      v:frame(0,0,800,500)
      v:fit({-10,-10,210,70},10)
      for _=1,200 do
        require('src/ui/map_canvas').beginFrame(0.016)
        rv.draw(v,map,false)
        if rv.state(map)=='ready' then break end
      end
      t.eq(rv.state(map),'ready')
      local count=0
      for _,q in ipairs(rec.quads) do
        if q.img==rec.shotObjs[1] then
          t.ok(q.uv[1].x>q.uv[2].x and q.uv[1].y>q.uv[4].y,'axes inversés par le décalage')
          t.near(q.uv[1].x+q.uv[2].x,1,1e-5)
          t.near(q.uv[1].y+q.uv[4].y,1,1e-5)
          count=count+1
        end
      end
      t.eq(count,rv.progress(map))
    end,debug.traceback)
    rv.reset()
    package.loaded['src/ui/real_view']=nil
    uninstall()
    assert(ok,err)
  end)
  end
  test('couverture de chaque pixel, y compris les bandes résiduelles et le champ intérieur',function()
    fakecsp.install()
    local rv=require('src/ui/real_view')
    fakecsp.uninstall()
    local map=buildMap()
    for _,size in ipairs({1,7,31,64,256}) do
      local count,area,seen=0,0,{}
      for _,tile in ipairs(rv.tiles(map,-47,-30,237,131,1,size)) do
        t.ok(not seen[tile.i])
        seen[tile.i]=true
        t.eq(tile.tx,(tile.i%math.ceil(237/size))*size)
        t.eq(tile.ty,math.floor(tile.i/math.ceil(237/size))*size)
        t.eq(tile.tw,math.min(size,237-tile.tx))
        t.eq(tile.th,math.min(size,131-tile.ty))
        area=area+tile.tw*tile.th
        count=count+1
      end
      t.eq(count,math.ceil(237/size)*math.ceil(131/size))
      t.eq(area,237*131)
    end
  end)
  test('série de plus de douze captures absentes, toutes les autres restent disponibles',function()
    local rec={canvases={},quads={},refs={},shots={},shotObjs={}}
    install(rec)
    local api=rawget(_G,'ac')
    local make=api.GeometryShot
    local broken,seen,blocked=true,{},0
    api.GeometryShot=function(...)
      local shot=make(...)
      local update=shot.update
      function shot:update(pos,...)
        update(self,pos,...)
        local k=pos.x..'/'..pos.z
        if not seen[k] and blocked<28 then seen[k]=true;blocked=blocked+1 end
        if seen[k] and broken then return false end
      end
      return shot
    end
    package.loaded['src/ui/real_view']=nil
    local rv=require('src/ui/real_view')
    local ok,err=xpcall(function()
      local map,v=buildMap(),view2d.new()
      map.x1,map.z1=520,520
      v:frame(0,0,800,500)
      v:fit({-10,-10,540,540},10)
      local raster=require('src/ui/map_canvas')
      local function paint()
        for _=1,800 do
          raster.beginFrame(0.030)
          rv.draw(v,map,false)
          if rv.state(map)~='loading' then break end
        end
      end
      paint()
      t.eq(rv.state(map),'partial')
      local done,total,missing=rv.progress(map)
      t.eq(missing,28)
      t.eq(done+missing,total)
      t.ok(done>0)
      local before=#rec.shots
      broken=false
      rv.retry(map)
      paint()
      t.eq(rv.state(map),'ready')
      t.eq(#rec.shots-before,28)
      t.eq(rv.progress(map),total)
      t.eq(#rec.canvases,1)
    end,debug.traceback)
    rv.reset()
    package.loaded['src/ui/real_view']=nil
    uninstall()
    assert(ok,err)
  end)
  test('tuile indisponible, reprise sélective et plafond de capture sur image lente',function()
    local rec={canvases={},quads={},refs={},shots={},shotObjs={}}
    install(rec)
    local api=rawget(_G,'ac')
    local make=api.GeometryShot
    local broken,attempts=true,0
    local lost
    api.GeometryShot=function(...)
      local shot=make(...)
      local update=shot.update
      function shot:update(pos,...)
        update(self,pos,...)
        lost=lost or pos
        if lost.x==pos.x and lost.z==pos.z then
          attempts=attempts+1
          if broken then return false end
        end
      end
      return shot
    end
    package.loaded['src/ui/real_view']=nil
    local rv=require('src/ui/real_view')
    local ok,err=xpcall(function()
      local map=buildMap()
      local v=view2d.new()
      v:frame(0,0,800,500)
      v:fit({-10,-10,210,70},10)
      local raster=require('src/ui/map_canvas')
      for _=1,300 do
        local before=#rec.shots
        raster.beginFrame(0.030)
        rv.draw(v,map,false)
        t.ok(#rec.shots-before<=1)
        if rv.state(map)~='loading' then break end
      end
      t.eq(rv.state(map),'partial')
      local count,total,missing=rv.progress(map)
      t.eq(attempts,3)
      t.eq(missing,1)
      t.eq(count+missing,total)
      local before=#rec.shots
      broken=false
      rv.retry(map)
      raster.beginFrame(0.016)
      rv.draw(v,map,false)
      t.eq(rv.state(map),'ready')
      t.eq(rv.progress(map),total)
      t.eq(#rec.shots,before+1)
      t.eq(#rec.canvases,1)
    end,debug.traceback)
    rv.reset()
    package.loaded['src/ui/real_view']=nil
    uninstall()
    assert(ok,err)
  end)
  test(
    'vue réelle : tuiles sur la piste, image replacée d’après les matrices, arbres retirés, coupe, libération',
    function()
      local rec = { canvases = {}, quads = {}, refs = {}, shots = {}, shotObjs = {} }
      install(rec)
      package.loaded['src/ui/real_view'] = nil
      local rv = require('src/ui/real_view')
      local ok, err = pcall(function()
        local map = buildMap()
        local view = view2d.new()
        view:frame(0, 0, 800, 500)
        view:fit({ -10, -10, 210, 70 }, 10)
        t.eq(rv.state(map), 'loading')
        for _ = 1, 200 do
          require('src/ui/map_canvas').beginFrame(0.016)
          rv.draw(view, map, false)
          if rv.state(map) == 'ready' then
            break
          end
        end
        t.eq(rv.state(map), 'ready')
        -- Arbres retirés : scène = maillages du circuit moins les filtres de végétation.
        local scene = rec.shotObjs[1].ref
        t.eq(scene.filter, '?')
        t.eq(#scene.subtracted, #rv.TREE_FILTERS)
        t.eq(scene.subtracted[1], 'shader:ksTree')
        -- Tuiles : les surfaces et les zones intermédiaires sont toutes capturées.
        t.ok(#rec.shots > 0, 'prises')
        for _, s in ipairs(rec.shots) do
          t.eq(s.fov, 0, 'orthogonale')
          t.eq(s.look.y, -1, 'verticale')
          local margin=s.pos.y-10-rv.NEAR_M
          t.ok(math.abs(margin-rv.CLEAR_M)<1e-6 or math.abs(margin-25)<1e-6)
          t.near(s.near, rv.NEAR_M, 1e-6)
        end
        -- Fausse prise retournée dans les deux sens (x caméra = −x, haut de l'image = +z) : sur chaque tuile posée,
        -- u décroît quand x monde croît, v décroît quand z croît, et reste dans [0, 1].
        local n = 0
        for _, q in ipairs(rec.quads) do
          if q.img ~= rec.canvases[1] and q.img.updates then
            n = n + 1
            t.ok(q.uv[2].x < q.uv[1].x, 'miroir compensé en x')
            t.ok(q.uv[4].y < q.uv[1].y, 'retournement compensé en z')
            for _, uv in ipairs(q.uv) do
              t.ok(uv.x >= -1e-9 and uv.x <= 1 + 1e-9 and uv.y >= -1e-9 and uv.y <= 1 + 1e-9, 'uv dans la prise')
            end
          end
        end
        t.eq(n, #rec.shots, 'une pose par prise')
        t.eq(rec.shotObjs[1].disposed, true, 'prise libérée une fois la texture faite')
        -- Arbres affichés : nouvelle texture, scène entière, coupe haute.
        local before = #rec.shotObjs
        for _ = 1, 200 do
          require('src/ui/map_canvas').beginFrame(0.016)
          rv.draw(view, map, true)
          if rv.state(map) == 'ready' then
            break
          end
        end
        require('src/ui/map_canvas').beginFrame(0.016)
        rv.draw(view,map,true) -- libération après la dernière image affichée
        t.eq(rec.canvases[1].disposed, true, 'ancienne texture libérée')
        local sc = rec.shotObjs[before + 1].ref
        t.eq(sc.filter, '?', 'maillages du circuit')
        t.eq(#sc.subtracted, 0, 'rien de retiré')
        t.near(rec.shots[#rec.shots].pos.y, 10 + rv.CLEAR_TREES_M + rv.NEAR_M, 1e-6)
        rv.reset()
        for _, cv in ipairs(rec.canvases) do
          t.eq(cv.disposed, true, 'texture libérée')
        end
      end)
      rv.reset()
      package.loaded['src/ui/real_view'] = nil
      uninstall()
      assert(ok, err)
    end
  )

  test('vue réelle : exposition mesurée, zones sans piste remplies, pose avec courbe', function()
    local rec = { canvases = {}, quads = {}, refs = {}, shots = {}, shotObjs = {}, shaded = {} }
    install(rec)
    local uiT = rawget(_G, 'ui')
    local make = uiT.ExtraCanvas
    rawset(uiT, 'ExtraCanvas', function(size)
      local cv = make(size)
      function cv.updateWithShader(self, prm)
        rec.shaded[#rec.shaded + 1] = { cv = self, prm = prm }
      end
      return cv
    end)
    -- Lecture de pixels : moitié opaque à 0,1 (herbe), un point clair à 0,5 ; réponse à l'image suivante.
    local pending = {}
    local acT = rawget(_G, 'ac')
    local shotMake = acT.GeometryShot
    acT.GeometryShot = function(ref, size)
      local sh = shotMake(ref, size)
      function sh.setAmbientColor(self, c)
        self.ambient = c.r
      end
      function sh.accessData(_, cb)
        pending[#pending + 1] = function()
          cb(nil, {
            size = function()
              return { x = 64, y = 64 }
            end,
            colorTo = function(_, col, x, y)
              local v = (x == 2 and y == 2) and 0.5 or 0.1
              col.r, col.g, col.b, col.mult = v, v, v, x < 32 and 1 or 0
              return col
            end,
            dispose = function() end,
          })
        end
      end
      return sh
    end
    package.loaded['src/ui/real_view'] = nil
    local rv = require('src/ui/real_view')
    local ok, err = pcall(function()
      local map = buildMap()
      local view = view2d.new()
      view:frame(0, 0, 800, 500)
      view:fit({ -10, -10, 210, 70 }, 10)
      for _ = 1, 400 do
        require('src/ui/map_canvas').beginFrame(0.016)
        rv.draw(view, map, false)
        for _, f in ipairs(pending) do
          f()
        end
        pending = {}
        if rv.state(map) == 'ready' then
          break
        end
      end
      t.eq(rv.state(map), 'ready')
      t.eq(rec.shotObjs[1].ambient, rv.AMBIENT, 'éclairage faible')
      -- Gain : médiane 0,1 amenée à TONE_MID après la courbe.
      local y = rv.TONE_MID ^ rv.TONE_GAMMA
      local gain = rec.shaded[1].prm.values.gGain
      t.near(gain, (y / (1 - y)) / 0.1, 1e-6)
      -- Toutes les tuiles posées avec la courbe, sur la texture, rectangle et uv dans la prise.
      t.ok(#rec.shaded > 0, 'pose avec courbe')
      for _,q in ipairs(rec.quads) do
        t.eq(q.img,rec.canvases[1],'seule la mosaïque est affichée sans courbe supplémentaire')
      end
      local surf, fill = 0, 0
      for _, q in ipairs(rec.shaded) do
        local prm = q.prm
        t.eq(prm.textures.txShot ~= nil, true)
        t.ok(prm.p2.x > prm.p1.x and prm.p2.y > prm.p1.y, 'rectangle')
        t.ok(prm.uv1.x >= 0 and prm.uv2.x <= 1 + 1e-9, 'uv')
        t.eq(prm.shader, rv.SHADER)
      end
      for _, tl in ipairs(rv.tiles(map, map.x0 - 20, map.z0 - 20, 300, 140, 1, 64)) do
        if tl.surf then
          surf = surf + 1
        else
          fill = fill + 1
        end
      end
      t.ok(surf > 0 and fill > 0, 'zones sans piste remplies')
      -- Gain bridé par les hautes lumières et sans mesure.
      t.near(rv.exposure({ 0.01, 0.01, 0.01, 0.9 }), math.min(rv.GAIN_MAX, rv.TONE_WHITE / 0.9), 1e-6)
      t.eq(rv.exposure({}), rv.GAIN_DEFAULT)
    end)
    rv.reset()
    package.loaded['src/ui/real_view'] = nil
    uninstall()
    assert(ok, err)
  end)

  test(
    'vue réelle : garde du shader (essai noté, arrêt pendant l’essai précédent = pose sans shader)',
    function()
      local mockfs = require('tests/mockfs')
      local SET = 'D:\\cfg\\whk_ailinestudio'
      local fs = mockfs.new():install()
      fs:put(SET .. '\\settings.ini', '')
      local rec = { canvases = {}, quads = {}, refs = {}, shots = {}, shotObjs = {}, shaded = {} }
      install(rec)
      local uiT = rawget(_G, 'ui')
      local make = uiT.ExtraCanvas
      rawset(uiT, 'ExtraCanvas', function(size)
        local cv = make(size)
        function cv.updateWithShader(self, prm)
          rec.shaded[#rec.shaded + 1] = { cv = self, prm = prm }
          rec.guardAtCall = rec.guardAtCall or fs:get(SET .. '\\real_view_shader.txt')
        end
        return cv
      end)
      package.loaded['src/ui/real_view'] = nil
      local rv = require('src/ui/real_view')
      local ok, err = pcall(function()
        local map = buildMap()
        local view = view2d.new()
        view:frame(0, 0, 800, 500)
        view:fit({ -10, -10, 210, 70 }, 10)
        local function run()
          for _ = 1, 400 do
            require('src/ui/map_canvas').beginFrame(0.016)
            rv.draw(view, map, false)
            if rv.state(map) == 'ready' then
              break
            end
          end
        end
        rv.setGuardDir(SET)
        run()
        t.eq(rec.guardAtCall, 'trial\n', 'essai noté avant la compilation')
        t.eq(fs:get(SET .. '\\real_view_shader.txt'), 'ok\n', 'réussite notée')
        t.ok(#rec.shaded > 0)
        -- Arrêt simulé pendant l'essai : au lancement suivant, pose sans shader.
        rv.reset()
        fs:put(SET .. '\\real_view_shader.txt', 'trial\n')
        rv.setGuardDir(SET)
        local n = #rec.shaded
        run()
        t.eq(rv.state(map), 'ready')
        t.eq(#rec.shaded, n, 'plus de shader')
        t.ok(#rec.quads > 0, 'pose directe')
      end)
      rv.setGuardDir(nil)
      rv.reset()
      package.loaded['src/ui/real_view'] = nil
      uninstall()
      mockfs.uninstall()
      assert(ok, err)
    end
  )

  test('vue réelle : une erreur de CSP arrête le calque sans bloquer la carte', function()
    local rec = { canvases = {}, quads = {}, refs = {}, shots = {}, shotObjs = {} }
    install(rec)
    -- Texture dont la mise à jour échoue (comportement inattendu de CSP).
    local uiT = rawget(_G, 'ui')
    local make = uiT.ExtraCanvas
    rawset(uiT, 'ExtraCanvas', function(size)
      local cv = make(size)
      function cv.update()
        error('échec simulé')
      end
      return cv
    end)
    package.loaded['src/ui/real_view'] = nil
    local rv = require('src/ui/real_view')
    local ok, err = pcall(function()
      local map = buildMap()
      local view = view2d.new()
      view:frame(0, 0, 800, 500)
      view:fit({ -10, -10, 210, 70 }, 10)
      -- Même appel protégé que map2d.draw.
      for _=1,100 do
        require('src/ui/map_canvas').beginFrame(0.016)
        t.ok(pcall(rv.draw,view,map,false),'erreur de tuile isolée')
        if rv.state(map)=='none' then break end
      end
      t.eq(rv.state(map), 'none', 'calque arrêté')
      for _, cv in ipairs(rec.canvases) do
        t.eq(cv.disposed, true, 'texture libérée')
      end
      local n = #rec.shots
      t.eq(pcall(rv.draw, view, map, false), true, 'plus d’erreur ensuite')
      t.eq(#rec.shots, n, 'plus de prise')
      rawset(uiT,'ExtraCanvas',make)
      rv.retry(map)
      for _=1,100 do
        require('src/ui/map_canvas').beginFrame(0.016)
        rv.draw(view,map,false)
        if rv.state(map)=='ready' then break end
      end
      t.eq(rv.state(map),'ready','reprise explicite après réparation du rendu')
    end)
    rv.reset()
    package.loaded['src/ui/real_view'] = nil
    uninstall()
    assert(ok, err)
  end)

  test('vue réelle sans ac.GeometryShot : rien dessiné, indisponible', function()
    fakecsp.install()
    package.loaded['src/ui/real_view'] = nil
    local rv = require('src/ui/real_view')
    local ok, err = pcall(function()
      local map = buildMap()
      local view = view2d.new()
      view:frame(0, 0, 800, 500)
      t.eq(rv.available(), false)
      require('src/ui/map_canvas').beginFrame(0.016)
      rv.draw(view, map, false)
      t.eq(rv.state(map), 'none')
    end)
    package.loaded['src/ui/real_view'] = nil
    fakecsp.uninstall()
    assert(ok, err)
  end)
  test('Vue réelle, la texture retournée sans appel de dessin ne valide aucune tuile',function()
    local rec={canvases={},quads={},refs={},shots={},shotObjs={}}
    install(rec)
    local api=rawget(_G,'ui')
    local make=api.ExtraCanvas
    local skipped,drawn=0,0
    api.ExtraCanvas=function(...)
      local cv=make(...)
      function cv:update(fn)
        if skipped<2 then skipped=skipped+1;return self end
        fn(0)
        drawn=drawn+1
        return self
      end
      return cv
    end
    package.loaded['src/ui/real_view']=nil
    local rv=require('src/ui/real_view')
    local ok,err=xpcall(function()
      local map,v=buildMap(),view2d.new()
      v:frame(0,0,800,500)
      v:fit({-10,-10,210,70},10)
      local raster=require('src/ui/map_canvas')
      for _=1,300 do
        raster.beginFrame(0.030)
        rv.draw(v,map,false)
        t.eq(rv.progress(map),drawn,'seules les poses effectives comptent')
        if rv.state(map)~='loading' then break end
      end
      local count,total,missing=rv.progress(map)
      t.eq(rv.state(map),'ready')
      t.eq(count,total)
      t.eq(missing,0)
      t.eq(#rec.shots,total+2)
      t.eq(#rec.canvases,1)
    end,debug.traceback)
    rv.reset()
    package.loaded['src/ui/real_view']=nil
    uninstall()
    assert(ok,err)
  end)

  test('le modèle physique agrandit la première photo une fois, sans perdre les stands',function()
    local rec={canvases={},quads={},refs={},shots={},shotObjs={}}
    install(rec)
    package.loaded['src/ui/real_view']=nil
    local rv=require('src/ui/real_view')
    local ok,err=xpcall(function()
      -- Segments de 60 points : une ligne de 2 points est refusée (minimum de points d'une ligne lue).
      local function seg(a,b,n)
        local r={}
        for i=0,n-1 do local f=i/(n-1) r[#r+1]={x=a.x+(b.x-a.x)*f,z=a.z+(b.z-a.z)*f} end
        return r
      end
      local fast=geometry.line(synth.doc(seg({x=0,z=0},{x=100,z=0},60)),false)
      local pit=geometry.line(synth.doc(seg({x=-140,z=20},{x=0,z=10},60)),false)
      local v=view2d.new()
      v:frame(0,0,800,500)
      v:fit({-200,-100,480,100},10)
      local map=rv.photoMap(nil,nil,fast,pit)
      local function paint()
        for _=1,300 do
          require('src/ui/map_canvas').beginFrame(0.016)
          rv.draw(v,map,false)
          if rv.state(map)=='ready' then return end
        end
        error('vue incomplète')
      end
      paint()
      local first=#rec.shots
      t.ok(first>0)
      local physical=buildMap()
      physical.x1=460
      t.eq(rv.photoMap(map,physical),map)
      t.ok(map.x0<=-140 and map.x1>=460)
      t.eq(map.heights,physical.heights)
      t.eq(rv.state(map),'loading')
      paint()
      local ready,total,missing=rv.progress(map)
      t.eq(ready,total)
      t.eq(missing,0)
      local count=#rec.shots
      t.ok(count>first)
      rv.photoMap(map,physical)
      paint()
      t.eq(#rec.shots,count)
    end,debug.traceback)
    rv.reset()
    uninstall()
    assert(ok,err)
  end)
end
