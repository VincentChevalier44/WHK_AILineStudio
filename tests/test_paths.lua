local t = require('tests/lib')
local paths = require('src/core/paths')
local platform = require('src/core/platform')

local BASE = 'D:\\Steam\\assettocorsa\\content\\tracks\\monza\\ai'

return function(test)
  test('normalize : séparateurs, doublons, racine, lecteur', function()
    t.eq(paths.normalize('d:/a//b/./c/'), 'D:\\a\\b\\c')
    t.eq(paths.normalize('C:\\'), 'C:\\')
    t.eq(paths.normalize('c:/'), 'C:\\')
    t.eq(paths.normalize('D:\\Pistes\\Circuit du Mans é\\ai'), 'D:\\Pistes\\Circuit du Mans é\\ai')
  end)

  test('normalize : refus', function()
    local bad = {
      '',
      'relatif\\a',
      '\\a\\b',
      '\\\\serveur\\partage\\a',
      '\\\\?\\C:\\a',
      '\\\\.\\PhysicalDrive0',
      'C:\\a\\..\\b',
      'C:\\a\\..',
      'C:\\a\\b:flux',
      'C:\\a\\CON',
      'C:\\a\\nul.txt',
      'C:\\a\\COM1.ai',
      'C:\\a\\fin.',
      'C:\\a\\fin ',
      'C:\\a\\x<y',
      'C:\\a\\x|y',
      'C:\\a\\x?',
      'C:\\a\\x*',
      'C:\\a\\x"y',
      'C:\\a\\tab\there',
      'C:\\a\0b',
      'C:a\\b',
    }
    for _, p in ipairs(bad) do
      local n = paths.normalize(p)
      t.eq(n, nil, ('refus attendu pour %q'):format(p))
    end
    t.eq(paths.normalize(nil), nil)
  end)

  test('assertInside : accepte les sous-chemins, casse et séparateurs indifférents', function()
    t.eq(paths.assertInside(BASE, BASE .. '\\WHK_AILineStudio\\x.ai'), BASE .. '\\WHK_AILineStudio\\x.ai')
    t.ok(paths.checkInside(BASE, 'd:/steam/ASSETTOCORSA/content/tracks/monza/ai/fast_lane.ai'))
    t.ok(paths.checkInside(BASE .. '\\', BASE .. '\\fast_lane.ai'))
  end)

  test('assertInside : refus hors dossier', function()
    local bad = {
      BASE,
      BASE .. '\\',
      BASE .. '\\..\\data\\ai_hints.ini',
      BASE .. '2\\fast_lane.ai',
      'D:\\Steam\\assettocorsa\\content\\tracks\\monza\\data\\x',
      'C:\\Steam\\assettocorsa\\content\\tracks\\monza\\ai\\x',
      '\\\\?\\' .. BASE .. '\\x',
      BASE .. '\\sub\\..\\..\\x',
      BASE .. '\\x:ads',
    }
    for _, p in ipairs(bad) do
      t.eq((paths.checkInside(BASE, p)), nil, ('refus attendu pour %q'):format(p))
    end
    t.raises(function()
      paths.assertInside(BASE, 'C:\\Windows\\x')
    end, 'refusée hors de')
  end)

  test('assertInside : liens symboliques et jonctions refusés', function()
    platform.set({
      isLink = function(p)
        return p:lower():find('\\lien', 1, true) ~= nil
      end,
    })
    local ok, e = pcall(function()
      t.ok(paths.checkInside(BASE, BASE .. '\\normal\\x'))
      t.eq((paths.checkInside(BASE, BASE .. '\\lien\\x')), nil)
      t.eq((paths.checkInside(BASE .. '\\lien', BASE .. '\\lien\\x')), nil, 'base elle-même un lien')
    end)
    platform.reset()
    assert(ok, e)
  end)

  test('join et dirname, basename', function()
    t.eq(
      paths.join(BASE, 'WHK_AILineStudio', 'versions/v1', 'fast_lane.ai'),
      BASE .. '\\WHK_AILineStudio\\versions\\v1\\fast_lane.ai'
    )
    t.eq(paths.join(BASE, '..'), nil)
    t.eq(paths.join(BASE, 'a:b'), nil)
    t.eq(paths.dirname('C:\\a\\b'), 'C:\\a')
    t.eq(paths.dirname('C:\\a'), 'C:\\')
    t.eq(paths.basename('C:\\a\\b.ai'), 'b.ai')
    t.eq(paths.basename('C:/a/b/'), 'b')
  end)

  test('same', function()
    t.ok(paths.same('c:/A/b', 'C:\\a\\B\\'))
    t.ok(not paths.same('c:/A/b', 'C:\\a\\c'))
  end)

  test('safeName', function()
    t.eq(paths.safeName('Ma version : test/1'), 'Ma version _ test_1')
    t.eq(paths.safeName('  ..  '), nil)
    t.eq(paths.safeName('CON'), nil)
    t.eq(paths.safeName('nom.'), 'nom')
    t.eq(paths.safeName(('é'):rep(40), 61), ('é'):rep(30), 'caractère UTF-8 coupé retiré')
    t.eq(paths.safeName(('a'):rep(100)), ('a'):rep(60))
    t.eq(paths.safeName(nil), nil)
  end)
end
