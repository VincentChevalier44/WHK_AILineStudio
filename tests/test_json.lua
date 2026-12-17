local t = require('tests/lib')
local json = require('src/core/json')

return function(test)
  test('aller-retour de valeurs typiques', function()
    local v = {
      schema = 1,
      app = 'WHK AI LineStudio',
      files = { { name = 'fast_lane.original.ai', size = 1296096, sha256 = ('a'):rep(64), absent = false } },
      empty = {},
      note = 'é "guillemets" \\ \n\t fin',
      ratio = 0.125,
      neg = -3,
    }
    local s = json.encode(v)
    local back, e = json.decode(s)
    t.ok(back, e)
    t.eq(json.encode(back), s, 'stabilité')
    t.eq(back.files[1].size, 1296096)
    t.eq(back.note, v.note)
    t.eq(back.ratio, 0.125)
  end)

  test('encodage déterministe (clés triées)', function()
    t.eq(json.encode({ b = 1, a = 2 }), '{\n  "a": 2,\n  "b": 1\n}\n')
    t.eq(json.encode({}), '[]\n')
    t.eq(json.encode({ 1, 2 }), '[\n  1,\n  2\n]\n')
  end)

  test('décodage : échappements, BOM, null', function()
    t.eq(json.decode('"\\u00e9\\u20ac\\/"'), 'é€/')
    t.eq(json.decode('\239\187\191 [1, 2.5e2, -0.5] ')[2], 250)
    t.eq(json.decode('null'), json.null)
    t.eq(json.decode('{"a":{"b":[true,false]}}').a.b[2], false)
  end)

  test("refus typés, jamais d'exception", function()
    local bad = {
      '',
      '{',
      '[1,]',
      '{"a" 1}',
      '{"a":1,}',
      '"non terminée',
      '"\\x"',
      '"\\u12"',
      'tru',
      '1 2',
      '{a:1}',
      '"ligne\nbrute"',
      ('['):rep(100) .. (']'):rep(100),
      '--',
      'function() end',
    }
    for _, s in ipairs(bad) do
      local ok, v, e = pcall(json.decode, s)
      t.ok(ok, 'exception sur ' .. s)
      t.eq(v, nil, s)
      t.ok(type(e) == 'string' and e:find('json.decode', 1, true), s)
    end
    t.eq(select(1, json.decode(nil)), nil)
    t.eq(select(1, json.decode((' '):rep(json.MAX_SIZE + 1))), nil)
  end)

  test('encodage refusé : nombres non finis, clés mixtes', function()
    t.raises(function()
      json.encode({ x = 0 / 0 })
    end, 'non fini')
    t.raises(function()
      json.encode({ [1] = 1, a = 2 })
    end, 'clé non textuelle')
  end)

  test("mutations aléatoires d'un manifeste : pas d'exception", function()
    local s = json.encode({ files = { { a = 'x', n = 12 } }, ok = true })
    math.randomseed(7)
    for _ = 1, 2000 do
      local i = math.random(1, #s)
      local m = s:sub(1, i - 1) .. string.char(math.random(0, 255)) .. s:sub(i + 1)
      local ok = pcall(json.decode, m)
      t.ok(ok)
    end
  end)
end
