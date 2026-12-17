local t = require('tests/lib')
local mockfs = require('tests/mockfs')
local atomic = require('src/core/atomic')

local BASE = 'D:\\AC\\content\\tracks\\piste'
local TARGET = BASE .. '\\ai\\fast_lane.ai'
local OLD_DATA = ('ancien'):rep(100)
local NEW_DATA = ('nouveau'):rep(120)
local BAK = TARGET .. '.bak'
local BAK_DATA = 'copie tierce, ne pas toucher'

local function fresh()
  local fs = mockfs.new():install()
  fs:put(TARGET, OLD_DATA)
  fs:put(BAK, BAK_DATA)
  return fs
end

local function onlyExpectedFiles(fs)
  for k in pairs(fs.files) do
    t.ok(not k:find('%.whk%.'), 'fichier temporaire restant : ' .. k)
  end
end

return function(test)
  test('écriture normale : contenu remplacé, .bak tiers intact, aucun temporaire', function()
    local fs = fresh()
    local ok, e = atomic.write(BASE, TARGET, NEW_DATA)
    mockfs.uninstall()
    t.ok(ok, e)
    t.eq(fs:get(TARGET), NEW_DATA)
    t.eq(fs:get(BAK), BAK_DATA)
    onlyExpectedFiles(fs)
  end)

  test("création d'un fichier absent", function()
    fresh()
    local ok = atomic.write(BASE, BASE .. '\\data\\ai_hints.ini', 'x')
    mockfs.uninstall()
    t.ok(not ok, 'dossier parent absent : refus')
    local fs = fresh()
    fs.dirs[('D:\\AC\\content\\tracks\\piste\\data'):lower()] = true
    ok = atomic.write(BASE, BASE .. '\\data\\ai_hints.ini', 'x')
    mockfs.uninstall()
    t.ok(ok)
    t.eq(fs:get(BASE .. '\\data\\ai_hints.ini'), 'x')
  end)

  test("refus hors dossier, rien n'est écrit", function()
    local fs = fresh()
    local ok, e = atomic.write(BASE, 'D:\\AC\\content\\tracks\\autre\\ai\\fast_lane.ai', NEW_DATA)
    local ok2 = atomic.write(BASE, BASE .. '\\..\\autre\\x', NEW_DATA)
    mockfs.uninstall()
    t.ok(not ok and e:find('hors', 1, true))
    t.ok(not ok2)
    t.eq(#fs.log, 0, 'aucune opération disque')
  end)

  test('validation refusée : cible intacte', function()
    local fs = fresh()
    local ok, e = atomic.write(BASE, TARGET, NEW_DATA, function()
      return false, 'fichier invalide'
    end)
    mockfs.uninstall()
    t.ok(not ok and e:find('fichier invalide', 1, true))
    t.eq(fs:get(TARGET), OLD_DATA)
    onlyExpectedFiles(fs)
  end)

  test('disque plein : cible intacte, temporaire partiel retiré', function()
    local fs = fresh()
    fs.capacity = fs:used() + 50
    local ok, e = atomic.write(BASE, TARGET, NEW_DATA)
    mockfs.uninstall()
    t.ok(not ok and e:find('disque plein', 1, true), e)
    t.eq(fs:get(TARGET), OLD_DATA)
    onlyExpectedFiles(fs)
  end)

  test('pannes à chaque opération : cible intacte ou nouvelle, jamais absente', function()
    for _, op in ipairs({ 'write', 'read', 'move', 'moveto', 'delete' }) do
      for once = 0, 1 do
        local fs = fresh()
        fs:fail(op, nil, 'panne ' .. op, once == 1)
        local ok = atomic.write(BASE, TARGET, NEW_DATA)
        fs:clearFailures()
        local data = fs:get(TARGET)
        t.ok(data == OLD_DATA or data == NEW_DATA, 'panne ' .. op)
        if not ok then
          t.eq(data, OLD_DATA, 'échec signalé mais cible modifiée (' .. op .. ')')
        end
        atomic.recover(BASE, TARGET)
        mockfs.uninstall()
        t.eq(fs:get(BAK), BAK_DATA)
      end
    end
  end)

  test('plantage du jeu à chaque étape, puis recover au démarrage suivant', function()
    -- Nombre d'opérations disque d'une écriture complète.
    local fs = fresh()
    fs.ops = 0
    assert(atomic.write(BASE, TARGET, NEW_DATA))
    local K = fs.ops
    mockfs.uninstall()
    t.ok(K >= 3, 'opérations : ' .. K)
    for k = 1, K do
      fs = fresh()
      fs.ops = 0
      fs.crashAt = k
      local ok, err = pcall(atomic.write, BASE, TARGET, NEW_DATA)
      t.ok(not ok and err == 'CRASH', "plantage attendu à l'étape " .. k)
      -- Démarrage suivant.
      atomic.recover(BASE, TARGET)
      local data = fs:get(TARGET)
      t.ok(data == OLD_DATA or data == NEW_DATA, 'étape ' .. k .. ' : cible ' .. tostring(data and #data))
      t.eq(fs:get(BAK), BAK_DATA)
      onlyExpectedFiles(fs)
      -- Une nouvelle écriture réussit ensuite.
      t.ok(atomic.write(BASE, TARGET, NEW_DATA), 'reprise après étape ' .. k)
      t.eq(fs:get(TARGET), NEW_DATA)
      mockfs.uninstall()
    end
  end)

  test('double panne (relecture finale fausse, cible impossible à retirer) : ancien contenu à l’abri', function()
    local fs = fresh()
    local platform = require('src/core/platform')
    local realRead = platform.readFile
    platform.readFile = function(p)
      if p == TARGET then
        return 'corrompu'
      end
      return realRead(p)
    end
    fs:fail('delete', 'ai\\fast_lane.ai', 'accès refusé')
    local ok, e = atomic.write(BASE, TARGET, NEW_DATA)
    platform.readFile = realRead
    fs:clearFailures()
    t.eq(ok, false)
    t.ok(e:find('whk.keep', 1, true), e)
    atomic.recover(BASE, TARGET)
    t.eq(fs:get(TARGET .. '.whk.keep'), OLD_DATA, 'ancien contenu gardé après recover')
    mockfs.uninstall()
  end)

  test('create ne remplace jamais un fichier existant', function()
    local fs = fresh()
    local ok, e = atomic.create(BASE, TARGET, NEW_DATA)
    t.ok(not ok and e:find('déjà présent', 1, true))
    t.eq(fs:get(TARGET), OLD_DATA)
    ok = atomic.create(BASE, BASE .. '\\ai\\fast_lane.original.ai', OLD_DATA)
    t.ok(ok)
    t.eq(fs:get(BASE .. '\\ai\\fast_lane.original.ai'), OLD_DATA)
    fs.capacity = fs:used() + 10
    ok = atomic.create(BASE, BASE .. '\\ai\\copie.ai', OLD_DATA)
    mockfs.uninstall()
    t.ok(not ok)
    t.eq(fs:get(BASE .. '\\ai\\copie.ai'), nil)
    onlyExpectedFiles(fs)
  end)

  test('remove : suppression directe, refus hors dossier', function()
    local fs = fresh()
    t.ok(atomic.remove(BASE, TARGET))
    t.eq(fs:get(TARGET), nil)
    t.ok(atomic.remove(BASE, TARGET), 'déjà absent : succès')
    t.ok(not atomic.remove(BASE, 'D:\\AC\\x'))
    mockfs.uninstall()
    t.eq(fs:get(BAK), BAK_DATA)
  end)
end
