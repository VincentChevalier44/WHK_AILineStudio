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
      sm.VECTOR_MAX = 0 -- textures seulement ; le tracé direct a son propre test
      local r = re()
      local view = view2d.new()
      view:frame(0, 0, 800, 500)
      view:fit({ -10, -10, 210, 70 }, 10)
      t.eq(sm.state(r), 'loading')
      local base = fakecsp.calls.drawTriangleFilled or 0
      local frames = 0
      while sm.state(r) ~= 'ready' and frames < 500 do
        sm.draw(view, r)
        frames = frames + 1
      end
      t.eq(sm.state(r), 'ready', 'prêt')
      local tris = (fakecsp.calls.drawTriangleFilled or 0) - base
      t.ok(tris > 80, 'triangles peints : ' .. tris)
      t.ok(canvases[1].updates > 1, 'peint par lots')
      t.ok((fakecsp.calls.drawImageQuad or 0) > 0, 'texture posée')
      -- Plus rien à peindre une fois prêt (vue d'ensemble assez fine à ce zoom).
      sm.draw(view, r)
      t.eq((fakecsp.calls.drawTriangleFilled or 0) - base, tris, 'rien de repeint')
      -- Zoom fort : texture de détail peinte pour la zone visible.
      view:zoomAt(400, 250, 40)
      for _ = 1, 50 do
        sm.draw(view, r)
      end
      t.ok(#canvases >= 2, 'texture de détail créée')
      -- Vue immobile : plus de nouvelle texture, plus de triangle peint.
      local nc, nt = #canvases, fakecsp.calls.drawTriangleFilled or 0
      for _ = 1, 100 do
        sm.draw(view, r)
      end
      t.eq(#canvases, nc, 'détail stable')
      t.eq(fakecsp.calls.drawTriangleFilled or 0, nt, 'rien de repeint')
      -- Vue très large (écran de 3 500 px) : texture plafonnée, et pourtant stable une fois peinte.
      view:frame(0, 0, 2400, 900)
      view:zoomAt(1200, 450, 1.3)
      for _ = 1, 100 do
        sm.draw(view, r)
      end
      nc, nt = #canvases, fakecsp.calls.drawTriangleFilled or 0
      for _ = 1, 100 do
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
    'fond de carte au zoom : triangles visibles tracés directement à chaque image, sans texture de plus',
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
          sm.draw(view, r)
          if sm.state(r) == 'ready' then
            break
          end
        end
        t.eq(sm.state(r), 'ready')
        local sx, sy = view:toScreen(100, 0) -- sur la route
        view:zoomAt(sx, sy, 40)
        local nc0 = canvases
        local quads = fakecsp.calls.drawImageQuad or 0
        local a = fakecsp.calls.drawTriangleFilled or 0
        sm.draw(view, r)
        local per = (fakecsp.calls.drawTriangleFilled or 0) - a
        t.ok(per > 0, 'triangles tracés : ' .. per)
        sm.draw(view, r)
        t.eq((fakecsp.calls.drawTriangleFilled or 0) - a, 2 * per, 'retracés à chaque image')
        t.eq((fakecsp.calls.drawImageQuad or 0) - quads, 2, 'seule la couche douce posée (deux images)')
        t.eq(canvases, nc0, 'aucune texture de détail')
        -- Seuil plus bas que la zone visible : retour aux textures.
        sm.VECTOR_MAX = per - 1
        view:pan(1, 0)
        local q1 = fakecsp.calls.drawImageQuad or 0
        sm.draw(view, r)
        t.eq((fakecsp.calls.drawImageQuad or 0) - q1, 2, 'couche douce et vue d’ensemble posées au-delà du seuil')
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
end
