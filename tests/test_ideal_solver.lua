-- Trajectoire idéale : src/core/ideal_solver (d'après Track Line Editor) et son branchement dans course_tools.ideal.
local ffi = require('ffi')
local t = require('tests/lib')
local synth = require('tests/synth')
local geometry = require('src/core/geometry')
local speed = require('src/core/speed_model')
local solver = require('src/core/ideal_solver')

local HALF_WIDTH_M = 6 -- m : demi-largeur des pistes synthétiques
local CLEARANCE_M = 1.05 -- m : garde minimale de course_tools.ideal

-- Entrées du solveur pour une ligne : couloir symétrique de ± (HALF_WIDTH_M - CLEARANCE_M) autour d'elle.
local function inputs(line)
  local n = line.n
  local function arr() return ffi.new('double[?]', n) end
  local o = { n = n, closed = line.closed, total = line.total, s = line.s, params = speed.params('gt3'),
    x = arr(), z = arr(), nx = arr(), nz = arr(), lo = arr(), hi = arr() }
  for i = 0, n - 1 do
    local x, _, z = line:pos(i)
    o.x[i], o.z[i] = x, z
    o.nx[i], o.nz[i] = line:leftNormal(i)
    o.lo[i], o.hi[i] = -(HALF_WIDTH_M - CLEARANCE_M), HALF_WIDTH_M - CLEARANCE_M
  end
  return o
end

-- Temps au tour de notre modèle pour la ligne décalée de off.
local function lapOf(o, off)
  local I = solver._internal
  local x, z = ffi.new('double[?]', o.n), ffi.new('double[?]', o.n)
  for i = 0, o.n - 1 do x[i], z[i] = o.x[i] + o.nx[i] * off[i], o.z[i] + o.nz[i] * off[i] end
  local p = o.params
  local S = I.scratch(o.n, { aLat = p.aLatG * speed.G, aLong = p.aLong, dMax = p.dMax }, o.total / o.n)
  return I.profileSeq(S, x, z, o.n, o.closed)
end

local function inBounds(o, off)
  for i = 0, o.n - 1 do
    if off[i] < o.lo[i] - 1e-9 or off[i] > o.hi[i] + 1e-9 then return false, i end
  end
  return true
end

return function(test)
  test('boucle : bornes tenues, lignes droites droites, jointure sans marche, corde à l’intérieur', function()
    local line = geometry.line(synth.doc(synth.stadium(300, 60, 1.5), { side = HALF_WIDTH_M }), true)
    t.ok(line.closed)
    local o = inputs(line)
    local off, info = solver.solve(o)
    t.ok(inBounds(o, off))
    t.ok(info.braking, 'freinages forts trouvés')
    -- Milieu de la ligne droite basse (départ au début de celle-ci) : décalage sans courbure.
    local bend = 0
    for i = 1, o.n - 2 do
      if line.s[i] > 75 and line.s[i] < 225 then
        bend = math.max(bend, math.abs(off[i - 1] - 2 * off[i] + off[i + 1]))
      end
    end
    t.ok(bend < 0.02, 'flexion sur la ligne droite : ' .. bend)
    -- Aucune marche, jointure de la boucle comprise.
    local jump = 0
    for i = 0, o.n - 1 do jump = math.max(jump, math.abs(off[(i + 1) % o.n] - off[i])) end
    t.ok(jump < 0.5, 'plus grand écart entre deux points : ' .. jump)
    -- Milieu du premier virage, centré en (300, 0) : la corde est du côté du centre.
    local apex
    for i = 0, o.n - 1 do
      if line.s[i] >= 300 + math.pi * 60 / 2 then apex = i; break end
    end
    local inside = (300 - o.x[apex]) * o.nx[apex] + (0 - o.z[apex]) * o.nz[apex]
    t.ok(off[apex] * inside > 0 and math.abs(off[apex]) > 2, 'corde à l’intérieur : ' .. off[apex])
  end)

  test('réglage fin : jamais plus lent que la ligne la moins courbée, plus rapide que le milieu', function()
    local line = geometry.line(synth.doc(synth.stadium(200, 40, 1.5), { side = HALF_WIDTH_M }), true)
    local o = inputs(line)
    local rough = solver.solve(setmetatable({ refine = false }, { __index = o }))
    local fine, info = solver.solve(o)
    t.ok(info.evals > 0)
    local zero = ffi.new('double[?]', o.n)
    local tMiddle, tRough, tFine = lapOf(o, zero), lapOf(o, rough), lapOf(o, fine)
    t.ok(tFine <= tRough + 1e-9, ('réglé %.3f s, brut %.3f s'):format(tFine, tRough))
    t.ok(tFine < tMiddle, ('réglé %.3f s, milieu %.3f s'):format(tFine, tMiddle))
  end)

  test('ligne ouverte : deux premiers et deux derniers points tenus, jamais refermée', function()
    local pts = {}
    for i = 0, 133 do pts[#pts + 1] = { x = i * 1.5, z = 0 } end
    for i = 1, 52 do
      local a = i / 52 * math.pi / 2
      pts[#pts + 1] = { x = 200 + 50 * math.sin(a), z = 50 - 50 * math.cos(a) }
    end
    for i = 1, 100 do pts[#pts + 1] = { x = 250, z = 50 + i * 1.5 } end
    local line = geometry.line(synth.doc(pts, { side = HALF_WIDTH_M }), false)
    t.ok(not line.closed)
    local o = inputs(line)
    local off = solver.solve(o)
    t.ok(inBounds(o, off))
    for _, i in ipairs({ 0, 1, o.n - 2, o.n - 1 }) do t.near(off[i], 0, 1e-9, 'point tenu ' .. i) end
    -- Refermée, la ligne relierait l’arrivée au départ : le virage serait pris de l’autre côté.
    local moved = 0
    for i = 0, o.n - 1 do moved = math.max(moved, math.abs(off[i])) end
    t.ok(moved > 1, 'le virage utilise la largeur : ' .. moved)
  end)

  test('course_tools.ideal : nouveau calcul retenu, mêmes points, bords respectés, tour plus rapide', function()
    local course = require('src/core/course_tools')
    local F = require('src/core/spline_io').F
    local doc = synth.doc(synth.stadium(300, 60, 1.5), { side = HALF_WIDTH_M })
    local line = geometry.line(doc, true)
    local res = course.ideal(line, line:turns(), 0.3, nil, 'gt3', {})
    t.ok(res, 'trajectoire acceptée')
    t.eq(res.n, doc.n)
    for i = 0, res.n - 1 do
      local v = res.extra[i].v
      if v[F.sideLeft] < CLEARANCE_M - 1e-3 or v[F.sideRight] < CLEARANCE_M - 1e-3 then
        t.ok(false, ('garde non tenue au point %d : %.2f / %.2f'):format(i, v[F.sideLeft], v[F.sideRight]))
      end
    end
    local before = speed.lapTime(line, speed.profile(line, 'gt3'))
    local after = geometry.line(res, true)
    after = speed.lapTime(after, speed.profile(after, 'gt3'))
    t.ok(after < before, ('tour %.2f s, avant %.2f s'):format(after, before))
  end)

  test('Vallelunga Club installé : nouvelle trajectoire acceptée avec les bords mesurés, plus rapide', function()
    local base = 'D:\\SteamLibrary\\steamapps\\common\\assettocorsa\\content\\tracks'
    local path = base .. '\\ks_vallelunga\\club_circuit\\ai\\fast_lane.ai'
    local f = io.open(path, 'rb')
    if not f then return end -- jeu absent : rien à vérifier
    local doc = require('src/core/spline_io').read(f:read('*a'))
    f:close()
    local te = require('src/core/track_edges')
    local rs = te.forLayout({ circuit = 'ks_vallelunga', layout = 'club_circuit',
      dir = base .. '\\ks_vallelunga\\club_circuit' }, base, doc)
    t.eq(rs.state, 'ready')
    local diagnostics = require('src/core/diagnostics')
    local bundle = { fast = doc, hints = require('src/core/hints_io').read('') }
    local ctx = diagnostics.context(bundle, {}, { realEdges = rs })
    local line = ctx.fast
    local res, why = require('src/core/course_tools').ideal(line, ctx.turns, 0.3, rs.result, 'gt3', ctx)
    t.ok(res, 'refus : ' .. tostring(why))
    t.eq(res.n, doc.n)
    local before = speed.lapTime(line, speed.profile(line, 'gt3'))
    local after = geometry.line(res, true)
    after = speed.lapTime(after, speed.profile(after, 'gt3'))
    t.ok(after < before, ('tour %.2f s, avant %.2f s'):format(after, before))
  end)

  test('une ligne admissible reste disponible si les variantes sont toutes plus lentes',function()
    local course = require('src/core/course_tools')
    local pts,n = {}, 255
    for i = 0, n-1 do
      local u = i/n
      local a = 2*math.pi*(u + 0.07*math.sin(4*math.pi*u))
      local r = 43*(1+0.035*math.cos(3*a))
      pts[i+1] = {x=r*math.cos(a),y=3*math.sin(2*a),z=r*math.sin(a)}
    end
    local doc = synth.doc(pts,{side=HALF_WIDTH_M})
    local line = geometry.line(doc,true)
    local before = speed.lapTime(line,speed.profile(line,'gt3'))
    local res = assert(course.ideal(line,line:turns(),0.3,nil,'gt3',{}))
    local updated = geometry.line(res,true)
    local after = speed.lapTime(updated,speed.profile(updated,'gt3'))
    t.ok(after <= before+1e-6, ('après %.5f, avant %.5f'):format(after,before))
    local open = require('src/core/spline_io').clone(doc)
    open.pointToPoint = true
    t.ok(course.stamp(open,0.3) ~= course.stamp(doc,0.3))
    t.ok(not course.sameShape(open,doc))
  end)

  test('échantillons très espacés, nombre de contrôles borné par les points réellement observés',function()
    local pts = {}
    for i = 0, 63 do pts[i+1]={ x=i*1500, z=20*math.sin(i*0.2) } end
    local o = inputs(geometry.line(synth.doc(pts,{side=HALF_WIDTH_M}),false))
    local raw, reads = o.s, 0
    o.s = setmetatable({}, {__index=function(_,k) reads=reads+1;return raw[k] end})
    local off, info = solver.solve(o)
    t.ok(reads < o.n * 2000, 'lectures excessives des abscisses '..reads)
    t.ok(inBounds(o,off))
    t.ok(info.evals <= o.n * #solver.REFINE_SPANS_M * #solver.REFINE_STEPS_LONG_M * solver.REFINE_SWEEPS * 2)
  end)
  test('L’éditeur et le calcul emploient les mêmes règles pour réutiliser une ligne idéale',function()
    local course = require('src/core/course_tools')
    local model = course.modelKey
    local loop = model(1.3,nil,'f1',{},true)
    local open = model(1.3,nil,'f1',{},false)
    t.ok(loop ~= open)
    t.ok(loop ~= model(1.3,nil,'f1',{drs={{start=0.1,finish=0.2}}},true))
    t.ok(loop ~= model(1.3,nil,'f1',{calib={f1={aLong=0.5}}},true))
    t.ok(loop ~= model(2,nil,'f1',{},true))
    t.eq(model(0.3,nil,'gt3',{},true),model(1.05,nil,'gt3',{},true))
    local doc = synth.doc(synth.stadium(150,45,2))
    t.ok(course.stamp(doc,1.3,nil,'f1',{},true) ~= course.stamp(doc,1.3,nil,'f1',{},false))
    doc.pointToPoint = true
    t.eq(course.stamp(doc,1.3,nil,'f1',{},true),course.stamp(doc,1.3,nil,'f1',{},false))
  end)
end
