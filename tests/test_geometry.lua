local t = require('tests/lib')
local synth = require('tests/synth')
local spline = require('src/core/spline_io')
local geometry = require('src/core/geometry')

local function stadiumLine(straight, R, step)
  return geometry.line(synth.doc(synth.stadium(straight, R, step)), true)
end

return function(test)
  test("abscisse : longueur d'un stade et cohérence avec point.length", function()
    local L = stadiumLine(300, 50, 2)
    t.near(L.total, 600 + 2 * math.pi * 50, 0.5)
    for i = 0, L.n - 1 do
      t.near(L.s[i], L.doc.points[i].length, 0.01)
    end
  end)

  test('abscisse sur un vrai fichier : écart à point.length (V-03 : ≤ 0,26 m)', function()
    local doc = assert(spline.read(t.readFile('tests/fixtures/ks_laguna_seca/ai/fast_lane.ai')))
    local L = geometry.line(doc, true)
    local maxd = 0
    for i = 0, L.n - 1 do
      maxd = math.max(maxd, math.abs(L.s[i] - doc.points[i].length))
    end
    t.ok(maxd < 1, 'écart max ' .. maxd)
    t.ok(L.total > 3000 and L.total < 4000, 'longueur ' .. L.total)
  end)

  test('courbure : 1/R dans les demi-cercles, 0 en ligne droite, signe constant', function()
    local L = stadiumLine(300, 50, 2)
    local k = L:curvatures()
    local sign
    for i = 0, L.n - 1 do
      local x = L.doc.points[i].x
      if x > 310 then
        t.near(math.abs(k[i]), 1 / 50, 0.002)
        sign = sign or (k[i] > 0 and 1 or -1)
        t.eq(k[i] > 0 and 1 or -1, sign)
      elseif x > 20 and x < 280 then
        t.near(k[i], 0, 1e-6)
      end
    end
  end)

  test('virages : deux virages de 180° sur un stade, nommés V1 et V2', function()
    local L = stadiumLine(300, 50, 2)
    local turns = L:turns()
    t.eq(#turns, 2)
    t.eq(turns[1].name, 'V1')
    t.eq(turns[2].name, 'V2')
    for _, tr in ipairs(turns) do
      t.near(tr.angle, math.pi, 0.25)
      t.near(tr.radius, 50, 5)
      t.eq(tr.dir, turns[1].dir)
    end
    t.ok(turns[1].sApex < turns[2].sApex)
    t.eq(L:turnAt(turns, turns[2].sApex).name, 'V2')
  end)

  test('virages sur Laguna Seca : nombre plausible (11 virages officiels)', function()
    local doc = assert(spline.read(t.readFile('tests/fixtures/ks_laguna_seca/ai/fast_lane.ai')))
    local turns = geometry.line(doc, true):turns()
    t.ok(#turns >= 8 and #turns <= 14, 'virages détectés : ' .. #turns)
  end)

  test('locate, pointAt, indicesBetween (boucle)', function()
    local L = stadiumLine(300, 50, 2)
    local i, tt = L:locate(L.s[10] + 0.5 * (L.s[11] - L.s[10]))
    t.eq(i, 10)
    t.near(tt, 0.5, 1e-9)
    local x, _, z = L:pointAt(L.total + 1)
    local x1, _, z1 = L:pointAt(1)
    t.near(x, x1, 1e-6)
    t.near(z, z1, 1e-6)
    local idx = L:indicesBetween(L.total - 5, 5)
    t.ok(#idx >= 4 and #idx <= 6, 'indices autour du départ : ' .. #idx)
    t.eq(idx[#idx], 2)
    t.near(L:forward(L.total - 5, 5), 10, 1e-9)
  end)

  test('projection : distance et côté cohérents avec la normale gauche', function()
    local L = stadiumLine(300, 50, 2)
    for _, i in ipairs({ 5, 100, 200, L.n - 3 }) do
      local x, _, z = L:pos(i)
      local nx, nz = L:leftNormal(i)
      for _, d in ipairs({ 3, -2.5 }) do
        local pr = L:project(x + nx * d, z + nz * d)
        t.near(pr.dist, math.abs(d), 0.05)
        t.near(pr.lateral, d, 0.05)
        t.near(pr.s, L.s[i], 0.6)
      end
    end
    -- Point très éloigné : recherche exhaustive.
    local pr = L:project(5000, 5000)
    t.ok(pr.dist > 4000)
  end)

  test('le signe du côté inverse normales, latéral et courbure ensemble', function()
    local L = stadiumLine(300, 50, 2)
    local k1 = L:curvature(200)
    local nx1 = L:leftNormal(200)
    geometry.setSideSign(1)
    local ok, e = pcall(function()
      t.near(L:curvature(200), -k1, 1e-12)
      t.near(L:leftNormal(200), -nx1, 1e-12)
      local x, _, z = L:pos(200)
      local nx, nz = L:leftNormal(200)
      t.near(L:project(x + nx * 2, z + nz * 2).lateral, 2, 0.05)
    end)
    geometry.SIDE_SIGN, geometry.sideConfirmedInGame = -1, false
    assert(ok, e)
  end)

  test(
    'côté gauche (SIDE_SIGN) : à la corde, la ligne frôle le bord intérieur, sur toutes les fixtures',
    function()
      local agree, disagree = 0, 0
      for _, rel in ipairs(t.fixtures()) do
        if rel:match('fast_lane%.ai$') then
          local doc = spline.read(t.readFile('tests/fixtures/' .. rel))
          if doc then
            local L = geometry.line(doc, true)
            for _, tr in ipairs(L:turns()) do
              local e = doc.extra[tr.apex].v
              local sl, sr = e[spline.F.sideLeft], e[spline.F.sideRight]
              if sl > 0 or sr > 0 then
                if (tr.dir == 1) == (sl < sr) then
                  agree = agree + 1
                else
                  disagree = disagree + 1
                end
              end
            end
          end
        end
      end
      t.ok(agree > 100 and agree > 8 * disagree, ('accord %d, désaccord %d'):format(agree, disagree))
    end
  )

  test('ligne ouverte (voie des stands)', function()
    local pts = {}
    for i = 0, 100 do
      pts[#pts + 1] = { x = i * 2, z = 0 }
    end
    local L = geometry.line(synth.doc(pts), false)
    t.near(L.total, 200, 1e-3)
    t.eq(L:wrap(150), 100)
    t.eq(L:headingChange(0), 0)
    t.eq(#L:turns(), 0)
    local pr = L:project(250, 1)
    t.eq(pr.i, 99)
    t.near(pr.t, 1, 1e-9)
    t.eq(#L:indicesBetween(10, 20), 6)
  end)

  test('performance : vue et virages sur la Nordschleife', function()
    local doc = assert(spline.read(t.readFile('tests/fixtures/ks_nordschleife/nordschleife/ai/fast_lane.ai')))
    local c = os.clock()
    local L = geometry.line(doc, true)
    local turns = L:turns()
    local c2 = os.clock()
    for i = 0, 999 do
      local x, _, z = L:pos(i * 13)
      L:project(x + 1, z)
    end
    local c3 = os.clock()
    t.ok(#turns > 50, 'virages ' .. #turns)
    t.ok(c2 - c < 0.5, ('vue + virages : %.0f ms'):format((c2 - c) * 1e3))
    t.ok(c3 - c2 < 0.5, ('1000 projections : %.0f ms'):format((c3 - c2) * 1e3))
  end)

  test('projection, cellules denses et franchissement en hauteur, tampon réutilisé puis géométrie modifiée',function()
    local pts = {}
    for i=0,120 do pts[#pts+1]={x=i/2-30,y=0,z=0} end
    for i=120,0,-1 do pts[#pts+1]={x=i/2-30,y=12,z=0} end
    local line=geometry.line(synth.doc(pts),false)
    local result={}
    line:prepareProjection()
    for i=-59,59 do
      local x=i/2+0.125
      local low=line:project(x,1,2,0)
      local high=line:project(x,1,2,12,result)
      t.eq(high,result)
      t.eq(low.i,i+60)
      t.eq(high.i,180-i)
      t.near(low.dist,1,1e-8)
      t.near(high.dist,1,1e-8)
      t.eq(line:project(x,4,2,nil,result),nil)
      t.near(low.t,0.25,1e-8)
    end
    for i=0,line.n-1 do line.doc.points[i].z=10 end
    line:update()
    t.eq(line:project(0,0,1,nil,result),nil)
    t.eq(line:project(0,10,1,nil,result),result)
  end)
end
