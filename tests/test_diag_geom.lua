-- Contrôles géométriques et de fichiers : D01 (bouclage), D03 (espacement), D04 (cassure), D05 (hors limites),
-- D14 (fichier absent ou illisible). Données synthétiques (vrais positifs et négatifs) et fixtures réelles.
local t = require('tests/lib')
local synth = require('tests/synth')
local spline = require('src/core/spline_io')
local geometry = require('src/core/geometry')
local diagnostics = require('src/core/diagnostics')
local hints = require('src/core/hints_io')
local i18n = require('src/i18n/init')
local d01 = require('src/core/diagnostics/d01')
local d03 = require('src/core/diagnostics/d03')
local d04 = require('src/core/diagnostics/d04')
local d05 = require('src/core/diagnostics/d05')
local d14 = require('src/core/diagnostics/d14')

local IDS = { 'D01', 'D03', 'D04', 'D05', 'D14' }

local function bundleOf(doc, pit)
  return { fast = doc, pit = pit, hints = hints.read('') }
end

-- Contexte et contrôle direct.
local function check(mod, doc, opts, loaded)
  local b = bundleOf(doc)
  local ctx = diagnostics.context(b, loaded, opts)
  return mod.check(b, ctx)
end

-- Copie d'une liste de points sans les indices (1-based) donnés.
local function without(pts, drop)
  local skip, out = {}, {}
  for _, i in ipairs(drop) do
    skip[i] = true
  end
  for i, p in ipairs(pts) do
    if not skip[i] then
      out[#out + 1] = { x = p.x, z = p.z }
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

-- Problème conforme au contrat minimal (docs/interfaces.md).
local function conform(p, id, severity, fixId, safe)
  t.eq(p.severity, severity, id .. ' gravité')
  t.eq(p.fixId, fixId, id .. ' correction')
  t.eq(p.safe, safe, id .. ' sûre')
  t.ok(p.where and p.where.sFrom and p.where.sTo, id .. ' where')
  t.ok(p.title and p.title.key and p.detail and p.detail.key, id .. ' textes')
  t.ok(type(p.metrics) == 'table', id .. ' metrics')
end

-- Ligne bruitée : un point sur 15 écarté de ±0,5 m (pas 1,5 m) → des dizaines de cassures distinctes.
local function noisyDoc()
  local p = synth.stadium(300, 60, 1.5)
  for i = 10, #p - 10, 15 do
    p[i].z = p[i].z + ((i % 2 == 0) and 0.5 or -0.5)
  end
  return synth.doc(p)
end

-- Ligne d'origine (bords à 3 m) et copie dont un point sur 10 est à 5 m de sa place : des dizaines de passages.
local function scatteredOffTrack()
  local orig = synth.doc(synth.stadium(300, 60, 2.5), { side = 3 })
  local bad = spline.clone(orig)
  local L = geometry.line(orig, true)
  for i = 5, orig.n - 5, 10 do
    local nx, nz = L:leftNormal(i)
    bad.points[i].x = bad.points[i].x + nx * 5
    bad.points[i].z = bad.points[i].z + nz * 5
  end
  return orig, bad
end

return function(test)
  test('D01 : ligne fermée sans problème, ligne ouverte grave', function()
    local pts = synth.stadium(300, 60, 2.5)
    t.eq(#check(d01, synth.doc(pts)), 0, 'stade fermé')
    local open = without(pts, range(#pts - 9, #pts))
    local doc = synth.doc(open)
    local res = check(d01, doc)
    t.eq(#res, 1)
    local p = res[1]
    conform(p, 'D01', 'grave', 'F01', true)
    local L = geometry.line(doc, true)
    t.near(p.metrics.gap, L:dist(L.n - 1, 0), 1e-9, 'écart mesuré')
    t.ok(p.metrics.gap > 20, 'écart de dix pas')
    t.near(p.where.sFrom, L.s[L.n - 1], 1e-9)
    t.near(p.where.sTo, L.total, 1e-9)
    t.eq(p.title.params.gap, p.metrics.gap)
    -- Juste sous le seuil : rien (ligne à 4,9 m d'écart).
    local near = {}
    for i = 0, 99 do
      near[#near + 1] = { x = i * 2, z = 0 }
    end
    for i = 99, 0, -1 do
      near[#near + 1] = { x = i * 2, z = 4.9 }
    end
    t.eq(#check(d01, synth.doc(near)), 0, '4,9 m : sous le seuil')
    local far = {}
    for i, q in ipairs(near) do
      far[i] = { x = q.x, z = q.z > 0 and 5.2 or 0 }
    end
    t.eq(#check(d01, synth.doc(far)), 1, '5,2 m : au-delà')
    -- Pas de ligne : non évalué.
    local r, why = d01.check(bundleOf(nil), diagnostics.context(bundleOf(nil)))
    t.eq(r, nil)
    t.eq(why.key, 'diag.common.noFast')
  end)

  test('D03 : pas régulier sans problème, segment long isolé toléré', function()
    t.eq(#check(d03, synth.doc(synth.stadium(300, 60, 2.5))), 0, 'pas 2,5 m')
    t.eq(#check(d03, synth.doc(synth.stadium(300, 60, 1.5))), 0, 'pas 1,5 m')
    -- Un point retiré sur la ligne droite : un segment de 5 m, isolé, comme sur les lignes Kunos (4,5–4,9 m).
    local pts = synth.stadium(300, 60, 2.5)
    t.eq(#check(d03, synth.doc(without(pts, { 40 }))), 0, 'segment isolé de 5 m')
    -- Deux segments courts isolés (comme Silverstone à la fermeture) : tolérés.
    local p2 = synth.stadium(300, 60, 2.5)
    table.insert(p2, 41, { x = (p2[40].x + p2[41].x) / 2, z = p2[40].z })
    t.eq(#check(d03, synth.doc(p2)), 0, 'point intercalé')
  end)

  test('D03 : trou, amas de points, passage par la ligne de départ', function()
    local pts = synth.stadium(300, 60, 2.5)
    -- Trou de 12,5 m : un seul segment, mais au-delà de SEG_HOLE_M.
    local res = check(d03, synth.doc(without(pts, range(40, 43))))
    t.eq(#res, 1, 'trou')
    conform(res[1], 'D03', 'advice', 'F03', true)
    t.near(res[1].metrics.maxSeg, 12.5, 0.01)
    t.eq(res[1].metrics.count, 1)
    t.eq(res[1].detail.key, 'diag.D03.detail')
    -- Amas : 5 points intercalés à 0,42 m.
    local p2 = synth.stadium(300, 60, 2.5)
    local a, b = p2[60], p2[61]
    for k = 5, 1, -1 do
      table.insert(p2, 61, { x = a.x + (b.x - a.x) * k / 6, z = a.z })
    end
    res = check(d03, synth.doc(p2))
    t.eq(#res, 1, 'amas')
    t.eq(res[1].metrics.count, 6)
    t.ok(res[1].metrics.minSeg < 0.5)
    t.ok(res[1].safe)
    -- Deux trous de part et d'autre du point 0 : un seul passage.
    local n = #pts
    local wrap = without(pts, { 3, 4, 5, 6, n - 5, n - 4, n - 3, n - 2 })
    local doc = synth.doc(wrap)
    res = check(d03, doc)
    t.eq(#res, 1, 'fusion à travers le départ')
    t.ok(res[1].where.sFrom > res[1].where.sTo, 'passage à cheval sur le départ')
    t.eq(res[1].metrics.count, 2)
  end)

  test('D03 : espacement fautif sur tout le tour = un seul problème non sûr', function()
    local doc = synth.doc(synth.stadium(300, 60, 0.9))
    local res = check(d03, doc)
    t.eq(#res, 1, 'un seul problème')
    conform(res[1], 'D03', 'advice', 'F03', false)
    t.eq(res[1].where.sFrom, 0)
    t.eq(res[1].detail.key, 'diag.D03.global.detail')
    local L = geometry.line(doc, true)
    t.near(res[1].where.sTo, L.s[L.n - 1], 1e-9, 'jusqu’au dernier point')
    t.ok(#L:indicesBetween(res[1].where.sFrom, res[1].where.sTo) == L.n, 'toute la ligne')
    -- Nombreux trous dispersés : un seul problème aussi.
    local pts = synth.stadium(1500, 60, 2.5)
    local drop = {}
    for base = 20, 560, 40 do
      for k = 0, 3 do
        drop[#drop + 1] = base + k
      end
    end
    res = check(d03, synth.doc(without(pts, drop)))
    t.eq(#res, 1, 'trous dispersés regroupés')
    t.ok(res[1].metrics.passages > d03.MAX_PASSAGES)
  end)

  test('D03 : segment de fermeture laissé à D01', function()
    local pts = synth.stadium(300, 60, 2.5)
    local doc = synth.doc(without(pts, range(#pts - 9, #pts)))
    t.eq(#check(d01, doc), 1)
    t.eq(#check(d03, doc), 0, 'pas de double signalement')
  end)

  test('D04 : épingle régulière sans problème, cassure signalée', function()
    -- Épingle de rayon 10 m au pas 1,5 m : le cap tourne de ≈ 8,6° à chaque point (comme à Monaco).
    local pts = synth.stadium(300, 10, 1.5)
    local doc = synth.doc(pts)
    local L = geometry.line(doc, true)
    local over = 0
    for i = 0, L.n - 1 do
      if math.abs(L:headingChange(i)) > d04.HEADING_MAX_RAD then
        over = over + 1
      end
    end
    t.ok(over > 10, 'l’épingle dépasse bien 8° par point')
    t.eq(#check(d04, doc), 0, 'épingle régulière')
    t.eq(#check(d04, synth.doc(synth.stadium(300, 60, 2.5))), 0, 'stade')
    -- Point déplacé de 0,5 m sur la ligne droite (pas 1,5 m).
    local p2 = synth.stadium(300, 60, 1.5)
    p2[50].z = p2[50].z + 0.5
    local d2 = synth.doc(p2)
    local res = check(d04, d2)
    t.eq(#res, 1, 'cassure')
    conform(res[1], 'D04', 'review', 'F04', true)
    t.ok(res[1].metrics.angle > d04.HEADING_MAX_RAD)
    t.ok(res[1].metrics.deviation > d04.DEVIATION_MAX_RAD)
    local L2 = geometry.line(d2, true)
    t.ok(res[1].where.sFrom <= L2.s[49] + 1e-6 and res[1].where.sTo >= L2.s[49] - 1e-6, 'à la cassure')
    -- Cassure dans l'épingle : point déplacé de 0,3 m vers l'extérieur.
    local p3 = synth.stadium(300, 10, 1.5)
    local ns = math.floor(300 / 1.5 + 0.5)
    local k = ns + 10 -- milieu du premier demi-cercle
    local cx = 300
    local dx, dz = p3[k].x - cx, p3[k].z
    local r = math.sqrt(dx * dx + dz * dz)
    p3[k].x, p3[k].z = cx + dx * (r + 0.3) / r, dz * (r + 0.3) / r
    t.eq(#check(d04, synth.doc(p3)), 1, 'cassure dans l’épingle')
  end)

  test('D04 : regroupement des cassures proches', function()
    local p = synth.stadium(300, 60, 1.5)
    p[50].z = p[50].z + 0.5
    p[53].z = p[53].z + 0.5 -- 4,5 m plus loin : même problème
    p[150].z = p[150].z - 0.5 -- 150 m plus loin : autre problème
    local res = check(d04, synth.doc(p))
    t.eq(#res, 2)
    t.ok(res[1].metrics.count >= 2)
  end)

  test('D04 : cassures sur tout le tour = un seul problème non sûr', function()
    local doc = noisyDoc()
    local res = check(d04, doc)
    t.eq(#res, 1, 'D04 regroupé')
    conform(res[1], 'D04', 'review', 'F04', false)
    t.eq(res[1].detail.key, 'diag.D04.global.detail')
    t.ok(res[1].metrics.groups > d04.MAX_PROBLEMS)
    t.eq(res[1].where.sFrom, 0)
  end)

  test('D05 : passages nombreux = un problème sûr par passage', function()
    local orig, bad = scatteredOffTrack()
    local res = check(d05, bad, { origin = { fast = orig } })
    t.ok(#res > 20, 'un problème par passage')
    for _, p in ipairs(res) do
      conform(p, 'D05', 'grave', 'F05', true)
      t.near(p.metrics.beyond, 2, 0.05)
      t.eq(p.metrics.count, 1)
    end
  end)

  test('D05 : ligne d’origine sans problème, point au-delà du bord signalé', function()
    local pts = synth.stadium(300, 60, 2.5)
    local orig = synth.doc(pts, { side = 3 })
    t.eq(#check(d05, orig), 0, 'origine')
    -- Points 20…30 de la ligne droite (z = −60) écartés de 5 m : 2 m au-delà du bord (largeur 3 m).
    local function shifted(dz)
      local d = spline.clone(orig)
      for i = 20, 30 do
        d.points[i].z = d.points[i].z + dz
      end
      return d
    end
    local opts = { origin = { fast = orig } }
    local a = check(d05, shifted(-5), opts)
    t.eq(#a, 1, 'un passage')
    conform(a[1], 'D05', 'grave', 'F05', true)
    t.near(a[1].metrics.beyond, 2, 0.05, 'dépassement')
    t.eq(a[1].metrics.count, 11)
    local b = check(d05, shifted(5), opts)
    t.eq(#b, 1)
    t.near(b[1].metrics.beyond, 2, 0.05)
    t.ok(a[1].metrics.side == 'left' or a[1].metrics.side == 'right')
    t.ok(a[1].metrics.side ~= b[1].metrics.side, 'côtés opposés')
    -- Écart dans la tolérance (3,05 m pour 3 m) : rien.
    t.eq(#check(d05, shifted(-3.05), opts), 0, 'tolérance 0,1 m')
    -- Sans origine fournie, la ligne modifiée est sa propre référence : piège évité dans les tests ci-dessus.
    t.eq(#check(d05, shifted(-5)), 0)
    -- Deux passages éloignés.
    local d = shifted(-5)
    for i = 100, 104 do
      d.points[i].z = d.points[i].z + 5
    end
    t.eq(#check(d05, d, opts), 2, 'deux passages')
  end)

  test('D05 : bords inconnus et ligne absente', function()
    local doc = synth.doc(synth.stadium(300, 60, 2.5), { side = 0 })
    local r, why = check(d05, doc)
    t.eq(r, nil)
    t.eq(why.key, 'diag.common.noEdges')
    r, why = d05.check(bundleOf(nil), diagnostics.context(bundleOf(nil)))
    t.eq(r, nil)
    t.eq(why.key, 'diag.common.noFast')
    -- Bords fournis en jeu : utilisés tels quels.
    local edges = {
      margin = function(_, z)
        return 0, z < -59 and -1 or 1, 1
      end,
    }
    local res = check(d05, doc, { edges = edges })
    t.ok(#res >= 1, 'bords du jeu')
  end)

  test('D14 : fichiers absents ou illisibles', function()
    local doc = synth.doc(synth.stadium(300, 60, 2.5))
    local pit = synth.doc(synth.stadium(100, 30, 2.5))
    local function run(b, loaded)
      return d14.check(b, diagnostics.context(b, loaded))
    end
    t.eq(#run(bundleOf(doc, pit)), 0, 'tout est lisible')
    -- fast_lane absent.
    local res = run(bundleOf(nil, pit), { fastError = { code = 'E_ABSENT' } })
    t.eq(#res, 1)
    t.eq(res[1].severity, 'block')
    t.eq(res[1].file, 'fast_lane')
    t.eq(res[1].fixId, nil)
    t.eq(res[1].metrics.code, 'E_ABSENT')
    t.eq(res[1].title.key, 'diag.D14.fast.absent.title')
    t.eq(res[1].where.sFrom, 0)
    t.eq(res[1].where.sTo, 0)
    -- Autre format.
    res = run(bundleOf(nil, pit), { fastError = { code = 'E_VERSION' } })
    t.eq(res[1].title.key, 'diag.D14.fast.version.title')
    -- Tronqué.
    res = run(bundleOf(nil, pit), { fastError = { code = 'E_TRUNCATED' } })
    t.eq(res[1].title.key, 'diag.D14.fast.unreadable.title')
    t.eq(res[1].title.params.code, 'E_TRUNCATED')
    -- pit_lane absent (avec ou sans erreur E_ABSENT) : info ; illisible : bloquant.
    res = run(bundleOf(doc), nil)
    t.eq(#res, 1)
    t.eq(res[1].severity, 'info')
    t.eq(res[1].file, 'pit_lane')
    res = run(bundleOf(doc), { pitError = { code = 'E_ABSENT' } })
    t.eq(res[1].severity, 'info')
    res = run(bundleOf(doc), { pitError = { code = 'E_NONFINITE' } })
    t.eq(res[1].severity, 'block')
    t.eq(res[1].title.key, 'diag.D14.pit.unreadable.title')
    -- Les deux : deux problèmes, identifiants distincts, bloquants pour l'enregistrement.
    local b = bundleOf(nil)
    local loaded = { fastError = { code = 'E_TOO_SHORT' }, pitError = { code = 'E_TOO_SHORT' } }
    local r = diagnostics.run(b, diagnostics.context(b, loaded), nil, IDS)
    t.eq(#r.problems, 2)
    t.ok(r.problems[1].uid ~= r.problems[2].uid)
    t.eq(#diagnostics.blocking(r), 2)
    -- Les contrôles géométriques sont « non évalués », sans erreur.
    t.eq(#r.skipped, 4)
    for _, s in ipairs(r.skipped) do
      t.eq(s.reason.key, 'diag.common.noFast', s.id)
    end
  end)

  test('textes : clés présentes en anglais et en français, mêmes paramètres, aucun côté nommé', function()
    local en = i18n.reference()
    local fr = {}
    for _, id in ipairs({ 'd01', 'd03', 'd04', 'd05', 'd14' }) do
      local fe = require('src/i18n/en/diag/' .. id)
      local ff = require('src/i18n/fr/diag/' .. id)
      for k, v in pairs(fe) do
        t.ok(ff[k], 'clé française manquante : ' .. k)
        t.eq(i18n.placeholders(ff[k]), i18n.placeholders(v), 'paramètres de ' .. k)
        t.ok(not v:find(' m[%s%.,)]') and not v:find('km/h'), 'unité en dur : ' .. k)
      end
      for k, v in pairs(ff) do
        t.ok(fe[k], 'clé anglaise manquante : ' .. k)
        fr[k] = v
        t.ok(not v:find("'"), 'apostrophe typographique attendue : ' .. k)
      end
    end
    for _, k in ipairs({ 'diag.D05.title', 'diag.D05.detail' }) do
      t.ok(not en[k]:lower():find('left') and not en[k]:lower():find('right'), k)
      t.ok(not fr[k]:find('gauche') and not fr[k]:find('droite'), k)
    end
    -- Chaque clé produite par les contrôles existe, avec tous ses paramètres fournis.
    local pts = synth.stadium(300, 60, 2.5)
    local orig = synth.doc(pts, { side = 3 })
    local bad = spline.clone(orig)
    for i = 20, 30 do
      bad.points[i].z = bad.points[i].z - 5
    end
    local cases = {
      check(d01, synth.doc(without(pts, range(#pts - 9, #pts)))),
      check(d03, synth.doc(without(pts, range(40, 43)))),
      check(d03, synth.doc(synth.stadium(300, 60, 0.9))),
      check(d04, bad, { origin = { fast = orig } }),
      check(d05, bad, { origin = { fast = orig } }),
      check(d04, noisyDoc()),
    }
    local o2, b2 = scatteredOffTrack()
    cases[#cases + 1] = check(d05, b2, { origin = { fast = o2 } })
    local b = bundleOf(nil)
    for _, code in ipairs({ 'E_ABSENT', 'E_VERSION', 'E_GRID' }) do
      cases[#cases + 1] =
        d14.check(b, diagnostics.context(b, { fastError = { code = code }, pitError = { code = code } }))
    end
    local seen = 0
    for _, list in ipairs(cases) do
      t.ok(#list > 0)
      for _, p in ipairs(list) do
        for _, msg in ipairs({ p.title, p.detail }) do
          seen = seen + 1
          t.ok(en[msg.key], 'clé absente : ' .. msg.key)
          for name in en[msg.key]:gmatch('{([%w_]+)') do
            t.ok(msg.params[name] ~= nil, msg.key .. ' : paramètre ' .. name)
          end
          t.ok(not i18n.t(msg.key, msg.params):find('{', 1, true), 'texte complet : ' .. msg.key)
        end
      end
    end
    t.ok(seen >= 20)
  end)

  test('fixtures réelles : aucune erreur, lignes Kunos saines sans D01, D03, D04 ni D05', function()
    for _, f in ipairs(t.fixtures()) do
      if f:match('/ai/fast_lane%.ai$') then
        local doc, e = spline.read(t.readFile('tests/fixtures/' .. f))
        local pitPath = f:gsub('fast_lane%.ai$', 'pit_lane.ai')
        local okPit, pitData = pcall(t.readFile, 'tests/fixtures/' .. pitPath)
        local pit, pe
        if okPit then
          pit, pe = spline.read(pitData)
        end
        local b = bundleOf(doc, pit)
        local ctx = diagnostics.context(b, { fastError = e, pitError = pe })
        local r = diagnostics.run(b, ctx, nil, IDS)
        local count = {}
        for _, p in ipairs(r.problems) do
          count[p.id] = (count[p.id] or 0) + 1
        end
        for _, s in ipairs(r.skipped) do
          t.ok(
            s.reason.key ~= 'diag.common.error',
            f .. ' ' .. s.id .. ' : ' .. tostring(s.reason.params and s.reason.params.message)
          )
        end
        if doc then
          t.eq(#r.skipped, 0, f .. ' : tous évalués')
          t.eq(count.D01, nil, f .. ' : D01')
          t.eq(count.D05, nil, f .. ' : D05 (ligne d’origine)')
          t.eq(count.D04, nil, f .. ' : D04')
          if f:match('^ks_') then
            t.eq(count.D03, nil, f .. ' : D03')
          end
        else
          t.eq(count.D14, pit and 1 or 2, f .. ' : D14')
        end
      end
    end
  end)

  test('performance : Nordschleife, chaque contrôle en moins d’une seconde', function()
    local doc = assert(spline.read(t.readFile('tests/fixtures/ks_nordschleife/nordschleife/ai/fast_lane.ai')))
    local b = bundleOf(doc)
    local ctx = diagnostics.context(b)
    for _, mod in ipairs({ d01, d03, d04, d05, d14 }) do
      local c = os.clock()
      mod.check(b, ctx)
      t.ok(os.clock() - c < 1.0, 'durée')
    end
  end)
end
