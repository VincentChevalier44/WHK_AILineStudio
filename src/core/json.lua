-- JSON minimal et strict pour les manifestes de l'app (manifest.json, versions.json).
-- Décodage par analyse descendante, sans jamais exécuter de code (PDR §18), profondeur et taille bornées.
-- Encodage déterministe : clés triées, indentation de 2 espaces, fins de ligne '\n'.
local M = {}

M.MAX_SIZE = 4 * 1024 * 1024 -- octets
M.MAX_DEPTH = 32

local ESC =
  { ['"'] = '\\"', ['\\'] = '\\\\', ['\b'] = '\\b', ['\f'] = '\\f', ['\n'] = '\\n', ['\r'] = '\\r', ['\t'] = '\\t' }

local function encodeString(s)
  return '"' .. s:gsub('[%c"\\]', function(c)
    return ESC[c] or ('\\u%04x'):format(c:byte())
  end) .. '"'
end

M.quote = encodeString

local function isArray(t)
  local n = 0
  for k in pairs(t) do
    if type(k) ~= 'number' or k < 1 or k % 1 ~= 0 then
      return false
    end
    n = n + 1
  end
  for i = 1, n do
    if t[i] == nil then
      return false
    end
  end
  return true, n
end

local function encode(v, indent, depth)
  assert(depth <= M.MAX_DEPTH, 'json.encode : profondeur excessive')
  local tv = type(v)
  if v == nil or v == M.null then
    return 'null'
  elseif tv == 'boolean' then
    return v and 'true' or 'false'
  elseif tv == 'number' then
    assert(v == v and v ~= math.huge and v ~= -math.huge, 'json.encode : nombre non fini')
    if v % 1 == 0 and math.abs(v) < 2 ^ 53 then
      return ('%d'):format(v)
    end
    return ('%.17g'):format(v)
  elseif tv == 'string' then
    return encodeString(v)
  elseif tv == 'table' then
    local pad, padIn = ('  '):rep(indent), ('  '):rep(indent + 1)
    local arr, n = isArray(v)
    if arr then
      if n == 0 then
        return '[]'
      end
      local parts = {}
      for i = 1, n do
        parts[i] = padIn .. encode(v[i], indent + 1, depth + 1)
      end
      return '[\n' .. table.concat(parts, ',\n') .. '\n' .. pad .. ']'
    end
    local keys = {}
    for k in pairs(v) do
      assert(type(k) == 'string', 'json.encode : clé non textuelle')
      keys[#keys + 1] = k
    end
    table.sort(keys)
    if #keys == 0 then
      return '{}'
    end
    local parts = {}
    for i, k in ipairs(keys) do
      parts[i] = padIn .. encodeString(k) .. ': ' .. encode(v[k], indent + 1, depth + 1)
    end
    return '{\n' .. table.concat(parts, ',\n') .. '\n' .. pad .. '}'
  end
  error('json.encode : type non pris en charge : ' .. tv)
end

-- Valeur sentinelle pour null (les tables Lua ne peuvent pas contenir nil).
M.null = setmetatable({}, {
  __tostring = function()
    return 'null'
  end,
})

---Encode une valeur Lua en JSON lisible.
---@param v any
---@return string
function M.encode(v)
  return encode(v, 0, 0) .. '\n'
end

---Décode un texte JSON. Ne lève pas d'erreur : renvoie valeur ou nil, message.
---@param s string
---@return any, string?
local function decode(s, track)
  if type(s) ~= 'string' then
    return nil, 'json.decode : texte attendu'
  end
  if #s > M.MAX_SIZE then
    return nil, 'json.decode : texte trop long'
  end
  local pos = 1
  if s:sub(1, 3) == '\239\187\191' then
    pos = 4
  end
  local function fail(msg)
    error({ json = ('%s (position %d)'):format(msg, pos) })
  end
  local function ws()
    while true do
      pos = s:find('[^ \t\r\n]', pos) or (#s + 1)
      if not track or s:byte(pos) ~= 47 then return end
      local mark = s:byte(pos + 1)
      if mark == 47 then
        pos = s:find('[\r\n]', pos + 2) or (#s + 1)
      elseif mark == 42 then
        local stop = s:find('*/', pos + 2, true)
        if not stop then fail('commentaire non terminé') end
        pos = stop + 2
      else
        return
      end
    end
  end
  local value
  local function str()
    pos = pos + 1
    local out = {}
    while true do
      local c = s:sub(pos, pos)
      if c == '' then
        fail('chaîne non terminée')
      elseif c == '"' then
        pos = pos + 1
        return table.concat(out)
      elseif c == '\\' then
        local e = s:sub(pos + 1, pos + 1)
        local map = { ['"'] = '"', ['\\'] = '\\', ['/'] = '/', b = '\b', f = '\f', n = '\n', r = '\r', t = '\t' }
        if map[e] then
          out[#out + 1] = map[e]
          pos = pos + 2
        elseif e == 'u' then
          local hex = s:sub(pos + 2, pos + 5)
          if not hex:match('^%x%x%x%x$') then
            fail('échappement \\u invalide')
          end
          local cp = tonumber(hex, 16)
          if cp >= 0xD800 and cp <= 0xDFFF then
            local low = s:match('^\\u(%x%x%x%x)', pos + 6)
            low = low and tonumber(low, 16)
            if cp >= 0xDC00 or not low or low < 0xDC00 or low > 0xDFFF then
              fail('paire de substitution Unicode invalide')
            end
            pos = pos + 6
            cp = 0x10000 + (cp - 0xD800) * 1024 + low - 0xDC00
            out[#out + 1] = string.char(0xF0 + math.floor(cp / 262144),
              0x80 + math.floor(cp / 4096) % 64, 0x80 + math.floor(cp / 64) % 64, 0x80 + cp % 64)
          elseif cp < 0x80 then
            out[#out + 1] = string.char(cp)
          elseif cp < 0x800 then
            out[#out + 1] = string.char(0xC0 + math.floor(cp / 64), 0x80 + cp % 64)
          else
            out[#out + 1] = string.char(0xE0 + math.floor(cp / 4096), 0x80 + math.floor(cp / 64) % 64, 0x80 + cp % 64)
          end
          pos = pos + 6
        else
          fail('échappement invalide')
        end
      elseif c:byte() < 32 then
        fail('caractère de contrôle dans une chaîne')
      else
        -- Ensemble explicite : %c inclurait l'octet 127, accepté ici, et la boucle n'avancerait plus.
        local stop = s:find('[%z\1-\31"\\]', pos) or (#s + 1)
        out[#out + 1] = s:sub(pos, stop - 1)
        pos = stop
      end
    end
  end
  value = function(depth)
    if depth > M.MAX_DEPTH then
      fail('profondeur excessive')
    end
    ws()
    local c = s:sub(pos, pos)
    if c == '{' then
      if track and depth==0 then track.root=pos end
      pos = pos + 1
      local obj = {}
      ws()
      if s:sub(pos, pos) == '}' then
        pos = pos + 1
        return obj
      end
      while true do
        ws()
        if s:sub(pos, pos) ~= '"' then
          fail('clé attendue')
        end
        local k = str()
        if not track and obj[k] ~= nil then fail('clé en double') end
        ws()
        if s:sub(pos, pos) ~= ':' then
          fail('« : » attendu')
        end
        pos = pos + 1
        if track and depth==0 and k==(track.field or 'name') then
          if track.first then fail('champ de circuit en double') end
          ws()
          track.first = pos
          obj[k] = value(depth + 1)
          track.last = pos - 1
        else
          obj[k] = value(depth + 1)
        end
        ws()
        local d = s:sub(pos, pos)
        pos = pos + 1
        if d == '}' then
          return obj
        elseif d ~= ',' then
          fail('« , » ou « } » attendu')
        elseif track then
          ws()
          if s:sub(pos, pos) == '}' then
            pos = pos + 1
            return obj
          end
        end
      end
    elseif c == '[' then
      pos = pos + 1
      local arr = {}
      ws()
      if s:sub(pos, pos) == ']' then
        pos = pos + 1
        return arr
      end
      while true do
        arr[#arr + 1] = value(depth + 1)
        ws()
        local d = s:sub(pos, pos)
        pos = pos + 1
        if d == ']' then
          return arr
        elseif d ~= ',' then
          fail('« , » ou « ] » attendu')
        elseif track then
          ws()
          if s:sub(pos, pos) == ']' then
            pos = pos + 1
            return arr
          end
        end
      end
    elseif c == '"' then
      return str()
    elseif s:sub(pos, pos + 3) == 'true' then
      pos = pos + 4
      return true
    elseif s:sub(pos, pos + 4) == 'false' then
      pos = pos + 5
      return false
    elseif s:sub(pos, pos + 3) == 'null' then
      pos = pos + 4
      return M.null
    else
      local num = s:match('^-?%d+%.?%d*[eE]?[-+]?%d*', pos)
      if not track and num and (num:match('^%-?0%d') or num:match('%.%D') or num:match('%.$')) then
        fail('nombre invalide')
      end
      local v = num and tonumber(num)
      if not v then
        fail('valeur attendue')
      end
      -- 1e999 ou 400 chiffres : infini, que encode refuse ; refusé dès la lecture (fichier altéré, J9 m1).
      if v ~= v or v == math.huge or v == -math.huge then
        fail('nombre non fini')
      end
      pos = pos + #num
      return v
    end
  end
  local ok, res = pcall(function()
    local v = value(0)
    ws()
    if pos <= #s then
      fail('contenu inattendu après la valeur')
    end
    return v
  end)
  if ok then
    return res
  end
  if type(res) == 'table' and res.json then
    return nil, 'json.decode : ' .. res.json
  end
  return nil, 'json.decode : ' .. tostring(res)
end

function M.decode(s)
  return decode(s)
end

-- Tolérance réservée à ui_track.json. Les manifestes et versions restent stricts.
function M.trackMetadata(text)
  local doc = decode(text, {})
  if type(doc) == 'table' then return doc end
end

-- Les indices d'octets permettent de modifier uniquement un champ de premier niveau.
function M.trackField(text,field)
  local range={field=field}
  local doc=decode(text,range)
  if type(doc)=='table' and range.root then return doc,range end
end

function M.trackName(text)
  local doc,range=M.trackField(text,'name')
  if type(doc) ~= 'table' or type(doc.name) ~= 'string' or not doc.name:find('%S') then return nil end
  return doc.name, range.first, range.last
end

return M
