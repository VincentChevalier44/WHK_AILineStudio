-- Corrections géométriques de fast_lane : F01 (fermer), F02 (recaler), F03 (rééchantillonner), F04 (lisser),
-- F05 (ramener sur la piste). Pour chacune : entrée intacte, problème résolu, reste intact octet pour octet,
-- annulable, passage à cheval sur la ligne de départ, drapeaux du diff, aucun nouveau problème grave.
-- Puis lignes réelles abîmées artificiellement et temps sur la Nordschleife.
local ffi = require('ffi')
local t = require('tests/lib')
local synth = require('tests/synth')
local spline = require('src/core/spline_io')
local geometry = require('src/core/geometry')
local edit = require('src/core/edit')
local commands = require('src/core/commands')
local diagnostics = require('src/core/diagnostics')
local hints = require('src/core/hints_io')
local i18n = require('src/i18n/init')
local fixes = require('src/core/fixes/init')
local f01 = require('src/core/fixes/f01')
local f02 = require('src/core/fixes/f02')
local f03 = require('src/core/fixes/f03')
local f04 = require('src/core/fixes/f04')
local f05 = require('src/core/fixes/f05')

local F = spline.F
local GUARD = { 'D01', 'D04', 'D05' } -- contrôles relancés sur le résultat (aucun nouveau problème grave)
-- Graves : jamais plus nombreux après. D04 (à revoir) : jugé par emplacement seulement, une cassure signalée pouvant
-- se scinder en deux sur le même passage.
local COUNTED = { D01 = true, D05 = true }

local function bundleOf(doc)
  return { fast = doc, hints = hints.read('') }
end

-- Empreinte exacte d'un document : en-tête utile, points et bloc extra (spline.write refuserait une grille périmée).
local function fingerprint(doc)
  return table.concat({
    tostring(doc.n),
    ffi.string(doc.points, doc.n * spline.POINT_SIZE),
    ffi.string(doc.extra, doc.n * spline.EXTRA_SIZE),
  }, '|')
end

local function ctxOf(bundle, origin, opts)
  local o = { origin = { fast = origin } }
  for k, v in pairs(opts or {}) do
    o[k] = v
  end
  return diagnostics.context(bundle, nil, o)
end

local function run(bundle, ctx, ids)
  local r = diagnostics.run(bundle, ctx, nil, ids)
  for _, s in ipairs(r.skipped) do
    t.ok(s.reason.key ~= 'diag.common.error', s.id .. ' : ' .. tostring(s.reason.params and s.reason.params.message))
  end
  return r.problems
end

local function ofId(list, id)
  local out = {}
  for _, p in ipairs(list) do
    if p.id == id then
      out[#out + 1] = p
    end
  end
  return out
end

-- Les deux passages (abscisses d'une boucle de longueur total) se recouvrent-ils ? (tolérance tol, m)
local function overlaps(a, b, total, tol)
  local function span(w)
    local s0, s1 = w.sFrom, w.sTo
    if s1 < s0 then
      s1 = s1 + total
    end
    return s0, s1
  end
  local a0, a1 = span(a)
  local b0, b1 = span(b)
  for _, sh in ipairs({ 0, total, -total }) do
    if b0 + sh <= a1 + tol and b1 + sh >= a0 - tol then
      return true
    end
  end
  return false
end

-- L'abscisse s (ligne d'entrée) est-elle hors de la fenêtre déclarée par le diff ?
local function outside(line, diff, s)
  if diff.sFrom == 0 and diff.sTo >= line.total then
    return false
  end
  return line:forward(diff.sFrom, s) > line:forward(diff.sFrom, diff.sTo) + 1e-6
end

-- Hors fenêtre : positions et bloc extra identiques octet pour octet (point.length / id recalculés en aval exclus).
-- Les points sont appariés par leurs octets x, y, z (le nombre de points peut changer). Renvoie le nombre vérifié.
local function restIntact(src, dst, diff, label)
  local line = geometry.line(src, true)
  local map = {}
  for j = 0, dst.n - 1 do
    map[ffi.string(dst.points + j, 12)] = j
  end
  local checked = 0
  local kept = {} -- points de dst repris tels quels, length comprise (abscisse d'origine, non recalculée)
  for i = 0, src.n - 1 do
    if outside(line, diff, line.s[i]) then
      local j = map[ffi.string(src.points + i, 12)]
      t.ok(j, label .. ' : point ' .. i .. ' hors fenêtre déplacé ou retiré')
      t.eq(ffi.string(dst.extra + j, 72), ffi.string(src.extra + i, 72), label .. ' : extra du point ' .. i)
      kept[j] = dst.points[j].length == src.points[i].length
      checked = checked + 1
    end
  end
  -- Champs recalculés : id séquentiels partout, abscisse cumulée cohérente avec les positions là où elle a été
  -- recalculée (les fichiers Kunos ont leur propre arrondi : V-03, écart cumulé jusqu'à 0,26 m).
  local p = dst.points
  t.eq(p[0].length, 0, label .. ' : length du point 0')
  for i = 1, dst.n - 1 do
    t.eq(p[i].id, i, label .. ' : id')
    if not (kept[i] and kept[i - 1]) then
      local d = math.sqrt((p[i].x - p[i - 1].x) ^ 2 + (p[i].y - p[i - 1].y) ^ 2 + (p[i].z - p[i - 1].z) ^ 2)
      t.near(p[i].length - p[i - 1].length, d, 2e-3, label .. ' : length ' .. i)
    end
  end
  return checked
end

-- Vérifications communes 1, 2, 3, 4, 6, 7. origin : ligne saine (référence des bords et des contrôles).
-- Renvoie le nouveau bundle et le diff.
local function verify(fixMod, b, p, ctx, origin, o)
  o = o or {}
  local label = o.label or p.fixId
  local before = fingerprint(b.fast)
  local guardBefore = run(b, ctx, GUARD)
  local nb, diff = fixMod.apply(b, p, ctx, o.intensity or 1)
  t.ok(nb, label .. ' : refus ' .. tostring(diff and diff.key))
  -- 1. Entrée intacte, sortie copiée.
  t.eq(fingerprint(b.fast), before, label .. ' : entrée modifiée')
  t.ok(nb.fast ~= b.fast and nb.fast.points ~= b.fast.points and nb.fast.extra ~= b.fast.extra, label .. ' : copie')
  t.eq(nb.hints, b.hints, label .. ' : consignes partagées')
  -- 6. Drapeaux.
  t.eq(diff.files[1], 'fast_lane')
  t.eq(#diff.files, 1)
  t.eq(diff.geometryChanged, true, label .. ' : geometryChanged')
  t.eq(diff.pointCountChanged, nb.fast.n ~= b.fast.n, label .. ' : pointCountChanged')
  if o.countChanges ~= nil then
    t.eq(diff.pointCountChanged, o.countChanges, label .. ' : nombre de points')
  end
  t.ok(type(diff.sFrom) == 'number' and type(diff.sTo) == 'number', label .. ' : fenêtre')
  -- 2. Problème résolu (contexte recalculé, même origine).
  local ctx2 = ctxOf(nb, origin, o.ctxOpts)
  local line2 = ctx2.fast
  for _, q in ipairs(run(nb, ctx2, { p.id })) do
    t.ok(
      not overlaps(p.where, q.where, math.max(line2.total, ctx.fast.total), 1),
      ('%s : %s encore présent (%.1f–%.1f)'):format(label, p.id, q.where.sFrom, q.where.sTo)
    )
  end
  -- 3. Reste intact.
  local checked = restIntact(b.fast, nb.fast, diff, label)
  if not o.whole then
    t.ok(checked > 0, label .. ' : vérification du reste non vide')
  end
  -- 4. Annulable exactement.
  local stack = commands.stack()
  local cur = stack:push({ key = 'diag.ui.cmdFix' }, b, nb)
  local back = stack:undo(cur)
  t.eq(fingerprint(back.fast), before, label .. ' : annulation')
  t.eq(fingerprint(stack:redo(back).fast), fingerprint(nb.fast), label .. ' : rétablissement')
  -- 7. Aucun nouveau problème grave (D01, D04, D05) : pas plus qu'avant, aucun nouveau passage.
  local guardAfter = run(nb, ctx2, GUARD)
  for _, id in ipairs(GUARD) do
    local a, z = ofId(guardBefore, id), ofId(guardAfter, id)
    t.ok(not COUNTED[id] or #z <= #a, ('%s : %s plus nombreux après (%d > %d)'):format(label, id, #z, #a))
    for _, q in ipairs(z) do
      local total = math.max(line2.total, ctx.fast.total)
      local known = false
      for _, r in ipairs(a) do
        known = known or overlaps(r.where, q.where, total, 5)
      end
      -- Point aberrant ramené par F05 : cassure tolérée aux bords de la fenêtre touchée (F04 la lisse ensuite).
      if id == 'D04' and o.d04AtWindow then
        known = known or overlaps(diff, q.where, total, 1)
      end
      t.ok(known, ('%s : nouveau %s à %.1f m'):format(label, id, q.where.sFrom))
    end
  end
  return nb, diff
end

local function only(list, id)
  local l = ofId(list, id)
  t.ok(#l >= 1, 'problème ' .. id .. ' attendu')
  return l[1]
end

-- Stade de référence (bords enregistrés à `side` m) et ligne de points.
local function stadium(step, side)
  return synth.stadium(300, 60, step or 2.5), side or 4
end

local function sub(pts, from, to)
  local out = {}
  for i = from, to do
    out[#out + 1] = pts[i]
  end
  return out
end

local function without(pts, drop)
  local skip, out = {}, {}
  for _, i in ipairs(drop) do
    skip[i] = true
  end
  for i, q in ipairs(pts) do
    if not skip[i] then
      out[#out + 1] = q
    end
  end
  return out
end

local function range(a, b)
  local r = {}
  for i = a, b do
    r[#r + 1] = i
  end
  return r
end

-- Décale latéralement (normale de la ligne d'origine) les points listés de d m.
local function shifted(orig, list, d)
  local L = geometry.line(orig, true)
  local doc = spline.clone(orig)
  for _, i in ipairs(list) do
    edit.shiftLateral(doc, L, i, d)
  end
  edit.refreshLength(doc, 0)
  return doc
end

-- Centre synthétique cohérent avec les bords de la ligne vraie (comme tests/test_diag_pits.lua).
local function centreOf(line)
  local e = line.doc.extra
  return function(s)
    local i = line:locate(s)
    local px, _, pz = line:pos(i)
    local nx, nz = line:leftNormal(i)
    local off = (e[i].v[F.sideRight] - e[i].v[F.sideLeft]) / 2
    return px - nx * off, pz - nz * off
  end
end

local function sidesDoc(pts, sL, sR)
  local doc = synth.doc(pts)
  for i = 0, doc.n - 1 do
    doc.extra[i].v[F.sideLeft] = sL
    doc.extra[i].v[F.sideRight] = sR
  end
  return doc
end

-- Ligne réelle sans les points listés (0-based), longueurs et id recalculés.
local function dropPoints(src, drop)
  local skip = {}
  for _, i in ipairs(drop) do
    skip[i] = true
  end
  local doc = f03.alloc(src, src.n - #drop)
  local o = 0
  for i = 0, src.n - 1 do
    if not skip[i] then
      doc.points[o], doc.extra[o] = src.points[i], src.extra[i]
      o = o + 1
    end
  end
  edit.refreshLength(doc, 0)
  return doc
end

return function(test)
  test('F01 : ligne ouverte refermée par un raccord, point 0 intact, dernier point à un pas', function()
    local pts, side = stadium(2.5)
    local origin = synth.doc(pts, { side = side })
    local doc = synth.doc(sub(pts, 1, #pts - 10), { side = side })
    local b = bundleOf(doc)
    local ctx = ctxOf(b, origin)
    local p = only(run(b, ctx, { 'D01' }), 'D01')
    local nb, diff = verify(f01, b, p, ctx, origin, { countChanges = true })
    -- 5. Le raccord est à cheval sur la ligne de départ.
    t.ok(diff.sFrom > diff.sTo, 'fenêtre à cheval sur le départ')
    local nd = nb.fast
    t.eq(ffi.string(nd.points, 12), ffi.string(doc.points, 12), 'point 0 inchangé')
    local L = geometry.line(nd, true)
    t.near(L:dist(nd.n - 1, 0), 2.5, 0.3, 'dernier point à un pas du premier')
    for i = 0, nd.n - 1 do
      local d = L:segLen(i)
      t.ok(d > 2.0 and d < 3.0, 'pas régulier ' .. i .. ' : ' .. d)
    end
    -- Champs non confirmés recopiés d'un point d'origine, vitesse interpolée, bords recalculés.
    for i = doc.n - 5, nd.n - 1 do
      local ev = nd.extra[i].v
      t.eq(ev[F.direction], doc.extra[0].v[F.direction])
      t.eq(ev[F.length], doc.extra[0].v[F.length])
      t.near(ev[F.speed], 40, 1e-4)
      t.near(ev[F.sideLeft], side, 0.5, 'bord recalculé')
      t.near(ev[F.forwardX] ^ 2 + ev[F.forwardY] ^ 2 + ev[F.forwardZ] ^ 2, 1, 1e-4)
    end
    -- Ligne déjà fermée : refus explicite.
    local closed = bundleOf(origin)
    local nb2, why = f01.apply(closed, p, ctxOf(closed, origin), 1)
    t.eq(nb2, nil)
    t.eq(why.key, 'fix.F01.notOpen')
  end)

  test('F01 : ligne qui dépasse le départ, écart trop grand refusé', function()
    local pts, side = stadium(2.5)
    local origin = synth.doc(pts, { side = side })
    -- Un tour et 8 points de plus, décalés de 6 m : la ligne finit au-delà du point 0, à côté.
    local over = sub(pts, 1, #pts)
    for i = 1, 8 do
      over[#over + 1] = { x = pts[i].x, z = pts[i].z + 6 }
    end
    local b = bundleOf(synth.doc(over, { side = side }))
    local ctx = ctxOf(b, origin)
    local p = only(run(b, ctx, { 'D01' }), 'D01')
    local nb = verify(f01, b, p, ctx, origin, { countChanges = true, label = 'F01 dépassement' })
    t.ok(nb.fast.n < b.fast.n, 'queue retirée')
    -- Demi-tour manquant : refus, rien n'est inventé.
    local half = bundleOf(synth.doc(sub(pts, 1, math.floor(#pts * 0.6)), { side = side }))
    local ch = ctxOf(half, origin)
    local ph = only(run(half, ch, { 'D01' }), 'D01')
    local nh, why = f01.apply(half, ph, ch, 1)
    t.eq(nh, nil)
    t.eq(why.key, 'fix.F01.tooFar')
    t.ok(why.params.gap > f01.MAX_GAP_M and why.params.max == f01.MAX_GAP_M)
  end)

  test('F02 : passage décalé recalé sur le centre sondé, sans contexte de jeu refusé', function()
    local pts = synth.stadium(300, 60, 2.5)
    local origin = sidesDoc(pts, 3, 7)
    local trueLine = geometry.line(origin, true)
    local bad = shifted(origin, range(20, 70), 2.5)
    local b = bundleOf(bad)
    local opts = { centre = centreOf(trueLine) }
    local ctx = ctxOf(b, bad, opts)
    local p = only(run(b, ctx, { 'D02' }), 'D02')
    -- Origine = la ligne décalée elle-même (cas réel de D02) : bords 'sides', non recalculés.
    local nb = verify(f02, b, p, ctx, bad, { countChanges = false, ctxOpts = opts })
    for i = 0, bad.n - 1 do
      t.eq(nb.fast.extra[i].v[F.sideLeft], bad.extra[i].v[F.sideLeft], 'bords sides gardés ' .. i)
    end
    -- Le passage est revenu à moins de 0,3 m de sa place vraie.
    for i = 30, 60 do
      local dx, dz = nb.fast.points[i].x - origin.points[i].x, nb.fast.points[i].z - origin.points[i].z
      t.ok(math.sqrt(dx * dx + dz * dz) < 0.3, 'recalé ' .. i)
    end
    -- Bords fournis par le jeu : distances aux bords recalculées pour les points déplacés.
    local game = diagnostics.edgesFromSides(trueLine)
    game.source = 'game'
    local gopts = { centre = opts.centre, edges = game }
    local gctx = ctxOf(b, bad, gopts)
    local gp = only(run(b, gctx, { 'D02' }), 'D02')
    local gb = verify(f02, b, gp, gctx, bad, { ctxOpts = gopts, label = 'F02 bords du jeu' })
    t.near(gb.fast.extra[45].v[F.sideLeft], 3, 0.2, 'bord sideLeft recalculé')
    -- Sans centre sondé : refus explicite ; sondage partout raté : refus.
    local c0 = ctxOf(b, bad)
    local r, why = f02.apply(b, p, c0, 1)
    t.eq(r, nil)
    t.eq(why.key, 'fix.F02.inGameOnly')
    local cNan = ctxOf(b, bad, {
      centre = function()
        return 0 / 0, 0
      end,
    })
    r, why = f02.apply(b, p, cNan, 1)
    t.eq(r, nil)
    t.eq(why.key, 'fix.F02.noProbe')
  end)

  test('F02 : passage à cheval sur la ligne de départ, sondages ratés interpolés', function()
    local pts = synth.stadium(300, 60, 2.5)
    local origin = sidesDoc(pts, 3, 7)
    local trueLine = geometry.line(origin, true)
    local n = origin.n
    local list = range(n - 45, n - 1)
    for _, i in ipairs(range(0, 45)) do
      list[#list + 1] = i
    end
    local bad = shifted(origin, list, -2.5)
    local b = bundleOf(bad)
    local base = centreOf(trueLine)
    local holes = 0
    local opts = {
      centre = function(s)
        -- Un sondage sur sept échoue.
        holes = holes + 1
        if holes % 7 == 0 then
          return nil
        end
        return base(s)
      end,
    }
    local ctx = ctxOf(b, bad, opts)
    local p = only(run(b, ctx, { 'D02' }), 'D02')
    t.ok(p.where.sFrom > p.where.sTo, 'D02 à cheval sur le départ')
    local _, diff = verify(f02, b, p, ctx, bad, { ctxOpts = { centre = base }, label = 'F02 départ' })
    t.ok(diff.sFrom > diff.sTo, 'fenêtre à cheval sur le départ')
  end)

  test('F03 : trou rééchantillonné, amas de points, champs interpolés ou recopiés', function()
    local pts, side = stadium(2.5)
    local origin = synth.doc(pts, { side = side })
    -- Trou de 12,5 m.
    local holed = synth.doc(without(pts, range(40, 43)), { side = side })
    for i = 0, holed.n - 1 do
      holed.extra[i].v[F.speed] = 20 + i * 0.1
      holed.extra[i].v[F.camber] = i
    end
    local b = bundleOf(holed)
    local ctx = ctxOf(b, origin)
    local p = only(run(b, ctx, { 'D03' }), 'D03')
    local nb = verify(f03, b, p, ctx, origin, { countChanges = true })
    t.eq(nb.fast.n, holed.n + 4, 'quatre points ajoutés au pas de 2,5 m')
    local a = 38 -- dernier point avant le trou (0-based)
    for k = 1, 4 do
      local ev = nb.fast.extra[a + k].v
      local u = k / 5
      t.near(ev[F.speed], holed.extra[a].v[F.speed] + 0.1 * u, 1e-4, 'vitesse interpolée')
      local nearest = u < 0.5 and a or a + 1
      t.eq(ev[F.camber], holed.extra[nearest].v[F.camber], 'champ non confirmé recopié du plus proche')
      t.near(nb.fast.points[a + k].z, -60, 1e-3, 'sur la ligne')
    end
    -- Amas : 5 points intercalés à 0,42 m.
    local p2 = synth.stadium(300, 60, 2.5)
    local q0, q1 = p2[60], p2[61]
    for k = 5, 1, -1 do
      table.insert(p2, 61, { x = q0.x + (q1.x - q0.x) * k / 6, z = q0.z })
    end
    local b2 = bundleOf(synth.doc(p2, { side = side }))
    local c2 = ctxOf(b2, origin)
    local pc = only(run(b2, c2, { 'D03' }), 'D03')
    local n2 = verify(f03, b2, pc, c2, origin, { countChanges = true, label = 'F03 amas' })
    t.eq(n2.fast.n, b2.fast.n - 5, 'amas retiré')
  end)

  test('F03 : passage à cheval sur le départ (point 0 gardé), tout le tour au pas de 2,5 m', function()
    local pts, side = stadium(2.5)
    local origin = synth.doc(pts, { side = side })
    local n = #pts
    local wrap = synth.doc(without(pts, { 3, 4, 5, 6, n - 5, n - 4, n - 3, n - 2 }), { side = side })
    local b = bundleOf(wrap)
    local ctx = ctxOf(b, origin)
    local p = only(run(b, ctx, { 'D03' }), 'D03')
    t.ok(p.where.sFrom > p.where.sTo, 'D03 à cheval sur le départ')
    local nb, diff = verify(f03, b, p, ctx, origin, { countChanges = true, label = 'F03 départ' })
    t.ok(diff.sFrom > diff.sTo, 'fenêtre à cheval sur le départ')
    t.eq(ffi.string(nb.fast.points, 12), ffi.string(wrap.points, 12), 'point 0 inchangé')
    -- Tout le tour (pas de 0,9 m).
    local fine = synth.doc(synth.stadium(300, 60, 0.9), { side = side })
    local bg = bundleOf(fine)
    local cg = ctxOf(bg, fine)
    local pg = only(run(bg, cg, { 'D03' }), 'D03')
    t.eq(pg.safe, false)
    local ng = verify(f03, bg, pg, cg, fine, { countChanges = true, whole = true, label = 'F03 tour' })
    local L = geometry.line(ng.fast, true)
    for i = 0, ng.fast.n - 1 do
      t.near(L:segLen(i), 2.5, 0.05, 'pas constant ' .. i)
    end
    t.eq(ffi.string(ng.fast.points, 12), ffi.string(fine.points, 12), 'point 0 inchangé')
  end)

  test('F04 : cassure lissée, cassure forte, intensité, passage à cheval sur le départ', function()
    for _, amp in ipairs({ 0.5, 3.0 }) do
      local pts = synth.stadium(300, 60, 1.5)
      pts[50].z = pts[50].z + amp
      local doc = synth.doc(pts, { side = 5 })
      local b = bundleOf(doc)
      local ctx = ctxOf(b, synth.doc(synth.stadium(300, 60, 1.5), { side = 5 }))
      local p = only(run(b, ctx, { 'D04' }), 'D04')
      verify(f04, b, p, ctx, ctx.origin.fast.doc, { countChanges = false, label = 'F04 ' .. amp })
    end
    -- Intensité 0,5 : déplacement moindre qu'à 1.
    local pts = synth.stadium(300, 60, 1.5)
    pts[50].z = pts[50].z + 0.5
    local doc = synth.doc(pts, { side = 5 })
    local b = bundleOf(doc)
    local ctx = ctxOf(b, doc)
    local p = only(run(b, ctx, { 'D04' }), 'D04')
    local full = f04.apply(b, p, ctx, 1)
    local half = f04.apply(b, p, ctx, 0.5)
    local function moved(nb)
      return math.abs(nb.fast.points[49].z - doc.points[49].z)
    end
    t.ok(moved(half) > 0 and moved(half) < moved(full), 'intensité')
    -- Cassures de part et d'autre du point 0.
    local pw = synth.stadium(300, 60, 1.5)
    pw[2].z = pw[2].z + 0.5
    pw[#pw - 1].z = pw[#pw - 1].z - 0.5
    local dw = synth.doc(pw, { side = 5 })
    local bw = bundleOf(dw)
    local cw = ctxOf(bw, dw)
    local pp = only(run(bw, cw, { 'D04' }), 'D04')
    t.ok(pp.where.sFrom > pp.where.sTo, 'D04 à cheval sur le départ')
    local _, diff = verify(f04, bw, pp, cw, dw, { label = 'F04 départ' })
    t.ok(diff.sFrom > diff.sTo, 'fenêtre à cheval sur le départ')
  end)

  test('F04 : ligne bruitée sur tout le tour (problème global)', function()
    local p = synth.stadium(300, 60, 1.5)
    for i = 10, #p - 10, 15 do
      p[i].z = p[i].z + ((i % 2 == 0) and 0.5 or -0.5)
    end
    local doc = synth.doc(p, { side = 5 })
    local b = bundleOf(doc)
    local ctx = ctxOf(b, doc)
    local pg = only(run(b, ctx, { 'D04' }), 'D04')
    t.eq(pg.safe, false)
    verify(f04, b, pg, ctx, doc, { whole = true, label = 'F04 tour' })
  end)

  test('F05 : passage hors limites ramené en deçà du bord, sans bords refusé', function()
    local pts = synth.stadium(300, 60, 2.5)
    local origin = synth.doc(pts, { side = 3 })
    for _, d in ipairs({ -5, 5 }) do
      local bad = spline.clone(origin)
      for i = 20, 30 do
        bad.points[i].z = bad.points[i].z + d
      end
      edit.refreshLength(bad, 0)
      local b = bundleOf(bad)
      local ctx = ctxOf(b, origin)
      local p = only(run(b, ctx, { 'D05' }), 'D05')
      local nb = verify(f05, b, p, ctx, origin, { countChanges = false, label = 'F05 ' .. d })
      -- Chaque point de la fenêtre est en deçà du bord, à au moins TARGET − CONVERGE.
      local L = geometry.line(nb.fast, true)
      for i = 15, 35 do
        local x, _, z = L:pos(i)
        local _, ml, mr = ctx.edges.margin(x, z)
        t.ok(math.min(ml, mr) >= f05.TARGET_INSIDE_M - f05.CONVERGE_M - 1e-6, 'en deçà du bord ' .. i)
        t.ok(nb.fast.extra[i].v[F.sideLeft] >= 0 and nb.fast.extra[i].v[F.sideRight] >= 0)
      end
    end
    local flat = synth.doc(pts, { side = 0 })
    local fb = bundleOf(flat)
    local fc = ctxOf(fb, flat)
    t.eq(fc.edges, nil)
    local r, why = f05.apply(fb, { fixId = 'F05', where = { sFrom = 10, sTo = 20 } }, fc, 1)
    t.eq(r, nil)
    t.eq(why.key, 'fix.F05.noEdges')
  end)

  test('F05 : point isolé très écarté, passage à cheval sur le départ', function()
    local pts = synth.stadium(300, 60, 2.5)
    local origin = synth.doc(pts, { side = 3 })
    local bad = shifted(origin, { 60 }, 5)
    local b = bundleOf(bad)
    local ctx = ctxOf(b, origin)
    local p = only(run(b, ctx, { 'D05' }), 'D05')
    verify(f05, b, p, ctx, origin, { label = 'F05 isolé' })
    local n = origin.n
    local w = shifted(origin, { n - 3, n - 2, n - 1, 0, 1, 2 }, -4.5)
    local bw = bundleOf(w)
    local cw = ctxOf(bw, origin)
    local pw = only(run(bw, cw, { 'D05' }), 'D05')
    t.ok(pw.where.sFrom > pw.where.sTo, 'D05 à cheval sur le départ')
    local _, diff = verify(f05, bw, pw, cw, origin, { label = 'F05 départ' })
    t.ok(diff.sFrom > diff.sTo, 'fenêtre à cheval sur le départ')
  end)

  test('registre : corrections trouvées, appliquées par fixes.apply, fenêtre absente refusée', function()
    for _, id in ipairs({ 'F01', 'F02', 'F03', 'F04', 'F05' }) do
      t.ok(fixes.get(id), id)
    end
    local doc = synth.doc(synth.stadium(300, 60, 2.5), { side = 3 })
    local b = bundleOf(doc)
    local ctx = ctxOf(b, doc)
    for _, mod in ipairs({ f03, f04, f05 }) do
      local r, why = mod.apply(b, { where = {} }, ctx, 1)
      t.eq(r, nil)
      t.eq(why.key, 'fix.F04.noWindow')
    end
    local r, why = fixes.apply({ fixId = 'F04', where = { sFrom = 0 / 0, sTo = 1 } }, b, ctx, 1)
    t.eq(r, nil)
    t.eq(why.key, 'fix.F04.noWindow')
    -- Sans fast_lane.
    for _, mod in ipairs({ f01, f02, f03, f04, f05 }) do
      local r2, why2 = mod.apply({ hints = b.hints }, { where = { sFrom = 0, sTo = 1 } }, ctx, 1)
      t.eq(r2, nil)
      t.eq(why2.key, 'diag.common.noFast')
    end
  end)

  test('grille : une grille recalculée devenue périmée est retirée, write la refuse', function()
    local doc = assert(spline.read(synth.ai({ n = 120, grid = 'nested' })))
    local c = spline.clone(doc)
    spline.setGrid(c, spline.gridBytes(doc))
    c.points[10].z = c.points[10].z + 3
    local b = bundleOf(c)
    local ctx = ctxOf(b, doc)
    local p = only(run(b, ctx, { 'D04' }), 'D04')
    local nb, diff = f04.apply(b, p, ctx, 1)
    t.ok(diff.geometryChanged)
    t.eq(nb.fast.gridRaw, nil, 'grille recalculée retirée')
    t.ok(b.fast.gridRaw ~= nil, 'entrée intacte')
    local bytes, e = spline.write(nb.fast)
    t.eq(bytes, nil)
    t.eq(e.code, 'E_GRID_STALE')
    -- L'annulation rend la grille recalculée.
    local stack = commands.stack()
    local back = stack:undo(stack:push({ key = 'x' }, b, nb))
    t.eq(back.fast.gridRaw, c.gridRaw)
  end)

  test('textes : clés présentes en anglais et en français, mêmes paramètres, aucun côté nommé', function()
    local en = i18n.reference()
    for i = 1, 5 do
      local id = ('f%02d'):format(i)
      local fe = require('src/i18n/en/fix/' .. id)
      local ff = require('src/i18n/fr/fix/' .. id)
      t.ok(fe[('fix.F%02d.desc'):format(i)], 'desc ' .. id)
      for k, v in pairs(fe) do
        t.ok(ff[k], 'clé française manquante : ' .. k)
        t.eq(i18n.placeholders(ff[k]), i18n.placeholders(v), 'paramètres de ' .. k)
        t.eq(en[k], v, 'chargée par i18n : ' .. k)
      end
      for k, v in pairs(ff) do
        t.ok(fe[k], 'clé anglaise manquante : ' .. k)
        t.ok(not v:find("'", 1, true), 'apostrophe typographique attendue : ' .. k)
      end
      for _, tab in ipairs({ fe, ff }) do
        for k, v in pairs(tab) do
          local low = v:lower()
          for _, w in ipairs({ 'gauche', 'droite', 'left', 'right' }) do
            t.ok(not low:find(w, 1, true), ('« %s » dans %s'):format(w, k))
          end
          t.ok(not v:find('%d') or k:find('desc') == nil, 'nombre en dur dans ' .. k)
          t.ok(not v:find(' m[%s%.,)]') and not v:find('km/h'), 'unité en dur : ' .. k)
          if k:match('%.desc$') then
            t.eq(i18n.placeholders(v), '', 'desc sans paramètre (affiché sans valeurs) : ' .. k)
          end
        end
      end
    end
    -- Toute clé de refus renvoyée par les corrections existe, avec ses paramètres.
    for _, k in ipairs({
      'fix.F01.notOpen',
      'fix.F01.tooFar',
      'fix.F02.inGameOnly',
      'fix.F02.noProbe',
      'fix.F03.pointCount',
      'fix.F04.noWindow',
      'fix.F05.noEdges',
      'diag.common.noFast',
    }) do
      t.ok(en[k], 'clé absente : ' .. k)
    end
    local txt = i18n.t('fix.F01.tooFar', { gap = 120, max = 100 })
    t.ok(not txt:find('{', 1, true), 'paramètres remplis')
    txt = i18n.t('fix.F03.pointCount', { n = 12, min = 50, max = 200000 })
    t.ok(not txt:find('{', 1, true), 'paramètres remplis')
  end)

  test('fixtures réelles abîmées : chaque correction résout son problème sans en créer', function()
    for _, f in ipairs({
      'ks_laguna_seca/ai/fast_lane.ai',
      'ks_brands_hatch/indy/ai/fast_lane.ai',
      'monaco_2020/ai/fast_lane.ai',
    }) do
      local bytes = t.readFile('tests/fixtures/' .. f)
      local origin = assert(spline.read(bytes))
      local n = origin.n
      local L = geometry.line(origin, true)
      -- Ligne coupée : les 30 derniers points manquent.
      local cut = dropPoints(origin, range(n - 30, n - 1))
      local b = bundleOf(cut)
      local ctx = ctxOf(b, origin)
      local p = only(run(b, ctx, { 'D01' }), 'D01')
      local nb = verify(f01, b, p, ctx, origin, { countChanges = true, label = f .. ' F01' })
      local e = select(2, spline.write(nb.fast))
      t.eq(e and e.code, 'E_GRID_STALE', 'grille périmée jamais écrite')
      -- Trou : 8 points consécutifs retirés.
      local i0 = math.floor(n / 3)
      local holed = dropPoints(origin, range(i0, i0 + 7))
      b = bundleOf(holed)
      ctx = ctxOf(b, origin)
      p = only(run(b, ctx, { 'D03' }), 'D03')
      verify(f03, b, p, ctx, origin, { countChanges = true, label = f .. ' F03' })
      -- Ligne qui coupe le bord : passage de 40 m bombé vers le bord sideLeft, sommet 1 m au-delà.
      local j0 = math.floor(n * 2 / 3)
      local bulge = spline.clone(origin)
      local nb0 = 26
      for k = 0, nb0 do
        local i = j0 + k
        local nx, nz = L:leftNormal(i)
        local d = (origin.extra[i].v[F.sideLeft] + 1) * math.sin(math.pi * k / nb0)
        bulge.points[i].x, bulge.points[i].z = bulge.points[i].x + nx * d, bulge.points[i].z + nz * d
      end
      edit.refreshLength(bulge, 0)
      b = bundleOf(bulge)
      ctx = ctxOf(b, origin)
      p = only(run(b, ctx, { 'D05' }), 'D05')
      verify(f05, b, p, ctx, origin, { countChanges = false, label = f .. ' F05' })
      -- Points aberrants : 6 points poussés 1 m puis 3 m au-delà du bord sideLeft (8 à 14 m de leur place).
      -- F05 les ramène en deçà du bord ; une excursion pareille ne peut pas redevenir lisse dans ± 15 m aux
      -- extrémités figées : les cassures restantes sont aux bords de la fenêtre, F04 les lisse ; à la fin, plus
      -- aucun D04 ni D05 sur la ligne.
      for _, beyond in ipairs({ 1, 3 }) do
        local bad = spline.clone(origin)
        for _, i in ipairs(range(j0, j0 + 5)) do
          local nx, nz = L:leftNormal(i)
          local d = origin.extra[i].v[F.sideLeft] + beyond
          bad.points[i].x, bad.points[i].z = bad.points[i].x + nx * d, bad.points[i].z + nz * d
        end
        edit.refreshLength(bad, 0)
        b = bundleOf(bad)
        ctx = ctxOf(b, origin)
        p = only(run(b, ctx, { 'D05' }), 'D05')
        local cur = verify(f05, b, p, ctx, origin, { d04AtWindow = true, label = f .. ' F05 aberrant ' .. beyond })
        for _ = 1, 6 do
          local c2 = ctxOf(cur, origin)
          local left = run(cur, c2, { 'D04' })
          if #left == 0 then
            break
          end
          cur = verify(f04, cur, left[1], c2, origin, { label = f .. ' F04 après F05' })
        end
        t.eq(#run(cur, ctxOf(cur, origin), { 'D04', 'D05' }), 0, f .. ' : F05 puis F04, ligne saine')
      end
      -- Cassure : un point déplacé de 1 m.
      local kink = shifted(origin, { math.floor(n / 2) }, 1)
      b = bundleOf(kink)
      ctx = ctxOf(b, origin)
      p = only(run(b, ctx, { 'D04' }), 'D04')
      verify(f04, b, p, ctx, origin, { countChanges = false, label = f .. ' F04 cassure' })
      -- Passage décalé de 2 m sur ≈ 150 m (origine = ligne décalée). F02 ne s'applique qu'en jeu : centre sondé et
      -- bords du jeu simulés d'après la ligne saine (des bords 'sides' tirés de l'origine décalée seraient décalés
      -- eux aussi, et D05 jugerait la ligne recalée contre eux).
      local k0 = math.floor(n / 6)
      local off = shifted(origin, range(k0, k0 + 100), 2)
      b = bundleOf(off)
      local game = diagnostics.edgesFromSides(L)
      game.source = 'game'
      local opts = { centre = centreOf(L), edges = game }
      ctx = ctxOf(b, off, opts)
      p = only(run(b, ctx, { 'D02' }), 'D02')
      verify(f02, b, p, ctx, off, { countChanges = false, ctxOpts = opts, label = f .. ' F02' })
      -- Le fichier d'origine relu n'a pas bougé.
      t.eq(spline.write(origin), bytes, f .. ' : origine intacte')
    end
  end)

  test('performance : Nordschleife, F01, F03 (tout le tour), F04, F05', function()
    local origin = assert(spline.read(t.readFile('tests/fixtures/ks_nordschleife/nordschleife/ai/fast_lane.ai')))
    local n = origin.n
    local L = geometry.line(origin, true)
    local times = {}
    local function timed(name, fn)
      local c = os.clock()
      local nb, diff = fn()
      times[#times + 1] = ('%s %.3f s'):format(name, os.clock() - c)
      t.ok(nb, name .. ' : ' .. tostring(diff and diff.key))
      t.ok(os.clock() - c < 2.0, name .. ' : durée')
      return nb, diff
    end
    local b = bundleOf(origin)
    local ctx = ctxOf(b, origin)
    local pg = { id = 'D03', fixId = 'F03', where = { sFrom = 0, sTo = L.s[n - 1] } }
    local nb = timed('F03 tour', function()
      return f03.apply(b, pg, ctx, 1)
    end)
    t.near(nb.fast.n, L.total / f03.STEP_M, 1, 'points au pas de 2,5 m')
    local cut = dropPoints(origin, range(n - 30, n - 1))
    local bc = bundleOf(cut)
    local cc = ctxOf(bc, origin)
    timed('F01', function()
      return f01.apply(bc, { id = 'D01', fixId = 'F01', where = { sFrom = 0, sTo = 0 } }, cc, 1)
    end)
    local kink = shifted(origin, { 5000 }, 1)
    local bk = bundleOf(kink)
    local ck = ctxOf(bk, origin)
    local pk = only(run(bk, ck, { 'D04' }), 'D04')
    timed('F04', function()
      return f04.apply(bk, pk, ck, 1)
    end)
    local bad = shifted(origin, range(8000, 8005), origin.extra[8000].v[F.sideLeft] + 3)
    local bb = bundleOf(bad)
    local cb = ctxOf(bb, origin)
    local pb = only(run(bb, cb, { 'D05' }), 'D05')
    timed('F05', function()
      return f05.apply(bb, pb, cb, 1)
    end)
    io.write('    [Nordschleife ', n, ' points] ', table.concat(times, ', '), '\n')
  end)

  test('bords corrigés (F15, F17) gardés par une retouche suivante : F03 sur tout le tour, lissage F04', function()
    -- Essai en jeu du 18/12/2026, Donington GP : F15 puis F03 (tout le tour) ; F03 recalculait les distances aux
    -- bords d'après la ligne d'origine et remettait les bords aberrants (393 m) sur 364 points.
    local pts = synth.stadium(200, 60, 2)
    for i = 41, 80 do
      pts[i].side = 200 -- passage aux bords aberrants dans l'origine
    end
    local origin = synth.doc(pts, { side = 6 })
    -- Bords corrigés comme par F15 : 6 m partout, rien d'autre ne change.
    local fixed = spline.clone(origin)
    for i = 40, 79 do
      fixed.extra[i].v[F.sideLeft], fixed.extra[i].v[F.sideRight] = 6, 6
    end
    local b = bundleOf(fixed)
    local ctx = ctxOf(b, origin)
    local L = geometry.line(fixed, true)
    local nb =
      assert(f03.apply(b, { id = 'D03', fixId = 'F03', where = { sFrom = 0, sTo = L.s[fixed.n - 1] } }, ctx, 1))
    t.ok(nb.fast.n ~= fixed.n, 'tout le tour rééchantillonné')
    local wmax = 0
    for i = 0, nb.fast.n - 1 do
      local v = nb.fast.extra[i].v
      wmax = math.max(wmax, v[F.sideLeft] + v[F.sideRight])
    end
    t.ok(wmax < 12.5, 'bords corrigés gardés après F03 : largeur max ' .. wmax)
    -- Lissage sur le passage corrigé : distances recalculées, bords corrigés gardés.
    local b2 = bundleOf(fixed)
    local nb2 = assert(
      f04.apply(b2, { id = 'D04', fixId = 'F04', where = { sFrom = L.s[45], sTo = L.s[75] } }, ctxOf(b2, origin), 1)
    )
    for i = 40, 79 do
      local v = nb2.fast.extra[i].v
      t.ok(v[F.sideLeft] + v[F.sideRight] < 12.5, 'F04 point ' .. i)
    end
    -- Document égal à l'origine : référence d'origine, comportement inchangé.
    local bo = bundleOf(origin)
    t.eq(ctxOf(bo, origin).edges.sideMargin, nil)
    -- Écran Diagnostic : correction appliquée, analyse pas encore refaite. Le contexte de l'ancienne analyse décrit
    -- l'ancien document ; celui qui sert à la correction suivante doit être refait (workspace.fresh).
    local workspace = require('src/core/workspace')
    local ws = workspace.new({ loaded = { fast = origin, hints = hints.read('') }, layout = {} })
    workspace.analyse(ws)
    workspace.commit(ws, { key = 'x' }, { fast = fixed, hints = ws.bundle.hints })
    t.eq(workspace.fresh(ws), false)
    local cx = workspace.fresh(ws) and ws.result.ctx or workspace.context(ws)
    local nb3 =
      assert(f03.apply(ws.bundle, { id = 'D03', fixId = 'F03', where = { sFrom = 0, sTo = L.s[fixed.n - 1] } }, cx, 1))
    local w3 = 0
    for i = 0, nb3.fast.n - 1 do
      local v = nb3.fast.extra[i].v
      w3 = math.max(w3, v[F.sideLeft] + v[F.sideRight])
    end
    t.ok(w3 < 12.5, 'contexte refait après la correction : largeur max ' .. w3)
  end)
end
