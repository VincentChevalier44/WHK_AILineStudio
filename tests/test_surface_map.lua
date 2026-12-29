-- Dessin du fond de carte (src/ui/surface_map.lua, PDR §10.2b) avec un faux CSP : chaque triangle peint une fois
-- dans la vue d'ensemble, par lots ; texture posée sous la vue ; détail repeint au zoom ; sans ui.ExtraCanvas,
-- calque inerte et signalé indisponible.
local t = require('tests/lib')
local fakecsp = require('tests/fakecsp')
local synth = require('tests/synth')
local geometry = require('src/core/geometry')
local te = require('src/core/track_edges')
local view2d = require('src/core/view2d')

local function mesh(rects)
  local v, idx = {}, {}
  for k, r in ipairs(rects) do
    local b = (k - 1) * 4
    for j, p in ipairs({ { r[1], r[2] }, { r[3], r[2] }, { r[1], r[4] }, { r[3], r[4] } }) do
      v[b + j - 1] = { x = p[1], y = 0, z = p[2] }
    end
    for j, q in ipairs({ 0, 1, 2, 1, 3, 2 }) do
      idx[(k - 1) * 6 + j - 1] = b + q
    end
  end
  return { v = v, idx = idx, nIdx = #rects * 6 }
end

local function re()
  local pts = {}
  for i = 0, 50 do
    pts[#pts + 1] = { x = i * 4, z = 0 }
  end
  for i = 49, 1, -1 do
    pts[#pts + 1] = { x = i * 4, z = 60 }
  end
  local line = geometry.line(synth.doc(pts), true)
  local rects = {}
  for i = 0, 39 do
    rects[#rects + 1] = { i * 5, -5, i * 5 + 5, 5 }
  end
  return {
    index = te.buildIndex({
      { name = '1ASPH', key = 'ASPH', mesh = mesh(rects) },
      { name = '1KERB', key = 'KERB', mesh = mesh({ { 50, -6, 80, -5 } }) },
    }),
    keys = { ASPH = { friction = 0.98 }, KERB = { friction = 0.95 } },
    origin = line,
  }
end

return function(test)
  test('carte de vitesse en 2D et relief avec les API de CSP 0.2.11 et 0.3',function()
    fakecsp.install()
    local ok,err=xpcall(function()
      local uiFake=rawget(_G,'ui')
      local map=require('src/ui/map2d')
      local doc=assert(require('src/core/spline_io').read(synth.ai({n=160,radius=80})))
      local line=geometry.line(doc,true)
      local v=view2d.new()
      v:frame(0,0,800,600)
      v:fit(view2d.bounds(line),15)
      local colors,segments=0,0
      rawset(uiFake,'pathSetColor',false)
      rawset(uiFake,'drawLine',function(_,_,col)
        t.ok(col and col.r and col.g and col.b)
        segments=segments+1
      end)
      map.draw(v,{fast=line,speed=true,edges=true})
      t.ok(segments>40,'tous les segments visibles')
      local n=segments
      v:relief(line,30)
      map.draw(v,{fast=line,speed=true})
      t.ok(segments>n+40)
      rawset(uiFake,'pathSetColor',function(col) t.ok(col);colors=colors+1 end)
      map.draw(v,{fast=line,speed=true})
      t.ok(colors>40)
    end,debug.traceback)
    fakecsp.uninstall()
    if not ok then error(err,0) end
  end)
  test('fond de carte : peint une fois par lots, posé sous la vue, détail au zoom, libéré', function()
    fakecsp.install()
    local canvases = {}
    rawset(rawget(_G, 'ui'), 'ExtraCanvas', function(size)
      local cv = { size = size, updates = 0, disposed = false }
      function cv.update(self, fn)
        self.updates = self.updates + 1
        fn(0)
        return self
      end
      function cv.clear(self)
        return self
      end
      function cv.dispose(self)
        self.disposed = true
      end
      canvases[#canvases + 1] = cv
      return cv
    end)
    package.loaded['src/ui/surface_map'] = nil
    local sm = require('src/ui/surface_map')
    local ok, err = pcall(function()
      sm.BATCH = 50
      sm.SETTLE_S = 0
      local r = re()
      local view = view2d.new()
      view:frame(0, 0, 800, 500)
      view:fit({ -10, -10, 210, 70 }, 10)
      t.eq(sm.state(r), 'loading')
      local base = fakecsp.calls.drawTriangleFilled or 0
      local frames = 0
      while sm.state(r) ~= 'ready' and frames < 500 do
        sm.beginFrame(0.016)
        sm.draw(view, r)
        frames = frames + 1
      end
      t.eq(sm.state(r), 'ready', 'prêt')
      t.eq(sm.metrics().source,r.index.n)
      t.eq(sm.metrics().triangles,sm.prepared(r).n)
      t.ok(sm.metrics().frames>0 and sm.metrics().activeMs>=sm.metrics().peakMs)
      local tris = (fakecsp.calls.drawTriangleFilled or 0) - base
      t.ok(tris > 80, 'triangles peints : ' .. tris)
      t.ok(canvases[1].updates > 1, 'peint par lots')
      t.ok((fakecsp.calls.drawImageQuad or 0) > 0, 'texture posée')
      -- Plus rien à peindre une fois prêt (vue d'ensemble assez fine à ce zoom).
      sm.beginFrame(0.016)
      sm.draw(view, r)
      t.eq((fakecsp.calls.drawTriangleFilled or 0) - base, tris, 'rien de repeint')
      -- Zoom fort : texture de détail peinte pour la zone visible.
      view:zoomAt(400, 250, 40)
      for _ = 1, 50 do
        sm.beginFrame(0.016)
        sm.draw(view, r)
      end
      t.ok(#canvases >= 2, 'texture de détail créée')
      -- Vue immobile : plus de nouvelle texture, plus de triangle peint.
      local nc, nt = #canvases, fakecsp.calls.drawTriangleFilled or 0
      for _ = 1, 100 do
        sm.beginFrame(0.016)
        sm.draw(view, r)
      end
      t.eq(#canvases, nc, 'détail stable')
      t.eq(fakecsp.calls.drawTriangleFilled or 0, nt, 'rien de repeint')
      -- Vue très large (écran de 3 500 px) : texture plafonnée, et pourtant stable une fois peinte.
      view:frame(0, 0, 2400, 900)
      view:zoomAt(1200, 450, 1.3)
      for _ = 1, 100 do
        sm.beginFrame(0.016)
        sm.draw(view, r)
      end
      nc, nt = #canvases, fakecsp.calls.drawTriangleFilled or 0
      for _ = 1, 100 do
        sm.beginFrame(0.016)
        sm.draw(view, r)
      end
      t.eq(#canvases, nc, 'détail stable sur une vue large')
      t.eq(fakecsp.calls.drawTriangleFilled or 0, nt, 'rien de repeint sur une vue large')
      sm.reset()
      for _, cv in ipairs(canvases) do
        t.eq(cv.disposed, true, 'texture libérée')
      end
    end)
    sm.reset()
    package.loaded['src/ui/surface_map'] = nil
    fakecsp.uninstall()
    assert(ok, err)
  end)

  test(
    'fond de carte au zoom : réutilisation du détail pour les petits déplacements',
    function()
      fakecsp.install()
      local canvases = 0
      rawset(rawget(_G, 'ui'), 'ExtraCanvas', function()
        canvases = canvases + 1
        local cv = {}
        function cv.update(self, fn)
          fn(0)
          return self
        end
        function cv.clear(self)
          return self
        end
        function cv.dispose() end
        return cv
      end)
      package.loaded['src/ui/surface_map'] = nil
      local sm = require('src/ui/surface_map')
      local ok, err = pcall(function()
        local r = re()
        local view = view2d.new()
        view:frame(0, 0, 800, 500)
        view:fit({ -10, -10, 210, 70 }, 10)
        for _ = 1, 500 do
          sm.beginFrame(0.016)
          sm.draw(view, r)
          if sm.state(r) == 'ready' then
            break
          end
        end
        t.eq(sm.state(r), 'ready')
        local sx, sy = view:toScreen(100, 0) -- sur la route
        view:zoomAt(sx, sy, 40)
        local nc0 = canvases
        local a = fakecsp.calls.drawTriangleFilled or 0
        sm.SETTLE_S=0
        for _=1,100 do
          sm.beginFrame(0.016)
          sm.draw(view, r)
        end
        local total=fakecsp.calls.drawTriangleFilled or 0
        t.ok(total>a,'nouveau détail dessiné')
        t.ok(canvases>nc0,'détail mis en cache')
        local n=canvases
        view:pan(1,0)
        sm.beginFrame(0.016)
        sm.draw(view, r)
        t.eq(canvases,n,'panorama dans la marge')
        t.eq(fakecsp.calls.drawTriangleFilled,total,'aucune géométrie redessinée')
      end)
      sm.reset()
      package.loaded['src/ui/surface_map'] = nil
      fakecsp.uninstall()
      assert(ok, err)
    end
  )

  test('fond de carte sans ui.ExtraCanvas : rien dessiné, calque indisponible', function()
    fakecsp.install()
    rawset(rawget(_G, 'ui'), 'ExtraCanvas', function()
      return nil
    end)
    package.loaded['src/ui/surface_map'] = nil
    local sm = require('src/ui/surface_map')
    local ok, err = pcall(function()
      local r = re()
      local view = view2d.new()
      view:frame(0, 0, 800, 500)
      view:fit({ -10, -10, 210, 70 }, 10)
      local base = fakecsp.calls.drawTriangleFilled or 0
      for _ = 1, 200 do
        sm.beginFrame(0.016)
        sm.draw(view, r)
      end
      t.eq(sm.state(r), 'none')
      t.eq((fakecsp.calls.drawTriangleFilled or 0) - base, 0)
    end)
    sm.reset()
    package.loaded['src/ui/surface_map'] = nil
    fakecsp.uninstall()
    assert(ok, err)
  end)
  test('Surface, CSP peut renvoyer le canevas sans exécuter le dessin du lot',function()
    fakecsp.install()
    local skipped, attempts, freed, block = 0,0,0,false
    rawset(rawget(_G,'ui'),'ExtraCanvas',function()
      local cv={}
      function cv:update(fn)
        attempts=attempts+1
        if block or skipped<2 then skipped=skipped+1;return self end
        fn(0)
        return self
      end
      function cv:clear() return self end
      function cv.dispose() freed=freed+1 end
      return cv
    end)
    package.loaded['src/ui/surface_map']=nil
    local sm=require('src/ui/surface_map')
    local ok,err=xpcall(function()
      local r,v=re(),view2d.new()
      v:frame(0,0,800,500)
      v:fit({-10,-10,210,70},10)
      local base=fakecsp.calls.drawTriangleFilled or 0
      sm.BATCH=42
      for _=1,100 do
        sm.beginFrame(0.016)
        sm.draw(v,r)
        if sm.state(r)=='ready' then break end
      end
      t.eq(sm.state(r),'ready')
      t.eq((fakecsp.calls.drawTriangleFilled or 0)-base,sm.map(r).n)
      sm.reset()
      block,attempts,freed=true,0,0
      for _=1,30 do
        sm.beginFrame(0.016)
        sm.draw(v,r)
      end
      t.eq(sm.state(r),'none')
      t.eq(attempts,3,'les essais sont bornés')
      t.eq(freed,1)
    end,debug.traceback)
    sm.reset()
    package.loaded['src/ui/surface_map']=nil
    fakecsp.uninstall()
    assert(ok,err)
  end)
  test('Surface immobile, la photo peut avancer à chaque image lente sans redessiner les triangles',function()
    fakecsp.install()
    local calls = 0
    rawset(rawget(_G,'ui'),'ExtraCanvas',function()
      local cv={}
      function cv:update(fn) fn(0); calls=calls+1; return self end
      function cv:clear() return self end
      function cv.dispose() end
      return cv
    end)
    package.loaded['src/ui/surface_map']=nil
    local sm=require('src/ui/surface_map')
    local raster=require('src/ui/map_canvas')
    local ok,err=xpcall(function()
      local r,v=re(),view2d.new()
      v:frame(0,0,800,500)
      v:fit({-10,-10,210,70},10)
      sm.SETTLE_S=0
      for _,k in ipairs({1,30}) do
        v:zoomAt(400,250,k)
        for _=1,130 do sm.beginFrame(0.016);sm.draw(v,r,false,true) end
        local before=calls
        t.eq(sm.state(r),'ready')
        for _=1,20 do
          sm.beginFrame(0.030)
          sm.draw(v,r,false,true)
          t.ok(raster.claim(true),'la photo doit avoir le créneau libre')
          t.eq(calls,before)
        end
      end
    end,debug.traceback)
    sm.reset()
    package.loaded['src/ui/surface_map']=nil
    fakecsp.uninstall()
    assert(ok,err)
  end)
end
