-- Répétition générale de bout en bout, côté CSP : platform_csp sur un faux « io » qui imite CSP 0.3.2 (attributs
-- en cdata, booléens), au-dessus du vrai disque, sur une copie de ks_laguna_seca dans tests/tmp. Enchaîne T-01,
-- premier import (R1), enregistrement avec grille reconstruite (R5, R6), réouverture (R3) et restauration (R7).
local t = require('tests/lib')
local realfs = require('tests/realfs')
local csp_io = require('tests/csp_io')
local platform = require('src/core/platform')

local function sha(data)
  return require('src/core/sha256').hex(data)
end

return function(test)
  test('CSP : T-01, origine, enregistrement, réouverture, restauration sur une copie réelle', function()
    local cwd = realfs.cwd()
    local src = cwd .. '\\tests\\fixtures\\ks_laguna_seca'
    local tmp = cwd .. '\\tests\\tmp'
    local L = tmp .. '\\rehearsal_laguna'
    local q, sh = csp_io.q, csp_io.sh
    if not csp_io.readAll(src .. '\\ai\\fast_lane.ai') then
      error('copie de circuit absente : ' .. src)
    end
    -- Dossier de travail sous tests\tmp uniquement (vérifié avant toute suppression).
    assert(L:sub(1, #tmp + 1) == tmp .. '\\' and not L:find('%.%.'), 'dossier de travail hors de tests\\tmp')
    sh('rmdir /s /q ' .. q(L))
    sh('mkdir ' .. q(L))
    for _, d in ipairs({ 'ai', 'data', 'ui' }) do
      sh('xcopy /e /i /q /y ' .. q(src .. '\\' .. d) .. ' ' .. q(L .. '\\' .. d))
    end
    -- Tracé sans ligne idéale (comme fn_snetterton/200) : un fichier absent doit être vu absent (essai en jeu).
    os.remove(L .. '\\data\\ideal_line.ai')
    local realIo = io
    rawset(_G, 'io', csp_io.io)
    local hadAc = rawget(_G, 'ac')
    rawset(_G, 'ac', hadAc or { FolderID = {} })
    local ok, err = pcall(function()
      platform.set(require('src/core/platform_csp').impl())
      local selftest = require('src/core/selftest')
      local scan = require('src/core/track_scan')
      local backup = require('src/core/backup')
      local versions = require('src/core/versions')
      local spline = require('src/core/spline_io')
      local read = csp_io.readAll
      local fast = L .. '\\ai\\fast_lane.ai'
      local before = {
        fast_lane = sha(read(fast)),
        pit_lane = sha(read(L .. '\\ai\\pit_lane.ai')),
      }

      local ls = scan.layouts(L)
      t.eq(#ls, 1)
      t.ok(ls[1].hasLine, 'ligne trouvée')
      t.eq(ls[1].files.fast_lane.size, #read(fast), 'taille lue par attributs cdata')

      local passed, steps = selftest.t01(L)
      local failed = {}
      for _, s in ipairs(steps) do
        if not s.ok then
          failed[#failed + 1] = s.name .. ' ' .. tostring(s.detail)
        end
      end
      t.ok(passed, 'T-01 : ' .. table.concat(failed, ', '))
      t.ok(not csp_io.isDir(L .. '\\ai\\WHK_AILineStudio\\selftest'), 'T-01 nettoyé')

      t.eq(ls[1].files.ideal_line.exists, false, 'ligne idéale absente vue absente')
      local st, e = backup.open(L)
      t.ok(st, 'R1 : ' .. tostring(e and e.message))
      t.ok(backup.currentOrigin(st, 'ideal_line').absent, 'origine de la ligne idéale : absente')
      for key, s0 in pairs(before) do
        local o = backup.currentOrigin(st, key)
        t.eq(sha(read(L .. '\\ai\\WHK_AILineStudio\\' .. o.file)), s0, 'origine ' .. key .. ' identique')
      end

      local doc = spline.clone(scan.load(ls[1]).fast)
      doc.points[100].x = doc.points[100].x + 0.5
      local bytes, we = spline.write(doc)
      if not bytes then
        t.eq(we.code, 'E_GRID_STALE')
        spline.setGrid(doc, assert(require('src/core/grid').build(doc)))
        bytes = assert(spline.write(doc))
      end
      local res = versions.save(st, { fast_lane = bytes }, { mode = 'version', name = 'répétition' })
      t.ok(res.ok, res.error)
      t.ok(read(fast) == bytes, 'fichier en jeu = ligne modifiée')
      t.ok(spline.read(read(fast)), 'ligne écrite relue')

      local st2 = assert(backup.open(L))
      for _, ev in ipairs(st2.events) do
        t.ok(ev.kind ~= 'newOrigin', 'R3 : pas de nouvelle origine')
      end
      local r2 = versions.restore(st2, { origin = 'first' })
      t.ok(r2.ok, r2.error)
      t.eq(sha(read(fast)), before.fast_lane, 'origine restaurée octet pour octet')
      t.ok(#assert(versions.list(st2)) >= 2, 'versions archivées')
    end)
    rawset(_G, 'io', realIo)
    rawset(_G, 'ac', hadAc)
    platform.reset()
    sh('rmdir /s /q ' .. q(L))
    if not ok then
      error(err, 0)
    end
  end)
end
