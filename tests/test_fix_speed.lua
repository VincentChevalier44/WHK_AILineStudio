-- Corrections F06 (vitesses réalistes), F07 (avancer le freinage), F10 (ouvrir les marges), F12 (réparer les
-- consignes), F13 (vitesse stands). Pour chacune : entrée intacte, problème résolu (contrôle relancé), reste intact,
-- annulation exacte, passage à travers la ligne de départ, aucun nouveau problème. Puis fixtures réelles.
local ffi = require('ffi')
local t = require('tests/lib')
local synth = require('tests/synth')
local spline = require('src/core/spline_io')
local geometry = require('src/core/geometry')
local drsio = require('src/core/drs_io')
local hints = require('src/core/hints_io')
local diagnostics = require('src/core/diagnostics')
local commands = require('src/core/commands')
local speed = require('src/core/speed_model')
local d06 = require('src/core/diagnostics/d06')
local d07 = require('src/core/diagnostics/d07')
local d10 = require('src/core/diagnostics/d10')
local d12 = require('src/core/diagnostics/d12')
local d13 = require('src/core/diagnostics/d13')
local fixes = require('src/core/fixes/init')
local f06 = require('src/core/fixes/f06')
local f07 = require('src/core/fixes/f07')
local f10 = require('src/core/fixes/f10')
local f12 = require('src/core/fixes/f12')
local f13 = require('src/core/fixes/f13')

local F = spline.F
local STEP = 1.5 -- m, pas des lignes synthétiques
local ALL = { f1 = true, gt3 = true, touring = true }

------------------------------------------------------------------------------------------------ Outils
local function stadium()
  return synth.stadium(600, 60, STEP)
end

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

-- Vitesse par point : v² linéaire entre des nœuds { s, v } ; 'end' = fin de la boucle. Pédales : gas 1 / brake 0
-- quand la vitesse monte ou reste, gas 0 / brake 1 quand elle baisse, rampe de deux points au début d'un freinage
-- (comme sur les fixtures : gas 0,7 / brake 0,15 puis gas 0,2 / brake 0,9).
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
        p.gas, p.brake = 1, 0
        if b[2] < a[2] then
          p.gas, p.brake = 0, 1
        end
        break
      end
    end
  end
  for i = 3, #pts do
    if pts[i].brake == 1 and pts[i - 1].brake == 0 then
      pts[i - 2].gas, pts[i - 2].brake = 0.7, 0.15
      pts[i - 1].gas, pts[i - 1].brake = 0.2, 0.9
    end
  end
  return pts, s, total
end

-- Document à partir de points (vitesse, pédales et marges par point).
local function docOf(pts, o)
  local doc = synth.doc(pts, o)
  for i, p in ipairs(pts) do
    local ev = doc.extra[i - 1].v
    ev[F.gas], ev[F.brake] = p.gas or 1, p.brake or 0
  end
  return doc
end

-- Rotation : le point k (1-based) devient le point 0.
local function rotate(pts, k)
  local out = {}
  for i = 1, #pts do
    out[i] = pts[(i + k - 2) % #pts + 1]
  end
  return out
end

local function vAfter(v0, a, d)
  return math.sqrt(v0 * v0 + 2 * a * d)
end

local function ctxFor(bundle, cats, drs, game, origin, edges)
  return diagnostics.context(bundle, { drs = drs or {} }, { cats = cats, game = game, origin = origin, edges = edges })
end

-- Octets de chaque partie d'un bundle.
local function bytesOf(b)
  return {
    fast = b.fast and assert(spline.write(b.fast)) or nil,
    pit = b.pit and assert(spline.write(b.pit)) or nil,
    hints = b.hints and hints.write(b.hints) or nil,
  }
end

local function sameBytes(a, b, msg)
  for _, k in ipairs({ 'fast', 'pit', 'hints' }) do
    t.ok(
      a[k] == b[k],
      (msg or '') .. ' : ' .. k .. ' différent (octet ' .. tostring(t.firstDiff(a[k] or '', b[k] or ''))
    )
  end
end

-- Octets d'un point (bloc points et bloc extra).
local function pointBytes(doc, i)
  return ffi.string(ffi.cast('const char*', doc.points) + i * spline.POINT_SIZE, spline.POINT_SIZE),
    ffi.string(ffi.cast('const char*', doc.extra) + i * spline.EXTRA_SIZE, spline.EXTRA_SIZE)
end

-- Hors des indices de la fenêtre [sFrom, sTo] (sens de marche), points et données identiques octet pour octet ;
-- dans la fenêtre, les points (géométrie) aussi.
local function sameOutside(a, b, line, sFrom, sTo, msg)
  local inside = {}
  for _, i in ipairs(line:indicesBetween(sFrom, sTo)) do
    inside[i] = true
  end
  for i = 0, a.n - 1 do
    local pa, ea = pointBytes(a, i)
    local pb, eb = pointBytes(b, i)
    t.ok(pa == pb, (msg or '') .. ' : point déplacé ' .. i)
    if not inside[i] then
      t.ok(ea == eb, (msg or '') .. ' : données modifiées hors fenêtre ' .. i)
    end
  end
end

-- Annulation : push puis undo redonne exactement les octets d'entrée ; redo redonne le résultat.
local function checkUndo(before, after)
  local stack = commands.stack()
  local cur, changed = stack:push({ key = 'fix' }, before, after)
  t.ok(changed, 'commande enregistrée')
  local back = stack:undo(cur)
  sameBytes(bytesOf(back), bytesOf(before), 'annulation')
  local again = stack:redo(back)
  sameBytes(bytesOf(again), bytesOf(after), 'rétablissement')
end

-- Applique une correction, vérifie l'entrée intacte et la forme du diff.
local function applyFix(mod, bundle, p, ctx, intensity)
  local b0 = bytesOf(bundle)
  local nb, diff = mod.apply(bundle, p, ctx, intensity or 1)
  sameBytes(bytesOf(bundle), b0, 'entrée modifiée')
  if nb then
    t.eq(diff.geometryChanged, false, 'géométrie')
    t.eq(diff.pointCountChanged, false, 'nombre de points')
    t.ok(type(diff.files) == 'table' and #diff.files >= 1, 'fichiers')
    t.ok(type(diff.sFrom) == 'number' and type(diff.sTo) == 'number', 'fenêtre')
    for _, k in ipairs({ 'fast', 'pit', 'hints' }) do
      local touched = false
      for _, f in ipairs(diff.files) do
        touched = touched or (k == 'fast' and f == 'fast_lane') or (k == 'pit' and f == 'pit_lane')
        touched = touched or (k == 'hints' and f == 'ai_hints')
      end
      if not touched then
        t.ok(nb[k] == bundle[k], 'partie non modifiée partagée : ' .. k)
      end
    end
  end
  return nb, diff
end

-- D12 sur des consignes : aucune faute, aucun chevauchement.
local function hintsClean(hd, line)
  local res = d12.check({ hints = hd }, { fast = line })
  for _, p in ipairs(res) do
    t.ok(false, 'D12 : ' .. p.detail.key .. ' ' .. tostring(p.metrics.section))
  end
end

-- Consignes HINT actives, triées par START.
local function hintList(hd)
  local out = {}
  for _, z in ipairs(hints.zonesOf(hd, 'HINT')) do
    if not (z.start == 0 and z.finish == 0) then
      out[#out + 1] = z
    end
  end
  table.sort(out, function(a, b)
    return a.start < b.start
  end)
  return out
end

-- Textes des corrections (mêmes clés, mêmes paramètres, apostrophes typographiques).
local TEXTS = {}
for _, lang in ipairs({ 'en', 'fr' }) do
  TEXTS[lang] = {}
  for _, id in ipairs({ 'f06', 'f07', 'f10', 'f12', 'f13' }) do
    for k, v in pairs(dofile(('src/i18n/%s/fix/%s.lua'):format(lang, id))) do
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

local function refused(nb, why, key)
  t.eq(nb, nil, 'refus attendu')
  t.eq(why.key, key)
  t.ok(TEXTS.en[key] and TEXTS.fr[key], 'texte du refus : ' .. key)
end

------------------------------------------------------------------------------------------------ Scénarios
local function accelPts()
  return withSpeeds(stadium(), {
    { 0, 20 },
    { 200, 20 },
    { 260, vAfter(20, 6, 60) },
    { 900, vAfter(20, 6, 60) },
    { 'end', 20 },
  })
end

local function brakingPts(decel)
  local vTop, vLow = 60, 30
  local d = (vTop * vTop - vLow * vLow) / (2 * decel)
  return withSpeeds(stadium(), {
    { 0, vLow },
    { 675, vTop },
    { 800, vTop },
    { 800 + d, vLow },
    { 'end', vLow },
  })
end

local function only(list, id)
  t.eq(#list, 1, 'un problème ' .. id)
  list[1].id = list[1].id or id
  return list[1]
end

-- Problèmes d'un contrôle qui recouvrent un passage (abscisses, boucle gérée).
local function overlapping(line, list, sFrom, sTo)
  local out = {}
  local function within(s, a, b)
    return line:forward(a, s) <= line:forward(a, b)
  end
  for _, q in ipairs(list) do
    if
      within(q.where.sFrom, sFrom, sTo)
      or within(q.where.sTo, sFrom, sTo)
      or within(sFrom, q.where.sFrom, q.where.sTo)
    then
      out[#out + 1] = q
    end
  end
  return out
end

return function(test)
  ------------------------------------------------------------------------------------------------ F06
  local function checkF06Value(p, ctx, diff, nb)
    local line = ctx.fast
    local v = d06.cleanSpeeds(line)
    local cats = f06.categories(p)
    local aLong, dMax = math.huge, math.huge
    for _, c in ipairs(cats) do
      aLong = math.min(aLong, speed.params(c).aLong)
      dMax = math.min(dMax, speed.params(c).dMax)
    end
    local idx = f06.span(line, p.where.sFrom, p.where.sTo, f06.EXTEND_M)
    local vt = f06.target(line, idx, v, aLong, dMax)
    local changed=0
    for k,i in ipairs(idx) do
      local after=nb.fast.extra[i].v[F.speed]
      if vt[k]<v[i]*(1-f06.REDUCE_RATIO_EPS) then
        t.ok(after<=vt[k]+0.00001,'dépassement du profil corrigé')
        changed=changed+1
      end
    end
    t.ok(changed>0)
    t.eq(diff.files[1],'fast_lane')
    sameOutside(line.doc,nb.fast,line,diff.sFrom,diff.sTo,'F06')
    for i=0,line.n-1 do
      local v0,v1=line.doc.extra[i].v,nb.fast.extra[i].v
      t.ok(v1[F.speed]>0 and v1[F.speed]<=v0[F.speed])
      for _,f in pairs(F) do
        if f~=F.speed then t.eq(v1[f],v0[f]) end
      end
    end
  end

  test('F06 : profil de vitesse directement dans la ligne, consignes intactes',function()
    local doc=docOf(accelPts())
    local bundle={fast=doc,hints=hints.read('[HINT_0]\nSTART=0.1\nEND=0.3\nVALUE=0.80\n')}
    local ctx=ctxFor(bundle,ALL)
    local p=only(d06.check(bundle,ctx),'D06')
    local nb,diff=applyFix(f06,bundle,p,ctx)
    t.eq(nb.hints,bundle.hints)
    checkF06Value(p,ctx,diff,nb)
    t.eq(#d06.check(nb,ctxFor(nb,ALL)),0)
    checkUndo(bundle,nb)
    local half=applyFix(f06,bundle,p,ctx,0.5)
    local changed=false
    for i=0,doc.n-1 do
      local h=half.fast.extra[i].v[F.speed]
      local full=nb.fast.extra[i].v[F.speed]
      t.ok(h>=full-1e-5 and h<=doc.extra[i].v[F.speed])
      if h>full then changed=true end
    end
    t.ok(changed)
    refused(nil,select(2,f06.apply(bundle,p,ctx,0)),'fix.F06.nothing')
  end)

  test('F06 : lot, chevauchement, vitesse extrême et entrée absente',function()
    local wild=docOf(withSpeeds(stadium(),{
      {0,15},{200,15},{260,vAfter(15,30,60)},{900,vAfter(15,30,60)},{'end',15},
    }))
    local wb={fast=wild,hints=hints.read('')}
    local wctx=ctxFor(wb,{touring=true})
    local wp=only(d06.check(wb,wctx),'D06')
    local nw,wd=applyFix(f06,wb,wp,wctx)
    checkF06Value(wp,wctx,wd,nw)
    local again,_,done=f06.batch(wb,{wp,wp},wctx,1)
    t.eq(#done,1)
    sameBytes(bytesOf(nw),bytesOf(again))
    local r0,w0=f06.apply({},wp,ctxFor({},ALL),1)
    refused(r0,w0,'fix.F06.noFast')
  end)

  test('F06 : correction à travers la ligne de départ',function()
    local pts = accelPts()
    local rot = rotate(pts, math.floor(215 / STEP))
    local doc = docOf(rot)
    local bundle = { fast = doc, hints = hints.read('[MAXSPEED_0]\nSTART=0.5\nEND=0.6\nVALUE=250\n') }
    local ctx = ctxFor(bundle, ALL)
    local p = only(d06.check(bundle, ctx), 'D06')
    t.ok(p.where.sFrom > p.where.sTo, 'passage qui traverse le point 0')
    local nb, diff = applyFix(f06, bundle, p, ctx)
    t.ok(diff.sFrom > diff.sTo, 'zone qui traverse le point 0')
    t.eq(nb.hints,bundle.hints)
    checkF06Value(p,ctx,diff,nb)
    t.eq(#d06.check(nb,ctxFor(nb,ALL)),0)
    checkUndo(bundle, nb)
  end)

  ------------------------------------------------------------------------------------------------ F07
  -- Relance D07 : plus rien sur le passage ; aucun D06 ni D07 nouveau.
  local function checkF07Resolved(bundle, nb, p, cats, drs)
    local ctx2 = ctxFor(nb, cats, drs, nil, { fast = bundle.fast })
    local before = {}
    for _, q in ipairs(diagnostics.run(bundle, ctxFor(bundle, cats, drs), nil, { 'D06', 'D07' }).problems) do
      before[q.uid] = true
    end
    local r2 = diagnostics.run(nb, ctx2, nil, { 'D06', 'D07' })
    local d07s = {}
    for _, q in ipairs(r2.problems) do
      if q.id == 'D07' then
        d07s[#d07s + 1] = q
      end
      t.ok(before[q.uid], 'nouveau problème ' .. q.uid)
    end
    t.eq(#overlapping(ctx2.fast, d07s, p.where.sFrom, p.where.sTo), 0, 'freinage toujours trop tardif')
  end

  test('F07 : point de freinage avancé, pédales déplacées, reste intact, annulable', function()
    local doc = docOf(brakingPts(18))
    local bundle = { fast = doc, hints = hints.read('[HINT_0]\nSTART=0.1\nEND=0.2\nVALUE=0.9\n') }
    local cats = { gt3 = true, touring = true }
    local ctx = ctxFor(bundle, cats)
    local p = only(d07.check(bundle, ctx), 'D07')
    local nb, diff = applyFix(f07, bundle, p, ctx)
    t.ok(nb, 'appliquée')
    t.eq(diff.files[1], 'fast_lane')
    t.ok(nb.hints == bundle.hints, 'pas de consigne ajoutée')
    checkF07Resolved(bundle, nb, p, cats)
    local line = ctx.fast
    sameOutside(doc, nb.fast, line, diff.sFrom, diff.sTo, 'F07')
    -- Point de freinage avancé de la distance demandée par d_max (tourisme, 11 m/s²) sur 60 → 30 m/s.
    local needed = (60 * 60 - 30 * 30) / (2 * speed.CATS.touring.dMax)
    local dOrig = (60 * 60 - 30 * 30) / (2 * 18)
    t.near(line:forward(diff.sFrom, 800 + dOrig), needed, 8, 'nouvelle longueur de freinage')
    t.ok(diff.shift and diff.shift > 0, 'avance ' .. tostring(diff.shift))
    -- Vitesses : jamais augmentées ; pédales : rampe d'origine au nouveau début, puis palier.
    local idx = line:indicesBetween(diff.sFrom, diff.sTo)
    for _, i in ipairs(idx) do
      t.ok(nb.fast.extra[i].v[F.speed] <= doc.extra[i].v[F.speed], 'vitesse augmentée ' .. i)
    end
    local e0 = nb.fast.extra[idx[1]].v
    t.near(e0[F.gas], 0.7, 1e-6, 'rampe : gas')
    t.near(e0[F.brake], 0.15, 1e-6, 'rampe : brake')
    t.near(nb.fast.extra[idx[2]].v[F.brake], 0.9, 1e-6)
    for q = 3, #idx do
      local ev = nb.fast.extra[idx[q]].v
      t.eq(ev[F.gas], 0, 'palier : gas ' .. idx[q])
      t.eq(ev[F.brake], 1, 'palier : brake ' .. idx[q])
    end
    t.ok(spline.write(nb.fast), 'écriture')
    checkUndo(bundle, nb)
    -- Intensité 0,5 : vitesses entre l'origine et la correction complète.
    local half = applyFix(f07, bundle, p, ctx, 0.5)
    local i = idx[math.floor(#idx / 2)]
    local v0, v1, vh = doc.extra[i].v[F.speed], nb.fast.extra[i].v[F.speed], half.fast.extra[i].v[F.speed]
    t.ok(vh < v0 and vh > v1, 'intensité')
    -- Rien à faire sur un freinage réaliste.
    local calm = { fast = docOf(brakingPts(10)), hints = hints.read('') }
    local nc, why = f07.apply(calm, p, ctxFor(calm, cats), 1)
    refused(nc, why, 'fix.F07.nothing')
  end)

  test('F07 : pic d’enregistrement en amont gardé tel quel (plage mesurée sur la vitesse nettoyée)', function()
    local pts = brakingPts(18)
    local s = cumS(pts)
    local k
    for i = 1, #pts do
      if s[i] >= 740 then
        k = i
        break
      end
    end
    pts[k].speed = 75
    local doc = docOf(pts)
    local bundle = { fast = doc, hints = hints.read('') }
    local cats = { gt3 = true, touring = true }
    local ctx = ctxFor(bundle, cats)
    local p = only(d07.check(bundle, ctx), 'D07')
    local nb, diff = applyFix(f07, bundle, p, ctx)
    t.eq(diff.files[1], 'fast_lane', 'pas de repli sur une consigne')
    local _, e0 = pointBytes(doc, k - 1)
    local _, e1 = pointBytes(nb.fast, k - 1)
    t.ok(e0 == e1, 'pic intact')
    t.ok(diff.sFrom > s[k], 'fenêtre en aval du pic')
    checkF07Resolved(bundle, nb, p, cats)
  end)

  test('F07 : F1 avec DRS en amont (bonus compté comme D07)', function()
    local d = (80 * 80 - 40 * 40) / (2 * 46)
    local pts, _, total = withSpeeds(stadium(), {
      { 0, 40 },
      { 480, 80 },
      { 700, 80 },
      { 700 + d, 40 },
      { 'end', 40 },
    })
    local doc = docOf(pts)
    local drs = { { index = 0, start = 450 / total, finish = 650 / total } }
    local bundle = { fast = doc, hints = hints.read('') }
    local cats = { f1 = true }
    local ctx = ctxFor(bundle, cats, drs)
    local p = only(d07.check(bundle, ctx), 'D07')
    t.eq(p.metrics.drs, true)
    local nb, diff = applyFix(f07, bundle, p, ctx)
    t.ok(nb and diff.files[1] == 'fast_lane')
    checkF07Resolved(bundle, nb, p, cats, drs)
    sameOutside(doc, nb.fast, ctx.fast, diff.sFrom, diff.sTo, 'F07 DRS')
    checkUndo(bundle, nb)
  end)

  test('F07 : freinage à travers la ligne de départ', function()
    local pts = brakingPts(18)
    local rot = rotate(pts, math.floor(820 / STEP))
    local doc = docOf(rot)
    local bundle = { fast = doc, hints = hints.read('') }
    local cats = { gt3 = true, touring = true }
    local ctx = ctxFor(bundle, cats)
    local p = only(d07.check(bundle, ctx), 'D07')
    t.ok(p.where.sFrom > p.where.sTo, 'passage qui traverse le point 0')
    local nb, diff = applyFix(f07, bundle, p, ctx)
    t.ok(diff.sFrom > diff.sTo, 'fenêtre qui traverse le point 0')
    checkF07Resolved(bundle, nb, p, cats)
    sameOutside(doc, nb.fast, ctx.fast, diff.sFrom, diff.sTo, 'F07 départ')
    checkUndo(bundle, nb)
  end)

  test('F07 : point de freinage trop loin → consigne de zone seule', function()
    -- 90 → 20 m/s à 30 m/s² : le tourisme (11 m/s²) devrait freiner ≈ 222 m plus tôt, au-delà de 140 m.
    local doc = docOf(withSpeeds(stadium(), {
      { 0, 20 },
      { 500, 90 },
      { 800, 90 },
      { 800 + (90 * 90 - 20 * 20) / 60, 20 },
      { 'end', 20 },
    }))
    local text = '; garder\n[DANGER_0]\nSTART=0.3\nEND=0.31\nLEFT=1\nRIGHT=0\n'
    local bundle = { fast = doc, hints = hints.read(text) }
    local cats = { touring = true }
    local ctx = ctxFor(bundle, cats)
    local p = only(d07.check(bundle, ctx), 'D07')
    local nb, diff = applyFix(f07, bundle, p, ctx)
    t.eq(diff.hintOnly, true)
    t.eq(diff.files[1], 'ai_hints')
    t.ok(nb.fast == bundle.fast, 'fast_lane non modifiée')
    t.eq(hints.write(nb.hints):sub(1, #text), text, 'DANGER intacte')
    local list = hintList(nb.hints)
    t.eq(#list, 1)
    t.eq(list[1].value, diff.value)
    t.ok(diff.value >= hints.UI_VALUE_MIN and diff.value < 1)
    hintsClean(nb.hints, ctx.fast)
    -- Le freinage reste signalé, rétrogradé en conseil : couvert par la consigne (effet à confirmer, T-04).
    local q = only(d07.check(nb, ctxFor(nb, cats)), 'D07')
    t.eq(q.severity, 'advice')
    t.eq(q.detail.key, 'diag.common.hintCovered')
    checkUndo(bundle, nb)
    local nr, why =
      f07.apply({ fast = doc, hints = hints.read('[HINT_0]\nSTART=0.5\nEND=0.4\nVALUE=0.9\n') }, p, ctx, 1)
    refused(nr, why, 'fix.F07.hintsInvalid')
  end)

  ------------------------------------------------------------------------------------------------ F10
  -- Ligne avec bords de 5 m, `side` m entre sA et sB (boucle si sA > sB) du côté demandé.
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

  -- Bords « du jeu » synthétiques : piste de 5 m de part et d'autre de la ligne d'origine.
  local function gameEdges(ref)
    return {
      source = 'game',
      margin = function(x, z)
        local pr = ref:project(x, z)
        return pr.s, 5 - pr.lateral, 5 + pr.lateral
      end,
    }
  end

  test('F10 : refusée sans bords du jeu (bords tirés des marges elles-mêmes)', function()
    local doc, total = sidesDoc(0.5, 100, 300, 'right')
    local zones = { { index = 0, start = 100 / total, finish = 400 / total } }
    local bundle = { fast = doc, hints = hints.read('') }
    local ctx = ctxFor(bundle, ALL, zones)
    t.eq(ctx.edges.source, 'sides')
    local p = only(d10.check(bundle, ctx), 'D10')
    local nb, why = applyFix(f10, bundle, p, ctx)
    refused(nb, why, 'fix.F10.inGameOnly')
    ctx.edges = nil
    nb, why = applyFix(f10, bundle, p, ctx)
    refused(nb, why, 'fix.F10.inGameOnly')
  end)

  test('F10 : marges = bord du jeu − 0,4 m sur la zone DRS, reste intact, annulable', function()
    local doc, total = sidesDoc(0.5, 100, 300, 'right')
    local zones = { { index = 0, start = 100 / total, finish = 400 / total } }
    local bundle = { fast = doc, hints = hints.read('') }
    local edges = gameEdges(geometry.line(doc, true))
    local ctx = ctxFor(bundle, ALL, zones, nil, nil, edges)
    local p = only(d10.check(bundle, ctx), 'D10')
    local nb, diff = applyFix(f10, bundle, p, ctx)
    t.ok(nb)
    t.eq(diff.files[1], 'fast_lane')
    sameOutside(doc, nb.fast, ctx.fast, diff.sFrom, diff.sTo, 'F10')
    for _, i in ipairs(ctx.fast:indicesBetween(diff.sFrom, diff.sTo)) do
      t.near(nb.fast.extra[i].v[F.sideLeft], 5 - f10.GUARD_M, 1e-4, 'sideLeft ' .. i)
      t.near(nb.fast.extra[i].v[F.sideRight], 5 - f10.GUARD_M, 1e-4, 'sideRight ' .. i)
    end
    local ctx2 = ctxFor(nb, ALL, zones, nil, { fast = doc }, edges)
    t.eq(#d10.check(nb, ctx2), 0, 'D10 résolu')
    checkUndo(bundle, nb)
    -- Zone DRS qui traverse la ligne de départ.
    local w = sidesDoc(0.5, 0.85 * total, 0.08 * total)
    local wz = { { index = 1, start = 0.9, finish = 0.1 } }
    local wb = { fast = w, hints = hints.read('') }
    local wedges = gameEdges(geometry.line(w, true))
    local wctx = ctxFor(wb, ALL, wz, nil, nil, wedges)
    local wp = only(d10.check(wb, wctx), 'D10')
    local nw, wd = applyFix(f10, wb, wp, wctx)
    t.ok(wd.sFrom > wd.sTo, 'fenêtre qui traverse le point 0')
    sameOutside(w, nw.fast, wctx.fast, wd.sFrom, wd.sTo, 'F10 départ')
    t.eq(#d10.check(nw, ctxFor(nw, ALL, wz, nil, { fast = w }, wedges)), 0, 'D10 résolu (départ)')
    checkUndo(wb, nw)
  end)

  ------------------------------------------------------------------------------------------------ F12
  local function d12Problems(bundle)
    local ctx = ctxFor(bundle, ALL)
    local r = diagnostics.run(bundle, ctx, nil, { 'D12' })
    return r.problems, ctx
  end

  local KEEP = '; ok\n[HINT_1]\nSTART=0.300\nEND=0.400\nVALUE=0.80\n'
  local OTHERS = '[BRAKEHINT_0]\nSTART=0.95\nEND=0.05\nVALUE=0.6\n\n[DANGER_0]\nSTART=0.5\nEND=0.52\nLEFT=1\nRIGHT=0\n'
    .. '\n[MAXSPEED_0]\nSTART=0.252\nEND=0.257\nVALUE=250\n'

  -- Applique F12 au premier problème D12 et vérifie : entrée intacte, D12 propre, blocs gardés identiques.
  local function runF12(text, keep)
    local doc = docOf(stadium())
    local bundle = { fast = doc, hints = hints.read(text) }
    local list, ctx = d12Problems(bundle)
    t.ok(#list >= 1, 'problème D12')
    local nb, diff = applyFix(fixes.get('F12'), bundle, list[1], ctx)
    t.ok(nb, 'appliquée')
    t.eq(diff.files[1], 'ai_hints')
    t.ok(nb.fast == bundle.fast)
    hintsClean(nb.hints, ctx.fast)
    local out = hints.write(nb.hints)
    for _, block in ipairs(keep or {}) do
      t.ok(out:find(block, 1, true), 'bloc intact : ' .. block)
    end
    checkUndo(bundle, nb)
    return nb, diff, list[1]
  end

  test('F12 : zone qui traverse la ligne de départ découpée en deux, le reste intact', function()
    local text = '[HINT_0]\nSTART=0.9\nEND=0.1\nVALUE=0.9\n\n' .. KEEP .. '\n' .. OTHERS
    local nb, diff = runF12(text, { KEEP, OTHERS })
    local list = hintList(nb.hints)
    t.eq(#list, 3)
    t.eq(list[1].start, 0)
    t.eq(list[1].finish, 0.1)
    t.eq(list[3].start, 0.9)
    t.eq(list[3].finish, 1)
    t.eq(list[3].value, 0.9)
    t.ok(diff.sFrom > diff.sTo, 'fenêtre qui traverse le point 0')
    -- Numérotation contiguë : HINT_0 (gardée), HINT_1 (intacte), HINT_2 (ajoutée).
    local names = {}
    for _, z in ipairs(hints.zonesOf(nb.hints, 'HINT')) do
      names[#names + 1] = z.section
    end
    t.eq(table.concat(names, ','), 'HINT_0,HINT_1,HINT_2')
  end)

  test('F12 : VALUE bornée, bornes 0–1, zones illisibles ou vides retirées, neutralisée gardée', function()
    local nb = runF12('[HINT_0]\nSTART=0.1\nEND=0.2\nVALUE=1.5\n\n' .. KEEP, { KEEP })
    t.eq(hintList(nb.hints)[1].value, hints.FILE_VALUE_MAX)
    nb = runF12('[HINT_0]\nSTART=0.1\nEND=0.2\nVALUE=0.2\n\n' .. KEEP, { KEEP })
    t.eq(hintList(nb.hints)[1].value, hints.FILE_VALUE_MIN)
    -- Bornage puis découpe : START = 1,2 et END = 0,1 gardent [0, 0,1].
    nb = runF12('[HINT_0]\nSTART=1.2\nEND=0.1\nVALUE=0.9\n\n' .. KEEP, { KEEP })
    local kept = hintList(nb.hints)
    t.eq(#kept, 2)
    t.eq(kept[1].start, 0)
    t.eq(kept[1].finish, 0.1)
    nb = runF12('[HINT_0]\nSTART=0.95\nEND=1.05\nVALUE=0.9\n\n' .. KEEP, { KEEP })
    local list = hintList(nb.hints)
    t.eq(list[2].start, 0.95)
    t.eq(list[2].finish, 1)
    -- VALUE illisible : zone supprimée, la suivante renumérotée (seule sa ligne d'en-tête change).
    nb = runF12('[HINT_0]\nSTART=0.1\nEND=0.2\nVALUE=abc\n\n' .. KEEP)
    list = hints.zonesOf(nb.hints, 'HINT')
    t.eq(#list, 1)
    t.eq(list[1].section, 'HINT_0')
    t.ok(hints.write(nb.hints):find('; ok\n[HINT_0]\nSTART=0.300\nEND=0.400\nVALUE=0.80\n', 1, true), 'contenu gardé')
    -- Zone vide : supprimée ; section neutralisée (START = END = 0) : jamais touchée.
    local neutral = '[HINT_2]\nSTART=0.0\nEND=0.0\nVALUE=0.5\n'
    nb = runF12('[HINT_0]\nSTART=0.5\nEND=0.5\nVALUE=0.9\n\n' .. KEEP .. '\n' .. neutral)
    t.eq(#hintList(nb.hints), 1)
    t.ok(hints.write(nb.hints):find('START=0.0\nEND=0.0\nVALUE=0.5\n', 1, true), 'neutralisée gardée')
    -- Les morceaux réparés cèdent la place aux zones bien formées.
    nb = runF12('[HINT_0]\nSTART=0.95\nEND=0.1\nVALUE=0.9\n\n[HINT_1]\nSTART=0.02\nEND=0.05\nVALUE=1.0\n')
    list = hintList(nb.hints)
    t.eq(#list, 4)
    t.eq(list[1].finish, 0.02)
    t.eq(list[2].value, 1.0)
    t.eq(list[3].start, 0.05)
    t.eq(list[3].finish, 0.1)
  end)

  test('F12 : chevauchement → fusion (même valeur) ou la plus basse l’emporte', function()
    local nb =
      runF12('[HINT_0]\nSTART=0.1\nEND=0.3\nVALUE=0.9\n\n[HINT_1]\nSTART=0.2\nEND=0.4\nVALUE=0.9\n\n' .. OTHERS, {
        OTHERS,
      })
    local list = hintList(nb.hints)
    t.eq(#list, 1, 'fusion')
    t.eq(list[1].start, 0.1)
    t.eq(list[1].finish, 0.4)
    nb = runF12('[HINT_0]\nSTART=0.1\nEND=0.3\nVALUE=0.95\n\n[HINT_1]\nSTART=0.2\nEND=0.4\nVALUE=0.85\n')
    list = hintList(nb.hints)
    t.eq(#list, 2)
    t.eq(list[1].finish, 0.2, 'zone haute raccourcie')
    t.eq(list[2].start, 0.2)
    t.eq(list[2].value, 0.85)
    -- Zone haute qui contient la basse : découpée en deux.
    nb = runF12('[HINT_0]\nSTART=0.1\nEND=0.5\nVALUE=1.0\n\n[HINT_1]\nSTART=0.2\nEND=0.3\nVALUE=0.8\n')
    list = hintList(nb.hints)
    t.eq(#list, 3)
    t.eq(list[1].finish, 0.2)
    t.eq(list[3].start, 0.3)
    t.eq(list[3].value, 1.0)
  end)

  test('F12 : problème périmé → refus', function()
    local doc = docOf(stadium())
    local bundle = { fast = doc, hints = hints.read('[HINT_0]\nSTART=0.9\nEND=0.1\nVALUE=0.9\n') }
    local list, ctx = d12Problems(bundle)
    local later = { fast = doc, hints = hints.read('[HINT_0]\nSTART=0.8\nEND=0.1\nVALUE=0.9\n') }
    local nb, why = f12.apply(later, list[1], ctx)
    refused(nb, why, 'fix.F12.notFound')
  end)

  ------------------------------------------------------------------------------------------------ F13
  local function pitDoc(speedAt)
    local pts = {}
    for x = 0, 600, STEP do
      pts[#pts + 1] = { x = x, z = 0, speed = speedAt(x) }
    end
    return synth.doc(pts)
  end

  test('F13 : limite − 2 km/h dans toute la zone, entrée progressive, jamais d’augmentation', function()
    local pit = pitDoc(function(x)
      if x >= 200 and x <= 300 then
        return 25
      elseif x < 100 then
        return 30
      end
      return 15
    end)
    local fast = docOf(stadium())
    local bundle = { fast = fast, pit = pit, hints = hints.read('') }
    local game = { pitLimiter = { sFrom = 100, sTo = 500 } }
    local ctx = ctxFor(bundle, ALL, {}, game)
    local p = only(d13.check(bundle, ctx), 'D13')
    local nb, diff = applyFix(f13, bundle, p, ctx)
    t.ok(nb)
    t.eq(diff.files[1], 'pit_lane')
    t.ok(nb.fast == bundle.fast, 'fast_lane partagée')
    local target = 80 / 3.6 - 2 / 3.6
    t.near(diff.target, target, 1e-9)
    local line = ctx.pit
    for i = 0, pit.n - 1 do
      local s, v0, v1 = line.s[i], pit.extra[i].v[F.speed], nb.pit.extra[i].v[F.speed]
      t.ok(v1 <= v0 + 1e-6, 'jamais augmentée ' .. i)
      if s >= 100 and s <= 500 then
        t.ok(v1 <= target + 1e-5, 'zone ' .. i)
      elseif s < 100 then
        t.ok(v1 <= math.sqrt(target * target + 2 * f13.DECEL_MS2 * (100 - s)) + 1e-5, 'entrée ' .. i)
      else
        t.eq(v1, v0, 'après la zone ' .. i)
      end
    end
    -- Décélération d'entrée bornée (aucune marche).
    for i = 0, pit.n - 2 do
      local a, b = nb.pit.extra[i].v[F.speed], nb.pit.extra[i + 1].v[F.speed]
      local ds = line:dist(i, i + 1)
      if line.s[i + 1] <= 100 and a > b then
        t.ok((a * a - b * b) / (2 * ds) <= f13.DECEL_MS2 + 1e-3, 'décélération ' .. i)
      end
    end
    sameOutside(pit, nb.pit, line, diff.sFrom, diff.sTo, 'F13')
    -- Points lointains en amont (30 m/s : sous la courbe au-delà de ≈ 20 m avant la zone) : intacts.
    t.eq(nb.pit.extra[0].v[F.speed], pit.extra[0].v[F.speed], 'amont lointain')
    local ctx2 = ctxFor(nb, ALL, {}, game, { fast = fast, pit = pit })
    t.eq(#d13.check(nb, ctx2), 0, 'D13 résolu')
    checkUndo(bundle, nb)
    -- La voie des stands est ouverte : pas de passage par la ligne de départ (test 5 sans objet pour F13).
    t.eq(line.closed, false)
    -- Refus : zone inconnue ; rien à faire.
    local nz, why = f13.apply(bundle, { metrics = {} }, ctx, 1)
    refused(nz, why, 'fix.F13.noZone')
    local nn, why2 = f13.apply(nb, p, ctx2, 1)
    refused(nn, why2, 'fix.F13.nothing')
  end)

  ------------------------------------------------------------------------------------------------ Textes
  test('textes : mêmes clés et paramètres en anglais et en français, jamais de côté nommé', function()
    for k, en in pairs(TEXTS.en) do
      local fr = TEXTS.fr[k]
      t.ok(fr, 'clé absente en français : ' .. k)
      t.eq(placeholders(fr), placeholders(en), 'paramètres de ' .. k)
      t.ok(not fr:find("'", 1, true), 'apostrophe droite : ' .. k)
      t.ok(not fr:lower():find('gauche') and not fr:lower():find('droite'), 'côté nommé : ' .. k)
      t.ok(not en:lower():find('%f[%a]left%f[%A]') and not en:lower():find('%f[%a]right%f[%A]'), 'côté : ' .. k)
    end
    for k in pairs(TEXTS.fr) do
      t.ok(TEXTS.en[k], 'clé absente en anglais : ' .. k)
    end
    for _, id in ipairs({ 'F06', 'F07', 'F10', 'F12', 'F13' }) do
      t.ok(TEXTS.en['fix.' .. id .. '.desc'], 'description ' .. id)
      t.ok(fixes.get(id), 'correction enregistrée ' .. id)
    end
    t.ok(TEXTS.fr['fix.F06.desc']:find('test en piste fait foi', 1, true))
    t.ok(TEXTS.fr['fix.F07.desc']:find('test en piste fait foi', 1, true))
  end)

  ------------------------------------------------------------------------------------------------ Fixtures
  test('fixtures réelles : D06, D07, D13 corrigés sans nouveau problème ; temps sur la Nordschleife', function()
    local function tryRead(path)
      local ok, b = pcall(t.readFile, path)
      return ok and b or nil
    end
    local IDS = { 'D06', 'D07', 'D12', 'D13' }
    local applied = {}
    for _, dir in ipairs({
      'ks_brands_hatch/gp',
      'ks_brands_hatch/indy',
      'monaco_2020',
      'ks_silverstone/gp',
      'ks_vallelunga/extended_circuit',
      'ks_vallelunga/club_circuit',
      'ks_nordschleife/nordschleife',
    }) do
      local base = 'tests/fixtures/' .. dir
      local fb, pb = tryRead(base .. '/ai/fast_lane.ai'), tryRead(base .. '/ai/pit_lane.ai')
      local bundle = {
        fast = fb and assert(spline.read(fb)) or nil,
        pit = pb and assert(spline.read(pb)) or nil,
        hints = hints.read(tryRead(base .. '/data/ai_hints.ini')),
      }
      local loaded = { drs = drsio.read(tryRead(base .. '/data/drs_zones.ini')) }
      local ctx = diagnostics.context(bundle, loaded, { cats = ALL })
      local r = diagnostics.run(bundle, ctx, nil, IDS)
      local before = {}
      for _, q in ipairs(r.problems) do
        before[q.uid] = true
      end
      local b0 = bytesOf(bundle)
      for _, p in ipairs(r.problems) do
        if p.fixId == 'F06' or p.fixId == 'F07' or p.fixId == 'F13' then
          local c0 = os.clock()
          local nb, diff = fixes.apply(p, bundle, ctx, 1)
          local dt = os.clock() - c0
          if dir:find('nordschleife', 1, true) then
            t.ok(dt < 0.5, ('Nordschleife %s : %.3f s'):format(p.fixId, dt))
          end
          if not nb then
            -- Seul refus admis : une consigne existante plus basse couvre déjà le passage (Monaco).
            t.eq(diff.key, 'fix.F06.covered', dir .. ' ' .. p.uid)
          else
            applied[p.fixId] = (applied[p.fixId] or 0) + 1
            for _, f in ipairs(diff.files) do
              if f == 'fast_lane' then
                t.ok(spline.write(nb.fast), 'écriture fast_lane (grille conservée)')
              elseif f == 'pit_lane' then
                t.ok(spline.write(nb.pit), 'écriture pit_lane')
              end
            end
            local ctx2 =
              diagnostics.context(nb, loaded, { cats = ALL, origin = { fast = bundle.fast, pit = bundle.pit } })
            local r2 = diagnostics.run(nb, ctx2, nil, IDS)
            local same = {}
            for _, q in ipairs(r2.problems) do
              t.ok(before[q.uid], dir .. ' : nouveau problème ' .. q.uid .. ' après ' .. p.uid)
              if q.id == p.id then
                same[#same + 1] = q
              end
            end
            if p.id ~= 'D06' then
              -- D06 ne lit pas ai_hints (écart de contrat signalé) ; D07 et D13 sont résolus sur le passage.
              t.eq(#overlapping(p.id == 'D13' and ctx2.pit or ctx2.fast, same, p.where.sFrom, p.where.sTo), 0, p.uid)
            end
            hintsClean(nb.hints, ctx2.fast)
          end
        end
      end
      sameBytes(bytesOf(bundle), b0, dir .. ' : entrée intacte')
    end
    t.ok((applied.F06 or 0) >= 20, 'F06 appliquées : ' .. tostring(applied.F06))
    t.ok((applied.F07 or 0) >= 25, 'F07 appliquées : ' .. tostring(applied.F07))
    t.ok((applied.F13 or 0) >= 4, 'F13 appliquées : ' .. tostring(applied.F13))
  end)
end
