-- Primitives d'E/S côté CSP (platform_csp) sur un faux « io » : formes d'io.scanDir (rappel, liste), attributs
-- en table ou absents, repli sur io.fileSize. Premier essai en jeu : inventaire vide et lignes « absentes ».
local t = require('tests/lib')
local csp = require('src/core/platform_csp')

local FILES = { ['D:\\T\\a\\x.ai'] = 7 }
local DIRS = { ['D:\\T'] = { 'a', 'b' }, ['D:\\T\\a'] = { 'x.ai' } }

local function fakeIo(opts)
  local io2 = {
    dirExists = function(p)
      return DIRS[p] ~= nil
    end,
    fileExists = function(p)
      return FILES[p] ~= nil
    end,
    exists = function(p)
      return FILES[p] ~= nil or DIRS[p] ~= nil
    end,
  }
  if opts.callback then
    io2.scanDir = function(p, _, cb)
      if type(cb) ~= 'function' then
        error('forme liste absente')
      end
      local names = { '.', '..' }
      for _, n in ipairs(DIRS[p] or {}) do
        names[#names + 1] = n
      end
      for _, n in ipairs(names) do
        local r = cb(n, {})
        if r ~= nil then
          return r
        end
      end
    end
  elseif opts.list then
    io2.scanDir = function(p, _, cb)
      if cb then
        error('rappel non géré')
      end
      return DIRS[p] or {}
    end
  end
  if opts.attrs then
    io2.getAttributes = function(p)
      if FILES[p] then
        return { exists = true, fileSize = FILES[p], isDirectory = false, lastWriteTime = 5 }
      end
      if opts.ambiguous then
        -- Comme CSP 0.3.2 en jeu : chemin absent sans exists = false, taille 0.
        return { fileSize = 0, isDirectory = DIRS[p] ~= nil }
      end
      return { exists = DIRS[p] ~= nil, isDirectory = DIRS[p] ~= nil }
    end
  end
  if opts.fileSize then
    io2.fileSize = function(p)
      return FILES[p] or -1
    end
  end
  return io2
end

return function(test)
  test('io.scanDir : forme à rappel ou forme liste ; tailles par attributs ou par io.fileSize', function()
    local realIo = io
    local ok, err = pcall(function()
      for _, opts in ipairs({
        { callback = true, attrs = true },
        { list = true, attrs = true },
        { callback = true, fileSize = true },
        { list = true, fileSize = true },
        { callback = true, attrs = true, ambiguous = true },
      }) do
        rawset(_G, 'io', fakeIo(opts))
        local impl = csp.impl()
        local names = impl.listDir('D:\\T')
        t.eq(names and #names, 2)
        t.eq(names[1], 'a')
        t.eq(impl.fileSize('D:\\T\\a\\x.ai'), 7)
        t.eq(impl.fileSize('D:\\T\\a\\absent.ai'), nil)
        t.eq(impl.fileSize('D:\\T\\a'), nil, 'dossier : pas une taille')
        t.eq(impl.attributes('D:\\T\\a\\absent.ai'), nil, "absent : pas d'attributs")
        t.eq(impl.isLink('D:\\T\\a\\absent.ai'), false)
        local at = impl.attributes('D:\\T\\a\\x.ai')
        t.eq(at and at.size, 7)
        t.eq(impl.attributes('D:\\T\\a').isDirectory, true)
        local r = csp.selfCheck('D:\\T')
        t.eq(r.entries, 2)
      end
    end)
    rawset(_G, 'io', realIo)
    if not ok then
      error(err, 0)
    end
  end)

  test('aucun appel à la bibliothèque C (ffi.C) : le LuaJIT de CSP ne résout pas memcmp (essai en jeu)', function()
    local realfs = require('tests/realfs')
    local h = assert(io.popen('dir /s /b "' .. realfs.cwd() .. '\\src\\*.lua"'))
    local found = {}
    for path in h:lines() do
      local f = assert(io.open(path, 'rb'))
      local n = 0
      for line in f:lines() do
        n = n + 1
        local code = line:gsub('%-%-.*$', '')
        if code:find('ffi%.C[%.%[]') then
          found[#found + 1] = path .. ':' .. n
        end
      end
      f:close()
    end
    h:close()
    t.eq(#found, 0, table.concat(found, ', '))
  end)

  test('binio.memeq : zones égales, différence au début, au milieu, dans les octets de fin', function()
    local binio = require('src/core/binio')
    local a = ('abcdefghij'):rep(7) -- 70 octets : 17 mots + 2 octets
    t.ok(binio.memeq(a, a, #a))
    for _, pos in ipairs({ 1, 35, 69, 70 }) do
      local b = a:sub(1, pos - 1) .. 'Z' .. a:sub(pos + 1)
      t.eq(binio.memeq(a, b, #a), false, 'différence à ' .. pos)
      t.ok(binio.memeq(a, b, pos - 1), 'égal avant ' .. pos)
    end
    t.ok(binio.memeq(a, 'x', 0))
  end)
end
