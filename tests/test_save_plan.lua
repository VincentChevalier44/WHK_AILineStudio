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
  test('D14 et F14, grille incompatible, copie, cache et retour à l’origine',function()
    local diag=require('src/core/diagnostics')
    local fixes=require('src/core/fixes/init')
    local doc=synth.doc(synth.stadium(100,50,5))
    spline.setGrid(doc,assert(grid.build(doc)))
    local raw=assert(spline.write(doc))
    local healthy=assert(spline.read(raw))
    t.eq(grid.issue(healthy),nil)
    local off=healthy.gridOffset
    local change=require('src/core/binio').writer()
    change:f32(healthy.grid.maxX+2)
    local old=assert(spline.read(raw:sub(1,off)..change:result()..raw:sub(off+5)))
    t.eq(grid.issue(old),'bounds')
    local w=ws(old,nil)
    w.loaded.ideal=old
    local idealOnly=plan.plan(w,{passed=all,ideal=true})
    t.eq(idealOnly.contents.ideal_line,raw)
    t.eq(idealOnly.contents.fast_lane,nil)
    t.eq(plan.testBytes(old,all,idealOnly),raw)
    local result=diag.run(w.bundle,workspace.context(w),nil,{'D14'})
    t.eq(#result.problems,3)
    t.eq(#diag.blocking(result),0)
    local p=result.problems[1]
    t.eq(p.fixId,'F14')
    t.eq(p.safe,false)
    local after=assert(fixes.apply(p,w.bundle,result.ctx))
    t.ok(workspace.commit(w,{key='repair'},after))
    t.eq(grid.issue(w.bundle.fast),nil)
    local a=plan.plan(w,{passed=all})
    t.eq(a.error,nil)
    t.eq(a.contents.fast_lane,raw)
    t.eq(a.contents.ideal_line,nil)
    t.ok(a.validate.fast_lane(raw))
    local build=grid.build
    local calls=0
    grid.build=function(...)
      calls=calls+1
      return build(...)
    end
    local ok,err=xpcall(function()
      local b=plan.plan(w,{passed=all,ideal=true,previous=a})
      t.eq(b.contents.ideal_line,raw)
      t.eq(plan.testBytes(w.bundle.fast,all,b),raw)
      t.eq(calls,0)
      w.bundle.fast.extra[10].v[0]=77
      local bytes=plan.testBytes(w.bundle.fast,all,a)
      t.eq(spline.read(bytes).extra[10].v[0],77)
      t.eq(calls,1)
      w.bundle.fast.extra[10].v[0]=old.extra[10].v[0]
    end,debug.traceback)
    grid.build=build
    assert(ok,err)
    t.ok(workspace.undo(w))
    t.ok(not workspace.dirty(w))
    t.eq(w.bundle.fast,old)
    t.ok(workspace.redo(w))
    t.eq(grid.issue(w.bundle.fast),nil)
  end)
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
