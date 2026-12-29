-- Lecture seule des maillages physiques d'un modèle .kn5 (PDR §7.1, v1.2).
--
-- Format (relevé sur les circuits installés, lecture hors jeu validée sur Donington, Laguna Seca, Vallelunga) :
--   "sc6969" ; int32 version ; si version > 5 : int32 (inconnu)
--   int32 nTextures ; nTextures × { int32 type ; chaîne nom ; int32 taille ; taille octets }
--   int32 nMatériaux ; nMatériaux × { chaîne nom ; chaîne shader ; u8 ; u8 ; int32 ;
--       int32 nProp × { chaîne ; float ; 36 octets } ; int32 nSampler × { chaîne ; int32 ; chaîne } }
--   nœud racine, récursif : int32 classe ; chaîne nom ; int32 nEnfants ; u8 actif ; puis selon la classe
--     1 (vide) : 16 float (matrice 4×4, ligne-majeure, v' = v · M)
--     2 (maillage) : 3 × u8 ; int32 nSommets ; nSommets × 44 octets (position 3 float en tête) ;
--        int32 nIndices ; nIndices × u16 ; int32 matériau ; int32 couche ; 2 float ; 4 float ; u8
--     3 (maillage animé) : non pris en charge → lecture arrêtée (le reste du fichier est ignoré, signalé).
--   chaîne = int32 longueur + octets.
-- Textures et maillages non retenus sont sautés par seek : seule une petite partie d'un modèle de 500 Mo est lue.
-- Pur : l'accès au fichier passe par un lecteur { read(n), seek(pos), size } (platform.openRead).
local ffi = require('ffi')
local platform = require('src/core/platform')

local M = {}

M.CHUNK = 65536 -- octets lus d'un coup
M.VERTEX_BYTES = 44 -- position, normale, uv, tangente
M.MAX_STRING = 4096 -- octets : au-delà, fichier jugé corrompu
M.MAX_COUNT = 50000000 -- bornes des compteurs (sommets, indices, textures…)
M.MAX_DEPTH = 64 -- profondeur de nœuds
M.YIELD_EVERY = 50 -- nœuds entre deux points de reprise
M.VERTEX_BATCH = 8192 -- sommets lus et placés entre deux points de reprise (budget de frame, PDR §3)

ffi.cdef([[ typedef struct { float x, y, z; } whk_kn5_v3; ]])

-- Lecteur tamponné : lecture séquentielle, saut par seek au-delà du tampon.
local function reader(h)
  local r = { buf = '', off = 1, base = 0, size = h.size }
  function r.pos()
    return r.base + r.off - 1
  end
  local function fill(n)
    local have = #r.buf - r.off + 1
    if have >= n then
      return true
    end
    local rest = r.buf:sub(r.off)
    local more = h.read(math.max(M.CHUNK, n - have))
    r.base = r.base + r.off - 1
    r.buf, r.off = rest .. (more or ''), 1
    return #r.buf >= n
  end
  function r.bytes(n)
    if n < 0 or not fill(n) then
      error('kn5 : fin de fichier inattendue', 0)
    end
    local s = r.buf:sub(r.off, r.off + n - 1)
    r.off = r.off + n
    return s
  end
  function r.skip(n)
    if n < 0 then
      error('kn5 : taille négative', 0)
    end
    local have = #r.buf - r.off + 1
    if n <= have then
      r.off = r.off + n
      return
    end
    local target = r.pos() + n
    if target > r.size then
      error('kn5 : fin de fichier inattendue', 0)
    end
    h.seek(target)
    r.buf, r.off, r.base = '', 1, target
  end
  function r.i32()
    local s = r.bytes(4)
    return ffi.cast('const int32_t*', s)[0]
  end
  function r.u8()
    return r.bytes(1):byte()
  end
  function r.f32s(n)
    local s = r.bytes(4 * n)
    local p = ffi.cast('const float*', s)
    local t = {}
    for k = 0, n - 1 do
      t[k + 1] = p[k]
    end
    return t
  end
  function r.str()
    local n = r.i32()
    if n < 0 or n > M.MAX_STRING then
      error('kn5 : chaîne de longueur ' .. n, 0)
    end
    return r.bytes(n)
  end
  function r.count(what)
    local n = r.i32()
    if n < 0 or n > M.MAX_COUNT then
      error(('kn5 : %s : nombre invalide %d'):format(what, n), 0)
    end
    return n
  end
  return r
end

local function mul(a, b)
  local c = {}
  for i = 0, 3 do
    for j = 0, 3 do
      local s = 0
      for k = 0, 3 do
        s = s + a[i * 4 + k + 1] * b[k * 4 + j + 1]
      end
      c[i * 4 + j + 1] = s
    end
  end
  return c
end

local IDENTITY = { 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1 }

---@class kn5.Mesh
---@field name string
---@field n integer                 -- sommets
---@field v ffi.cdata*              -- whk_kn5_v3[n], positions monde
---@field nIdx integer
---@field idx ffi.cdata*            -- uint16_t[nIdx]

---Lit les maillages retenus d'un .kn5 ouvert.
---@param h {read:fun(n:integer):string?, seek:fun(pos:integer), size:integer}
---@param want fun(name:string):boolean   -- maillages à garder (les autres sont sautés)
---@return {meshes:kn5.Mesh[], partial:string?}? result
---@return string? err
function M.read(h, want)
  local r = reader(h)
  local ok, res = pcall(function()
    if r.bytes(6) ~= 'sc6969' then
      error('kn5 : signature absente', 0)
    end
    local version = r.i32()
    if version > 5 then
      r.i32()
    end
    for q = 1, r.count('textures') do
      if q % 8 == 0 then
        platform.yield()
      end
      r.i32()
      r.str()
      r.skip(r.count('taille de texture'))
    end
    for q = 1, r.count('matériaux') do
      if q % 8 == 0 then
        platform.yield()
      end
      r.str()
      r.str()
      r.u8()
      r.u8()
      r.i32()
      for _ = 1, r.count('propriétés') do
        r.str()
        r.skip(4 + 36)
      end
      for _ = 1, r.count('échantillonneurs') do
        r.str()
        r.i32()
        r.str()
      end
    end
    local meshes, seen = {}, 0
    local anchors,marks,doors = {},{},{}
    local partial
    local function node(parent, depth)
      if depth > M.MAX_DEPTH then
        error('kn5 : nœuds trop imbriqués', 0)
      end
      local cls = r.i32()
      local name = r.str()
      local offset=r.pos()-#name+1
      local nch = r.count('enfants')
      local activeOffset=r.pos()+1
      local active=r.u8()
      local mark,w,l=name:match('^WHK_GRID_(%d+)_(%d+)_(%d+)$')
      if cls==2 and mark and active==1 then
        marks[tonumber(mark)]={activeOffset=activeOffset,width=tonumber(w)/100,length=tonumber(l)/100}
      end
      local m = parent
      seen = seen + 1
      if seen % M.YIELD_EVERY == 0 then
        platform.yield()
      end
      if cls == 1 then
        m = mul(r.f32s(16), parent)
        if active==1 and name:upper():match('GARAGE[_%- ]*%d+$') then
          doors[#doors+1]={x=m[13],y=m[14],z=m[15]}
        end
        if name:match("^WHK_SC_ADD_%d+$") or name:match("^WHK_SC_PIT_%d+$") or name:match("^AC_AB_START_[LR]$")
          or name:match("^AC_AB_FINISH_[LR]$") or name:match("^AC_PIT_%d+$") or name:match("^AC_START_%d+$")
            or name:match("^AC_TIME_%d+_[LR]$") then
          if anchors[name] then partial='duplicate '..name end
          anchors[name] = {x=m[13],y=m[14],z=m[15],fx=m[9],fz=m[11],matrix=m,offset=offset}
        end
      elseif cls == 2 then
        r.skip(3)
        local nv = r.count('sommets')
        if want(name) then
          -- Lecture par lots : un maillage d'un million de sommets ne bloque pas la frame.
          local v = ffi.new('whk_kn5_v3[?]', math.max(1, nv))
          local k0 = 0
          while k0 < nv do
            local cnt = math.min(M.VERTEX_BATCH, nv - k0)
            local raw = r.bytes(cnt * M.VERTEX_BYTES)
            local src = ffi.cast('const uint8_t*', raw)
            for k = 0, cnt - 1 do
              local p = ffi.cast('const float*', src + k * M.VERTEX_BYTES)
              local x, y, z = p[0], p[1], p[2]
              local o = v[k0 + k]
              o.x = x * m[1] + y * m[5] + z * m[9] + m[13]
              o.y = x * m[2] + y * m[6] + z * m[10] + m[14]
              o.z = x * m[3] + y * m[7] + z * m[11] + m[15]
            end
            k0 = k0 + cnt
            platform.yield()
          end
          local ni = r.count('indices')
          local rawi = r.bytes(ni * 2)
          local idx = ffi.new('uint16_t[?]', math.max(1, ni))
          ffi.copy(idx, rawi, ni * 2)
          for k = 0, ni - 1 do
            if idx[k] >= nv then
              error('kn5 : indice hors maillage dans ' .. name, 0)
            end
            if k % (M.VERTEX_BATCH * 8) == 0 then
              platform.yield()
            end
          end
          meshes[#meshes + 1] = { name = name, n = nv, v = v, nIdx = ni, idx = idx }
        else
          r.skip(nv * M.VERTEX_BYTES)
          r.skip(r.count('indices') * 2)
        end
        r.skip(4 + 4 + 8 + 16 + 1)
      else
        -- Maillage animé ou classe inconnue : la suite du fichier ne peut pas être décodée sûrement.
        partial = ('nœud %s de classe %d'):format(name, cls)
        return false
      end
      for _ = 1, nch do
        if node(m, depth + 1) == false then
          return false
        end
      end
      return true
    end
    node(IDENTITY, 0)
    for i,a in pairs(marks) do
      local p=anchors['AC_START_'..i]
      if p then p.painted,p.width,p.length=true,a.width,a.length end
    end
    return { meshes = meshes, partial = partial, anchors = anchors, marks=marks, doors=doors }
  end)
  if not ok then
    return nil, tostring(res)
  end
  return res
end

---Ouvre et lit un fichier .kn5 par la plateforme.
---@param path string
---@param want fun(name:string):boolean
---@return {meshes:kn5.Mesh[], partial:string?}? result
---@return string? err
function M.load(path, want)
  local h, e = platform.openRead(path)
  if not h then
    return nil, e
  end
  local res, err = M.read(h, want)
  h.close()
  return res, err
end

return M
