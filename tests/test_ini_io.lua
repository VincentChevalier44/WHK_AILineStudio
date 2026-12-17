local t = require('tests/lib')
local ini = require('src/core/ini_io')

local function rt(s)
  return ini.serialize(ini.parse(s))
end

return function(test)
  test('aller-retour exact : BOM, CRLF, LF, CR, mixte, sans fin de ligne finale', function()
    local samples = {
      '',
      '\239\187\191[A]\r\nX=1\r\n',
      '[A]\nX = 1 ; commentaire\n\n[B]\nY=2',
      '[A]\rX=1\r',
      '[A]\r\nX=1\n\nY = 2   // note\r\n',
      '  ; en-tête\n[ A ]  ; sec\n  KEY  =   v a l  \n=sans clé\nligne libre\n[B]\nK=1\nK=2\n',
      '\n\n\n',
      '[HINT_0]\r\nSTART=0.105     ; position\r\nEND=0.155\r\nVALUE=0.96\r\nFROM=1\r\nTO=2',
    }
    for i, s in ipairs(samples) do
      t.eq(rt(s), s, 'échantillon ' .. i)
    end
  end)

  test('aller-retour exact sur tous les .ini des fixtures', function()
    local n = 0
    for _, rel in ipairs(t.fixtures()) do
      if rel:sub(-4) == '.ini' then
        local s = t.readFile('tests/fixtures/' .. rel)
        t.eq(rt(s), s, rel)
        n = n + 1
      end
    end
    t.ok(n >= 10, 'fichiers INI testés : ' .. n)
  end)

  test('lecture : valeurs sans espaces ni commentaires, clés insensibles à la casse, dernier doublon', function()
    local d = ini.parse('[ZONE_0]\r\nDETECTION = 0.880 ; d\r\nstart=0.912\r\nEND=0.050//x\r\n[Z]\r\nK=1\r\nK=2\r\n')
    t.eq(ini.get(d, 'zone_0', 'DETECTION'), '0.880')
    t.eq(ini.get(d, 'ZONE_0', 'START'), '0.912')
    t.eq(ini.get(d, 'ZONE_0', 'END'), '0.050')
    t.eq(ini.get(d, 'Z', 'K'), '2')
    t.eq(ini.get(d, 'ABSENTE', 'K'), nil)
    t.eq(ini.get(d, 'Z', 'ABSENTE'), nil)
    t.eq(#ini.sections(d), 2)
  end)

  test('set : seule la valeur change, espaces et commentaire conservés', function()
    local s = '[A]\r\nX =  1   ; garde\r\nY=2\r\n[B]\r\nZ=3\r\n'
    local d = ini.parse(s)
    ini.set(d, 'A', 'X', '0.5')
    t.eq(ini.serialize(d), '[A]\r\nX =  0.5   ; garde\r\nY=2\r\n[B]\r\nZ=3\r\n')
    ini.set(d, 'A', 'NEW', '7')
    t.eq(ini.serialize(d), '[A]\r\nX =  0.5   ; garde\r\nY=2\r\nNEW=7\r\n[B]\r\nZ=3\r\n')
    ini.set(d, 'B', 'W', '9')
    t.eq(ini.serialize(d), '[A]\r\nX =  0.5   ; garde\r\nY=2\r\nNEW=7\r\n[B]\r\nZ=3\r\nW=9\r\n')
  end)

  test('set en fin de fichier sans fin de ligne finale', function()
    local d = ini.parse('[A]\nX=1')
    ini.set(d, 'A', 'Y', '2')
    t.eq(ini.serialize(d), '[A]\nX=1\nY=2')
  end)

  test('set refuse les valeurs dangereuses', function()
    local d = ini.parse('[A]\nX=1\n')
    t.raises(function()
      ini.set(d, 'A', 'X', '1\n[B]')
    end, 'fin de ligne')
    t.raises(function()
      ini.set(d, 'A', 'X', '1;x')
    end, 'commentaire')
    t.raises(function()
      ini.set(d, 'A', 'X=Y', '1')
    end, 'clé invalide')
    t.raises(function()
      ini.set(d, 'ABSENTE', 'X', '1')
    end, 'section absente')
  end)

  test('addSection, renameSection, removeSection', function()
    local d = ini.parse('[A]\r\nX=1\r\n\r\n; avant B\r\n[B]\r\nY=2\r\n')
    ini.addSection(d, 'C')
    ini.set(d, 'C', 'Z', '3')
    t.eq(ini.serialize(d), '[A]\r\nX=1\r\n\r\n; avant B\r\n[B]\r\nY=2\r\n\r\n[C]\r\nZ=3')
    ini.renameSection(d, 'C', 'D')
    t.eq(ini.get(d, 'D', 'Z'), '3')
    ini.removeSection(d, 'A')
    t.eq(ini.serialize(d), '; avant B\r\n[B]\r\nY=2\r\n\r\n[D]\r\nZ=3')
    t.raises(function()
      ini.addSection(d, 'B')
    end, 'déjà présente')
  end)

  test('addSection sur document vide', function()
    local d = ini.parse('')
    ini.addSection(d, 'HINT_0')
    ini.set(d, 'HINT_0', 'START', '0.1')
    t.eq(ini.serialize(d), '[HINT_0]\r\nSTART=0.1')
  end)

  test('entrées malformées : jamais de plantage', function()
    local nasty = {
      '[',
      ']',
      '[A',
      '=',
      '==',
      ';',
      '[]\n=\n',
      ('x'):rep(100000),
      '\0\1\2[A]\0=\0',
      '[A]\n' .. ('K=V\n'):rep(5000),
    }
    for i, s in ipairs(nasty) do
      local ok, out = pcall(rt, s)
      t.ok(ok, 'cas ' .. i)
      t.eq(out, s, 'cas ' .. i)
    end
  end)
end
