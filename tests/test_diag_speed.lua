-- Contrôles de vitesse : D06 (accélération impossible), D07 (freinage trop tardif), D10 (marge en zone DRS),
-- D13 (vitesse dans les stands). Données synthétiques (vrais positifs, faux négatifs) puis fixtures réelles.
local t = require('tests/lib')
local synth = require('tests/synth')
local spline = require('src/core/spline_io')
local drsio = require('src/core/drs_io')
local diagnostics = require('src/core/diagnostics')
local speed = require('src/core/speed_model')
local d06 = require('src/core/diagnostics/d06')
local d07 = require('src/core/diagnostics/d07')
local d10 = require('src/core/diagnostics/d10')
local d13 = require('src/core/diagnostics/d13')

local F = spline.F
local STEP = 1.5 -- m, pas des lignes synthétiques
local ALL = { f1 = true, gt3 = true, touring = true }

-- Abscisses cumulées d'une liste de points ; total de la boucle.
local function cumS(pts)
  local s, acc = { 0 }, 0
  for i = 2, #pts do
    local a, b = pts[i - 1], pts[i]
    acc = acc + math.sqrt((b.x - a.x) ^ 2 + (b.z - a.z) ^ 2)
    s[i] = acc
  end
  local a, b = pts[#pts], pts[1]
  return s, acc + math.sqrt((b.x - a.x) ^ 2 + (b.z - a.z) ^ 2)
end

-- Vitesse par point : v² linéaire entre des nœuds { s, v } (accélération constante entre deux nœuds).
-- Un nœud à s = 'end' vaut la fin de la boucle.
local function withSpeeds(pts, knots)
  local s, total = cumS(pts)
  local ks = {}
  for i, k in ipairs(knots) do
    ks[i] = { k[1] == 'end' and total or k[1], k[2] }
  end
  for i, p in ipairs(pts) do
    local x = s[i]
    for k = 1, #ks - 1 do
      local a, b = ks[k], ks[k + 1]
      if x >= a[1] and x <= b[1] then
        local f = (b[1] > a[1]) and (x - a[1]) / (b[1] - a[1]) or 0
        p.speed = math.sqrt(a[2] ^ 2 + (b[2] ^ 2 - a[2] ^ 2) * f)
        break
      end
    end
  end
  return pts, s, total
end

local function stadium()
  return synth.stadium(600, 60, STEP)
end

-- Vitesse d'arrivée après une distance d à accélération constante a.
local function vAfter(v0, a, d)
  return math.sqrt(v0 * v0 + 2 * a * d)
end

local function ctxFor(bundle, cats, drs, game)
  return diagnostics.context(bundle, { drs = drs or {} }, { cats = cats, game = game })
end

local function check(mod, doc, cats, drs, game)
  local bundle = { fast = doc }
  return mod.check(bundle, ctxFor(bundle, cats, drs, game))
end

local function sameList(a, b, msg)
  t.eq(#a, #b, msg)
  for i = 1, #b do
    t.eq(a[i], b[i], msg)
  end
end

-- Textes : clés présentes en anglais et en français, paramètres du texte tous fournis.
local TEXTS = {}
for _, lang in ipairs({ 'en', 'fr' }) do
  TEXTS[lang] = {}
  for _, id in ipairs({ 'd06', 'd07', 'd10', 'd13' }) do
    for k, v in pairs(dofile(('src/i18n/%s/diag/%s.lua'):format(lang, id))) do
      TEXTS[lang][k] = v
    end
  end
end

local function placeholders(s)
  local out = {}
  for name, fmt in s:gmatch('{([%w_]+):?(%a*)}') do
    out[#out + 1] = name .. ':' .. fmt
  end
  table.sort(out)
  return table.concat(out, ',')
end

local function checkTexts(p)
  for _, msg in ipairs({ p.title, p.detail }) do
    t.ok(msg and msg.key, 'clé de texte')
    for _, lang in ipairs({ 'en', 'fr' }) do
      local s = TEXTS[lang][msg.key]
      t.ok(s, 'texte absent : ' .. lang .. ' ' .. msg.key)
      for name in s:gmatch('{([%w_]+)') do
        t.ok(msg.params and msg.params[name] ~= nil, 'paramètre absent : ' .. msg.key .. ' ' .. name)
      end
    end
  end
end

return function(test)
  ------------------------------------------------------------------------------------------------ D06
  test('D06 : accélération au-delà du tourisme seulement, filtre des catégories', function()
    local pts = withSpeeds(stadium(), {
      { 0, 20 },
      { 200, 20 },
      { 260, vAfter(20, 6, 60) },
      { 900, vAfter(20, 6, 60) },
      { 'end', 20 },
    })
    local doc = synth.doc(pts)
    local res = check(d06, doc, ALL)
    t.eq(#res, 1, 'un passage')
    local p = res[1]
    sameList(p.cats, { 'touring' }, 'catégories')
    t.near(p.metrics.accel, 6, 0.3, 'accélération')
    t.near(p.metrics.limit, speed.CATS.touring.aLong * 1.10, 1e-9, 'limite')
    t.eq(p.metrics.cat, 'touring')
    t.eq(p.severity, 'review')
    t.eq(p.fixId, 'F06')
    t.eq(p.safe, true)
    t.eq(p.file, 'fast_lane')
    t.ok(p.where.sFrom > 170 and p.where.sFrom < 215, 'début du passage ' .. p.where.sFrom)
    checkTexts(p)
    -- GT3 seul : 6 m/s² < 6,5 × 1,10.
    t.eq(#check(d06, doc, { gt3 = true }), 0, 'GT3 seul')
    t.eq(#check(d06, doc, {}), 0, 'aucune catégorie')
    local two = check(d06, doc, { gt3 = true, touring = true })
    t.eq(#two, 1)
    sameList(two[1].cats, { 'touring' })
  end)

  test('D06 : un seul problème pour plusieurs catégories', function()
    local doc = synth.doc(withSpeeds(stadium(), {
      { 0, 20 },
      { 200, 20 },
      { 230, vAfter(20, 30, 30) },
      { 400, vAfter(20, 30, 30) },
      { 'end', 20 },
    }))
    local res = check(d06, doc, ALL)
    t.eq(#res, 1, 'un passage')
    sameList(res[1].cats, { 'f1', 'gt3', 'touring' })
    t.ok(res[1].metrics.accel > 25, 'accélération ' .. res[1].metrics.accel)
    t.eq(res[1].metrics.cat, 'touring', 'catégorie la plus dépassée')
    t.ok(res[1].metrics.byCat.f1.limit > res[1].metrics.byCat.gt3.limit)
  end)

  test('D06 : vitesse réaliste → aucun problème (faux positifs)', function()
    local doc = synth.doc(withSpeeds(stadium(), {
      { 0, 20 },
      { 200, 20 },
      { 400, vAfter(20, 4, 200) },
      { 'end', 20 },
    }))
    t.eq(#check(d06, doc, ALL), 0)
    t.eq(#check(d07, doc, ALL), 0)
  end)

  test('D06/D07 : trous d’enregistrement ignorés, vraie marche gardée', function()
    local pts = withSpeeds(stadium(), { { 0, 40 }, { 'end', 40 } })
    -- Trou façon Silverstone : transition, zéros, transitions étalées sur deux points.
    local dip = { 30, 0, 0, 0, 0, 0, 11, 16 }
    for k, v in ipairs(dip) do
      pts[300 + k].speed = v
    end
    -- Chute isolée sans zéro (83 → 24 → 59 → 85 km/h).
    pts[600].speed, pts[601].speed = 6.7, 16.4
    local doc = synth.doc(pts)
    local bundle = { fast = doc }
    local ctx = ctxFor(bundle, ALL)
    local v, repaired = d06.cleanSpeeds(ctx.fast)
    t.ok(v ~= nil)
    t.ok(repaired >= #dip + 1, 'points réparés : ' .. repaired)
    for i = 0, doc.n - 1 do
      t.near(v[i], 40, 1e-3, 'vitesse nettoyée ' .. i)
    end
    t.eq(#d06.check(bundle, ctx), 0, 'D06')
    t.eq(#d07.check(bundle, ctx), 0, 'D07')
    -- Trou dont la sortie s'étale sur deux points sans rupture (Silverstone, 59 → 17 → 0 → 41 → 59 km/h) :
    -- seuls les points de bord le délimitent.
    local slow = withSpeeds(stadium(), { { 0, 16.4 }, { 'end', 16.4 } })
    slow[400].speed, slow[401].speed, slow[402].speed = 4.7, 0, 11.4
    local sb = { fast = synth.doc(slow) }
    local sctx = ctxFor(sb, ALL)
    local sv, sr = d06.cleanSpeeds(sctx.fast)
    t.eq(sr, 3, 'points de bord réparés')
    t.near(sv[401], 16.4, 1e-3)
    t.eq(#d06.check(sb, sctx), 0, 'D06 trou étalé')
    t.eq(#d07.check(sb, sctx), 0, 'D07 trou étalé')
    -- Marche réelle (20 → 40 m/s d'un point à l'autre, sans retour) : gardée et signalée.
    local step = withSpeeds(stadium(), { { 0, 20 }, { 300, 20 }, { 301.5, 40 }, { 700, 40 }, { 'end', 20 } })
    local res = check(d06, synth.doc(step), ALL)
    t.eq(#res, 1, 'marche signalée')
    sameList(res[1].cats, { 'f1', 'gt3', 'touring' })
  end)

  test('D06 : passage à travers le point 0 de la boucle', function()
    local pts = withSpeeds(stadium(), {
      { 0, 20 },
      { 200, 20 },
      { 230, vAfter(20, 30, 30) },
      { 400, vAfter(20, 30, 30) },
      { 'end', 20 },
    })
    -- Rotation : le nouveau point 0 tombe au milieu de l'accélération.
    local k = math.floor(215 / STEP)
    local rot = {}
    for i = 1, #pts do
      rot[i] = pts[(i + k - 1) % #pts + 1]
    end
    local res = check(d06, synth.doc(rot), ALL)
    t.eq(#res, 1, 'un seul passage')
    t.ok(res[1].where.sFrom > res[1].where.sTo, 'passage qui traverse le point 0')
  end)

  test('D06/D07 : sans vitesse, sans ligne', function()
    local doc = synth.doc(stadium(), { speed = 0 })
    local r, why = check(d06, doc, ALL)
    t.eq(r, nil)
    t.eq(why.key, 'diag.D06.noSpeed')
    r, why = check(d07, doc, ALL)
    t.eq(r, nil)
    t.eq(why.key, 'diag.D07.noSpeed')
    local bundle = {}
    local ctx = ctxFor(bundle, ALL)
    for _, mod in ipairs({ d06, d07, d10 }) do
      r, why = mod.check(bundle, ctx)
      t.eq(r, nil)
      t.eq(why.key, 'diag.common.noFast')
    end
    r, why = d13.check(bundle, ctx)
    t.eq(r, nil)
    t.eq(why.key, 'diag.common.noPit')
  end)

  ------------------------------------------------------------------------------------------------ D07
  local function brakingDoc(decel)
    local vTop, vLow = 60, 30
    local d = (vTop * vTop - vLow * vLow) / (2 * decel)
    return synth.doc(withSpeeds(stadium(), {
      { 0, vLow },
      { 675, vTop },
      { 800, vTop },
      { 800 + d, vLow },
      { 'end', vLow },
    }))
  end

  test('D07 : freinage à 18 m/s² (GT3 et tourisme), valeurs cohérentes', function()
    local doc = brakingDoc(18)
    local res = check(d07, doc, ALL)
    t.eq(#res, 1, 'un passage')
    local p = res[1]
    sameList(p.cats, { 'gt3', 'touring' })
    t.near(p.metrics.byCat.gt3.decel, 18, 0.3, 'décélération GT3')
    local m = p.metrics
    t.near(m.decel, (m.vFrom * m.vFrom - m.vTo * m.vTo) / (2 * m.distance), 1e-9, 'decel = (vFrom² − vTo²) / 2d')
    t.ok(m.distance >= d07.WINDOW_M and m.distance < d07.WINDOW_M + 2 * STEP, 'fenêtre ' .. m.distance)
    t.eq(m.drs, false)
    t.eq(p.severity, 'grave')
    t.eq(p.fixId, 'F07')
    t.eq(p.safe, true)
    t.eq(p.detail.key, 'diag.D07.detail')
    t.ok(p.where.sFrom > 770 and p.where.sFrom < 810, 'début ' .. p.where.sFrom)
    checkTexts(p)
    t.eq(#check(d07, doc, { f1 = true }), 0, 'F1 seule')
    local gt3 = check(d07, doc, { gt3 = true })
    t.eq(#gt3, 1)
    sameList(gt3[1].cats, { 'gt3' })
  end)

  test('D07 : freinage à 10 m/s² → aucun problème', function()
    t.eq(#check(d07, brakingDoc(10), ALL), 0)
  end)

  test('D07 : DRS en amont (F1) relève la vitesse d’arrivée', function()
    -- Freinage à 46 m/s² de 80 à 40 m/s : sous 45 × 1,05 = 47,25 sans DRS, au-dessus avec +12 km/h.
    local d = (80 * 80 - 40 * 40) / (2 * 46)
    local pts, _, total = withSpeeds(stadium(), {
      { 0, 40 },
      { 480, 80 },
      { 700, 80 },
      { 700 + d, 40 },
      { 'end', 40 },
    })
    local doc = synth.doc(pts)
    t.eq(#check(d07, doc, { f1 = true }), 0, 'sans DRS')
    local near = { { index = 0, start = 450 / total, finish = 650 / total } }
    local res = check(d07, doc, { f1 = true }, near)
    t.eq(#res, 1, 'avec DRS 50 m en amont')
    local m = res[1].metrics
    sameList(res[1].cats, { 'f1' })
    t.eq(m.drs, true)
    t.eq(res[1].detail.key, 'diag.D07.detailDrs')
    t.ok(m.decel > 47.25, 'décélération ' .. m.decel)
    t.ok(m.vFrom > 80 + 12 / 3.6 - 1 and m.vFrom < 80 + 12 / 3.6 + 0.1, 'vitesse d’arrivée ' .. m.vFrom)
    t.near(m.decel, (m.vFrom * m.vFrom - m.vTo * m.vTo) / (2 * m.distance), 1e-9)
    checkTexts(res[1])
    -- Zone qui finit 620 m avant le freinage : sans effet.
    local far = { { index = 0, start = 0, finish = 80 / total } }
    t.eq(#check(d07, doc, { f1 = true }, far), 0, 'DRS lointain')
    -- Zone qui traverse le point 0 et finit juste avant le freinage.
    local wrap = { { index = 0, start = 0.95, finish = 680 / total } }
    t.eq(#check(d07, doc, { f1 = true }, wrap), 1, 'zone bouclée')
    -- Le DRS ne concerne que la F1 : la GT3 voit le même freinage, sans bonus.
    local g = check(d07, doc, { gt3 = true }, near)
    t.eq(#g, 1)
    sameList(g[1].cats, { 'gt3' })
    t.eq(g[1].metrics.drs, false)
    t.near(g[1].metrics.decel, 46, 0.5)
  end)

  ------------------------------------------------------------------------------------------------ D10
  -- Ligne avec bords : 5 m partout, `side` m entre sA et sB (abscisses, boucle possible si sA > sB).
  local function sidesDoc(side, sA, sB, which)
    local pts = stadium()
    local s, total = cumS(pts)
    local doc = synth.doc(pts)
    for i = 0, doc.n - 1 do
      local x = s[i + 1]
      local inside = (sA <= sB) and (x >= sA and x <= sB) or (sA > sB and (x >= sA or x <= sB))
      if inside then
        if which ~= 'right' then
          doc.extra[i].v[F.sideLeft] = side
        end
        if which ~= 'left' then
          doc.extra[i].v[F.sideRight] = side
        end
      end
    end
    return doc, total
  end

  test('D10 : marge < 1 m sur 2/3 de la zone → problème F1, jamais sûr', function()
    local doc, total = sidesDoc(0.5, 100, 300, 'right')
    local zones = { { index = 0, start = 100 / total, finish = 400 / total } }
    local res = check(d10, doc, ALL, zones)
    t.eq(#res, 1)
    local p = res[1]
    sameList(p.cats, { 'f1' })
    t.eq(p.safe, false)
    t.eq(p.severity, 'review')
    t.eq(p.fixId, 'F10')
    t.near(p.metrics.share, 2 / 3, 0.02, 'part')
    t.near(p.metrics.zoneLen, 300, 0.01)
    t.near(p.metrics.minRight, 0.5, 1e-6)
    t.near(p.metrics.minLeft, 5, 1e-6)
    t.near(p.where.sFrom, 100, 0.01)
    t.near(p.where.sTo, 400, 0.01)
    t.eq(p.title.params.zone, 1)
    checkTexts(p)
    -- Le moteur cache D10 si la F1 n'est pas cochée ; le contrôle ne l'évalue même pas.
    t.eq(#check(d10, doc, { gt3 = true }, zones), 0, 'F1 non cochée')
    t.eq(#check(d10, doc, ALL, {}), 0, 'sans zone DRS')
  end)

  test('D10 : marge < 1 m sur 1/3 de la zone → rien ; zone bouclée ; zone minuscule', function()
    local doc, total = sidesDoc(0.5, 100, 200, 'left')
    t.eq(#check(d10, doc, ALL, { { index = 0, start = 100 / total, finish = 400 / total } }), 0)
    -- Zone 0,9 → 0,1 du tour, bords serrés de 0,85 à 0,08 : 90 % de la zone.
    local w = sidesDoc(0.5, 0.85 * total, 0.08 * total)
    local res = check(d10, w, ALL, { { index = 1, start = 0.9, finish = 0.1 } })
    t.eq(#res, 1, 'zone bouclée')
    t.near(res[1].metrics.share, 0.9, 0.02)
    t.near(res[1].metrics.zoneLen, 0.2 * total, 0.01)
    t.ok(res[1].where.sFrom > res[1].where.sTo, 'abscisses bouclées')
    t.eq(res[1].title.params.zone, 2)
    -- Zone de 0,1 % du tour (fichier de remplissage, Laguna Seca) : ignorée.
    local all = sidesDoc(0.5, 0, total)
    t.eq(#check(d10, all, ALL, { { index = 0, start = 0, finish = 0.001 } }), 0, 'zone minuscule')
  end)

  test('D10 : ligne sans bords → non évalué', function()
    local doc, total = sidesDoc(0, 0, 1e9)
    local r, why = check(d10, doc, ALL, { { index = 0, start = 0.1, finish = 200 / total } })
    t.eq(r, nil)
    t.eq(why.key, 'diag.common.noEdges')
  end)

  ------------------------------------------------------------------------------------------------ D13
  -- Voie des stands droite le long de x (z = zOff(x)), vitesse donnée par speedAt(x).
  local function pitDoc(speedAt, zOff, x0, x1)
    local pts = {}
    for x = x0 or 0, x1 or 600, STEP do
      pts[#pts + 1] = { x = x, z = zOff and zOff(x) or 0, speed = speedAt(x) }
    end
    return synth.doc(pts)
  end

  local function checkPit(pit, fast, game)
    local bundle = { fast = fast, pit = pit }
    return d13.check(bundle, ctxFor(bundle, ALL, {}, game))
  end

  test('D13 : zone fournie, marge de 1 km/h, limite connue ou non', function()
    local pit = pitDoc(function(x)
      return (x >= 200 and x <= 300) and 25 or 15
    end)
    local zone = { sFrom = 100, sTo = 500 }
    local res = checkPit(pit, nil, { pitLimiter = zone })
    t.eq(#res, 1)
    local p = res[1]
    t.near(p.metrics.vMax, 25, 1e-4)
    t.near(p.metrics.limit, 80 / 3.6, 1e-9)
    t.eq(p.metrics.zoneEstimated, false)
    t.eq(p.metrics.limitKnown, false)
    t.eq(p.detail.key, 'diag.D13.detailLimit')
    t.eq(p.severity,'review')
    t.eq(p.fixId, 'F13')
    t.eq(p.safe,false,'limite inconnue')
    t.eq(p.file, 'pit_lane')
    t.eq(p.where.line, 'pit')
    t.ok(p.where.sFrom >= 199 and p.where.sTo <= 301, 'étendue')
    t.eq(p.cats, nil)
    checkTexts(p)
    res = checkPit(pit, nil, { pitLimiter = zone, pitSpeedKmh = 80, pitSpeedKnown = true })
    t.eq(res[1].detail.key, 'diag.D13.detail')
    t.eq(res[1].severity,'grave')
    t.eq(res[1].safe,true)
    -- Hors de la zone : rien.
    t.eq(#checkPit(pit, nil, { pitLimiter = { sFrom = 320, sTo = 600 } }), 0, 'hors zone')
    -- Marge : 79,2 km/h signalé, 78,8 km/h non.
    local function flat(v)
      return pitDoc(function()
        return v
      end)
    end
    t.eq(#checkPit(flat(22.0), nil, { pitLimiter = zone }), 1, '79,2 km/h')
    t.eq(#checkPit(flat(21.9), nil, { pitLimiter = zone }), 0, '78,8 km/h')
    -- Limite de 60 km/h fixée par le serveur.
    t.eq(#checkPit(flat(20), nil, { pitLimiter = zone, pitSpeedKmh = 60, pitSpeedKnown = true }), 1, '72 km/h')
    t.eq(#checkPit(flat(20), nil, { pitLimiter = zone }), 0, '72 km/h sous 80')
  end)

  test('D13 : zone estimée (voie écartée de plus de 12 m)', function()
    -- Piste : ligne droite basse du stade en z = −60, x de 0 à 600. Stands : de x = 50 à 550, écartés de 20 m
    -- entre x = 150 et 450 (raccords de 50 m).
    local fast = synth.doc(stadium())
    local function off(x)
      if x < 100 or x > 500 then
        return -60
      elseif x < 150 then
        return -60 - 20 * (x - 100) / 50
      elseif x > 450 then
        return -60 - 20 * (500 - x) / 50
      end
      return -80
    end
    local pit = pitDoc(function(x)
      return (x >= 200 and x <= 300) and 25 or 15
    end, off, 50, 550)
    local res = checkPit(pit, fast, {})
    t.eq(#res, 1)
    local m = res[1].metrics
    t.eq(m.zoneEstimated, true)
    t.eq(res[1].detail.key, 'diag.D13.detailZoneLimit')
    -- Zone estimée : à revoir, correction non sûre (elle peut englober l'entrée ou la sortie).
    t.eq(res[1].severity, 'review')
    t.eq(res[1].safe, false)
    -- Écart > 12 m à partir de x ≈ 130 (s ≈ 80 m sur la voie) et jusqu'à x ≈ 470.
    t.ok(m.zoneFrom > 70 and m.zoneFrom < 100, 'début de zone ' .. m.zoneFrom)
    t.ok(m.zoneTo > 400 and m.zoneTo < 440, 'fin de zone ' .. m.zoneTo)
    checkTexts(res[1])
    t.eq(
      checkPit(pit, fast, { pitSpeedKnown = true, pitSpeedKmh = 80 })[1].detail.key,
      'diag.D13.detailZone',
      'limite connue'
    )
    -- Vitesse élevée dans le raccord (écart < 12 m) : hors de la zone estimée.
    local entry = pitDoc(function(x)
      return (x >= 60 and x <= 110) and 25 or 15
    end, off, 50, 550)
    t.eq(#checkPit(entry, fast, {}), 0, 'raccord')
    -- Voie à 8 m seulement : pas de zone, non évalué.
    local close = pitDoc(function()
      return 25
    end, function()
      return -68
    end, 50, 550)
    local r, why = checkPit(close, fast, {})
    t.eq(r, nil)
    t.eq(why.key, 'diag.D13.noZone')
    -- Sans fast_lane ni zone fournie : non évalué.
    r, why = checkPit(pit, nil, {})
    t.eq(r, nil)
    t.eq(why.key, 'diag.common.noFast')
    -- Sans vitesse.
    r, why = checkPit(
      pitDoc(function()
        return 0
      end),
      nil,
      { pitLimiter = { sFrom = 100, sTo = 500 } }
    )
    t.eq(r, nil)
    t.eq(why.key, 'diag.D13.noSpeed')
  end)

  ------------------------------------------------------------------------------------------------ Moteur, textes
  test('moteur : les quatre contrôles passent par diagnostics.run', function()
    local fast = brakingDoc(18)
    local pit = pitDoc(function()
      return 25
    end)
    local bundle = { fast = fast, pit = pit }
    local ctx = diagnostics.context(
      bundle,
      { drs = {} },
      { cats = { gt3 = true }, game = { pitLimiter = { sFrom = 0, sTo = 600 } } }
    )
    local r = diagnostics.run(bundle, ctx, nil, { 'D06', 'D07', 'D10', 'D13' })
    t.eq(#r.skipped, 0, 'aucun contrôle non évalué')
    local ids = {}
    for _, p in ipairs(r.problems) do
      ids[p.id] = (ids[p.id] or 0) + 1
      t.ok(p.uid:find(p.id, 1, true) == 1, 'uid')
    end
    t.eq(ids.D07, 1)
    t.eq(ids.D13, 1)
    t.eq(ids.D06, nil)
    -- Un problème des seules catégories non cochées est caché par le moteur.
    ctx.cats = { f1 = true }
    r = diagnostics.run(bundle, ctx, nil, { 'D07' })
    t.eq(#r.problems, 0)
  end)

  test('textes : mêmes clés et mêmes paramètres en anglais et en français', function()
    for k, en in pairs(TEXTS.en) do
      local fr = TEXTS.fr[k]
      t.ok(fr, 'clé absente en français : ' .. k)
      t.eq(placeholders(fr), placeholders(en), 'paramètres de ' .. k)
      t.ok(not fr:find("'", 1, true), 'apostrophe droite : ' .. k)
    end
    for k in pairs(TEXTS.fr) do
      t.ok(TEXTS.en[k], 'clé absente en anglais : ' .. k)
    end
    local used = {
      'diag.D06.title',
      'diag.D06.detail',
      'diag.D06.noSpeed',
      'diag.D07.title',
      'diag.D07.detail',
      'diag.D07.detailDrs',
      'diag.D07.noSpeed',
      'diag.D10.title',
      'diag.D10.detail',
      'diag.D13.title',
      'diag.D13.detail',
      'diag.D13.detailZone',
      'diag.D13.detailLimit',
      'diag.D13.detailZoneLimit',
      'diag.D13.noZone',
      'diag.D13.noSpeed',
    }
    for _, k in ipairs(used) do
      t.ok(TEXTS.en[k], 'texte absent : ' .. k)
    end
  end)

  ------------------------------------------------------------------------------------------------ Fixtures
  test('fixtures réelles : passage sans erreur, chiffres attendus, Nordschleife', function()
    local function tryRead(p)
      local ok, b = pcall(t.readFile, p)
      return ok and b or nil
    end
    local counts = {}
    local seen = 0
    for _, rel in ipairs(t.fixtures()) do
      local dir = rel:match('^(.*)/ai/fast_lane%.ai$')
      if dir then
        local base = 'tests/fixtures/' .. dir
        local fb, pb = tryRead(base .. '/ai/fast_lane.ai'), tryRead(base .. '/ai/pit_lane.ai')
        local fast = fb and spline.read(fb) or nil
        local pit = pb and spline.read(pb) or nil
        local bundle = { fast = fast, pit = pit }
        local ctx = ctxFor(bundle, ALL, drsio.read(tryRead(base .. '/data/drs_zones.ini')))
        local c0 = os.clock()
        local r = diagnostics.run(bundle, ctx, nil, { 'D06', 'D07', 'D10', 'D13' })
        local dt = os.clock() - c0
        if dir:find('ks_nordschleife', 1, true) then
          t.ok(dt < 2, ('Nordschleife : %.3f s'):format(dt))
        end
        for _, s in ipairs(r.skipped) do
          t.ok(s.reason.key ~= 'diag.common.error', dir .. ' ' .. s.id .. ' : ' .. tostring(s.reason.params))
        end
        local c = {}
        for _, p in ipairs(r.problems) do
          checkTexts(p)
          c[p.id] = (c[p.id] or 0) + 1
          for _, cat in ipairs(p.cats or {}) do
            c[p.id .. '.' .. cat] = (c[p.id .. '.' .. cat] or 0) + 1
          end
          if p.id == 'D07' then
            local m = p.metrics
            t.near(m.decel, (m.vFrom * m.vFrom - m.vTo * m.vTo) / (2 * m.distance), 1e-9)
          elseif p.id == 'D10' then
            t.eq(p.safe, false)
          end
        end
        counts[dir] = c
        seen = seen + 1
      end
    end
    t.ok(seen >= 9, 'fixtures parcourues')
    -- Silverstone GP : 139 vitesses nulles (trous d'enregistrement) ne produisent aucun D06.
    t.eq(counts['ks_silverstone/gp'].D06, nil, 'Silverstone : trous ignorés')
    -- Vallelunga extended : saut de vitesse au point 0 (≈ 19 m/s²), un seul passage, toutes catégories.
    t.eq(counts['ks_vallelunga/extended_circuit'].D06, 1)
    t.eq(counts['ks_vallelunga/extended_circuit']['D06.f1'], 1)
    -- Brands Hatch GP : freinages à 16–18,5 m/s², au-delà de la GT3 (15,75).
    t.ok((counts['ks_brands_hatch/gp']['D07.gt3'] or 0) >= 1, 'Brands Hatch GP : D07 GT3')
    t.eq(counts['ks_brands_hatch/gp']['D07.f1'], nil)
    -- Aucune ligne Kunos ne manque de marge en zone DRS.
    for dir, c in pairs(counts) do
      t.eq(c.D10, nil, 'D10 ' .. dir)
    end
  end)
end
