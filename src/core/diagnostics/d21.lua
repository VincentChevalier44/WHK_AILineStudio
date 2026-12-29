-- D21 Bords élargis au-delà de la piste (22/12/2026) : sur un passage, le fichier donne aux IA plus de place que la
-- ligne d'origine ET que la piste réelle mesurée sur le modèle physique. Les IA croient pouvoir s'écarter là où il
-- n'y a ni asphalte ni bord d'origine, et partent en tête-à-queue.
--
-- Cas réel : copie « Spa F1 2026 – WHK » écrite le 19/12/2026, ligne identique à l'origine mais bords élargis
-- (7 m annoncés à droite pour environ 1 m de piste à 4 500 m, 14 m au lieu de 3,3 m à Bus Stop) : 46 tête-à-queue
-- en 25 min dont 35 sur ces passages (essai AdvancedIA du 22/12/2026), contre 3 sur le tracé d'origine.
--
-- La largeur seule ne suffit pas : plusieurs tracés d'origine déclarent par endroits jusqu'à 8 m de plus que la
-- piste mesurée (COTA, Mexico, Sepang : vibreurs, dégagements) et roulent bien. Seul un élargissement par rapport à
-- l'origine est donc jugé : un tracé jamais modifié n'est jamais signalé. Un élargissement jusqu'aux vrais bords
-- (F17 sur des bords d'origine trop étroits) n'est pas signalé non plus. Un dégagement asphalté (saut du bord
-- mesuré, src/core/fixes/f17.lua) ne compte pas comme piste. Correction F21 : ramener le passage au plus large des
-- deux, bord d'origine ou vrai bord ; jamais d'élargissement.
local spline = require('src/core/spline_io')
local geometry = require('src/core/geometry')
local platform = require('src/core/platform')
local te = require('src/core/track_edges')

local M = {}
local F = spline.F

M.EXCESS_M = 1.5 -- m, place annoncée en trop (au-delà du bord d'origine et du vrai bord) pour être signalée
M.RUN_MIN_M = 10 -- m, longueur minimale d'un passage au-dessus de EXCESS_M (Bus Stop : 10 m de trop sur 13 m)
M.EXTEND_M = 0.25 -- m, le passage s'étend de part et d'autre tant que l'excès dépasse cette valeur
M.SIDE_MAX_M = 20.0 -- m, vrai bord mesuré au-delà : zone ouverte, non retenu (comme F17)
M.SAMPLE_EVERY = 4 -- points de l'origine : sous-échantillonnage pour le choix de l'ensemble de surfaces
M.RAYS_CACHE_MAX = 200000 -- rayons gardés au plus (au-delà le cache repart de zéro)
M.YIELD_EVERY = 8 -- points mesurés entre deux points de reprise (chaque mesure sonde deux rayons)

local SIDE_FIELD = { F.sideLeft, F.sideRight }

-- Rayons d'un point, gardés d'une analyse à l'autre tant que le point ne bouge pas (une retouche locale ne fait
-- sonder que les points déplacés).
local function raysAt(re, line, i)
  local x, y, z = line:pos(i)
  local nx, nz = line:leftNormal(i)
  local key = ('%.3f|%.3f|%.3f|%.4f|%.4f'):format(x, y, z, nx, nz)
  local cache = re.d21Rays
  if not cache or cache.count > M.RAYS_CACHE_MAX then
    cache = { count = 0, map = {} }
    re.d21Rays = cache
  end
  local hit = cache.map[key]
  if not hit then
    local l, r = te.raysAt(re, x, y, z, nx, nz)
    hit = { l, r }
    cache.map[key] = hit
    cache.count = cache.count + 1
  end
  return hit
end

-- Ensemble de surfaces qui reproduit le mieux les bords d'ORIGINE (écart médian le plus faible) : la mesure faite
-- à l'import se cale sur le fichier chargé, élargi compris ; ici la référence est la piste telle que l'auteur du
-- tracé la déclarait. Sans candidats (mesure ancienne) : l'ensemble de la mesure.
local function setFor(re, origin)
  re.d21Set = re.d21Set or setmetatable({}, { __mode = 'k' })
  -- Le tableau des distances est remplacé à chaque Line:update, y compris
  -- pour un déplacement en place. Il ne retient pas le document en mémoire.
  local hit = re.d21Set[origin.s]
  if hit and hit.sign == geometry.SIDE_SIGN then return hit.set end
  local best, bestMed = re.set, math.huge
  if re.cands and re.index and te.raysAt then
    local e = origin.doc.extra
    local samples = {}
    for i = 0, origin.n - 1, M.SAMPLE_EVERY do
      local fl, fr = e[i].v[F.sideLeft], e[i].v[F.sideRight]
      if fl == fl and fr == fr and fl < math.huge and fr < math.huge and (fl > 0 or fr > 0) then
        samples[#samples + 1] = { raysAt(re, origin, i), fl, fr }
      end
      if i % (M.SAMPLE_EVERY * M.YIELD_EVERY) == 0 then
        platform.yield()
      end
    end
    for _, c in ipairs(re.cands) do
      local d = {}
      for _, smp in ipairs(samples) do
        local el, er = te.edgeIn(smp[1][1], c.set), te.edgeIn(smp[1][2], c.set)
        d[#d + 1] = el and math.abs(el - smp[2]) or math.huge
        d[#d + 1] = er and math.abs(er - smp[3]) or math.huge
      end
      table.sort(d)
      local med = d[math.floor(#d / 2) + 1]
      if med and med < bestMed then
        best, bestMed = c.set, med
      end
    end
  end
  re.d21Set[origin.s] = { set = best, sign = geometry.SIDE_SIGN }
  return best
end

-- Vrais bords aux points de la ligne courante, avec l'ensemble choisi par setFor (gardés pour ce document).
local function measured(line, re, set)
  re.d21Cache = re.d21Cache or setmetatable({}, { __mode = 'k' })
  local hit = re.d21Cache[line.s]
  if hit and hit.set == set and hit.sign == geometry.SIDE_SIGN then
    return hit.values
  end
  local out = {}
  for i = 0, line.n - 1 do
    local l, r
    if re.index and te.raysAt then
      local rays = raysAt(re, line, i)
      l, r = te.edgeIn(rays[1], set), te.edgeIn(rays[2], set)
    else
      local x, y, z = line:pos(i)
      local nx, nz = line:leftNormal(i)
      l, r = te.measureAt(re, x, y, z, nx, nz)
    end
    out[i] = { l and l <= M.SIDE_MAX_M and l or nil, r and r <= M.SIDE_MAX_M and r or nil }
    if i % M.YIELD_EVERY == 0 then
      platform.yield()
    end
  end
  re.d21Cache[line.s] = { set = set, values = out, sign = geometry.SIDE_SIGN }
  return out
end

---Place permise à chaque point et chaque côté : le plus large du bord d'origine et du vrai bord (hors dégagement).
---@param line geometry.Line  -- ligne courante
---@param origin geometry.Line -- ligne d'origine (ses bords sideLeft / sideRight)
---@param re table             -- vrais bords (track_edges)
---@return table allowed       -- allowed[i] = { gauche, droite } (nil : côté sans référence)
function M.allowed(line, origin, re)
  local edges = require('src/core/diagnostics').edgesFromSides(origin)
  if not edges then
    return nil
  end
  local n = line.n
  local meas = measured(line, re, setFor(re, origin))
  local orig = {}
  for i = 0, n - 1 do
    local x, y, z = line:pos(i)
    local _, ml, mr = edges.margin(x, z, y)
    orig[i] = { ml, mr }
    if i % 512 == 0 then
      platform.yield()
    end
  end
  local f17 = require('src/core/fixes/f17')
  local run = { f17.runoffs(meas, 1, line, orig), f17.runoffs(meas, 2, line, orig) }
  local out = {}
  for i = 0, n - 1 do
    local a = {}
    for k = 1, 2 do
      local o, m = orig[i][k], meas[i][k]
      -- Une correction requiert deux références. Aucune largeur utilisable si
      -- la surface est absente ou si la trajectoire dépasse déjà le bord initial.
      if o and o > 0 and o < math.huge and m and m > 0 and m < math.huge then
        a[k] = run[k][i] and o or math.max(o, m)
      end
    end
    out[i] = a
  end
  return out
end

---Passages où le fichier annonce plus de place que permis.
---@param line geometry.Line
---@param allowed table
---@return {side:integer, i1:integer, i2:integer, len:number, excess:number}[]
function M.passages(line, allowed)
  local n, e = line.n, line.doc.extra
  local out = {}
  for k = 1, 2 do
    local field = SIDE_FIELD[k]
    local function excess(i)
      i = i % n
      local a = allowed[i][k]
      local v = e[i].v[field]
      if not a or v ~= v or math.abs(v) == math.huge then
        return 0
      end
      return v - a
    end
    -- Départ sur un point sans excès, pour qu'aucun passage ne soit coupé par le point 0.
    local start, weak
    for i = 0, n - 1 do
      local x = excess(i)
      if not line.closed or x <= M.EXTEND_M then
        start = i
        break
      end
      if x <= M.EXCESS_M then weak = i end
    end
    -- Si le bord est trop large partout, la boucle forme un seul passage.
    -- Partir d'un point faible évite de couper une portion forte à la couture.
    local full = start == nil and n > 0
    if full then start = weak or 0 end
    if start then
      local q = 0
      while q < n do
        local i = start + q
        if excess(i) > M.EXTEND_M then
          local a, b = i, i
          while b + 1 < start + n and (line.closed or b + 1 < n) and excess(b + 1) > M.EXTEND_M do
            b = b + 1
          end
          local best, cur, mx = 0, nil, 0
          for j = a, b do
            local x = excess(j)
            mx = math.max(mx, x)
            if x > M.EXCESS_M then
              cur = cur and (cur + line:segLen((j - 1) % n)) or 0
              best = math.max(best, cur)
            else
              cur = nil
            end
          end
          if full and not weak then best = line.total end
          if best >= M.RUN_MIN_M then
            local i1, i2, len = 0, n - 1, line.total
            if not full then
              i1, i2, len = a % n, b % n, 0
              for j = a, b - 1 do
                len = len + line:segLen(j % n)
              end
            end
            out[#out + 1] = { side = k, i1 = i1, i2 = i2, len = len, excess = mx, full = full }
          end
          q = b - start + 1
        else
          q = q + 1
        end
      end
    end
  end
  return out
end

---Ligne de référence : l'origine sauvegardée au premier import si le fichier en jeu en diffère, sinon l'origine
---du document de travail.
---@param ctx table
---@return geometry.Line?
function M.reference(ctx)
  local doc = ctx.pristineFast
  if doc then
    -- La copie lue depuis le fichier ne transporte pas la topologie A2B.
    -- Conserver la vue dans ce diagnostic, sans retenir une ancienne piste.
    local closed = not doc.pointToPoint and not (ctx.fast and not ctx.fast.closed)
    local line = ctx.pristineLine
    if not line or line.doc ~= doc or line.closed ~= closed then
      line = geometry.line(doc, closed)
      ctx.pristineLine = line
    end
    return line
  end
  return ctx.origin and ctx.origin.fast
end

---Contrôle D21.
---@param bundle table
---@param ctx table
---@return table[]? problems
---@return table? skipReason
function M.check(bundle, ctx)
  local line = ctx.fast
  if not bundle.fast or not line then
    return nil, { key = 'diag.common.noFast' }
  end
  local origin = M.reference(ctx)
  -- Document identique à l'origine : rien n'a pu être élargi.
  if not origin or origin == line or origin.doc == bundle.fast then
    return {}
  end
  local rs = ctx.realEdges
  if not rs or rs.state == 'loading' then
    return nil, { key = 'diag.D17.skip.loading' }
  end
  local re = rs.state == 'ready' and rs.result
  if not re or not re.usable then
    return nil, { key = 'diag.D17.skip.unavailable' }
  end
  local allowed = M.allowed(line, origin, re)
  if not allowed then
    return {}
  end
  local out = {}
  for _, r in ipairs(M.passages(line, allowed)) do
    out[#out + 1] = {
      severity = 'grave',
      file = 'fast_lane',
      where = { sFrom = line.s[r.i1], sTo = r.full and line.total or line.s[r.i2] },
      title = { key = 'diag.D21.title', params = { len = r.len } },
      detail = {
        key = r.side == 1 and 'diag.D21.detailLeft' or 'diag.D21.detailRight',
        params = { len = r.len, excess = r.excess },
      },
      metrics = { length = r.len, excess = r.excess, side = r.side, i1 = r.i1, i2 = r.i2 },
      fixId = 'F21',
      safe = false,
    }
  end
  return out
end

return M
