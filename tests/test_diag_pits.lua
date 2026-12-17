-- Contrôles D02 (alignement), D08 (ligne blanche), D09 (raccord stands), D11 (boxes), D12 (consignes) :
-- vrais positifs et vrais négatifs sur données synthétiques, passage sur les fixtures réelles, mesures de temps.
local t = require('tests/lib')
local synth = require('tests/synth')
local spline = require('src/core/spline_io')
local hints = require('src/core/hints_io')
local diagnostics = require('src/core/diagnostics')
local i18n = require('src/i18n/init')

local F = spline.F
local d02 = require('src/core/diagnostics/d02')
local d08 = require('src/core/diagnostics/d08')
local d09 = require('src/core/diagnostics/d09')
local d11 = require('src/core/diagnostics/d11')
local d12 = require('src/core/diagnostics/d12')

local IDS = { 'D02', 'D08', 'D09', 'D11', 'D12' }

-- Textes : chaque problème émis a un titre et un détail connus, avec tous leurs paramètres.
local EN, FR = {}, {}
for _, id in ipairs(IDS) do
  for k, v in pairs(require('src/i18n/en/diag/' .. id:lower())) do
    EN[k] = v
  end
  for k, v in pairs(require('src/i18n/fr/diag/' .. id:lower())) do
    FR[k] = v
  end
end
local COMMON = require('src/i18n/en/diagnostics')

local function checkText(msg)
  t.ok(msg and msg.key, 'clé de texte absente')
  local text = EN[msg.key]
  t.ok(text, 'clé inconnue : ' .. msg.key)
  for name in text:gmatch('{([%w_]+):?%a*}') do
    t.ok(msg.params and msg.params[name] ~= nil, ('paramètre %s absent pour %s'):format(name, msg.key))
  end
end

local function checkProblems(list, id)
  for _, p in ipairs(list) do
    t.ok(p.severity and p.file and p.where and p.where.sFrom and p.where.sTo, id .. ' : champs obligatoires')
    t.ok(p.metrics, id .. ' : metrics')
    checkText(p.title)
    checkText(p.detail)
  end
end

local function checkSkip(why, key)
  t.ok(why and why.key == key, ('motif attendu %s, obtenu %s'):format(key, why and why.key or 'nil'))
  t.ok(EN[key] or COMMON[key], 'texte du motif absent : ' .. key)
end

-- Stade de 300 m × R 60 m, pas 2,5 m (≈ 977 m), bords sideLeft = 3 m, sideRight = 7 m.
local function stadiumBundle(sL, sR)
  local doc = synth.doc(synth.stadium(300, 60, 2.5))
  for i = 0, doc.n - 1 do
    doc.extra[i].v[F.sideLeft] = sL or 3
    doc.extra[i].v[F.sideRight] = sR or 7
  end
  return { fast = doc, hints = hints.read(nil) }
end

-- Centre synthétique cohérent avec les bords enregistrés ; shift(s) (m) décale la ligne par rapport à la place que
-- lui donnent ses bords, le long de la normale gauche (+ : vers sideLeft) : l'écart mesuré par D02 vaut shift(s).
local function centreOf(line, shift)
  local e = line.doc.extra
  return function(s)
    local i = line:locate(s)
    local px, _, pz = line:pos(i)
    local nx, nz = line:leftNormal(i)
    local off = (e[i].v[F.sideRight] - e[i].v[F.sideLeft]) / 2 + (shift and shift(s) or 0)
    return px - nx * off, pz - nz * off
  end
end

-- Voie des stands ouverte, de (x0, z0) à (x1, z1), bossue de `bump` m vers −z, pas 2,5 m.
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

local function only(id, bundle, ctx)
  local r = diagnostics.run(bundle, ctx, nil, { id })
  for _, s in ipairs(r.skipped) do
    t.ok(
      s.reason.key ~= 'diag.common.error',
      id .. ' : erreur ' .. tostring(s.reason.params and s.reason.params.message)
    )
  end
  return r
end

return function(test)
  test('textes : mêmes clés et mêmes paramètres en anglais et en français, aucun côté nommé', function()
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
      end
    end
  end)

  test('D02 : ligne de course cohérente avec ses bords (hors du centre) : rien', function()
    local bundle = stadiumBundle(3, 7)
    local ctx = diagnostics.context(bundle, {})
    ctx.centre = centreOf(ctx.fast)
    local res = d02.check(bundle, ctx)
    t.eq(#res, 0, 'ligne cohérente')
    -- Bords symétriques et centre sur la ligne : rien non plus.
    local b2 = stadiumBundle(5, 5)
    local c2 = diagnostics.context(b2, {})
    c2.centre = function(s)
      local x, _, z = c2.fast:pointAt(s)
      return x, z
    end
    t.eq(#d02.check(b2, c2), 0, 'ligne centrée, bords symétriques')
  end)

  test('D02 : décalage du mauvais côté (signe des bords) détecté sur toute la boucle', function()
    local bundle = stadiumBundle(3, 7)
    local ctx = diagnostics.context(bundle, {})
    -- Centre placé de l'autre côté : écart 4 m partout.
    ctx.centre = centreOf(ctx.fast, function()
      return -4
    end)
    local res = d02.check(bundle, ctx)
    t.eq(#res, 1, 'un seul passage')
    local p = res[1]
    t.eq(p.severity, 'grave')
    t.eq(p.fixId, 'F02')
    t.eq(p.safe, false)
    t.eq(p.where.sFrom, 0)
    t.near(p.where.sTo, ctx.fast.total, 1e-6)
    t.near(p.metrics.mean, 4, 1e-3)
    t.near(p.metrics.shift, -4, 1e-3, 'écart signé : ligne décalée vers sideRight par rapport à ses bords')
    checkProblems(res, 'D02')
  end)

  test('D02 : décalage de 2 m sur 300 m : un passage, bornes à la fenêtre', function()
    local bundle = stadiumBundle(3, 7)
    local ctx = diagnostics.context(bundle, {})
    ctx.centre = centreOf(ctx.fast, function(s)
      return (s >= 300 and s < 600) and 2 or 0
    end)
    local res = d02.check(bundle, ctx)
    t.eq(#res, 1)
    t.eq(res[1].where.sFrom, 300)
    t.eq(res[1].where.sTo, 600)
    t.near(res[1].metrics.mean, 2, 1e-3)
    t.near(res[1].metrics.max, 2, 1e-3)
    -- Décalage de 0,8 m : sous le seuil moyen, rien.
    ctx.centre = centreOf(ctx.fast, function(s)
      return (s >= 300 and s < 600) and 0.8 or 0
    end)
    t.eq(#d02.check(bundle, ctx), 0, 'écart moyen sous 1,0 m')
  end)

  test('D02 : pic isolé > 3 m (branche du maximum) et passage à cheval sur le point 0', function()
    local bundle = stadiumBundle(3, 7)
    local ctx = diagnostics.context(bundle, {})
    local i0 = 200
    local sPeak = ctx.fast.s[i0]
    ctx.centre = centreOf(ctx.fast, function(s)
      return s == sPeak and 3.5 or 0
    end)
    local res = d02.check(bundle, ctx)
    t.eq(#res, 1)
    t.ok(res[1].metrics.mean < 1, 'moyenne sous le seuil')
    t.near(res[1].metrics.max, 3.5, 1e-3)
    t.ok(res[1].where.sFrom <= sPeak and res[1].where.sTo >= sPeak)
    -- Passage de part et d'autre de la ligne de départ : les deux bouts sont un seul problème.
    local total = ctx.fast.total
    ctx.centre = centreOf(ctx.fast, function(s)
      return (s < 160 or s > total - 150) and 2 or 0
    end)
    res = d02.check(bundle, ctx)
    t.eq(#res, 1, 'passage regroupé à travers la ligne de départ')
    t.ok(res[1].where.sFrom > res[1].where.sTo, 'passage qui traverse le point 0')
    t.near(res[1].where.sTo, 200, 1e-6)
  end)

  test('D02 : non évalué sans centre, sans bords ou sans ligne', function()
    local bundle = stadiumBundle(3, 7)
    local ctx = diagnostics.context(bundle, {})
    local res, why = d02.check(bundle, ctx)
    t.eq(res, nil)
    checkSkip(why, 'diag.common.inGameOnly')
    ctx.centre = function()
      return nil
    end
    res, why = d02.check(bundle, ctx)
    t.eq(res, nil)
    checkSkip(why, 'diag.common.inGameOnly')
    local flat = stadiumBundle(0, 0)
    local c2 = diagnostics.context(flat, {})
    c2.centre = centreOf(c2.fast, function()
      return 5
    end)
    res, why = d02.check(flat, c2)
    t.eq(res, nil)
    checkSkip(why, 'diag.common.noEdges')
    res, why = d02.check({ hints = hints.read(nil) }, diagnostics.context({ hints = hints.read(nil) }, {}))
    t.eq(res, nil)
    checkSkip(why, 'diag.common.noFast')
  end)

  test('D08 : franchissement détecté, voie parallèle ignorée, sommet sur la ligne compté une fois', function()
    local pit = synth.doc(pitPts(0, 0, 300, 0, 0))
    local bundle = { pit = pit, hints = hints.read(nil) }
    local ctx = diagnostics.context(bundle, {}, {
      game = {
        whiteLines = {
          entry = { { x = 51, z = -5 }, { x = 51, z = 5 } },
          exit = { { x = 0, z = 3 }, { x = 300, z = 3 } }, -- parallèle à 3 m : jamais touchée
        },
      },
    })
    local res = d08.check(bundle, ctx)
    t.eq(#res, 1)
    local p = res[1]
    t.eq(p.severity, 'grave')
    t.eq(p.fixId, 'F08')
    t.eq(p.safe, true)
    t.eq(p.file, 'pit_lane')
    t.eq(p.where.line, 'pit')
    t.near(p.metrics.s, 51, 1e-3)
    t.near(p.where.sFrom, 51 - d08.HALF_WINDOW_M, 1e-3)
    t.near(p.where.sTo, 51 + d08.HALF_WINDOW_M, 1e-3)
    t.eq(p.metrics.whiteLine, 'entry')
    t.eq(p.detail.key, 'diag.D08.detail.entry')
    checkProblems(res, 'D08')
    -- Ligne blanche passant exactement par un sommet (x = 50 : point 20) : un seul problème.
    ctx.game.whiteLines = { exit = { { x = 50, z = -5 }, { x = 50, z = 5 } } }
    res = d08.check(bundle, ctx)
    t.eq(#res, 1)
    t.eq(res[1].metrics.crossings, 2)
    t.eq(res[1].metrics.whiteLine, 'exit')
    -- Deux franchissements éloignés (ligne en zigzag) : deux problèmes.
    ctx.game.whiteLines =
      { entry = { { x = 100, z = -5 }, { x = 100, z = 5 }, { x = 200, z = 5 }, { x = 200, z = -5 } } }
    t.eq(#d08.check(bundle, ctx), 2)
    -- Ligne blanche loin de la voie : rien.
    ctx.game.whiteLines = { entry = { { x = 0, z = 50 }, { x = 300, z = 40 } } }
    t.eq(#d08.check(bundle, ctx), 0)
  end)

  test('D08 : non évalué sans lignes blanches ou sans voie des stands', function()
    local pit = synth.doc(pitPts(0, 0, 300, 0, 0))
    local bundle = { pit = pit, hints = hints.read(nil) }
    local ctx = diagnostics.context(bundle, {})
    local res, why = d08.check(bundle, ctx)
    t.eq(res, nil)
    checkSkip(why, 'diag.D08.skip.unknown')
    ctx.game.whiteLines = { entry = { { x = 1, z = 1 } }, exit = { { x = 0 / 0, z = 0 }, { x = 1, z = 1 } } }
    res, why = d08.check(bundle, ctx)
    t.eq(res, nil, 'polylignes inutilisables')
    checkSkip(why, 'diag.D08.skip.unknown')
    local empty = { hints = hints.read(nil) }
    res, why = d08.check(empty, diagnostics.context(empty, {}))
    t.eq(res, nil)
    checkSkip(why, 'diag.common.noPit')
  end)

  test('D09 : raccords exacts : rien ; entrée à 2 m : un problème « entry »', function()
    local fast = synth.doc(synth.stadium(300, 60, 2.5)) -- ligne droite basse : z = −60, x de 0 à 300
    local good = synth.doc(pitPts(20, -60, 280, -60, 10))
    local bundle = { fast = fast, pit = good, hints = hints.read(nil) }
    t.eq(#d09.check(bundle, diagnostics.context(bundle, {})), 0, 'raccords exacts')
    local bad = synth.doc(pitPts(20, -62, 280, -60.5, 10))
    bundle = { fast = fast, pit = bad, hints = hints.read(nil) }
    local ctx = diagnostics.context(bundle, {})
    local res = d09.check(bundle, ctx)
    t.eq(#res, 1, 'sortie à 0,5 m : tolérée')
    local p = res[1]
    t.eq(p.severity, 'review')
    t.eq(p.fixId, 'F09')
    t.eq(p.safe, true)
    t.eq(p.metrics.endpoint, 'entry')
    t.near(p.metrics.gap, 2, 1e-3)
    t.eq(p.where.sFrom, 0)
    t.eq(p.where.sTo, d09.JOIN_M)
    checkProblems(res, 'D09')
    -- Les deux extrémités décalées : deux problèmes, uid distincts.
    bundle.pit = synth.doc(pitPts(20, -62, 280, -63, 10))
    res = d09.check(bundle, diagnostics.context(bundle, {}))
    t.eq(#res, 2)
    t.eq(res[2].metrics.endpoint, 'exit')
    t.near(res[2].where.sTo, diagnostics.context(bundle, {}).pit.s[bundle.pit.n - 1], 1e-6)
    t.ok(res[1].uid ~= res[2].uid)
  end)

  test('D09 : non évalué sans voie des stands ou sans ligne de course', function()
    local fast = synth.doc(synth.stadium(300, 60, 2.5))
    local pit = synth.doc(pitPts(20, -60, 280, -60, 10))
    local b1 = { fast = fast, hints = hints.read(nil) }
    local res, why = d09.check(b1, diagnostics.context(b1, {}))
    t.eq(res, nil)
    checkSkip(why, 'diag.common.noPit')
    local b2 = { pit = pit, hints = hints.read(nil) }
    res, why = d09.check(b2, diagnostics.context(b2, {}))
    t.eq(res, nil)
    checkSkip(why, 'diag.common.noFast')
  end)

  test('D11 : boxes < places (nœuds, puis repli déclaré) ; égalité ; données inconnues', function()
    local function list(n)
      local l = {}
      for k = 1, n do
        l[k] = { x = k, y = 0, z = 0 }
      end
      return l
    end
    local bundle = { hints = hints.read(nil) }
    local ctx = diagnostics.context(bundle, {}, { game = { pits = list(8), starts = list(10) } })
    local res = d11.check(bundle, ctx)
    t.eq(#res, 1)
    t.eq(res[1].severity, 'info')
    t.eq(res[1].fixId, nil)
    t.eq(res[1].safe, false)
    t.eq(res[1].metrics.boxes, 8)
    t.eq(res[1].metrics.starts, 10)
    t.eq(res[1].metrics.source, 'nodes')
    checkProblems(res, 'D11')
    -- Repli sur ui_track.json (valeur texte comprise).
    ctx = diagnostics.context(bundle, {}, { game = { starts = list(24), pitboxesDeclared = '20' } })
    res = d11.check(bundle, ctx)
    t.eq(#res, 1)
    t.eq(res[1].metrics.source, 'declared')
    t.eq(res[1].detail.key, 'diag.D11.detail.declared')
    ctx = diagnostics.context(bundle, {}, { game = { starts = list(24), pitboxesDeclared = 24 } })
    t.eq(#d11.check(bundle, ctx), 0, 'autant de boxes que de places')
    ctx = diagnostics.context(bundle, {}, { game = { pits = list(30), starts = list(24), pitboxesDeclared = 2 } })
    t.eq(#d11.check(bundle, ctx), 0, 'les nœuds priment sur la valeur déclarée')
    local why
    res, why = d11.check(bundle, diagnostics.context(bundle, {}, { game = { pits = list(3) } }))
    t.eq(res, nil)
    checkSkip(why, 'diag.D11.skip.unknown')
    res, why = d11.check(bundle, diagnostics.context(bundle, {}, { game = { starts = list(3) } }))
    t.eq(res, nil)
    checkSkip(why, 'diag.D11.skip.noBoxes')
    -- Repli via ui_track.json du tracé chargé (track_scan).
    ctx = diagnostics.context(bundle, { layout = { ui = { pitboxes = 2 } } }, { game = { starts = list(3) } })
    t.eq(#d11.check(bundle, ctx), 1)
  end)

  test('D12 : consignes cohérentes, sections neutralisées et autres sections ignorées', function()
    local text = table.concat({
      '[HINT_0]\nSTART=0.1\nEND=0.2\nVALUE=0.5',
      '[HINT_1]\nSTART=0.2\nEND=0.3\nVALUE=1.2', -- bornes qui se touchent, VALUE aux bornes : permis
      '[HINT_2]\nSTART=0\nEND=0\nVALUE=7', -- neutralisée
      '[BRAKEHINT_0]\nSTART=0.15\nEND=0.25\nVALUE=0.3', -- non jugée (V-04)
      '[MAXSPEED_0]\nSTART=0.1\nEND=0.12\nVALUE=250',
      '',
    }, '\n\n')
    local bundle = { hints = hints.read(text) }
    t.eq(#d12.check(bundle, diagnostics.context(bundle, {})), 0)
    t.eq(#d12.check({ hints = hints.read(nil) }, diagnostics.context({ hints = hints.read(nil) }, {})), 0)
  end)

  test('D12 : chaque faute détectée, une par zone, abscisses en mètres', function()
    local text = table.concat({
      '[HINT_0]\nSTART=0.10\nEND=0.20\nVALUE=0.9',
      '[HINT_1]\nSTART=0.15\nEND=0.25\nVALUE=0.9', -- chevauche HINT_0
      '[HINT_2]\nSTART=0.95\nEND=0.05\nVALUE=0.9', -- traverse la ligne de départ
      '[HINT_3]\nSTART=0.5\nEND=1.2\nVALUE=0.9', -- hors 0–1
      '[HINT_4]\nSTART=0.6\nEND=0.7\nVALUE=1.3', -- VALUE trop haut
      '[HINT_5]\nSTART=0.72\nEND=0.73\nVALUE=0.49', -- VALUE trop bas
      '[HINT_6]\nSTART=0.8\nEND=0.81', -- VALUE absent
      '[HINT_7]\nSTART=0.4\nEND=0.4\nVALUE=0.9', -- zone vide
      '[HINT_8]\nSTART=abc\nEND=0.9\nVALUE=0.9', -- illisible
      '',
    }, '\n\n')
    local fast = synth.doc(synth.stadium(300, 60, 2.5))
    local bundle = { fast = fast, hints = hints.read(text) }
    local ctx = diagnostics.context(bundle, {})
    local res = d12.check(bundle, ctx)
    local by = {}
    for _, p in ipairs(res) do
      t.eq(p.severity, 'review')
      t.eq(p.fixId, 'F12')
      t.eq(p.safe, true)
      t.eq(p.file, 'ai_hints')
      by[p.uid] = p
    end
    t.eq(#res, 8, 'sept zones fautives + une paire')
    local total = ctx.fast.total
    local ov = by['D12:ai_hints:HINT_0+HINT_1']
    t.ok(ov, 'paire HINT_0 / HINT_1')
    t.eq(ov.detail.key, 'diag.D12.detail.overlap')
    t.near(ov.where.sFrom, 0.15 * total, 1e-6)
    t.near(ov.where.sTo, 0.20 * total, 1e-6)
    t.near(ov.metrics.overlap, 0.05, 1e-9)
    t.eq(by['D12:ai_hints:HINT_2'].detail.key, 'diag.D12.detail.crossesStart')
    t.near(by['D12:ai_hints:HINT_2'].where.sFrom, 0.95 * total, 1e-6)
    t.eq(by['D12:ai_hints:HINT_3'].detail.key, 'diag.D12.detail.range')
    t.near(by['D12:ai_hints:HINT_3'].where.sTo, total, 1e-6, 'borné à la longueur du tour')
    t.eq(by['D12:ai_hints:HINT_4'].detail.key, 'diag.D12.detail.value')
    t.eq(by['D12:ai_hints:HINT_5'].detail.key, 'diag.D12.detail.value')
    t.eq(by['D12:ai_hints:HINT_6'].detail.key, 'diag.D12.detail.missing')
    t.eq(by['D12:ai_hints:HINT_7'].detail.key, 'diag.D12.detail.empty')
    t.eq(by['D12:ai_hints:HINT_8'].detail.key, 'diag.D12.detail.missing')
    t.eq(by['D12:ai_hints:HINT_8'].metrics.section, 'HINT_8')
    checkProblems(res, 'D12')
    -- Le moteur garde ces uid (Ignorer reste propre à chaque section).
    local r = only('D12', bundle, ctx)
    t.eq(#r.problems, 8)
    t.ok(r.problems[1].uid:find('HINT_', 1, true))
  end)

  test('D12 : sans fast_lane, fractions gardées et uid distincts ; trois zones empilées', function()
    local text = '[HINT_0]\nSTART=0.1\nEND=0.5\nVALUE=0.9\n\n[HINT_1]\nSTART=0.2\nEND=0.3\nVALUE=0.9\n\n'
      .. '[HINT_2]\nSTART=0.25\nEND=0.6\nVALUE=0.9\n\n[HINT_1]\nSTART=2\nEND=3\nVALUE=0.9\n'
    local bundle = { hints = hints.read(text) }
    local res = d12.check(bundle, diagnostics.context(bundle, {}))
    t.eq(#res, 3, 'deux paires + une section en double hors 0–1')
    local uids = {}
    for _, p in ipairs(res) do
      t.eq(p.where.sFrom, 0)
      t.ok(not uids[p.uid], 'uid unique : ' .. p.uid)
      uids[p.uid] = true
    end
    t.ok(uids['D12:ai_hints:HINT_1#2'], 'section en double distinguée')
    t.ok(uids['D12:ai_hints:HINT_0+HINT_1'] and uids['D12:ai_hints:HINT_0+HINT_2'])
  end)

  test('fixtures réelles : aucun contrôle en erreur, mesures', function()
    -- Regroupement des fixtures par tracé.
    local tracks, order = {}, {}
    for _, rel in ipairs(t.fixtures()) do
      local dir, kind = rel:match('^(.-)/(%a+)/[^/]+$')
      local file = rel:match('[^/]+$')
      if dir and (kind == 'ai' or kind == 'data') then
        if not tracks[dir] then
          tracks[dir] = {}
          order[#order + 1] = dir
        end
        tracks[dir][file] = 'tests/fixtures/' .. rel
      end
    end
    local function list(n)
      local l = {}
      for k = 1, n do
        l[k] = { x = 0, y = 0, z = 0 }
      end
      return l
    end
    for _, dir in ipairs(order) do
      local f = tracks[dir]
      local fast = f['fast_lane.ai'] and spline.read(t.readFile(f['fast_lane.ai'])) or nil
      local pit = f['pit_lane.ai'] and spline.read(t.readFile(f['pit_lane.ai'])) or nil
      local hd = hints.read(f['ai_hints.ini'] and t.readFile(f['ai_hints.ini']) or nil)
      local bundle = { fast = fast, pit = pit, hints = hd }
      local c0 = os.clock()
      local ctx = diagnostics.context(bundle, {}, { game = { pits = list(20), starts = list(24) } })
      local tCtx = os.clock() - c0
      local timings = {}
      local counts = {}
      -- Centre cohérent avec les bords : D02 ne doit rien trouver sur une ligne réelle.
      if ctx.fast then
        ctx.centre = centreOf(ctx.fast)
      end
      -- Lignes blanches synthétiques : un segment loin de tout (aucun franchissement attendu).
      ctx.game.whiteLines = { entry = { { x = 1e6, z = 1e6 }, { x = 1e6 + 10, z = 1e6 } } }
      for _, id in ipairs(IDS) do
        local c = os.clock()
        local r = only(id, bundle, ctx)
        timings[id] = os.clock() - c
        counts[id] = #r.problems
        for _, s in ipairs(r.skipped) do
          counts[id] = s.reason.key
        end
        checkProblems(r.problems, id)
      end
      if ctx.fast and ctx.edges then
        t.eq(counts.D02, 0, dir .. ' : D02 sur centre cohérent')
      end
      t.eq(counts.D08, ctx.pit and 0 or 'diag.common.noPit', dir .. ' : D08')
      t.eq(counts.D11, 1, dir .. ' : D11 (20 boxes, 24 places)')
      local gaps = {}
      if ctx.pit and ctx.fast then
        for _, i in ipairs({ 0, ctx.pit.n - 1 }) do
          local x, _, z = ctx.pit:pos(i)
          gaps[#gaps + 1] = ('%.2f'):format(ctx.fast:project(x, z).dist)
        end
      end
      io.write(
        ('  [diag_pits] %-40s n=%-6s ctx %.2fs | D02 %s (%.3fs) D08 %s D09 %s [%s] D12 %s | %s\n'):format(
          dir,
          ctx.fast and ctx.fast.n or '-',
          tCtx,
          tostring(counts.D02),
          timings.D02,
          tostring(counts.D08),
          tostring(counts.D09),
          table.concat(gaps, ' / '),
          tostring(counts.D12),
          ('D08 %.3fs D09 %.3fs D12 %.3fs'):format(timings.D08, timings.D09, timings.D12)
        )
      )
      if f['ai_hints.ini'] then
        t.eq(counts.D12, 0, dir .. ' : consignes réelles cohérentes')
      end
    end
  end)

  test('performance : D02 en détection complète sur ks_nordschleife', function()
    local data = t.readFile('tests/fixtures/ks_nordschleife/nordschleife/ai/fast_lane.ai')
    local fast = assert(spline.read(data))
    local bundle = { fast = fast, hints = hints.read(nil) }
    local ctx = diagnostics.context(bundle, {})
    ctx.centre = centreOf(ctx.fast, function(s)
      return (s % 1000 < 300) and 2 or 0
    end)
    local c = os.clock()
    local res = d02.check(bundle, ctx)
    local dt = os.clock() - c
    local expected = math.floor(ctx.fast.total / 1000) + ((ctx.fast.total % 1000 > 0) and 1 or 0)
    io.write(
      ('  [diag_pits] D02 Nordschleife : %d points, %.0f m, %d passages, %.3f s\n'):format(
        ctx.fast.n,
        ctx.fast.total,
        #res,
        dt
      )
    )
    t.ok(#res >= expected - 1 and #res <= expected, 'un passage par kilomètre')
    t.ok(dt < 2, 'D02 sous 2 s')
  end)
end
