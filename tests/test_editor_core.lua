-- Cœur de l'éditeur (J6) : opérations par virage, profils, réglages par tracé.
local t = require('tests/lib')
local synth = require('tests/synth')
local mockfs = require('tests/mockfs')
local spline = require('src/core/spline_io')
local geometry = require('src/core/geometry')
local corner = require('src/core/corner_ops')
local diagnostics = require('src/core/diagnostics')
local hints = require('src/core/hints_io')
local prefs = require('src/core/track_prefs')
local redraw = require('src/core/redraw')
local speedHints = require('src/core/speed_hints')
local pitOps = require('src/core/pit_ops')
local workspace = require('src/core/workspace')

local F = spline.F

-- Stade avec un vrai profil de vitesse : 70 m/s en ligne droite, 25 m/s dans les virages, freinage sur 120 m.
local function braking()
  local doc = synth.doc(synth.stadium(600, 60, 2), { side = 6 })
  local line = geometry.line(doc, true)
  local turns = line:turns()
  for i = 0, doc.n - 1 do
    local ev = doc.extra[i].v
    ev[F.speed], ev[F.gas], ev[F.brake] = 70, 1, 0
  end
  for _, tr in ipairs(turns) do
    for _, i in ipairs(line:indicesBetween(tr.sStart, tr.sEnd)) do
      doc.extra[i].v[F.speed] = 25
      doc.extra[i].v[F.gas] = 0.4
    end
    for _, i in ipairs(line:indicesBetween(line:wrapS(tr.sApex - 160), tr.sApex)) do
      local ev = doc.extra[i].v
      if ev[F.speed] > 25 then
        local u = line:forward(line:wrapS(tr.sApex - 160), line.s[i]) / 160
        ev[F.speed], ev[F.gas], ev[F.brake] = 70 - 45 * u, 0, 0.9
      end
    end
  end
  return doc, geometry.line(doc, true)
end

return function(test)
  test('temps sur un segment accéléré, fermeture et virage comparé à la même fraction',function()
    local d=synth.doc(synth.stadium(320,50,2))
    local loop=geometry.line(d,true)
    local n=d.n
    d.extra[0].v[F.speed],d.extra[1].v[F.speed]=0,20
    local lap,cum=corner.lapTime(loop)
    t.near(corner.segmentTime(loop,lap,cum,0,0.25),cum[1]*0.5,1e-8)
    t.near(corner.segmentTime(loop,lap,cum,n-1,0.75),cum[n-1]+(lap-cum[n-1])*0.5,1e-8)
    local function course(samples,length,speed)
      local pts={}
      for i=0,samples do pts[i+1]={x=i*length/samples,z=1} end
      local doc=synth.doc(pts,{speed=speed})
      for i=samples*0.25,samples*0.48 do doc.extra[i].v[F.brake]=0.7 end
      return geometry.line(doc,false)
    end
    local cur,orig=course(100,200,40),course(200,100,10)
    local tc,cc=corner.lapTime(cur)
    local to,co=corner.lapTime(orig)
    local tr={sStart=80,sApex=100,apex=50,sEnd=130}
    local row=corner.compareTurn(cur,orig,tr,tc,cc,to,co)
    t.near(row.brakeO,25,1e-6)
    t.near(row.brakeC,50,1e-6)
    t.near(row.gain,-2,1e-6)
  end)
  test('freinage de part et d’autre du départ et fenêtre traversant la fermeture',function()
    local doc=synth.doc(synth.stadium(320,50,2),{speed=20})
    local orig=geometry.line(doc,true)
    local now=spline.clone(doc)
    for i=0,doc.n-1 do now.extra[i].v[F.speed]=40 end
    local cur=geometry.line(now,true)
    for i=0,2 do doc.extra[i].v[F.brake]=0.7 end
    for i=doc.n-8,doc.n-2 do now.extra[i].v[F.brake]=0.7 end
    local tr={sStart=cur.total-0.1,sApex=cur.s[3],apex=3,sEnd=cur.s[10]}
    local tc,cc=corner.lapTime(cur)
    local to,co=corner.lapTime(orig)
    local row=corner.compareTurn(cur,orig,tr,tc,cc,to,co)
    local dist=cur.total-cur.s[doc.n-8]+tr.sEnd
    t.near(row.gain,-dist/40,1e-7)
    t.near(row.brakeO,tr.sApex,1e-6)
  end)
  test('voie ouverte inversée sans durée fictive et médiane de deux écarts de stands',function()
    local a,b={},{}
    for i=0,100 do a[#a+1]={x=i,z=1};b[#b+1]={x=100-i,z=8} end
    local pit=geometry.line(synth.doc(a),false)
    t.eq(pitOps.timeLost(pit,geometry.line(synth.doc(b),false)),nil)
    local _,gap=pitOps.boxes(pit,{{x=10,z=2},{x=25,z=2},{x=50,z=2}})
    t.near(gap,20,1e-7)
  end)
  test('virage : vitesses, début du freinage, déplacement du point de freinage', function()
    local doc, line = braking()
    local turns = line:turns()
    t.eq(#turns, 2, 'deux virages')
    local tr = turns[1]
    local info = corner.info(line, tr)
    t.near(info.vApex, 25, 1e-3)
    t.ok(info.brakeS, 'freinage trouvé')
    t.near(info.brakeDist, 160, 3)
    -- Plus tôt de 20 m.
    local d = spline.clone(doc)
    t.ok(corner.shiftBrake(d, line, tr, -20))
    local l2 = geometry.line(d, true)
    t.near(corner.info(l2, tr).brakeDist, 180, 3, 'freinage avancé')
    -- La corde et la suite ne bougent pas.
    t.near(l2:extraAt(tr.sApex, F.speed), 25, 0.5)
    local after = line:indicesBetween(tr.sApex, tr.sEnd)
    for _, i in ipairs(after) do
      t.eq(d.extra[i].v[F.speed], doc.extra[i].v[F.speed])
    end
    -- Plus tard de 20 m.
    local d2 = spline.clone(doc)
    t.ok(corner.shiftBrake(d2, line, tr, 20))
    t.near(corner.info(geometry.line(d2, true), tr).brakeDist, 140, 3, 'freinage retardé')
    -- Borné.
    local ok, why = corner.shiftBrake(spline.clone(doc), line, tr, -200)
    t.eq(ok, false)
    t.eq(why, 'editor.corner.brakeLimit')
    -- Positions inchangées.
    for i = 0, doc.n - 1 do
      t.eq(d.points[i].x, doc.points[i].x)
    end
  end)

  test('virage : placement à la corde, lissage, retour à l’origine', function()
    local doc, line = braking()
    local tr = line:turns()[1]
    local ctx = diagnostics.context({ fast = doc, hints = hints.read('') }, { drs = {} })
    t.near(corner.placement(line, line, tr), 0, 1e-6)
    local d = spline.clone(doc)
    corner.shiftCorner(d, line, tr, 0.8, ctx.edges)
    local l2 = geometry.line(d, true)
    t.near(corner.placement(l2, line, tr), 0.8, 0.05, 'corde 0,8 m vers l’intérieur')
    -- Intérieur = plus près du centre du demi-cercle : le rayon à la corde diminue.
    t.ok(d.extra[tr.apex].v[F.sideLeft] ~= doc.extra[tr.apex].v[F.sideLeft], 'bords recalculés')
    t.ok(corner.modified(d, doc, l2, tr))
    -- Hors du virage : intact.
    local other = line:turns()[2]
    t.eq(corner.modified(d, doc, l2, other), false)
    -- Retour à l'origine : octets identiques.
    t.ok(corner.revertCorner(d, doc, l2, tr))
    t.eq(spline.write(d), spline.write(doc))
    -- Lissage d'un virage abîmé.
    local d3 = spline.clone(doc)
    d3.points[tr.apex].x = d3.points[tr.apex].x + 2
    corner.smoothCorner(d3, geometry.line(d3, true), tr, ctx.edges)
    t.ok(math.abs(d3.points[tr.apex].x - doc.points[tr.apex].x) < 2)
    -- Nombre de points différent : retour refusé.
    local short = synth.doc(synth.stadium(500, 60, 2))
    local ok, why = corner.revertCorner(spline.clone(doc), short, line, tr)
    t.eq(ok, false)
    t.eq(why, 'editor.corner.revertCount')
  end)

  test('profil du tour : temps estimé cohérent', function()
    local doc, line = braking()
    local lap = corner.lapTime(line)
    -- Bornes : tout à 25 m/s / tout à 70 m/s.
    t.ok(lap < line.total / 25 and lap > line.total / 70)
    local pr = corner.profile(line)
    t.eq(#pr.speed, corner.PROFILE_SAMPLES)
    t.near(pr.time[#pr.time], lap, lap * 0.01)
    t.ok(pr.time[300] > pr.time[100])
    local _ = doc
  end)

  test('réglages par tracé : validation et écriture atomique sous le dossier de réglages', function()
    local fs = mockfs.new():install()
    local dir = 'C:\\Docs\\cfg\\apps\\whk_ailinestudio'
    local p = prefs.load(dir, 'ks_x', '')
    t.eq(p.whiteLines, nil)
    p.whiteLines = { entry = { { x = 0, z = 0 }, { x = 10, z = 0 } } }
    p.pitLimiter = { sFrom = 100, sTo = 400 }
    p.ignored['D04:fast_lane:120'] = true
    t.ok(prefs.save(dir, 'ks_x', '', p))
    local q = prefs.load(dir, 'ks_x', '')
    t.eq(#q.whiteLines.entry, 2)
    t.eq(q.pitLimiter.sTo, 400)
    t.ok(q.ignored['D04:fast_lane:120'])
    -- Nom de fichier sûr, même avec des caractères hostiles.
    t.ok(prefs.fileName('..\\evil', 'a/b'):match('^__evil__a_b%-%x%x%x%x%x%x%x%x%.json$'))
    -- Noms proches : fichiers distincts (empreinte du couple exact).
    local seen = {}
    for _, pair in ipairs({
      { 'a b', 'gp' },
      { 'a_b', 'gp' },
      { 'côte', '' },
      { 'cète', '' },
      { 'trk', '' },
      { 'trk', 'default' },
    }) do
      local n = prefs.fileName(pair[1], pair[2])
      t.eq(seen[n], nil, 'collision ' .. n)
      seen[n] = true
    end
    -- Données invalides : ignorées champ par champ.
    local v = prefs.validate({
      schema = 1,
      whiteLines = { entry = { { x = 0 / 0, z = 0 }, { x = 1, z = 1 } }, exit = 'x' },
      pitLimiter = { sFrom = 5, sTo = 1 },
      ignored = { 'ok', 42 },
    })
    t.eq(v.whiteLines, nil)
    t.eq(v.pitLimiter, nil)
    t.ok(v.ignored.ok)
    t.eq(prefs.validate('pas une table').pitLimiter, nil)
    local _ = fs
  end)
  test('outil Sélectionner : déplacement atténué, reste du tour intact', function()
    local doc, line = braking()
    local d = spline.clone(doc)
    local i0, i1 = redraw.move(d, line, { 100 }, 2, 0, 20, 'soft')
    t.ok(i0 and i1 and i0 < 100 and i1 > 100)
    t.near(d.points[100].x, doc.points[100].x + 2, 1e-4)
    t.ok(math.abs(d.points[95].x - doc.points[95].x) < 2 and math.abs(d.points[95].x - doc.points[95].x) > 0)
    for i = 0, doc.n - 1 do
      if i < i0 - 1 or i > i1 + 1 then
        t.eq(d.points[i].x, doc.points[i].x)
        t.eq(d.extra[i].v[F.speed], doc.extra[i].v[F.speed])
      end
    end
    t.near(redraw.weight(10, 20, 'linear'), 0.5, 1e-9)
    t.eq(redraw.weight(25, 20, 'soft'), 0)
  end)

  test('outil Redessiner : passage remplacé, ancres et reste intacts', function()
    local doc, line = braking()
    local iA, iB = 50, 120
    local path = {}
    for k = 1, 30 do
      local f = k / 31
      local a, b = doc.points[iA], doc.points[iB]
      path[k] = { x = a.x + (b.x - a.x) * f, z = a.z + (b.z - a.z) * f + math.sin(f * math.pi) * 3 }
    end
    local nd = assert(redraw.replaceSpan(line, iA, iB, path, { smooth = 0.5 }))
    -- Ancres et début intacts.
    for i = 0, iA do
      t.eq(nd.points[i].x, doc.points[i].x)
      t.eq(nd.points[i].z, doc.points[i].z)
    end
    -- Fin du tour décalée mais identique en position.
    local shift = nd.n - doc.n
    for i = iB, doc.n - 1 do
      t.eq(nd.points[i + shift].x, doc.points[i].x)
      t.eq(nd.extra[i + shift].v[F.speed], doc.extra[i].v[F.speed])
    end
    -- id séquentiels, longueurs croissantes, entrée intacte.
    for i = 1, nd.n - 1 do
      t.eq(nd.points[i].id, i)
      t.ok(nd.points[i].length > nd.points[i - 1].length)
    end
    t.eq(spline.write(spline.clone(doc)) ~= nil, true)
    local _, why = redraw.replaceSpan(line, 120, 50, path)
    t.eq(why, 'editor.draw.order')
  end)

  test('outil Marges : bornées par l’origine hors jeu', function()
    local doc, line = braking()
    local d = spline.clone(doc)
    redraw.setMargins(d, line, { 10, 11, 12 }, 9, 2, nil, 0.4, doc)
    t.eq(d.extra[10].v[F.sideLeft], 6, 'pas plus que l’origine')
    t.eq(d.extra[10].v[F.sideRight], 2)
    t.eq(d.extra[13].v[F.sideRight], doc.extra[13].v[F.sideRight])
  end)
  test('consignes : peindre, couper, effacer, franchir le départ, refuser un fichier illisible', function()
    local _, line = braking()
    local txt =
      '; commentaire\n[HINT_0]\nSTART=0.1\nEND=0.3\nVALUE=0.9\n[DANGER_0]\nSTART=0.5\nEND=0.6\nLEFT=1\nRIGHT=0\n'
    local hd = hints.read(txt)
    t.near(speedHints.valueAt(hd, line, 0.2 * line.total), 0.9, 1e-9)
    local L = line.total
    local nd = assert(speedHints.paint(hd, line, 0.15 * L, 0.2 * L, 1.05, 0))
    t.eq(hints.write(hd), txt, 'original intact')
    local hs = hints.zonesOf(nd, 'HINT')
    t.eq(#hs, 3, 'zone coupée en deux + nouvelle')
    t.near(speedHints.valueAt(nd, line, 0.17 * L), 1.05, 1e-9)
    t.near(speedHints.valueAt(nd, line, 0.25 * L), 0.9, 1e-9)
    t.ok(hints.write(nd):find('; commentaire', 1, true), 'commentaire gardé')
    t.ok(hints.write(nd):find('[DANGER_0]', 1, true), 'autres sections gardées')
    -- Effacer (100 %).
    local cleared = assert(speedHints.paint(hd, line, 0, 0.5 * L, 1.0, 0))
    t.eq(#hints.zonesOf(cleared, 'HINT'), 0)
    -- Franchir le départ : deux zones.
    local wrap = assert(speedHints.paint(hints.read(nil), line, 0.95 * L, 0.05 * L, 0.95, 0))
    t.eq(#hints.zonesOf(wrap, 'HINT'), 2)
    t.eq(wrap.existed, false)
    -- Transition : valeurs moyennes de part et d'autre.
    local tr = assert(speedHints.paint(hints.read(nil), line, 0.5 * L, 0.6 * L, 0.9, 20))
    t.near(speedHints.valueAt(tr, line, 0.5 * L - 10), 0.95, 1e-9)
    -- Bornes et fichiers illisibles.
    local _, why = speedHints.paint(hd, line, 0, 10, 1.5, 0)
    t.eq(why, 'editor.paint.range')
    local bad = hints.read('[HINT_0]\nSTART=0.4\nEND=0.2\nVALUE=0.9\n')
    _, why = speedHints.paint(bad, line, 0, 10, 0.95, 0)
    t.eq(why, 'editor.paint.badHints')
    -- Zone neutralisée admise et gardée ; valeurs existantes non reformatées (0.80 reste 0.80).
    local neu = '[HINT_0]\nSTART=0.0\nEND=0.0\nVALUE=0.9\n[HINT_1]\nSTART=0.6\nEND=0.7\nVALUE=0.80\n'
    local nn = assert(speedHints.paint(hints.read(neu), line, 0.1 * L, 0.2 * L, 0.95, 0))
    t.eq(hints.write(nn):sub(1, #neu), neu, 'sections existantes intactes octet pour octet')
  end)
  test('stands : zone, vitesse visée, rampe de freinage, temps perdu, boxes', function()
    local fast = geometry.line(synth.doc(synth.stadium(300, 60, 2.5), { speed = 60 }), true)
    local pts = {}
    for k = 0, 104 do
      local u = k / 104
      pts[#pts + 1] = { x = 20 + 260 * u, z = -60 - 25 * math.sin(math.pi * u) }
    end
    local pitDoc = synth.doc(pts, { speed = 30 })
    local pit = geometry.line(pitDoc, false)
    local lim, known = pitOps.limit({})
    t.eq(lim, 80)
    t.eq(known, false)
    t.eq(select(1, pitOps.limit({ pitSpeedKmh = 60, pitSpeedKnown = true })), 60)
    for _, v in ipairs({ 0, -15, 0/0, math.huge }) do
      local fallback, measured = pitOps.limit({ pitSpeedKmh = v, pitSpeedKnown = true })
      t.eq(fallback, 80)
      t.ok(not measured)
    end
    for _, v in ipairs({ 2, 10, 30, 60, 80, 120 }) do
      local target, low, high = pitOps.targetRange(v)
      t.ok(low > 0 and low <= target and target <= high and high < v)
    end
    local def, lo, hi = pitOps.targetRange(80)
    t.eq(def, 78)
    t.eq(lo, 65)
    t.eq(hi,79,'marge de 1 km/h sous la limite')
    local z = assert(pitOps.zone(pit, fast, { sFrom = 100, sTo = 200 }))
    t.eq(z.estimated, false)
    local ze = pitOps.zone(pit, fast, nil)
    t.ok(ze and ze.estimated, 'zone estimée')
    local d = spline.clone(pitDoc)
    local n = pitOps.applySpeed(d, pit, z, 72, 60)
    t.ok(n > 0)
    local nl = geometry.line(d, false)
    t.near(nl:extraAt(150, F.speed), 20, 1e-4, '72 km/h dans la zone')
    -- Avant la rampe : intact ; vitesse d'origine (30 m/s) plus haute que la cible : plafonnée dans la rampe.
    t.near(nl:extraAt(30, F.speed), 30, 1e-4)
    local mid = nl:extraAt(70, F.speed)
    t.ok(mid < 30 and mid > 20, 'rampe')
    t.near(nl:extraAt(230, F.speed), 30, 1e-4, 'après la zone : intact')
    for i = 0, d.n - 1 do
      t.eq(d.extra[i].v[F.gas], pitDoc.extra[i].v[F.gas])
    end
    local lost = pitOps.timeLost(pit, fast)
    t.ok(lost and lost > 0, 'la voie coûte du temps')
    local boxes, gap =
      pitOps.boxes(pit, { { x = 100, y = 0, z = -80 }, { x = 120, y = 0, z = -82 }, { x = 900, y = 0, z = 0 } })
    t.eq(#boxes, 2, 'box lointain écarté')
    t.ok(gap and gap > 15 and gap < 25)
  end)

  test('réglages par tracé appliqués au document de travail', function()
    local doc = synth.doc(synth.stadium(300, 60, 2.5))
    local ws =
      workspace.new({ layout = {}, loaded = { fast = doc, hints = hints.read(nil), game = { pitSpeedKmh = 60 } } })
    local p = prefs.validate({
      schema = 1,
      whiteLines = { entry = { { x = 0, z = 0 }, { x = 1, z = 0 } } },
      pitLimiter = { sFrom = 1, sTo = 2 },
      ignored = { 'u1' },
      respectWhite = false,
    })
    workspace.applyPrefs(ws, p)
    t.eq(ws.game.whiteLines, nil, 'lignes blanches non respectées')
    t.eq(ws.game.pitLimiter.sTo, 2)
    t.eq(ws.game.pitSpeedKmh, 60)
    t.ok(ws.ignored.u1)
    workspace.ignore(ws, 'u2', true)
    t.ok(p.ignored.u2, 'ignorer est mémorisé')
    t.eq(ws.loaded.game.pitLimiter, nil, 'données du jeu intactes')
  end)
end
