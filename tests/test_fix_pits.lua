-- Corrections des stands F08 (ligne blanche) et F09 (raccord) : pour chaque correction, entrée intacte, problème
-- résolu, reste intact, annulable, drapeaux exacts, pas de nouveau problème ni de cassure ; refus ; fixtures réelles.
local t = require('tests/lib')
local synth = require('tests/synth')
local spline = require('src/core/spline_io')
local geometry = require('src/core/geometry')
local hints = require('src/core/hints_io')
local diagnostics = require('src/core/diagnostics')
local commands = require('src/core/commands')
local fixes = require('src/core/fixes/init')
local i18n = require('src/i18n/init')
local d04 = require('src/core/diagnostics/d04')
local d08 = require('src/core/diagnostics/d08')
local d09 = require('src/core/diagnostics/d09')
local f08 = require('src/core/fixes/f08')
local f09 = require('src/core/fixes/f09')

local F = spline.F

-- Variation de cap qu'une correction peut ajouter à un point (au-delà : cassure).
local HEADING_DELTA_MAX_RAD = math.rad(3) -- rad
local TOL_M = 1e-3 -- m, tolérance de position (coordonnées stockées en float32)

local EN, FR = {}, {}
for _, id in ipairs({ 'f08', 'f09' }) do
  for k, v in pairs(require('src/i18n/en/fix/' .. id)) do
    EN[k] = v
  end
  for k, v in pairs(require('src/i18n/fr/fix/' .. id)) do
    FR[k] = v
  end
end

-- Motif de refus : clé connue, tous les paramètres présents.
local function checkReason(r, key)
  t.ok(r and r.key == key, ('refus attendu %s, obtenu %s'):format(key, r and r.key or 'nil'))
  local text = EN[key]
  t.ok(text, 'texte absent : ' .. key)
  for name in text:gmatch('{([%w_]+):?%a*}') do
    t.ok(r.params and type(r.params[name]) == 'number', ('paramètre %s absent pour %s'):format(name, key))
  end
end

local function bytes(doc)
  return spline.write(doc)
end

-- Voie des stands ouverte de (x0, z0) à (x1, z1), bossue de `bump` m vers −z, pas 2,5 m (comme test_diag_pits).
local function pitPts(x0, z0, x1, z1, bump)
  local len = math.sqrt((x1 - x0) ^ 2 + (z1 - z0) ^ 2)
  local n = math.floor(len / 2.5 + 0.5)
  local pts = {}
  for k = 0, n do
    local u = k / n
    pts[#pts + 1] = { x = x0 + (x1 - x0) * u, z = z0 + (z1 - z0) * u - (bump or 0) * math.sin(math.pi * u) }
  end
  return pts
end

-- Voie le long de x (pas 2,5 m) dont z suit la fonction zOf(x).
local function lanePts(x1, zOf)
  local pts = {}
  for k = 0, math.floor(x1 / 2.5 + 0.5) do
    local x = k * 2.5
    pts[#pts + 1] = { x = x, z = zOf(x), speed = 15 + k * 0.01 }
  end
  return pts
end

local function ramp(xa, za, xb, zb)
  return function(x)
    if x <= xa then
      return za
    elseif x >= xb then
      return zb
    end
    return za + (zb - za) * (x - xa) / (xb - xa)
  end
end

-- Indices de la ligne d'origine dont l'abscisse est dans la fenêtre annoncée par diff.
local function windowOf(line, diff)
  local i0, i1
  for i = 0, line.n - 1 do
    if line.s[i] >= diff.sFrom - 1e-9 and line.s[i] <= diff.sTo + 1e-9 then
      i0 = i0 or i
      i1 = i
    end
  end
  return i0, i1
end

-- 3. Reste intact : hors de la fenêtre annoncée, positions et bloc extra identiques ; dans la fenêtre, extra identique
-- aussi (le nombre de points ne change pas, aucun champ n'est inventé).
local function checkRest(orig, new, diff)
  t.eq(new.n, orig.n, 'nombre de points')
  local line = geometry.line(orig, false)
  local i0, i1 = windowOf(line, diff)
  t.ok(i0 and i1, 'fenêtre non vide')
  local moved = 0
  for i = 0, orig.n - 1 do
    local a, b = orig.points[i], new.points[i]
    local same = a.x == b.x and a.y == b.y and a.z == b.z
    if i < i0 or i > i1 then
      t.ok(same, 'point hors fenêtre déplacé : ' .. i)
    elseif not same then
      moved = moved + 1
    end
    -- forward (tangente, rôle confirmé) est recalculé autour des points déplacés là où il n'était pas nul
    -- (lignes synthétiques ; il vaut 0 dans les pit_lane réelles, V-03) ; tout le reste est identique.
    local ea, eb = orig.extra[i].v, new.extra[i].v
    for f = 0, 17 do
      local derived = f == F.forwardX or f == F.forwardY or f == F.forwardZ
      if not (derived and i >= i0 - 1 and i <= i1 + 1) then
        t.ok(ea[f] == eb[f], ('champ extra %d modifié au point %d'):format(f, i))
      end
    end
    t.eq(b.id, i, 'id')
  end
  t.ok(moved > 0, 'au moins un point déplacé')
  -- Abscisse cumulée cohérente.
  for i = 1, new.n - 1 do
    local a, b = new.points[i - 1], new.points[i]
    local d = math.sqrt((b.x - a.x) ^ 2 + (b.y - a.y) ^ 2 + (b.z - a.z) ^ 2)
    t.near(b.length - a.length, d, 1e-2, 'length ' .. i)
  end
  return i0, i1
end

-- 6. Pas de cassure : sur la fenêtre (± 1 point), la variation de cap de chaque point ne grandit pas de plus de
-- HEADING_DELTA_MAX_RAD et ne dépasse pas le seuil de D04 si la ligne d'origine ne le dépassait pas.
local function checkHeading(orig, new, i0, i1)
  local a, b = geometry.line(orig, false), geometry.line(new, false)
  local worst = 0
  for i = math.max(1, i0 - 1), math.min(orig.n - 2, i1 + 1) do
    local ha, hb = math.abs(a:headingChange(i)), math.abs(b:headingChange(i))
    worst = math.max(worst, hb - ha)
    t.ok(
      hb - ha <= HEADING_DELTA_MAX_RAD,
      ('cassure au point %d : %.2f° → %.2f°'):format(i, math.deg(ha), math.deg(hb))
    )
    t.ok(hb <= math.max(ha, d04.HEADING_MAX_RAD) + 1e-6, 'cap au-delà du seuil de D04 : ' .. i)
  end
  return worst
end

-- 4. Annulable : la pile d'annulation rend exactement les octets d'origine, puis ceux du résultat.
local function checkUndo(before, after)
  local stack = commands.stack()
  local cur, changed = stack:push({ key = 'fix.test' }, before, after)
  t.ok(changed, 'commande enregistrée')
  local back = stack:undo(cur)
  t.eq(bytes(back.pit), bytes(before.pit), 'annulation exacte')
  local again = stack:redo(back)
  t.eq(bytes(again.pit), bytes(after.pit), 'rétablissement exact')
end

-- 5. Drapeaux.
local function checkDiff(diff)
  t.eq(#diff.files, 1)
  t.eq(diff.files[1], 'pit_lane')
  t.eq(diff.geometryChanged, true)
  t.eq(diff.pointCountChanged, false)
  t.ok(diff.sFrom <= diff.sTo)
end

local function count(list, which)
  local c = 0
  for _, p in ipairs(list or {}) do
    if not which or p.metrics.whiteLine == which or p.metrics.endpoint == which then
      c = c + 1
    end
  end
  return c
end

-- Distance horizontale d'un point à une polyligne.
local function distTo(poly, x, z)
  local best = math.huge
  for k = 1, #poly - 1 do
    local a, b = poly[k], poly[k + 1]
    local ux, uz = b.x - a.x, b.z - a.z
    local l2 = ux * ux + uz * uz
    local s = math.max(0, math.min(1, ((x - a.x) * ux + (z - a.z) * uz) / l2))
    best = math.min(best, math.sqrt((x - a.x - ux * s) ^ 2 + (z - a.z - uz * s) ^ 2))
  end
  return best
end

-- Les six vérifications communes ; renvoie nb, diff, fenêtre.
local function checkAll(bundle, nb, diff)
  checkDiff(diff)
  local i0, i1 = checkRest(bundle.pit, nb.pit, diff)
  checkUndo(bundle, nb)
  local worst = checkHeading(bundle.pit, nb.pit, i0, i1)
  t.eq(nb.fast, bundle.fast, 'fast_lane partagée, non modifiée')
  t.eq(nb.hints, bundle.hints, 'consignes partagées')
  return i0, i1, worst
end

local function apply(mod, bundle, problem, ctx, intensity)
  local before = { pit = bytes(bundle.pit), fast = bundle.fast and bytes(bundle.fast) }
  local c = os.clock()
  local nb, diff = mod.apply(bundle, problem, ctx, intensity)
  local dt = os.clock() - c
  -- 1. Entrée intacte.
  t.eq(bytes(bundle.pit), before.pit, 'pit_lane d’entrée modifiée')
  if bundle.fast then
    t.eq(bytes(bundle.fast), before.fast, 'fast_lane d’entrée modifiée')
  end
  return nb, diff, dt
end

-- Lignes blanches posées le long de fast_lane, à `off` m du côté de la normale gauche, de fsA à fsB (pas 10 m).
local function alongFast(fast, fsA, fsB, off)
  local pts = {}
  for fs = fsA, fsB, 10 do
    local x, _, z = fast:pointAt(fs)
    local nx, nz = fast:leftNormal(fast:locate(fs))
    pts[#pts + 1] = { x = x + nx * off, z = z + nz * off }
  end
  return pts
end

-- Écart (m) entre une extrémité de pit_lane et fast_lane, mesuré comme D09.
local function d09Gap(ctx, endpoint)
  local x, _, z = ctx.pit:pos(endpoint == 'entry' and 0 or ctx.pit.n - 1)
  return ctx.fast:project(x, z).dist
end

local function fixture(dir)
  local base = 'tests/fixtures/' .. dir .. '/ai/'
  return {
    fast = assert(spline.read(t.readFile(base .. 'fast_lane.ai'))),
    pit = assert(spline.read(t.readFile(base .. 'pit_lane.ai'))),
    hints = hints.read(nil),
  }
end

return function(test)
  test(
    'textes : mêmes clés et paramètres en anglais et en français, aucun côté nommé, apostrophes typographiques',
    function()
      for k, v in pairs(EN) do
        t.ok(FR[k], 'clé absente en français : ' .. k)
        t.eq(i18n.placeholders(FR[k]), i18n.placeholders(v), 'paramètres de ' .. k)
      end
      for k in pairs(FR) do
        t.ok(EN[k], 'clé absente en anglais : ' .. k)
      end
      for _, tab in ipairs({ EN, FR }) do
        for k, v in pairs(tab) do
          local low = v:lower()
          for _, w in ipairs({ 'gauche', 'droite', 'left', 'right' }) do
            t.ok(not low:find(w, 1, true), ('« %s » dans %s'):format(w, k))
          end
          t.ok(not v:find("'", 1, true) or tab == EN, 'apostrophe droite dans le texte français ' .. k)
          -- Unités écrites par le formateur seulement.
          t.ok(not v:find('%d ?m[%s%.,;)]') and not v:find('km/h', 1, true), 'unité en dur dans ' .. k)
        end
      end
      for _, id in ipairs({ 'F08', 'F09' }) do
        t.ok(EN['fix.' .. id .. '.desc'] and i18n.placeholders(EN['fix.' .. id .. '.desc']) == '', id .. ' : desc')
        t.ok(fixes.get(id), id .. ' : correction chargée par le registre')
      end
    end
  )

  -- F09 -------------------------------------------------------------------------------------------------------------

  test('F09 entrée : raccord résolu, reste intact, annulable, sans cassure', function()
    local fast = synth.doc(synth.stadium(300, 60, 2.5)) -- ligne droite basse : z = −60
    local pit = synth.doc(pitPts(20, -62, 280, -60, 10))
    local bundle = { fast = fast, pit = pit, hints = hints.read(nil) }
    local ctx = diagnostics.context(bundle, {})
    local probs = d09.check(bundle, ctx)
    t.eq(#probs, 1)
    t.eq(probs[1].metrics.endpoint, 'entry')
    -- Par le registre, comme l'interface.
    local c = os.clock()
    local nb, diff = fixes.apply(probs[1], bundle, ctx, 1)
    local dt = os.clock() - c
    t.ok(nb, diff and diff.key)
    local i0, i1 = checkAll(bundle, nb, diff)
    t.eq(i0, 0, 'fenêtre depuis le premier point')
    t.ok(diff.sTo < d09.JOIN_M and diff.sTo > d09.JOIN_M - 2.5, 'fenêtre de 30 m')
    -- 2. Résolu : l'extrémité est sur fast_lane.
    local nctx = diagnostics.context(nb, {})
    t.eq(#d09.check(nb, nctx), 0, 'D09 relancé')
    local x, _, z = nctx.pit:pos(0)
    t.near(nctx.fast:project(x, z).dist, 0, TOL_M)
    -- Le point à 15 m (milieu) a bougé de la moitié du décalage : atténuation en cosinus.
    local mid = 6
    local sMid = geometry.line(pit, false).s[mid]
    t.near(nb.pit.points[mid].z - pit.points[mid].z, 2 * 0.5 * (1 + math.cos(math.pi * sMid / 30)), 1e-3)
    -- Hauteur : sur fast_lane aussi (0 ici).
    t.near(nb.pit.points[0].y, 0, 1e-6)
    io.write(('  [fix_pits] F09 synthétique entrée : %d points déplacés, %.4f s\n'):format(i1 - i0 + 1, dt))
  end)

  test('F09 sortie, intensité partielle, sortie déjà raccordée laissée telle quelle', function()
    local fast = synth.doc(synth.stadium(300, 60, 2.5))
    local pit = synth.doc(pitPts(20, -60, 280, -63, 10))
    local bundle = { fast = fast, pit = pit, hints = hints.read(nil) }
    local ctx = diagnostics.context(bundle, {})
    local probs = d09.check(bundle, ctx)
    t.eq(#probs, 1)
    t.eq(probs[1].metrics.endpoint, 'exit')
    local nb, diff = apply(f09, bundle, probs[1], ctx, 1)
    local i0, i1 = checkAll(bundle, nb, diff)
    t.eq(i1, pit.n - 1, 'fenêtre jusqu’au dernier point')
    t.ok(i0 > 0)
    local nctx = diagnostics.context(nb, {})
    t.eq(#d09.check(nb, nctx), 0, 'D09 relancé')
    -- Entrée intacte (premier point identique).
    t.eq(nb.pit.points[0].x, pit.points[0].x)
    -- Intensité 0,5 : la moitié du décalage.
    local half = apply(f09, bundle, probs[1], ctx, 0.5)
    local n = pit.n
    t.near(half.pit.points[n - 1].z - pit.points[n - 1].z, 1.5, 1e-3)
    -- Contexte absent : vues recalculées, même résultat.
    local nb2 = apply(f09, bundle, probs[1], nil, 1)
    t.eq(bytes(nb2.pit), bytes(nb.pit))
  end)

  test('F09 : refus propres', function()
    local fast = synth.doc(synth.stadium(300, 60, 2.5))
    local pit = synth.doc(pitPts(20, -62, 280, -60, 10))
    local p = { metrics = { endpoint = 'entry' } }
    local _, r = f09.apply({ fast = fast, hints = hints.read(nil) }, p, {}, 1)
    checkReason(r, 'fix.F09.noPit')
    _, r = f09.apply({ pit = pit, hints = hints.read(nil) }, p, {}, 1)
    checkReason(r, 'fix.F09.noFast')
    _, r = f09.apply({ fast = fast, pit = pit }, { metrics = {} }, {}, 1)
    checkReason(r, 'fix.F09.badProblem')
    -- Voie de 50 points espacés de 1 m (49 m < 2 × 30 m).
    local tiny = {}
    for k = 0, 49 do
      tiny[#tiny + 1] = { x = 20 + k, z = -62 }
    end
    _, r = f09.apply({ fast = fast, pit = synth.doc(tiny) }, p, {}, 1)
    checkReason(r, 'fix.F09.tooShort')
    -- Entrée à 25 m de la ligne de course : un raccord sur 30 m ferait une cassure ; refus, entrée intacte.
    local wide = synth.doc(pitPts(20, -85, 280, -60, 10))
    local before = bytes(wide)
    local nb
    nb, r = f09.apply({ fast = fast, pit = wide }, p, {}, 1)
    t.eq(nb, nil)
    checkReason(r, 'fix.F09.kink')
    t.near(r.params.gap, 25, 1e-3)
    t.eq(bytes(wide), before)
  end)

  test('F09 fixtures réelles : les trois raccords Kunos signalés sont réparés', function()
    local cases = {
      { dir = 'ks_laguna_seca', endpoint = 'entry', gap = 1.38 },
      { dir = 'ks_brands_hatch/gp', endpoint = 'entry', gap = 1.08 },
      { dir = 'ks_vallelunga/extended_circuit', endpoint = 'exit', gap = 1.75 },
    }
    for _, cs in ipairs(cases) do
      local bundle = fixture(cs.dir)
      local ctx = diagnostics.context(bundle, {})
      local probs = d09.check(bundle, ctx)
      t.eq(#probs, 1, cs.dir .. ' : un raccord signalé')
      local p = probs[1]
      t.eq(p.metrics.endpoint, cs.endpoint, cs.dir)
      t.near(p.metrics.gap, cs.gap, 0.01, cs.dir)
      local nb, diff, dt = apply(f09, bundle, p, ctx, 1)
      t.ok(nb, cs.dir .. ' : ' .. tostring(diff and diff.key))
      local i0, i1, worst = checkAll(bundle, nb, diff)
      local nctx = diagnostics.context(nb, {})
      t.eq(#d09.check(nb, nctx), 0, cs.dir .. ' : D09 relancé')
      -- Pas de nouveau problème : D08 (ligne blanche loin de tout) et l'autre extrémité inchangée.
      nctx.game.whiteLines = { entry = { { x = 1e6, z = 1e6 }, { x = 1e6 + 10, z = 1e6 } } }
      t.eq(#d08.check(nb, nctx), 0)
      local e = cs.endpoint == 'entry' and nb.pit.n - 1 or 0
      t.eq(nb.pit.points[e].x, bundle.pit.points[e].x, cs.dir .. ' : autre extrémité')
      io.write(
        ('  [fix_pits] F09 %-32s %s %.2f m → %.4f m, %d points, cap ajouté max %.2f°, %.4f s\n'):format(
          cs.dir,
          cs.endpoint,
          p.metrics.gap,
          d09Gap(nctx, cs.endpoint),
          i1 - i0 + 1,
          math.deg(worst),
          dt
        )
      )
    end
  end)

  -- F08 -------------------------------------------------------------------------------------------------------------

  -- Sortie : la voie vient des stands (z = 4), coupe la ligne blanche z = 1 vers x = 110 et file sur la piste
  -- (z = −3) ; la ligne blanche va de x = 60 à x = 250.
  local function exitCase(reverse)
    local pit = synth.doc(lanePts(450, ramp(80, 4, 150, -3)))
    local wl = { { x = 60, z = 1 }, { x = 250, z = 1 } }
    if reverse then
      wl = { wl[2], wl[1] }
    end
    local bundle = { pit = pit, hints = hints.read(nil) }
    local ctx = diagnostics.context(bundle, {}, { game = { whiteLines = { exit = wl } } })
    return bundle, ctx, wl
  end

  test('F08 sortie : la voie reste côté stands jusqu’à la fin de la ligne blanche, raccord ≥ 60 m', function()
    local bundle, ctx, wl = exitCase(false)
    local probs = d08.check(bundle, ctx)
    t.eq(#probs, 1, 'franchissement signalé')
    local nb, diff, dt = apply(f08, bundle, probs[1], ctx, 1)
    t.ok(nb, diff and diff.key)
    local i0, i1, worst = checkAll(bundle, nb, diff)
    -- 2. Résolu.
    local nctx = diagnostics.context(nb, {}, { game = ctx.game })
    t.eq(#d08.check(nb, nctx), 0, 'D08 relancé')
    -- Côté stands (z > 1), à CLEARANCE_M au moins, sur toute la longueur de la ligne blanche.
    for i = 0, nb.pit.n - 1 do
      local q = nb.pit.points[i]
      if q.x >= 60 and q.x <= 250 then
        t.ok(q.z >= 1 + f08.CLEARANCE_M - TOL_M, ('point %d à %.3f de la ligne'):format(i, q.z - 1))
      end
    end
    -- Raccord : de la fin de la ligne blanche (x = 250) au dernier point déplacé, au moins 60 m le long de la voie.
    local line = geometry.line(nb.pit, false)
    local iEnd = 100 -- x = 250
    t.eq(bundle.pit.points[iEnd].x, 250)
    t.ok(line.s[i1] - line.s[iEnd] >= f08.RACCORD_MIN_M - 2.5, 'raccord ≥ 60 m')
    t.ok(nb.pit.points[i1 + 1].z == bundle.pit.points[i1 + 1].z, 'au-delà du raccord : ligne d’origine')
    -- Avant la ligne blanche, la voie (à 3 m, dans la transition douce) ne bouge que de quelques centimètres, et son
    -- premier point jamais.
    t.ok(i0 >= 1)
    for i = i0, 20 do
      t.ok(math.abs(nb.pit.points[i].z - bundle.pit.points[i].z) < 0.05, 'amorce douce ' .. i)
    end
    -- Ligne blanche tracée dans l'autre sens : même résultat.
    local b2, c2 = exitCase(true)
    local nb2 = apply(f08, b2, d08.check(b2, c2)[1], c2, 1)
    t.eq(bytes(nb2.pit), bytes(nb.pit), 'orientation de la polyligne sans effet')
    -- Intensité ignorée (une correction partielle laisserait la ligne franchie).
    local nb3 = apply(f08, bundle, probs[1], ctx, 0.3)
    t.eq(bytes(nb3.pit), bytes(nb.pit))
    t.ok(distTo(wl, nb.pit.points[60].x, nb.pit.points[60].z) >= f08.CLEARANCE_M - TOL_M)
    io.write(
      ('  [fix_pits] F08 synthétique sortie : %d points, cap ajouté max %.2f°, %.4f s\n'):format(
        i1 - i0 + 1,
        math.deg(worst),
        dt
      )
    )
  end)

  test('F08 entrée : la voie passe côté stands avant le début de la ligne blanche, raccord ≥ 60 m', function()
    -- La voie arrive de la piste (z = −3) et ne rejoint les stands (z = 4) qu'après x = 290 ; ligne blanche z = 1
    -- de x = 150 à x = 400.
    local pit = synth.doc(lanePts(500, ramp(250, -3, 320, 4)))
    local bundle = { pit = pit, hints = hints.read(nil) }
    local ctx = diagnostics.context(bundle, {}, {
      game = {
        whiteLines = {
          entry = { { x = 150, z = 1 }, { x = 280, z = 1 }, { x = 400, z = 1.5 } },
          exit = { { x = 0, z = 30 }, { x = 500, z = 30 } }, -- loin : jamais touchée
        },
      },
    })
    local probs = d08.check(bundle, ctx)
    t.eq(#probs, 1)
    t.eq(probs[1].metrics.whiteLine, 'entry')
    local nb, diff, dt = apply(f08, bundle, probs[1], ctx, 1)
    t.ok(nb, diff and diff.key)
    local i0, i1, worst = checkAll(bundle, nb, diff)
    t.eq(#d08.check(nb, diagnostics.context(nb, {}, { game = ctx.game })), 0, 'D08 relancé')
    for i = 0, nb.pit.n - 1 do
      local q = nb.pit.points[i]
      if q.x >= 150 and q.x <= 400 then
        t.ok(
          distTo(ctx.game.whiteLines.entry, q.x, q.z) >= f08.CLEARANCE_M - TOL_M and q.z > 1,
          ('point %d trop près de la ligne blanche'):format(i)
        )
      end
    end
    -- Raccord avant le début de la ligne blanche (x = 150, point 60).
    local line = geometry.line(nb.pit, false)
    t.ok(line.s[60] - line.s[i0] >= f08.RACCORD_MIN_M - 2.5, 'raccord ≥ 60 m')
    t.ok(diff.sFrom > 0 and diff.sTo < geometry.line(pit, false).s[pit.n - 1])
    io.write(
      ('  [fix_pits] F08 synthétique entrée : %d points, cap ajouté max %.2f°, %.4f s\n'):format(
        i1 - i0 + 1,
        math.deg(worst),
        dt
      )
    )
  end)

  test('F08 : refus propres, rien de modifié', function()
    local bundle, ctx = exitCase(false)
    local p = d08.check(bundle, ctx)[1]
    local function refuse(key, b, c, prob)
      b = b or bundle
      local before = b.pit and bytes(b.pit)
      local nb, r = f08.apply(b, prob or p, c or ctx, 1)
      t.eq(nb, nil, key)
      checkReason(r, key)
      t.eq(b.pit and bytes(b.pit), before)
    end
    refuse('fix.F08.noPit', { hints = hints.read(nil) })
    refuse('fix.F08.noWhiteLines', nil, { pit = ctx.pit, game = {} })
    refuse('fix.F08.noWhiteLines', nil, { pit = ctx.pit })
    refuse(
      'fix.F08.noWhiteLines',
      nil,
      { game = { whiteLines = { exit = { { x = 0 / 0, z = 0 }, { x = 1, z = 1 } } } } }
    )
    refuse('fix.F08.noWhiteLines', nil, { game = { whiteLines = { exit = { { x = 1, z = 1 }, { x = 1, z = 1 } } } } })
    refuse('fix.F08.badProblem', nil, nil, { metrics = {} })
    refuse('fix.F08.notCrossed', nil, { game = { whiteLines = { exit = { { x = 0, z = 50 }, { x = 300, z = 50 } } } } })
    -- Ligne blanche en travers de la voie.
    refuse('fix.F08.across', nil, { game = { whiteLines = { exit = { { x = 110, z = -10 }, { x = 110, z = 10 } } } } })
    -- Ligne blanche jusqu'à 20 m de la fin de la voie : pas de place pour 60 m de raccord.
    local _, r = f08.apply(bundle, p, { game = { whiteLines = { exit = { { x = 60, z = 1 }, { x = 430, z = 1 } } } } })
    checkReason(r, 'fix.F08.noRoom')
    t.near(r.params.have, 20, 1e-6)
    t.eq(r.params.need, f08.RACCORD_MIN_M)
    -- Entrée commençant à 30 m du début de la voie.
    local entry = synth.doc(lanePts(500, ramp(40, -3, 110, 4)))
    local be = { pit = entry, hints = hints.read(nil) }
    local ce = diagnostics.context(
      be,
      {},
      { game = { whiteLines = { entry = { { x = 30, z = 1 }, { x = 300, z = 1 } } } } }
    )
    local pe = d08.check(be, ce)[1]
    t.ok(pe)
    _, r = f08.apply(be, pe, ce)
    checkReason(r, 'fix.F08.noRoom')
    t.near(r.params.have, 30, 1e-6)
    -- Voie qui s'éloigne de 25 m de la ligne blanche après l'avoir coupée : déplacement > MAX_PUSH_M.
    local far = synth.doc(lanePts(450, ramp(80, 4, 150, -25)))
    local bf = { pit = far, hints = hints.read(nil) }
    local cf = diagnostics.context(bf, {}, { game = ctx.game })
    refuse('fix.F08.tooFar', bf, cf, d08.check(bf, cf)[1])
    -- Ligne d'entrée (courte, côté stands) que la voie d'origine ne coupe pas mais que la correction de la sortie
    -- viendrait couper : refus par le contrôle final.
    local trap = {
      exit = { { x = 60, z = 1 }, { x = 250, z = 1 } },
      entry = { { x = 200, z = 2 }, { x = 200, z = 3 } },
    }
    t.eq(count(d08.check(bundle, { pit = ctx.pit, game = { whiteLines = trap } }), 'entry'), 0)
    refuse('fix.F08.unresolved', nil, { game = { whiteLines = trap } })
  end)

  test('F08 fixture réelle : lignes blanches synthétiques le long de la voie des stands de Laguna Seca', function()
    local bundle = fixture('ks_laguna_seca')
    local ctx = diagnostics.context(bundle, {})
    local d09Before = d09.check(bundle, ctx)
    -- Sortie : la voie rejoint la ligne de course vers fs ≈ 680 ; ligne blanche à 3 m côté stands, de fs 640 à 760.
    -- Entrée : la voie quitte la ligne de course vers fs ≈ 3070 ; ligne blanche à 3 m côté stands, de fs 3060 à 3160.
    ctx.game.whiteLines = {
      exit = alongFast(ctx.fast, 640, 760, 3),
      entry = alongFast(ctx.fast, 3060, 3160, 3),
    }
    local probs = d08.check(bundle, ctx)
    t.eq(count(probs, 'exit'), 1, 'franchissement de la sortie signalé')
    t.eq(count(probs, 'entry'), 1, 'franchissement de l’entrée signalé')
    local cur = bundle
    local stack = commands.stack()
    for _, which in ipairs({ 'exit', 'entry' }) do
      local cctx = diagnostics.context(cur, {}, { game = ctx.game })
      local p
      for _, q in ipairs(d08.check(cur, cctx)) do
        if q.metrics.whiteLine == which then
          p = q
        end
      end
      t.ok(p, which)
      local nb, diff, dt = apply(f08, cur, p, cctx, 1)
      t.ok(nb, which .. ' : ' .. tostring(diff and diff.key))
      local i0, i1, worst = checkAll(cur, nb, diff)
      local nctx = diagnostics.context(nb, {}, { game = ctx.game })
      t.eq(count(d08.check(nb, nctx), which), 0, which .. ' : D08 relancé')
      -- Pas de nouveau problème : D09 identique (extrémités immobiles).
      local d09After = d09.check(nb, nctx)
      t.eq(#d09After, #d09Before, 'D09 inchangé')
      for k, q in ipairs(d09After) do
        t.near(q.metrics.gap, d09Before[k].metrics.gap, 1e-9)
      end
      -- Points le long de la ligne blanche : au moins CLEARANCE_M.
      local wl = ctx.game.whiteLines[which]
      for i = i0, i1 do
        local q = nb.pit.points[i]
        local d = distTo(wl, q.x, q.z)
        t.ok(d >= f08.CLEARANCE_M - TOL_M, ('%s : point %d à %.3f m'):format(which, i, d))
      end
      io.write(
        ('  [fix_pits] F08 Laguna Seca %-5s : %d points (%.0f–%.0f m), cap ajouté max %.2f°, %.4f s\n'):format(
          which,
          i1 - i0 + 1,
          diff.sFrom,
          diff.sTo,
          math.deg(worst),
          dt
        )
      )
      cur = stack:push({ key = 'fix.F08' }, cur, nb)
    end
    t.eq(#d08.check(cur, diagnostics.context(cur, {}, { game = ctx.game })), 0, 'plus aucun franchissement')
    -- Les deux corrections s'annulent en deux pas, jusqu'aux octets d'origine.
    local back = stack:undo(stack:undo(cur))
    t.eq(bytes(back.pit), bytes(bundle.pit), 'deux annulations')
  end)
end
