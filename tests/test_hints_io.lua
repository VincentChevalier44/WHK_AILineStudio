local t = require('tests/lib')
local hints = require('src/core/hints_io')
local ini = require('src/core/ini_io')

local SAMPLE = table.concat({
  '[BRAKEHINT_0]',
  'START=0.0',
  'END=0.0',
  'VALUE=0.00',
  '',
  '[HINT_0]',
  'START=0.105     ; zone 1',
  'END=0.155',
  'VALUE=0.96',
  '',
  '[DANGER_0]',
  'START=0.101',
  'END=0.13',
  'LEFT=1.0',
  'RIGHT=0',
  '',
  '[HINT_1]',
  'START=0.5',
  'END=0.6',
  'VALUE=1.05',
  '',
  '[MAXSPEED_0]',
  'START=0.2',
  'END=0.3',
  'VALUE=150',
  '',
}, '\r\n')

return function(test)
  test('lecture des quatre types de sections', function()
    local hd = hints.read(SAMPLE)
    t.ok(hd.existed)
    t.eq(#hd.zones, 5)
    local h = hints.zonesOf(hd, 'HINT')
    t.eq(#h, 2)
    t.eq(h[1].start, 0.105)
    t.eq(h[1].finish, 0.155)
    t.eq(h[1].value, 0.96)
    local dz = hints.zonesOf(hd, 'DANGER')[1]
    t.eq(dz.left, 1)
    t.eq(dz.right, 0)
    t.eq(hints.zonesOf(hd, 'MAXSPEED')[1].value, 150)
    t.eq(hints.write(hd), SAMPLE)
  end)

  test('aller-retour sur les ai_hints.ini des fixtures', function()
    local n = 0
    for _, rel in ipairs(t.fixtures()) do
      if rel:match('ai_hints%.ini$') then
        local s = t.readFile('tests/fixtures/' .. rel)
        local hd = hints.read(s)
        t.eq(hints.write(hd), s, rel)
        n = n + 1
      end
    end
    t.ok(n >= 4)
  end)

  test('setHints : HINT modifiées, autres sections intactes', function()
    local hd = hints.read(SAMPLE)
    hints.setHints(hd, {
      { start = 0.10, finish = 0.16, value = 0.95 },
      { start = 0.7, finish = 0.75, value = 1.0 },
      { start = 0.8, finish = 0.85, value = 0.9 },
    })
    local h = hints.zonesOf(hd, 'HINT')
    t.eq(#h, 3)
    t.eq(h[1].section, 'HINT_0')
    t.eq(h[2].section, 'HINT_1')
    t.eq(h[3].section, 'HINT_2')
    t.eq(h[1].value, 0.95)
    t.eq(h[3].start, 0.8)
    -- Commentaire de la première consigne conservé.
    t.ok(hints.write(hd):find('START=0.1     ; zone 1', 1, true))
    -- Sections non HINT identiques à l'original.
    local before, after = ini.parse(SAMPLE), hd.ini
    for _, name in ipairs({ 'BRAKEHINT_0', 'DANGER_0', 'MAXSPEED_0' }) do
      local a, b = ini.findSection(before, name), ini.findSection(after, name)
      local sa, sb = {}, {}
      for i = a.first, a.last do
        sa[#sa + 1] = before.lines[i].text
      end
      for i = b.first, b.last do
        sb[#sb + 1] = after.lines[i].text
      end
      -- Une ligne vide de séparation peut s'ajouter en fin de section quand une consigne est ajoutée après.
      t.eq((table.concat(sb, '|'):gsub('|$', '')), (table.concat(sa, '|'):gsub('|$', '')), name)
    end
  end)

  test('setHints : réduction et renumérotation contiguë', function()
    local hd = hints.read('[HINT_0]\nSTART=0.1\nEND=0.2\nVALUE=1\n[HINT_3]\nSTART=0.4\nEND=0.5\nVALUE=1\n')
    hints.setHints(hd, { { start = 0.4, finish = 0.5, value = 0.9 } })
    t.eq(hints.write(hd), '[HINT_0]\nSTART=0.4\nEND=0.5\nVALUE=0.9\n')
    hints.setHints(hd, {})
    t.eq(#hints.zonesOf(hd, 'HINT'), 0)
  end)

  test('fichier absent : créé à la première consigne', function()
    local hd = hints.read(nil)
    t.ok(not hd.existed)
    t.eq(hints.write(hd), '')
    hints.setHints(hd, { { start = 0.25, finish = 0.3, value = 0.96 } })
    t.eq(hints.write(hd), '[HINT_0]\r\nSTART=0.25\r\nEND=0.3\r\nVALUE=0.96')
  end)

  test('setHints refuse les consignes invalides', function()
    local hd = hints.read(SAMPLE)
    t.raises(function()
      hints.setHints(hd, { { start = 0.5, finish = 0.4, value = 1 } })
    end, 'hors 0–1')
    t.raises(function()
      hints.setHints(hd, { { start = 0.1, finish = 0.2, value = 3 } })
    end, 'VALUE')
    t.raises(function()
      hints.setHints(hd, { { start = 0.1 } })
    end, 'incomplète')
    t.eq(hints.write(hd), SAMPLE, 'document inchangé après refus')
  end)

  test("valeurs illisibles : nil, pas d'erreur", function()
    local hd = hints.read('[HINT_0]\nSTART=abc\nEND=nan\nVALUE=inf\n')
    local z = hd.zones[1]
    t.eq(z.start, nil)
    t.eq(z.finish, nil)
    t.eq(z.value, nil)
  end)

  test('format des nombres', function()
    t.eq(hints.fmt(0.105, 6), '0.105')
    t.eq(hints.fmt(1, 3), '1.0')
    t.eq(hints.fmt(0.96, 3), '0.96')
  end)
end
