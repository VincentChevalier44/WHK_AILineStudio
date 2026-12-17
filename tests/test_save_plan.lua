-- Préparation de l'enregistrement (§14) : octets, relecture, grille, contrôles bloquants, vérifications en jeu.
local t = require('tests/lib')
local synth = require('tests/synth')
local spline = require('src/core/spline_io')
local grid = require('src/core/grid')
local hints = require('src/core/hints_io')
local plan = require('src/core/save_plan')
local workspace = require('src/core/workspace')

local function ws(fast, pit)
  local h = hints.read('[HINT_0]\nSTART=0.1\nEND=0.2\nVALUE=0.9\n')
  return workspace.new({ layout = {}, loaded = { fast = fast, pit = pit, hints = h, game = {} } })
end

local function all()
  return true
end

local function none()
  return false
end

return function(test)
  test('rien de modifié, lecture seule, vérification T-01 absente', function()
    local w = ws(synth.doc(synth.stadium(300, 60, 2.5)))
    t.eq(plan.plan(w, { passed = all }).error.key, 'save.err.nothing')
    w.readOnly = true
    t.eq(plan.plan(w, { passed = all }).error.key, 'save.err.readOnly')
    w.readOnly = false
    local nh = hints.read(hints.write(w.bundle.hints) .. '[HINT_1]\nSTART=0.3\nEND=0.4\nVALUE=0.95\n')
    workspace.commit(w, { key = 'x' }, { fast = w.bundle.fast, hints = nh })
    local p = plan.plan(w, { passed = none })
    t.eq(p.error, nil)
    t.eq(p.files[1], 'ai_hints')
    t.eq(p.gates[1], 'T-01')
    t.eq(plan.ready(p, true), false, 'T-01 non validé : enregistrement désactivé')
    p = plan.plan(w, { passed = all })
    t.ok(plan.ready(p, false))
    t.ok(p.validate.ai_hints(p.contents.ai_hints))
    t.eq(p.validate.ai_hints(p.contents.ai_hints .. ' '), false)
  end)

  test('ligne sans grille modifiée : octets relus à l’identique, ideal_line en option', function()
    local w = ws(synth.doc(synth.stadium(300, 60, 2.5)))
    local d = spline.clone(w.bundle.fast)
    d.points[5].x = d.points[5].x + 1
    workspace.commit(w, { key = 'x' }, { fast = d, hints = w.bundle.hints })
    local p = plan.plan(w, { passed = all, ideal = true })
    t.eq(table.concat(p.files, ','), 'fast_lane,ideal_line')
    t.eq(p.contents.fast_lane, p.contents.ideal_line)
    t.ok(p.validate.fast_lane(p.contents.fast_lane))
    t.eq(p.validate.fast_lane(p.contents.fast_lane:sub(1, -2)), false)
    t.eq(#p.gates, 0)
  end)

  test('grille imbriquée périmée : reconstruite exactement (pas besoin de T-02)', function()
    local doc = spline.read(t.readFile('tests/fixtures/monaco_2020/ai/pit_lane_with_grid.ai'))
    t.eq(doc.grid.variant, 'nested')
    local w = ws(synth.doc(synth.stadium(300, 60, 2.5)), doc)
    local d = spline.clone(doc)
    d.points[3].x = d.points[3].x + 0.5
    workspace.commit(w, { key = 'x' }, { fast = w.bundle.fast, pit = d, hints = w.bundle.hints })
    local p = plan.plan(w, {
      passed = function(id)
        return id ~= 'T-02'
      end,
    })
    t.eq(#p.gates, 0)
    t.eq(p.notes[1].key, 'save.note.gridRebuilt')
    local back = assert(spline.read(p.contents.pit_lane))
    t.eq(back.hasGrid, 1)
    local c = spline.clone(d)
    spline.setGrid(c, assert(grid.build(d)))
    t.eq(p.contents.pit_lane, spline.write(c))
  end)

  test('grille plate (Donington) périmée : reconstruite en variante imbriquée, pas de blocage T-02', function()
    -- Essai en jeu : la ligne de Donington rééchantillonnée ne pouvait pas être enregistrée (T-02 exigé).
    local doc = spline.read(t.readFile('tests/fixtures/fn_donington/layout_national/ai/fast_lane.ai'))
    t.eq(doc.grid.variant, 'flat')
    local w = ws(doc)
    local d = spline.clone(doc)
    d.points[100].x = d.points[100].x + 0.5
    workspace.commit(w, { key = 'x' }, { fast = d, hints = w.bundle.hints })
    local p = plan.plan(w, {
      passed = function(id)
        return id ~= 'T-02'
      end,
    })
    t.eq(#p.gates, 0, 'aucune vérification en jeu exigée')
    t.eq(p.notes[1].key, 'save.note.gridRebuilt')
    t.ok(plan.ready(p, false))
    local back = assert(spline.read(p.contents.fast_lane))
    t.eq(back.hasGrid, 1)
    t.eq(back.grid.variant, 'nested')
    t.eq(back.n, d.n)
    t.ok(p.validate.fast_lane(p.contents.fast_lane))
  end)
end
