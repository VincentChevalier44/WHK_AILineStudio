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
        -- Tuiles : seulement autour des deux lignes droites (surfaces à z ≈ 0 et z ≈ 60), pas au milieu vide.
        t.ok(#rec.shots > 0, 'prises')
        for _, s in ipairs(rec.shots) do
          t.eq(s.fov, 0, 'orthogonale')
          t.eq(s.look.y, -1, 'verticale')
          -- Coupe : caméra à 3 m (+0,5) au-dessus des surfaces (y = 10).
          t.near(s.pos.y, 10 + rv.CLEAR_M + rv.NEAR_M, 1e-6)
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
          rv.draw(view, map, true)
          if rv.state(map) == 'ready' then
            break
          end
        end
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
      t.eq(#rec.quads, 0, 'aucune pose sans courbe')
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
      local okd, e = pcall(rv.draw, view, map, false)
      t.eq(okd, false, 'erreur remontée')
      rv.fail(e)
      t.eq(rv.state(map), 'none', 'calque arrêté')
      for _, cv in ipairs(rec.canvases) do
        t.eq(cv.disposed, true, 'texture libérée')
      end
      local n = #rec.shots
      t.eq(pcall(rv.draw, view, map, false), true, 'plus d’erreur ensuite')
      t.eq(#rec.shots, n, 'plus de prise')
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
      rv.draw(view, map, false)
      t.eq(rv.state(map), 'none')
    end)
    package.loaded['src/ui/real_view'] = nil
    fakecsp.uninstall()
    assert(ok, err)
  end)
end
