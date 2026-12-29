-- Session de travail sauvegardée automatiquement (PDR §16) : aller-retour octet pour octet du document courant et
-- de chaque niveau de la pile, session périmée (R4), fichiers tronqués / géants / piégés, borne de taille, pannes.
local ffi = require('ffi')
local t = require('tests/lib')
local mockfs = require('tests/mockfs')
local synth = require('tests/synth')
local spline = require('src/core/spline_io')
local hints = require('src/core/hints_io')
local json = require('src/core/json')
local platform = require('src/core/platform')
local sha256 = require('src/core/sha256')
local workspace = require('src/core/workspace')
local geometry = require('src/core/geometry')
local corner = require('src/core/corner_ops')
local autosave = require('src/core/autosave')

local SET = 'D:\\Documents\\Assetto Corsa\\cfg\\apps\\whk_ailinestudio'
local SET_KEY = SET:lower()
local CIRCUIT, LAYOUT = 'ks_piste', 'gp'
local SESS = autosave.dirFor(SET, CIRCUIT, LAYOUT)
local MANIFEST = SESS .. '\\session.json'

local FAST = synth.ai({ n = 120, grid = 'nested' })
local PIT = synth.ai({ n = 80, radius = 50 })
local HINTS = '; consignes\n[HINT_0]\nSTART=0.1\nEND=0.2\nVALUE=0.9\n'

-- Document de travail d'un import (objets neufs à chaque appel, comme une relecture des fichiers).
local function newWs(fast, pit, hintsText)
  local f = fast and assert(spline.read(fast))
  local p = pit and assert(spline.read(pit))
  return workspace.new({ layout = {}, loaded = { fast = f, pit = p, hints = hints.read(hintsText), game = {} } })
end

-- Signature exacte d'un document : octets, champs Lua, et ce que l'enregistrement écrirait.
local function sig(doc)
  if doc == nil then
    return 'nil'
  end
  if doc.ini then
    return 'H' .. tostring(doc.existed) .. '|' .. hints.write(doc)
  end
  local keys = {}
  for k in pairs(doc) do
    keys[#keys + 1] = k
  end
  table.sort(keys)
  local written = spline.write(doc)
  return table.concat({
    doc.version,
    doc.n,
    doc.lapTime,
    doc.sampleCount,
    doc.hasGrid,
    tostring(doc.gridOffset),
    ffi.string(doc.points, doc.n * spline.POINT_SIZE),
    ffi.string(doc.extra, doc.n * spline.EXTRA_SIZE),
    doc.gridRaw or '-',
    doc.gridRawPoints or '-',
    doc.gridSrc and sha256.hex(doc.gridSrc) or '-',
    json.encode(doc.grid or {}),
    table.concat(keys, ','),
    type(written) == 'string' and written or 'périmé',
  }, '|')
end

local function sameState(a, b, msg)
  for _, k in ipairs({ 'fast', 'pit', 'hints' }) do
    t.ok(sig(a.bundle[k]) == sig(b.bundle[k]), (msg or '') .. ' : ' .. k .. ' différent')
    t.eq(a.bundle[k] == a.origin[k], b.bundle[k] == b.origin[k], (msg or '') .. ' : identité d’origine ' .. k)
  end
  t.eq(workspace.dirty(a), workspace.dirty(b), (msg or '') .. ' : dirty')
  t.eq(table.concat(workspace.changedFiles(a), ','), table.concat(workspace.changedFiles(b), ','))
end

local function moved(doc, from, to, dx)
  local d = spline.clone(doc)
  for i = from, to do
    d.points[i].x = d.points[i].x + dx
    d.extra[i].v[0] = d.extra[i].v[0] + 1
  end
  return d
end

local function commitFast(ws, doc, label)
  local b = ws.bundle
  return workspace.commit(ws, label, { fast = doc, pit = b.pit, hints = b.hints })
end

-- Six commandes couvrant tous les cas de commands.lua, puis deux annulations (pile de rétablissement non vide).
local function edit(ws)
  commitFast(ws, moved(ws.bundle.fast, 10, 12, 1.5), { key = 'editor.cmd.move', params = { n = 3, name = 'virage 1' } })
  local b = ws.bundle
  local nh = hints.read(hints.write(b.hints) .. '[HINT_1]\nSTART=0.3\nEND=0.4\nVALUE=0.95\n')
  workspace.commit(ws, { key = 'editor.cmd.hint' }, { fast = b.fast, pit = b.pit, hints = nh })
  -- Stands : grille recalculée puis points déplacés (métadonnées gridRaw, hasGrid, lapTime).
  b = ws.bundle
  local p = spline.clone(b.pit)
  spline.setGrid(p, 'GRILLE-RECALCULEE')
  p.points[5].z = p.points[5].z + 2
  p.lapTime = 81234
  workspace.commit(ws, { key = 'pits.cmd.edit' }, { fast = b.fast, pit = p, hints = b.hints })
  -- Document entier (nombre de points changé), puis une plage dessus.
  commitFast(ws, assert(spline.read(synth.ai({ n = 140 }))), { key = 'editor.cmd.redraw' })
  commitFast(ws, moved(ws.bundle.fast, 100, 139, -0.5), { key = 'editor.cmd.move', params = { n = 1 } })
  commitFast(ws, moved(ws.bundle.fast, 0, 3, 0.25), { key = 'editor.cmd.move', params = { n = 2 } })
  workspace.undo(ws)
  workspace.undo(ws)
end

local function freshFs()
  local fs = mockfs.new():install()
  fs:put(SET .. '\\settings.ini', '[SETTINGS]\n')
  return fs
end

local function newSess(fs)
  return assert(autosave.new(SET, CIRCUIT, LAYOUT, fs.clock))
end

-- Compare deux documents de travail niveau par niveau : annuler jusqu'au bout, puis tout rétablir.
local function lockstep(a, b)
  sameState(a, b, 'courant')
  t.eq(#b.stack.undoList, #a.stack.undoList, 'niveaux d’annulation')
  t.eq(#b.stack.redoList, #a.stack.redoList, 'niveaux de rétablissement')
  t.eq(b.stack.bytes, a.stack.bytes, 'coût mémoire de la pile')
  local depth = 0
  while a.stack:canUndo() do
    local ca, cb = workspace.undo(a), workspace.undo(b)
    depth = depth + 1
    t.ok(cb, 'annulation possible après restauration')
    t.eq(json.encode(cb.label), json.encode(ca.label), 'libellé')
    sameState(a, b, 'annuler ' .. depth)
  end
  t.ok(not b.stack:canUndo())
  while a.stack:canRedo() do
    local ca, cb = workspace.redo(a), workspace.redo(b)
    t.ok(cb, 'rétablissement possible après restauration')
    t.eq(json.encode(cb.label), json.encode(ca.label), 'libellé')
    sameState(a, b, 'rétablir')
  end
  t.ok(not b.stack:canRedo())
  return depth
end

-- Toute opération qui modifie le disque reste sous le dossier de réglages.
local function onlyInside(fs)
  for _, line in ipairs(fs.log) do
    local op, p = line:match('^(%S+) (.*)$')
    if op ~= 'read' then
      local k = p:lower()
      t.ok(k == SET_KEY or k:sub(1, #SET_KEY + 1) == SET_KEY .. '\\', 'opération hors réglages : ' .. line)
    end
  end
end

local function blobs()
  local out = {}
  for _, name in ipairs(platform.listDir(SESS) or {}) do
    if name:match('^%x+%.bin$') then
      out[#out + 1] = name
    end
  end
  return out
end

local function untouched(ws)
  t.ok(not ws.stack:canUndo() and not ws.stack:canRedo(), 'pile intacte')
  t.ok(ws.bundle.fast == ws.origin.fast and ws.bundle.pit == ws.origin.pit and ws.bundle.hints == ws.origin.hints)
end

return function(test)
  test('session A vers B : récupérer le type de tracé et le conserver après annuler puis rétablir',function()
    local fs=freshFs()
    local ws=newWs(nil,nil,HINTS)
    local doc=assert(spline.read(FAST))
    doc.pointToPoint=true
    commitFast(ws,doc,{key='maj.genCommand'})
    commitFast(ws,moved(doc,8,10,0.2),{key='maj.genCommand'})
    t.ok(autosave.save(newSess(fs),ws))
    local ws2=newWs(nil,nil,HINTS)
    t.ok(autosave.load(SET,CIRCUIT,LAYOUT,ws2))
    t.ok(ws2.bundle.fast.pointToPoint)
    t.ok(workspace.undo(ws2))
    t.ok(ws2.bundle.fast.pointToPoint)
    t.ok(workspace.redo(ws2))
    t.ok(ws2.bundle.fast.pointToPoint)
    mockfs.uninstall()
  end)
  test('aller-retour octet pour octet : document courant et chaque niveau, annuler/rétablir identiques', function()
    local fs = freshFs()
    local ws = newWs(FAST, PIT, HINTS)
    edit(ws)
    local sess = newSess(fs)
    local ok, info = autosave.save(sess, ws)
    t.ok(ok, info)
    t.eq(info.undo, 4)
    t.eq(info.redo, 2)
    t.eq(info.truncated, false)
    t.ok(fs:get(MANIFEST), 'session.json écrit')
    -- Les octets d'origine (corps lus, grille source = fichier entier) ne sont jamais copiés.
    for _, name in ipairs(blobs()) do
      t.ok(fs:get(SESS .. '\\' .. name) ~= FAST, 'fichier d’origine copié')
    end
    onlyInside(fs)
    local ws2 = newWs(FAST, PIT, HINTS)
    local peek, why = autosave.peek(SET, CIRCUIT, LAYOUT, ws2)
    t.ok(peek, why)
    t.eq(peek.undo, 4)
    t.eq(peek.redo, 2)
    local sess2, info2 = autosave.load(SET, CIRCUIT, LAYOUT, ws2)
    t.ok(sess2, info2)
    t.eq(info2.undo, 4)
    -- Le contexte de jeu et l'origine du document de travail ne bougent pas.
    t.ok(ws2.origin.fast and ws2.bundle.fast ~= ws2.origin.fast)
    t.eq(lockstep(ws, ws2), 4)
    -- Après tout annulé : plus rien de modifié (les documents d'origine ont repris leur identité).
    while ws2.stack:canUndo() do
      workspace.undo(ws2)
    end
    t.eq(workspace.dirty(ws2), false)
    t.eq(#workspace.changedFiles(ws2), 0)
    t.ok(ws2.bundle.fast == ws2.origin.fast and ws2.bundle.pit == ws2.origin.pit)
    t.ok(ws2.bundle.hints == ws2.origin.hints)
    -- L'état de sauvegarde rendu par load reprend sans rien réécrire.
    t.eq(autosave.due(sess2, fs.clock + 1000, ws2), true)
    local ok3, info3 = autosave.save(sess2, ws2)
    t.ok(ok3, info3)
    t.eq(info3.written, 0, 'aucun blob réécrit après restauration')
  end)

  test('sans pit_lane ni ai_hints.ini : documents absents et consignes « existed » restaurés', function()
    local fs = freshFs()
    local ws = newWs(FAST, nil, nil)
    local b = ws.bundle
    workspace.commit(ws, { key = 'editor.cmd.hint' }, {
      fast = b.fast,
      pit = nil,
      hints = hints.read('[HINT_0]\nSTART=0.5\nEND=0.6\nVALUE=0.9\n'),
    })
    commitFast(ws, moved(ws.bundle.fast, 50, 60, 2), { key = 'editor.cmd.move' })
    local ok, info = autosave.save(newSess(fs), ws)
    t.ok(ok, info)
    local ws2 = newWs(FAST, nil, nil)
    t.ok(autosave.load(SET, CIRCUIT, LAYOUT, ws2))
    t.eq(ws2.bundle.pit, nil)
    lockstep(ws, ws2)
    while ws2.stack:canUndo() do
      workspace.undo(ws2)
    end
    t.ok(ws2.bundle.hints == ws2.origin.hints and ws2.bundle.hints.existed == false)
    -- Fichier de consignes apparu depuis : l'origine a changé, session périmée.
    t.eq(select(2, autosave.load(SET, CIRCUIT, LAYOUT, newWs(FAST, nil, HINTS))), 'stale')
  end)

  test('session périmée (mod mis à jour, R4), autre tracé, document déjà modifié, aucune session', function()
    local fs = freshFs()
    local ws = newWs(FAST, PIT, HINTS)
    edit(ws)
    t.ok(autosave.save(newSess(fs), ws))
    -- Fichier en jeu différent de l'origine enregistrée.
    local updated = newWs(synth.ai({ n = 120, grid = 'nested', radius = 201 }), PIT, HINTS)
    t.eq(select(2, autosave.peek(SET, CIRCUIT, LAYOUT, updated)), 'stale')
    t.eq(select(2, autosave.load(SET, CIRCUIT, LAYOUT, updated)), 'stale')
    untouched(updated)
    local hintsChanged = newWs(FAST, PIT, HINTS .. '\n')
    t.eq(select(2, autosave.load(SET, CIRCUIT, LAYOUT, hintsChanged)), 'stale')
    -- Autre tracé (même nom à la casse près) : dossier distinct, rien à proposer.
    t.eq(select(2, autosave.load(SET, 'KS_PISTE', LAYOUT, newWs(FAST, PIT, HINTS))), 'none')
    -- Manifeste d'un autre tracé posé dans ce dossier : jamais proposé, jamais effacé.
    local otherDir = autosave.dirFor(SET, 'KS_PISTE', LAYOUT)
    fs:put(otherDir .. '\\session.json', fs:get(MANIFEST))
    t.eq(select(2, autosave.load(SET, 'KS_PISTE', LAYOUT, newWs(FAST, PIT, HINTS))), 'other')
    t.eq(autosave.clear(SET, 'KS_PISTE', LAYOUT), false, 'session d’un autre tracé non effacée')
    t.ok(fs:get(otherDir .. '\\session.json'))
    platform.deleteFile(otherDir .. '\\session.json')
    -- Document déjà modifié : la session ne l'écrase pas.
    local busy = newWs(FAST, PIT, HINTS)
    commitFast(busy, moved(busy.bundle.fast, 1, 2, 1), { key = 'x' })
    t.eq(select(2, autosave.load(SET, CIRCUIT, LAYOUT, busy)), 'busy')
    t.eq(#busy.stack.undoList, 1)
    t.eq(select(2, autosave.load(SET, 'autre', LAYOUT, newWs(FAST, PIT, HINTS))), 'none')
    t.eq(select(2, autosave.peek(SET, 'autre', LAYOUT, newWs(FAST, PIT, HINTS))), 'none')
  end)

  test('fichiers tronqués, géants, altérés, JSON piégé : refusés proprement, document intact', function()
    local fs = freshFs()
    local ws = newWs(FAST, PIT, HINTS)
    edit(ws)
    t.ok(autosave.save(newSess(fs), ws))
    local good = fs:get(MANIFEST)
    local m0 = assert(json.decode(good))
    local goodBlobs = {}
    for _, name in ipairs(blobs()) do
      goodBlobs[name] = fs:get(SESS .. '\\' .. name)
    end
    local function reset()
      fs:put(MANIFEST, good)
      for name, data in pairs(goodBlobs) do
        fs:put(SESS .. '\\' .. name, data)
      end
      fs.log = {}
    end
    -- Un seul document de travail pour tous les refus (un refus ne doit jamais le modifier : untouched le vérifie).
    -- Relire les fichiers à chaque cas déclenche un plantage du JIT de LuaJIT dans spline_io.read, sans lien
    -- avec ce module (problème antérieur, reproductible sans autosave).
    local probe = newWs(FAST, PIT, HINTS)
    local function expectCorrupt(label)
      local w = probe
      local s, why, detail = autosave.load(SET, CIRCUIT, LAYOUT, w)
      t.eq(s, nil, label)
      t.eq(why, 'corrupt', label .. ' (' .. tostring(detail) .. ')')
      untouched(w)
      return detail
    end
    local function withManifest(label, mutate)
      reset()
      local m = assert(json.decode(good))
      mutate(m)
      fs:put(MANIFEST, json.encode(m))
      expectCorrupt(label)
    end

    reset()
    fs:put(MANIFEST, good:sub(1, math.floor(#good / 2)))
    expectCorrupt('manifeste tronqué')
    reset()
    fs:put(MANIFEST, ('['):rep(autosave.MAX_MANIFEST_BYTES + 1))
    fs.log = {}
    expectCorrupt('manifeste géant')
    for _, line in ipairs(fs.log) do
      t.ok(line ~= 'read ' .. MANIFEST, 'manifeste géant relu')
    end
    reset()
    fs:put(MANIFEST, ('['):rep(200) .. (']'):rep(200))
    expectCorrupt('imbrication excessive')
    reset()
    fs:put(MANIFEST, '')
    expectCorrupt('manifeste vide')

    -- Blobs : altéré (même taille), géant (jamais relu), absent.
    local name = next(goodBlobs)
    reset()
    local data = goodBlobs[name]
    fs:put(SESS .. '\\' .. name, string.char((data:byte(1) + 1) % 256) .. data:sub(2))
    expectCorrupt('blob altéré')
    for n2 in pairs(goodBlobs) do
      reset()
      fs:put(SESS .. '\\' .. n2, ('G'):rep(autosave.MAX_BYTES + 1))
      fs.log = {}
      expectCorrupt('blob géant')
      for _, line in ipairs(fs.log) do
        t.ok(line ~= 'read ' .. SESS .. '\\' .. n2, 'blob géant relu')
      end
    end
    reset()
    platform.deleteFile(SESS .. '\\' .. name)
    expectCorrupt('blob absent')

    -- JSON piégé.
    withManifest('format inconnu', function(m)
      m.format = 99
    end)
    withManifest('chemin dans une empreinte', function(m)
      for _, d in ipairs(m.docs) do
        if d.k == 'spline' then
          d.body = '..\\..\\..\\AC\\content\\tracks\\piste\\ai\\fast_lane'
        end
      end
    end)
    withManifest('plage hors du document', function(m)
      for _, c in ipairs(m.undo) do
        if c.fast and c.fast.points then
          c.fast.points.off = 1000000
        end
      end
    end)
    withManifest('plage négative', function(m)
      for _, c in ipairs(m.undo) do
        if c.fast and c.fast.points then
          c.fast.points.off = -20
        end
      end
    end)
    withManifest('métadonnée n injectée', function(m)
      for _, c in ipairs(m.undo) do
        if c.pit then
          c.pit.meta.n = { old = { n = 5 }, new = { n = 100000 } }
        end
      end
    end)
    withManifest('champ de document inconnu', function(m)
      for _, d in ipairs(m.docs) do
        if d.k == 'spline' then
          d.f.evil = { n = 1 }
        end
      end
    end)
    withManifest('drapeau de grille effacé', function(m)
      for _, d in ipairs(m.docs) do
        if d.k == 'spline' then
          d.f.hasGrid = { z = true }
        end
      end
    end)
    withManifest('libellé non textuel', function(m)
      m.undo[1].label = { key = 42 }
    end)
    withManifest('libellé avec code', function(m)
      m.undo[1].label = { key = 'x', params = { f = { { { { { { 'trop profond' } } } } } } } }
    end)
    withManifest('référence de document hors liste', function(m)
      m.current.fast = #m.docs + 5
    end)
    withManifest('document de mauvais type', function(m)
      m.current.fast = m.current.hints
    end)
    withManifest('nombre géant', function(m)
      for _, c in ipairs(m.undo) do
        if c.pit then
          c.pit.meta.lapTime = { old = { n = 0 }, new = { n = 1e300 } }
        end
      end
    end)
    withManifest('pile trop longue', function(m)
      for i = 1, autosave.MAX_LEVELS + 1 do
        m.undo[i] = m.undo[1]
      end
    end)
    withManifest('document entier incohérent', function(m)
      for _, c in ipairs(m.undo) do
        if c.fast and c.fast.kind == 'whole' then
          c.fast.after = c.fast.before
        end
      end
    end)
    withManifest('origine forgée vers un fichier', function(m)
      for _, d in ipairs(m.docs) do
        if d.k == 'spline' and d.f.gridSrc then
          d.f.gridSrc = { o = 'C:\\Windows\\win.ini' }
        end
      end
    end)
    -- Le manifeste d'origine reste lisible : rien n'a été abîmé par les refus.
    reset()
    local w = newWs(FAST, PIT, HINTS)
    t.ok(autosave.load(SET, CIRCUIT, LAYOUT, w))
    t.eq(#w.stack.undoList, #m0.undo)
  end)

  test(
    'fixture Kunos : diagnostic et opération d’éditeur réelle avant la sauvegarde, aller-retour exact',
    function()
      local fs = freshFs()
      local base = 'tests/fixtures/ks_laguna_seca/'
      local fast, pit = t.readFile(base .. 'ai/fast_lane.ai'), t.readFile(base .. 'ai/pit_lane.ai')
      local text = t.readFile(base .. 'data/ai_hints.ini')
      local ws = newWs(fast, pit, text)
      t.eq(ws.origin.fast.hasGrid, 1, 'fixture avec grille')
      -- Le diagnostic et la géométrie passent sur les documents avant la sauvegarde (aucun champ ajouté).
      workspace.analyse(ws)
      local ctx = workspace.context(ws)
      local line = geometry.line(ws.bundle.fast, true)
      local turns = line:turns()
      t.ok(#turns > 1)
      local done = 0
      for k = 1, 2 do
        local d = spline.clone(ws.bundle.fast)
        corner.shiftCorner(d, line, turns[k], 0.5, ctx.edges)
        if commitFast(ws, d, { key = 'editor.corner.shift', params = { delta = 0.5 } }) then
          done = done + 1
        end
        line = geometry.line(ws.bundle.fast, true)
      end
      local d = spline.clone(ws.bundle.fast)
      if corner.shiftBrake(d, line, turns[1], -10) then
        commitFast(ws, d, { key = 'editor.corner.brake' })
      end
      t.ok(done > 0, 'opération d’éditeur appliquée')
      commitFast(ws, moved(ws.bundle.fast, 0, 30, 0.2), { key = 'editor.cmd.move' })
      workspace.undo(ws)
      workspace.analyse(ws)
      local ok, info = autosave.save(newSess(fs), ws)
      t.ok(ok, info)
      local ws2 = newWs(fast, pit, text)
      local s2, why = autosave.load(SET, CIRCUIT, LAYOUT, ws2)
      t.ok(s2, why)
      lockstep(ws, ws2)
      while ws2.stack:canUndo() do
        workspace.undo(ws2)
      end
      t.eq(workspace.dirty(ws2), false)
      t.ok(spline.write(ws2.bundle.fast) == fast, 'retour à l’origine octet pour octet')
    end
  )

  test('blob retiré entre deux sauvegardes : réécrit, session toujours lisible', function()
    local fs = freshFs()
    local ws = newWs(FAST, PIT, HINTS)
    edit(ws)
    local sess = newSess(fs)
    t.ok(autosave.save(sess, ws))
    for _, name in ipairs(blobs()) do
      platform.deleteFile(SESS .. '\\' .. name)
    end
    commitFast(ws, moved(ws.bundle.fast, 5, 6, 1), { key = 'n' })
    local ok, info = autosave.save(sess, ws)
    t.ok(ok, info)
    local ws2 = newWs(FAST, PIT, HINTS)
    t.ok(autosave.load(SET, CIRCUIT, LAYOUT, ws2))
    lockstep(ws, ws2)
  end)

  test('stockage adressé par contenu : rien de réécrit, seulement le neuf, blobs orphelins retirés', function()
    local fs = freshFs()
    local ws = newWs(FAST, PIT, HINTS)
    edit(ws)
    local sess = newSess(fs)
    local ok, info = autosave.save(sess, ws)
    t.ok(ok, info)
    t.ok(info.written > 0)
    local ok2, info2 = autosave.save(sess, ws)
    t.ok(ok2, info2)
    t.eq(info2.written, 0, 'deuxième sauvegarde : aucun blob écrit')
    -- Une nouvelle commande vide la pile de rétablissement : ses blobs deviennent orphelins.
    commitFast(ws, moved(ws.bundle.fast, 20, 21, 3), { key = 'editor.cmd.move' })
    local ok3, info3 = autosave.save(sess, ws)
    t.ok(ok3, info3)
    -- Neuf : corps du document courant + octets avant/après des deux plages (points, extra).
    t.ok(info3.written >= 1 and info3.written <= 5, 'seulement le neuf : ' .. info3.written)
    t.eq(info3.redo, 0)
    local m = assert(json.decode(fs:get(MANIFEST)))
    local onDisk = {}
    for _, name in ipairs(blobs()) do
      local h = name:sub(1, 64)
      onDisk[h] = true
      t.ok(m.blobs[h], 'blob orphelin resté : ' .. name)
    end
    for h in pairs(m.blobs) do
      t.ok(onDisk[h], 'blob cité absent : ' .. h)
    end
    local total = 0
    for _, name in ipairs(blobs()) do
      total = total + #fs:get(SESS .. '\\' .. name)
    end
    t.eq(total, info3.bytes, 'octets annoncés = octets sur disque')
    onlyInside(fs)
  end)

  test('borne de taille : niveaux anciens écartés et signalés, document courant toujours gardé', function()
    local fs = freshFs()
    local ws = newWs(FAST, PIT, HINTS)
    for i = 1, 20 do
      commitFast(
        ws,
        moved(ws.bundle.fast, (i * 5) % 100, (i * 5) % 100 + 15, 0.1 * i),
        { key = 'm', params = { i = i } }
      )
    end
    local sess = newSess(fs)
    local ok, full = autosave.save(sess, ws)
    t.ok(ok, full)
    t.eq(full.undo, 20)
    local saved = autosave.MAX_BYTES
    autosave.MAX_BYTES = math.floor(full.bytes / 2)
    local ok2, info = autosave.save(sess, ws)
    autosave.MAX_BYTES = saved
    t.ok(ok2, info)
    t.eq(info.truncated, true)
    t.ok(info.undo > 0 and info.undo < 20, 'niveaux gardés : ' .. info.undo)
    t.ok(info.bytes <= math.floor(full.bytes / 2))
    local total = 0
    for _, name in ipairs(blobs()) do
      total = total + #fs:get(SESS .. '\\' .. name)
    end
    t.ok(total <= math.floor(full.bytes / 2), 'disque borné')
    local ws2 = newWs(FAST, PIT, HINTS)
    local s2, i2 = autosave.load(SET, CIRCUIT, LAYOUT, ws2)
    t.ok(s2, i2)
    t.eq(i2.truncated, true)
    t.eq(#ws2.stack.undoList, info.undo)
    sameState(ws, ws2, 'courant')
    -- Les niveaux gardés sont les plus récents, identiques.
    for k = 1, info.undo do
      local ca, cb = workspace.undo(ws), workspace.undo(ws2)
      t.eq(cb.label.params.i, ca.label.params.i)
      sameState(ws, ws2, 'niveau ' .. k)
    end
    t.ok(not ws2.stack:canUndo())
    -- Document courant seul au-delà de la borne : refus, session précédente intacte.
    local before = fs:get(MANIFEST)
    autosave.MAX_BYTES = 100
    local ok3, e3 = autosave.save(sess, ws)
    autosave.MAX_BYTES = saved
    t.eq(ok3, false)
    t.ok(tostring(e3):find('volumineux', 1, true), e3)
    t.eq(fs:get(MANIFEST), before)
  end)

  test('pannes : écriture impossible ou jeu fermé pendant la sauvegarde, session précédente lisible', function()
    local fs = freshFs()
    local ws = newWs(FAST, PIT, HINTS)
    edit(ws)
    local sess = newSess(fs)
    t.ok(autosave.save(sess, ws))
    local undoBefore = #ws.stack.undoList
    commitFast(ws, moved(ws.bundle.fast, 30, 40, 1), { key = 'n' })
    fs:fail('write', '.bin', 'disque plein', true)
    local ok, e = autosave.save(sess, ws)
    t.eq(ok, false)
    t.ok(tostring(e):find('disque plein', 1, true), e)
    local w = newWs(FAST, PIT, HINTS)
    t.ok(autosave.load(SET, CIRCUIT, LAYOUT, w))
    t.eq(#w.stack.undoList, undoBefore, 'session précédente')
    -- Plantage à chaque étape possible de la sauvegarde : jamais d'exception, toujours une session lisible.
    for step = 1, 12 do
      fs:clearFailures()
      commitFast(ws, moved(ws.bundle.fast, step, step + 1, 0.5), { key = 's', params = { step = step } })
      fs.crashAt = fs.ops + step
      local okc = autosave.save(sess, ws)
      fs:clearFailures()
      local w2 = newWs(FAST, PIT, HINTS)
      local s2, why = autosave.load(SET, CIRCUIT, LAYOUT, w2)
      t.ok(s2, 'session illisible après plantage à l’étape ' .. step .. ' : ' .. tostring(why))
      if okc then
        t.eq(#w2.stack.undoList, math.min(#ws.stack.undoList, autosave.MAX_LEVELS))
      end
    end
    -- Après remise en état, une sauvegarde complète réussit.
    local okf, inf = autosave.save(sess, ws)
    t.ok(okf, inf)
    onlyInside(fs)
  end)

  test('tâche : cède la main, instantané cohérent même si l’édition continue', function()
    local fs = freshFs()
    local ws = newWs(FAST, PIT, HINTS)
    edit(ws)
    local impl = fs:impl()
    impl.yield = coroutine.yield
    platform.set(impl)
    local sess = newSess(fs)
    local undoAtStart = #ws.stack.undoList
    local co = coroutine.create(function()
      return autosave.save(sess, ws)
    end)
    local yields, ok, a, b = 0
    repeat
      ok, a, b = coroutine.resume(co)
      t.ok(ok, a)
      if coroutine.status(co) ~= 'dead' then
        yields = yields + 1
        if yields == 1 then
          commitFast(ws, moved(ws.bundle.fast, 60, 70, 1), { key = 'pendant' })
        end
      end
    until coroutine.status(co) == 'dead'
    t.ok(yields > 0, 'la sauvegarde cède la main')
    t.ok(a, b)
    t.eq(b.undo, undoAtStart)
    -- Hors tâche, la plateforme ne cède jamais la main (comme platform_csp hors de jobs).
    platform.set(fs:impl())
    local ws2 = newWs(FAST, PIT, HINTS)
    t.ok(autosave.load(SET, CIRCUIT, LAYOUT, ws2))
    t.eq(#ws2.stack.undoList, undoAtStart)
    -- La commande faite pendant la sauvegarde rend une nouvelle sauvegarde due.
    t.eq(autosave.due(sess, fs.clock + autosave.INTERVAL_S + 1, ws), true)
  end)

  test('cadence de 30 s, session vide, effacement limité aux fichiers de l’app', function()
    local fs = freshFs()
    local ws = newWs(FAST, PIT, HINTS)
    local sess = assert(autosave.new(SET, CIRCUIT, LAYOUT, 1000))
    t.eq(autosave.due(sess, 1029), false)
    t.eq(autosave.due(sess, 1030), true)
    -- Rien de modifié : rien n'est écrit.
    local ok, info = autosave.save(sess, ws)
    t.ok(ok, info)
    t.eq(info.empty, true)
    t.ok(not platform.dirExists(SESS), 'aucun dossier de session créé')
    t.eq(autosave.due(sess, fs.clock + 1000, ws), false, 'pas de modification : rien de dû')
    edit(ws)
    t.eq(autosave.due(sess, sess.lastSave + autosave.INTERVAL_S - 1, ws), false)
    t.eq(autosave.due(sess, sess.lastSave + autosave.INTERVAL_S, ws), true)
    t.ok(autosave.save(sess, ws))
    t.eq(autosave.due(sess, sess.lastSave + 1000, ws), false, 'sauvegardé, pas de modification')
    -- Effacement : un fichier étranger dans le dossier est gardé.
    fs:put(SESS .. '\\notes.txt', 'à moi')
    t.ok(autosave.clear(SET, CIRCUIT, LAYOUT, sess))
    t.ok(not fs:get(MANIFEST))
    t.eq(#blobs(), 0)
    t.eq(fs:get(SESS .. '\\notes.txt'), 'à moi')
    platform.deleteFile(SESS .. '\\notes.txt')
    t.ok(autosave.save(sess, ws))
    t.ok(autosave.clear(SET, CIRCUIT, LAYOUT, sess))
    t.ok(not platform.dirExists(SESS), 'dossier vide retiré')
    t.eq(select(2, autosave.load(SET, CIRCUIT, LAYOUT, newWs(FAST, PIT, HINTS))), 'none')
    -- Après effacement, l'état de sauvegarde réécrit tout ce qu'il faut.
    local ok2, info2 = autosave.save(sess, ws)
    t.ok(ok2, info2)
    t.ok(info2.written > 0)
    t.ok(autosave.load(SET, CIRCUIT, LAYOUT, newWs(FAST, PIT, HINTS)))
    -- Noms de tracé dangereux : refus propre, jamais d'exception.
    t.ok(autosave.new(SET, 'a', 'CON'), 'nom réservé nettoyé')
    t.ok(autosave.new(SET, 'a', 'b.').dir:find('a__b%.%-%x+$'), 'nom terminé par l’empreinte')
    local bad = autosave.new('relatif', CIRCUIT, LAYOUT)
    t.eq(bad, nil)
    t.eq(autosave.clear('relatif', CIRCUIT, LAYOUT), false)
    onlyInside(fs)
  end)
end
