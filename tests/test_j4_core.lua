-- Socle de J4 : modèle de vitesse, primitives d'édition, pile d'annulation, moteur du diagnostic.
local t = require('tests/lib')
local synth = require('tests/synth')
local spline = require('src/core/spline_io')
local geometry = require('src/core/geometry')
local speed = require('src/core/speed_model')
local edit = require('src/core/edit')
local commands = require('src/core/commands')
local diagnostics = require('src/core/diagnostics')
local hints = require('src/core/hints_io')

local F = spline.F

local function stadiumDoc(o)
  return synth.doc(synth.stadium(300, 60, 2.5), o)
end

return function(test)
  test('modèle de vitesse : virage lent, ligne droite rapide, freinage borné', function()
    local doc = stadiumDoc()
    local line = geometry.line(doc, true)
    local prof = speed.profile(line, 'gt3')
    -- Dans le demi-cercle de 60 m : v ≈ sqrt(1,7 g × 60).
    local vCorner = math.sqrt(1.7 * speed.G * 60)
    local i, _ = line:locate(300 + 60 * math.pi / 2) -- milieu du premier virage
    t.near(prof.v[i], vCorner, 1.0, 'vitesse au milieu du virage')
    -- Ligne droite plus rapide qu'au virage, jamais au-dessus du plafond.
    local maxV = 0
    for j = 0, line.n - 1 do
      maxV = math.max(maxV, prof.v[j])
      t.ok(prof.ax[j] <= speed.CATS.gt3.aLong + 1e-6, 'accélération bornée')
      t.ok(prof.ax[j] >= -speed.CATS.gt3.dMax - 1e-6, 'freinage borné')
    end
    t.ok(maxV > vCorner + 5 and maxV <= speed.V_CAP_MS)
    -- F1 plus rapide que tourisme.
    local f1 = speed.profile(line, 'f1')
    local tour = speed.profile(line, 'touring')
    t.ok(speed.lapTime(line, f1) < speed.lapTime(line, prof))
    t.ok(speed.lapTime(line, prof) < speed.lapTime(line, tour))
    t.raises(function()
      speed.profile(line, 'karting')
    end, 'catégorie inconnue')
  end)

  test('modèle de vitesse : bonus DRS pour F1 seulement', function()
    local doc = synth.doc(synth.stadium(1200, 60, 2.5))
    local line = geometry.line(doc, true)
    local drs = { { start = 0.05, finish = 0.30 } }
    local a = speed.profile(line, 'f1')
    local b = speed.profile(line, 'f1', { drs = drs })
    local g1, g2 = speed.profile(line, 'gt3'), speed.profile(line, 'gt3', { drs = drs })
    local up, same = false, true
    for j = 0, line.n - 1 do
      up = up or b.v[j] > a.v[j] + 1
      same = same and math.abs(g1.v[j] - g2.v[j]) < 1e-9
    end
    t.ok(up or a.v[0] >= speed.V_CAP_MS, 'F1 plus rapide avec DRS')
    t.ok(same, 'GT3 inchangé')
  end)

  test('accélération demandée par la vitesse enregistrée', function()
    local pts = {}
    for i = 0, 99 do
      pts[#pts + 1] = { x = i * 2, z = 0, speed = 20 + i * 0.2 }
    end
    local doc = synth.doc(pts)
    local line = geometry.line(doc, false)
    local a = speed.demanded(line, function(i)
      return doc.extra[i].v[F.speed]
    end, 20)
    -- v² croît : a = (v1² − v0²) / 2d, positive.
    t.ok(a[10] > 0)
    local v0, v1 = doc.extra[10].v[F.speed], doc.extra[20].v[F.speed]
    t.near(a[10], (v1 * v1 - v0 * v0) / (2 * 20), 0.05)
  end)

  test('édition : lissage borné à la fenêtre, champs dérivés recalculés', function()
    local doc = stadiumDoc()
    local orig = spline.clone(doc)
    -- Point écarté de 3 m : cassure.
    local line = geometry.line(doc, true)
    edit.shiftLateral(doc, line, 40, 3)
    local idx = {}
    for i = 30, 50 do
      idx[#idx + 1] = i
    end
    edit.smooth(doc, true, idx)
    -- Hors fenêtre : octets identiques.
    for i = 0, doc.n - 1 do
      if i < 30 or i > 50 then
        t.eq(doc.points[i].x, orig.points[i].x, 'x hors fenêtre ' .. i)
        t.eq(doc.points[i].z, orig.points[i].z, 'z hors fenêtre ' .. i)
      end
    end
    -- Le point écarté s'est rapproché de sa place.
    local d0 = math.abs(doc.points[40].x - orig.points[40].x) + math.abs(doc.points[40].z - orig.points[40].z)
    t.ok(d0 < 3, 'lissé')
    -- Abscisse cumulée cohérente et id séquentiels.
    for i = 1, doc.n - 1 do
      local a, b = doc.points[i - 1], doc.points[i]
      local d = math.sqrt((b.x - a.x) ^ 2 + (b.y - a.y) ^ 2 + (b.z - a.z) ^ 2)
      t.near(b.length - a.length, d, 1e-3, 'length ' .. i)
      t.eq(b.id, i)
    end
    -- forward unitaire autour des points touchés ; champs non confirmés intacts.
    for i = 29, 51 do
      local e = doc.extra[i].v
      t.near(e[F.forwardX] ^ 2 + e[F.forwardY] ^ 2 + e[F.forwardZ] ^ 2, 1, 1e-4)
      t.eq(e[F.direction], orig.extra[i].v[F.direction])
      t.eq(e[F.length], orig.extra[i].v[F.length])
      t.eq(e[F.speed], orig.extra[i].v[F.speed])
    end
  end)

  test('édition : radius recalculé positif, 0 laissé à 0', function()
    local doc = stadiumDoc()
    for i = 0, doc.n - 1 do
      doc.extra[i].v[F.radius] = 50
    end
    doc.extra[5].v[F.radius] = 0
    edit.refresh(doc, true, 0, doc.n - 1)
    local i = geometry.line(doc, true):locate(300 + 60 * math.pi / 2)
    t.near(doc.extra[i].v[F.radius], 60, 0.5, 'rayon du virage')
    t.eq(doc.extra[5].v[F.radius], 0, 'champ vide gardé vide')
    t.eq(doc.extra[2].v[F.radius], edit.RADIUS_STRAIGHT_M, 'ligne droite')
    t.near(edit.falloff(0, 10), 1, 1e-12)
    t.near(edit.falloff(10, 10), 0, 1e-12)
    t.near(edit.falloff(5, 10), 0.5, 1e-12)
  end)

  test('édition : distances aux bords recalculées pour un point déplacé', function()
    local doc = stadiumDoc({ side = 6 })
    local ctx = diagnostics.context({ fast = doc, hints = hints.read('') }, { drs = {} })
    local d = spline.clone(doc)
    local line = geometry.line(d, true)
    edit.shiftLateral(d, line, 20, 1)
    edit.refresh(d, true, 20, 20, ctx.edges)
    t.near(d.extra[20].v[F.sideLeft], 5, 0.05, 'bord côté sideLeft')
    t.near(d.extra[20].v[F.sideRight], 7, 0.05, 'bord côté sideRight')
    t.eq(d.extra[21].v[F.sideLeft], doc.extra[21].v[F.sideLeft], 'voisin intact')
    -- Au-delà du bord : 0, jamais négatif.
    edit.shiftLateral(d, line, 40, 8)
    edit.refresh(d, true, 40, 40, ctx.edges)
    t.eq(d.extra[40].v[F.sideLeft], 0)
  end)

  test('commandes : annuler et rétablir exactement, octets identiques', function()
    local doc = stadiumDoc()
    local b0 = { fast = doc, pit = nil, hints = hints.read('') }
    local stack = commands.stack()
    local d1 = spline.clone(doc)
    local line = geometry.line(d1, true)
    edit.shiftLateral(d1, line, 100, 1.5)
    edit.refresh(d1, true, 100, 100)
    local b1 = stack:push({ key = 'x' }, b0, { fast = d1, hints = b0.hints })
    t.ok(stack:canUndo())
    local cmd = stack:peek()
    t.ok(cmd.bytes < 2 * doc.n * (spline.POINT_SIZE + spline.EXTRA_SIZE), 'plage seulement')
    local back = stack:undo(b1)
    t.eq(spline.write(back.fast), spline.write(doc), 'annulation exacte')
    local again = stack:redo(back)
    t.eq(spline.write(again.fast), spline.write(d1), 'rétablissement exact')
    -- Changement du nombre de points : documents entiers.
    local short = synth.doc(synth.stadium(200, 60, 2.5))
    local b2 = stack:push({ key = 'y' }, again, { fast = short, hints = again.hints })
    local u = stack:undo(b2)
    t.eq(spline.write(u.fast), spline.write(d1))
    -- Consignes.
    local h2 = hints.read('[HINT_0]\nSTART=0.1\nEND=0.2\nVALUE=0.9\n')
    local b3 = stack:push({ key = 'z' }, u, { fast = u.fast, hints = h2 })
    t.eq(stack:undo(b3).hints, u.hints)
    -- Rien de changé : pas de commande.
    local _, changed = stack:push({ key = 'w' }, u, { fast = u.fast, hints = u.hints })
    t.eq(changed, false)
  end)

  test('commandes : limites de niveaux et de mémoire', function()
    local doc = stadiumDoc()
    local stack = commands.stack()
    local cur = { fast = doc, hints = hints.read('') }
    local old = commands.MAX_LEVELS
    commands.MAX_LEVELS = 5
    for k = 1, 8 do
      local d = spline.clone(cur.fast)
      d.points[k].x = d.points[k].x + 1
      cur = stack:push({ key = 'k' }, cur, { fast = d, hints = cur.hints })
    end
    commands.MAX_LEVELS = old
    t.eq(#stack.undoList, 5)
    local oldB = commands.BUDGET_BYTES
    commands.BUDGET_BYTES = 1
    local d = spline.clone(cur.fast)
    d.points[50].x = 0
    stack:push({ key = 'k' }, cur, { fast = d, hints = cur.hints })
    commands.BUDGET_BYTES = oldB
    t.eq(#stack.undoList, 1, 'la plus récente est toujours gardée')
  end)

  test('diagnostic : contexte, bords, score, contrôle en erreur isolé', function()
    local doc = stadiumDoc({ side = 6 })
    local bundle = { fast = doc, hints = hints.read('') }
    local ctx = diagnostics.context(bundle, { drs = {} })
    t.ok(ctx.fast and ctx.edges)
    -- Point de la ligne : 6 m de marge de chaque côté.
    local x, _, z = ctx.fast:pos(10)
    local _, ml, mr = ctx.edges.margin(x, z)
    t.near(ml, 6, 0.05)
    t.near(mr, 6, 0.05)
    t.eq(diagnostics.score({ { severity = 'grave' }, { severity = 'review' }, { severity = 'advice' } }), 79)
    t.eq(diagnostics.score({}), 100)
    local many = {}
    for i = 1, 20 do
      many[i] = { severity = 'grave' }
    end
    t.eq(diagnostics.score(many), 0)
    t.eq(diagnostics.uid('D04', 'fast_lane', 1234.4), 'D04:fast_lane:1230')
    -- Un contrôle qui lève une erreur est « non évalué », les autres continuent.
    package.loaded['src/core/diagnostics/d99'] = {
      check = function()
        error('boum')
      end,
    }
    package.loaded['src/core/diagnostics/d98'] = {
      check = function(_, c)
        return {
          { severity = 'grave', file = 'fast_lane', where = { sFrom = 10, sTo = 20 } },
          { severity = 'review', file = 'fast_lane', where = { sFrom = 500, sTo = 510 }, cats = { 'f1' } },
        },
          nil,
          c
      end,
    }
    local r = diagnostics.run(bundle, ctx, nil, { 'D99', 'D98' })
    t.eq(
      #r.skipped,
      1,
      r.skipped[2]
        and (
          r.skipped[1].id
          .. ' '
          .. r.skipped[1].reason.key
          .. ' '
          .. r.skipped[2].id
          .. ' '
          .. r.skipped[2].reason.key
          .. ' '
          .. tostring(r.skipped[2].reason.params and r.skipped[2].reason.params.message)
        )
    )
    t.eq(r.skipped[1].reason.key, 'diag.common.error')
    t.eq(#r.problems, 1, 'catégorie F1 non cochée : masquée')
    t.eq(r.score,nil,'une analyse incomplète ne reçoit pas de note')
    t.eq(r.failed[1], 'D99')
    local ign = diagnostics.run(bundle, ctx, { [r.problems[1].uid] = true }, { 'D98' })
    t.eq(#ign.problems, 0)
    t.eq(#ign.ignored, 1)
    package.loaded['src/core/diagnostics/d99'] = nil
    package.loaded['src/core/diagnostics/d98'] = nil
  end)
end
