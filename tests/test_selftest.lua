-- T-01 (auto-test d'écriture) sur système de fichiers simulé : réussite, pannes, liens, résultats gardés.
local t = require('tests/lib')
local mockfs = require('tests/mockfs')
local selftest = require('src/core/selftest')
local session = require('src/core/session')
local synth = require('tests/synth')
local platform = require('src/core/platform')

local L = 'D:\\AC\\content\\tracks\\circuit\\gp'
local CFG = 'D:\\Docs\\cfg\\apps\\whk_ailinestudio'

local function setup()
  local fs = mockfs.new():install()
  fs:put(L .. '\\ai\\fast_lane.ai', 'ligne')
  selftest.WAIT_MTIME_S = 0
  return fs
end

local function same(a, b)
  for k, v in pairs(a) do
    t.eq(b[k], v, k)
  end
  for k in pairs(b) do
    t.ok(a[k] ~= nil, 'fichier en trop : ' .. k)
  end
end

local function snapshot(fs)
  local out = {}
  for k, f in pairs(fs.files) do
    out[k] = f.data
  end
  return out
end

return function(test)
  test('T-01 réussit et ne laisse rien', function()
    local fs = setup()
    local before = snapshot(fs)
    local ok, steps = selftest.t01(L)
    t.ok(ok, steps[#steps].name)
    t.ok(#steps >= 10)
    same(snapshot(fs), before)
    t.eq(platform.dirExists(L .. '\\ai\\WHK_AILineStudio'), false, 'dossier créé par le test retiré')
    -- Dossier WHK déjà présent (sauvegarde existante) : gardé tel quel.
    fs:put(L .. '\\ai\\WHK_AILineStudio\\manifest.json', '{}')
    ok = selftest.t01(L)
    t.ok(ok)
    t.eq(fs:get(L .. '\\ai\\WHK_AILineStudio\\manifest.json'), '{}')
    t.eq(platform.dirExists(L .. '\\ai\\WHK_AILineStudio\\selftest'), false)
  end)

  test('T-01 échoue proprement à chaque panne', function()
    for _, case in ipairs({
      { 'write', 'a.bin' },
      { 'read', 'a.bin' },
      { 'move', 'a.bin' },
      { 'delete', 'b.bin' },
      { 'mkdir', 'selftest' },
      { 'mkdir', 'vide' },
      { 'rmdir', 'vide' },
    }) do
      local fs = setup()
      fs:fail(case[1], case[2], 'refusé')
      local ok, steps = selftest.t01(L)
      t.eq(ok, false, case[1] .. ' ' .. case[2])
      t.eq(fs:get(L .. '\\ai\\fast_lane.ai'), 'ligne', 'ligne intacte')
      local failed = false
      for _, s in ipairs(steps) do
        failed = failed or not s.ok
      end
      t.ok(failed)
    end
  end)

  test('T-01 refuse un dossier ai en lien et un tracé sans ai', function()
    local fs = setup()
    fs.links[(L .. '\\ai'):lower()] = true
    local ok, steps = selftest.t01(L)
    t.eq(ok, false)
    t.eq(steps[1].name, 'liens')
    local fs2 = mockfs.new():install()
    fs2:put(L .. '\\data\\x.ini', '')
    t.eq((selftest.t01(L)), false)
  end)

  test('résultats : version de CSP, fichier malformé', function()
    local fs = setup()
    local st = selftest.load(CFG)
    t.eq(selftest.passed(st, 'T-01', 'csp-1'), false)
    t.ok(selftest.record(st, 'T-01', true, 'csp-1'))
    local again = selftest.load(CFG)
    t.eq(selftest.passed(again, 'T-01', 'csp-1'), true)
    t.eq(selftest.passed(again, 'T-01', 'csp-2'), false, 'à refaire après mise à jour de CSP')
    fs:put(CFG .. '\\selftest.json', '{"schema":1,"results":{"T-01":{"ok":true}},"../x":1}')
    t.eq(selftest.passed(selftest.load(CFG), 'T-01', 'csp-1'), false, 'env absent')
    fs:put(CFG .. '\\selftest.json', '{"schema":1,"results":{"x":{"ok":true,"env":"csp-1"}}}')
    t.eq(next(selftest.load(CFG).results), nil, 'identifiant invalide ignoré')
    fs:put(CFG .. '\\selftest.json', '\0\1')
    t.eq(next(selftest.load(CFG).results), nil)
  end)

  test('session : sans T-01 validé, import en lecture seule sans écriture', function()
    local fs = mockfs.new():install()
    local T = 'D:\\AC\\content\\tracks'
    fs:put(T .. '\\alpha\\ui\\ui_track.json', '{"name":"Alpha"}')
    fs:put(T .. '\\alpha\\ai\\fast_lane.ai', synth.ai({ n = 60 }))
    local allowed = false
    local s = session.new({
      tracksDir = T,
      canWrite = function()
        return allowed
      end,
    })
    session.scanLibrary(s):finish()
    local before = fs.ops
    local ok, r = session.import(s, s.library[1].layouts[1]):finish()
    t.ok(ok, r)
    t.eq(r.readOnly, true)
    t.eq(r.readOnlyReason, 'selftest')
    t.eq(fs.ops, before)
    t.ok(r.loaded.fast)
    allowed = true
    ok, r = session.import(s, s.library[1].layouts[1]):finish()
    t.ok(ok, r)
    t.eq(r.readOnly, false)
    t.ok(r.backup)
  end)
end
