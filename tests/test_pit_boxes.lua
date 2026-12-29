-- Boxes supplémentaires (PDR §14.3, v1.2) : lecture de l'arbre de nœuds .kn5, ajout de nœuds (octets d'origine
-- gardés), emplacements mesurés (sol, murs), écriture dans une copie sur disque simulé (nouveau .kn5,
-- models_*.ini et ui_track.json de la copie), puis Donington GP installé en lecture seule.
local t = require('tests/lib')
local mockfs = require('tests/mockfs')
local binio = require('src/core/binio')
local pb = require('src/core/pit_boxes')
local platform = require('src/core/platform')

local function str(w, s)
  w:i32(#s)
  w:raw(s)
end

-- nodes : { name, dummy = {x,y,z} } ou { name, verts, idx } ; racine factice, translation (tx, ty, tz).
local function kn5file(nodes, tx, ty, tz)
  local w = binio.writer()
  w:raw('sc6969')
  w:i32(6)
  w:i32(0)
  w:i32(0) -- textures
  w:i32(0) -- matériaux
  w:i32(1)
  str(w, 'root')
  w:i32(#nodes)
  w:raw(string.char(1))
  for _, v in ipairs({ 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, tx or 0, ty or 0, tz or 0, 1 }) do
    w:f32(v)
  end
  for _, nd in ipairs(nodes) do
    if nd.dummy then
      w:i32(1)
      str(w, nd.name)
      w:i32(0)
      w:raw(string.char(1))
      local d = nd.dummy
      for _, v in ipairs({ 0, 0, -1, 0, 0, 1, 0, 0, 1, 0, 0, 0, d[1], d[2], d[3], 1 }) do
        w:f32(v)
      end
    else
      w:i32(2)
      str(w, nd.name)
      w:i32(0)
      w:raw(string.char(1, 0, 0, 0))
      w:i32(#nd.verts)
      for _, v in ipairs(nd.verts) do
        w:f32(v[1])
        w:f32(v[2])
        w:f32(v[3])
        for _ = 1, 8 do
          w:f32(0)
        end
      end
      w:i32(#nd.idx)
      for _, i in ipairs(nd.idx) do
        w:raw(string.char(i % 256, math.floor(i / 256)))
      end
      w:i32(0)
      w:i32(0)
      for _ = 1, 6 do
        w:f32(0)
      end
      w:raw(string.char(1))
    end
  end
  return w:result()
end

local function rect(name, x0, x1, z0, z1, y)
  return {
    name = name,
    verts = { { x0, y, z0 }, { x1, y, z0 }, { x0, y, z1 }, { x1, y, z1 } },
    idx = { 0, 1, 2, 1, 3, 2 },
  }
end

-- Mur vertical en travers de la rangée, en x, de z0 à z1, hauteur 0 à 2 m.
local function wall(name, x, z0, z1)
  return {
    name = name,
    verts = { { x, 0, z0 }, { x, 0, z1 }, { x, 2, z0 }, { x, 2, z1 } },
    idx = { 0, 1, 2, 1, 3, 2 },
  }
end

-- Mur haut (20 m) parallèle à la rangée, de x0 à x1 en z : deux grands triangles, sommets au pied et au sommet
-- seulement (comme à Donington).
local function tallWall(name, x0, x1, z)
  return {
    name = name,
    verts = { { x0, 0, z }, { x1, 0, z }, { x0, 20, z }, { x1, 20, z } },
    idx = { 0, 1, 2, 1, 3, 2 },
  }
end

-- Rangée de 5 boxes (x = -18 … 18, pas 9 m, z = 5, à 1 m du sol) et 9 places de grille.
local function spawns()
  local nodes = {}
  for k = 0, 4 do
    nodes[#nodes + 1] = { name = 'AC_PIT_' .. k, dummy = { -18 + 9 * k, 1, 5 } }
  end
  for k = 0, 8 do
    nodes[#nodes + 1] = { name = 'AC_START_' .. k, dummy = { 10 * k, 1, 40 } }
  end
  return kn5file(nodes, 0, 0, 0)
end

local C = 'D:\\ac\\content\\tracks\\don_whk_x'

return function(test)
  test(
    'arbre .kn5 : nœuds ajoutés à la racine, octets d’origine gardés, relecture identique plus les ajouts',
    function()
      local data = spawns()
      local tree = assert(pb.readTree(data))
      t.eq(#tree.nodes, 15)
      t.eq(#pb.numbered(tree, 'PIT'), 5)
      t.eq(pb.numbered(tree, 'PIT')[5].node.world[13], 18)
      local w = {}
      for k = 1, 16 do
        w[k] = tree.nodes[2].world[k]
      end
      w[13], w[14], w[15] = 27, 1, 5
      local out = assert(pb.append(data, tree, { { name = 'AC_PIT_5', world = w, active = 1 } }))
      local off = tree.root.nchOffset
      t.eq(out:sub(1, off), data:sub(1, off))
      t.eq(out:sub(off + 5, #data), data:sub(off + 5))
      local back = assert(pb.readTree(out))
      t.eq(#back.nodes, 16)
      local pits = pb.numbered(back, 'PIT')
      t.eq(#pits, 6)
      t.near(pits[6].node.world[13], 27, 1e-4)
      -- Racine décalée : la matrice locale compense, la position monde est celle demandée.
      local moved = kn5file({ { name = 'AC_PIT_0', dummy = { 0, 1, 5 } } }, 100, 0, -50)
      local mt = assert(pb.readTree(moved))
      local w2 = {}
      for k = 1, 16 do
        w2[k] = mt.nodes[2].world[k]
      end
      w2[13], w2[14], w2[15] = 109, 1, -45
      local mo = assert(pb.readTree(assert(pb.append(moved, mt, { { name = 'AC_PIT_1', world = w2, active = 1 } }))))
      t.near(mo.nodes[3].world[13], 109, 1e-3)
      t.near(mo.nodes[3].world[15], -45, 1e-3)
      -- Fichiers malformés : refus, jamais d'erreur Lua.
      for _, bad in ipairs({ '', 'sc6969', data:sub(1, 200), data .. 'x', 'xx' .. data:sub(3) }) do
        local r, e = pb.readTree(bad)
        t.eq(r, nil)
        t.ok(type(e) == 'string', 'message')
      end
    end
  )

  test('champ pitboxes : texte ou nombre remplacé, reste du fichier intact', function()
    t.eq(pb.setJsonNumber('{"name":"A","pitboxes": "30",}', 'pitboxes', 24), '{"name":"A","pitboxes": "24",}')
    t.eq(pb.setJsonNumber('{"pitboxes": 30}', 'pitboxes', 24), '{"pitboxes": 24}')
    t.eq(pb.setJsonNumber('{"name":"A"}', 'pitboxes', 24), nil)
  end)

  test('nombre de boxes CM : champ racine uniquement, commentaires, champ absent et doublon',function()
    local a='/* "pitboxes": 8 */{"other":{"pitboxes":13},"pitboxes":"7"}'
    t.eq(pb.withCount(a,12),'/* "pitboxes": 8 */{"other":{"pitboxes":13},"pitboxes":"12"}')
    t.eq(pb.withCount('{}',12),'{"pitboxes":12}')
    t.eq(pb.withCount('{"pitboxes":3,"pitboxes":2}',12),nil)
    t.eq(pb.withCount('[]',12),nil)
    t.eq(pb.withCount('{"name":"OK"}',12),'{"pitboxes":12,"name":"OK"}')
    t.eq(pb.withCount('{"name":"OK"}',-1),nil)
  end)

  test('boxes : numéros discontinus et panne à chaque publication, aucune référence orpheline',function()
    local path=C..'\\models_gp.ini'
    local file=C..'\\ui\\gp\\ui_track.json'
    local model=C..'\\spawns.kn5'
    local newFile=C..'\\spawns_whkpits.kn5'
    local text='[MODEL_0]\nFILE=physics.kn5\n[MODEL_1]\nFILE=spawns.kn5\n[DYNAMIC_OBJECT_0]\nFILE=spawns.kn5\n'
    local original='{"name":"GP","pitboxes":5}'
    local opts={copyDir=C,circuit='don',layout='gp',layoutDir=C..'\\gp',uiFile=file,allowed=function() return true end}
    for _,scenario in ipairs({'none','hole','duplicate','spawns_whkpits.kn5','ui_track.json','models_gp.ini','ok'}) do
      local fs=mockfs.new()
      fs:put(C..'\\physics.kn5',kn5file({rect('1PITS',-60,60,0,10,0)}))
      fs:put(C..'\\gp\\data\\surfaces.ini','[SURFACE_0]\nKEY=PITS\nFRICTION=0.97\nIS_VALID_TRACK=0\n')
      fs:put(file,original)
      fs:put(path,text)
      local data=spawns()
      if scenario=='none' then data=data:gsub('AC_PIT_','XX_PIT_')
      elseif scenario=='hole' then data=data:gsub('AC_PIT_2','AC_PIT_7')
      elseif scenario=='duplicate' then data=data:gsub('AC_START_2','AC_START_1')
      elseif scenario~='ok' then fs:fail('write',scenario,'simulation',true) end
      fs:put(model,data)
      fs:install()
      local result,err=pb.addToCopy(opts)
      mockfs.uninstall()
      t.eq(fs:get(model),data)
      if scenario=='ok' then
        t.ok(result,err and err.key)
        t.eq(result.after,9)
        t.eq(fs:get(path),(text:gsub('spawns.kn5','spawns_whkpits.kn5',1)))
        t.eq(fs:get(file),'{"name":"GP","pitboxes":9}')
      else
        t.eq(result,nil,scenario)
        t.eq(err.key,scenario=='none' and 'pits.err.noPits' or
          (scenario=='hole' or scenario=='duplicate') and 'pits.err.incomplete' or 'pits.err.write')
        t.eq(fs:get(newFile),nil,scenario)
        t.eq(fs:get(path),text,scenario)
        t.eq(fs:get(file),original,scenario)
      end
    end
  end)

  test(
    'copie : 4 boxes ajoutés là où la place est mesurée, mur évité, models_*.ini et ui_track.json mis à jour',
    function()
      local fs = mockfs.new()
      local physics = kn5file({
        rect('1PITS', -60, 60, 0, 10, 0),
        wall('1WALL', 27, 0, 10), -- en travers de l'emplacement x = 27
        tallWall('2WALL', -40, -32, 6.5), -- mur haut à 1,5 m de l'emplacement x = -36
      })
      fs:put(C .. '\\physics.kn5', physics)
      fs:put(C .. '\\spawns.kn5', spawns())
      fs:put(C .. '\\models_gp.ini', '[MODEL_0]\r\nFILE=physics.kn5\r\n\r\n[MODEL_1]\r\nFILE=spawns.kn5\r\n')
      fs:put(C .. '\\gp\\data\\surfaces.ini', '[SURFACE_0]\nKEY=PITS\nFRICTION=0.97\nIS_VALID_TRACK=0\n')
      fs:put(C .. '\\ui\\gp\\ui_track.json', '{"name":"X GP","pitboxes":"9"}')
      fs:install()
      local spawnsBefore = fs:get(C .. '\\spawns.kn5')
      local res, err = pb.addToCopy({
        copyDir = C,
        circuit = 'don_whk_x',
        layout = 'gp',
        layoutDir = C .. '\\gp',
        uiFile = C .. '\\ui\\gp\\ui_track.json',
        allowed = function(p)
          return p:lower():sub(1, #C + 1) == C:lower() .. '\\'
        end,
      })
      t.ok(res, err and err.key)
      t.eq(res.before, 5)
      t.eq(res.starts, 9)
      t.eq(res.added, 4)
      t.eq(res.after, 9)
      t.eq(fs:get(C .. '\\spawns.kn5'), spawnsBefore, 'fichier copié intact')
      t.eq(
        fs:get(C .. '\\models_gp.ini'),
        '[MODEL_0]\r\nFILE=physics.kn5\r\n\r\n[MODEL_1]\r\nFILE=spawns_whkpits.kn5\r\n'
      )
      t.eq(fs:get(C .. '\\ui\\gp\\ui_track.json'), '{"name":"X GP","pitboxes":"9"}', 'déjà 9 places')
      local tree = assert(pb.readTree(fs:get(C .. '\\spawns_whkpits.kn5')))
      local xs = {}
      for _, e in ipairs(pb.numbered(tree, 'PIT')) do
        local w = e.node.world
        if e.n >= 5 then
          xs[#xs + 1] = math.floor(w[13] + 0.5)
          t.near(w[14], 1, 1e-3, 'hauteur au-dessus du sol')
          t.near(w[15], 5, 1e-3)
        end
      end
      t.eq(table.concat(xs, ','), '-27,36,-45,45', 'emplacements x = 27 et x = -36 écartés (murs)')
      -- Deuxième passage : déjà fait, rien de plus.
      local again = assert(pb.addToCopy({
        copyDir = C,
        circuit = 'don_whk_x',
        layout = 'gp',
        layoutDir = C .. '\\gp',
        allowed = function()
          return true
        end,
      }))
      t.eq(again.added, 0)
      mockfs.uninstall()
    end
  )

  test('Donington GP installé : 2 emplacements sûrs (murs de 20 m), 21 boxes ; les 19 existants passent', function()
    local te = require('src/core/track_edges')
    local kn5 = require('src/core/kn5_io')
    local root = 'D:\\SteamLibrary\\steamapps\\common\\assettocorsa'
    local cdir = root .. '\\content\\tracks\\fn_donington'
    local data = platform.readFile(cdir .. '\\spawns_gp.kn5')
    if not data then
      io.write('    (Donington GP absent : test sauté)\n')
      return
    end
    local keys = te.surfaceKeys({
      platform.readFile(root .. '\\system\\data\\surfaces.ini'),
      platform.readFile(cdir .. '\\layout_gp\\data\\surfaces.ini'),
    })
    local match = te.keyMatcher(keys)
    local meshes, walls = {}, {}
    for _, f in ipairs(te.modelFiles(cdir, 'fn_donington', 'layout_gp')) do
      local r = kn5.load(f, function(n)
        return match(n) ~= nil or n:match('^%d+WALL') ~= nil
      end)
      for _, m in ipairs(r and r.meshes or {}) do
        if m.name:match('^%d+WALL') then
          walls[#walls + 1] = m
        else
          meshes[#meshes + 1] = { name = m.name, key = match(m.name), mesh = m }
        end
      end
    end
    local tree = assert(pb.readTree(data))
    local boxes = {}
    for _, e in ipairs(pb.numbered(tree, 'PIT')) do
      local w = e.node.world
      boxes[#boxes + 1] = { x = w[13], y = w[14], z = w[15] }
    end
    t.eq(#boxes, 19)
    local starts = #pb.numbered(tree, 'START')
    t.eq(starts, 30)
    local slots = pb.findSlots(boxes, starts - #boxes, te.buildIndex(meshes), walls)
    t.eq(#slots, 2)
    local ks = {}
    for _, s in ipairs(slots) do
      ks[#ks + 1] = s.k
    end
    t.eq(table.concat(ks, ','), '-1,1')
    -- Contre-épreuve : le même contrôle de sol et de murs accepte les 19 boxes existants.
    local again = pb.findSlots(boxes, 19, te.buildIndex(meshes), walls, { existing = true })
    t.eq(#again, 19)
    io.write(('    Donington GP : 19 boxes + %d emplacements sûrs\n'):format(#slots))
  end)
end
