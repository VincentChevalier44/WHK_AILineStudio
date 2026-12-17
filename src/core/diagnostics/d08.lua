-- D08 Ligne blanche franchie (PDR §8) : la voie des stands ne doit pas couper les lignes blanches d'entrée et de
-- sortie. V-07 : aucune donnée de fichier ne les décrit ; elles sont tracées dans l'éditeur des stands et arrivent
-- en polylignes XZ dans ctx.game.whiteLines = { entry = { {x=, z=}… }, exit = { … } }.
-- Règle : un segment de pit_lane qui coupe un segment d'une polyligne = franchissement (plan XZ).
local platform = require('src/core/platform')

local M = {}

M.HALF_WINDOW_M = 10 -- m, demi-fenêtre affichée autour de l'intersection (abscisse pit_lane)
M.MERGE_M = 20 -- m, franchissements d'une même ligne blanche plus proches : un seul problème
M.EPS = 1e-12 -- m², produit vectoriel en dessous duquel deux segments sont tenus pour parallèles
M.YIELD_EVERY = 2000 -- itérations entre deux points de reprise

local WHICH = { 'entry', 'exit' }

local function finite(v)
  return type(v) == 'number' and v == v and v ~= math.huge and v ~= -math.huge
end

-- Polyligne utilisable : au moins 2 points, coordonnées finies ; sinon nil (ignorée).
local function polyline(list)
  if type(list) ~= 'table' or #list < 2 then
    return nil
  end
  local pts = { minX = math.huge, maxX = -math.huge, minZ = math.huge, maxZ = -math.huge }
  for k, p in ipairs(list) do
    if type(p) ~= 'table' or not finite(p.x) or not finite(p.z) then
      return nil
    end
    pts[k] = { x = p.x, z = p.z }
    pts.minX, pts.maxX = math.min(pts.minX, p.x), math.max(pts.maxX, p.x)
    pts.minZ, pts.maxZ = math.min(pts.minZ, p.z), math.max(pts.maxZ, p.z)
  end
  return pts
end

-- Intersection des segments [a, b] et [c, d] : fraction t sur [a, b], ou nil. Segments parallèles ou colinéaires :
-- pas de franchissement (une ligne qui longe la ligne blanche ne la traverse pas).
local function intersect(ax, az, bx, bz, cx, cz, dx, dz)
  local rx, rz = bx - ax, bz - az
  local qx, qz = dx - cx, dz - cz
  local den = rx * qz - rz * qx
  if math.abs(den) < M.EPS then
    return nil
  end
  local wx, wz = cx - ax, cz - az
  local t = (wx * qz - wz * qx) / den
  local u = (wx * rz - wz * rx) / den
  if t >= 0 and t <= 1 and u >= 0 and u <= 1 then
    return t
  end
  return nil
end

---Contrôle D08.
---@param bundle table
---@param ctx table
---@return table[]?, table?
function M.check(bundle, ctx)
  local L = ctx.pit
  if not L or not bundle.pit then
    return nil, { key = 'diag.common.noPit' }
  end
  local wl = ctx.game and ctx.game.whiteLines
  if type(wl) ~= 'table' then
    return nil, { key = 'diag.D08.skip.unknown' }
  end
  local lines = {}
  for _, which in ipairs(WHICH) do
    local pl = polyline(wl[which])
    if pl then
      lines[#lines + 1] = { which = which, pts = pl }
    end
  end
  if #lines == 0 then
    return nil, { key = 'diag.D08.skip.unknown' }
  end

  local length = L.s[L.n - 1]
  local out = {}
  local iter = 0
  for _, wline in ipairs(lines) do
    local pl = wline.pts
    local hits = {}
    for i = 0, L.n - 2 do
      iter = iter + 1
      if iter % M.YIELD_EVERY == 0 then
        platform.yield()
      end
      local ax, _, az = L:pos(i)
      local bx, _, bz = L:pos(i + 1)
      -- Rejet rapide par boîtes englobantes.
      if
        math.max(ax, bx) >= pl.minX
        and math.min(ax, bx) <= pl.maxX
        and math.max(az, bz) >= pl.minZ
        and math.min(az, bz) <= pl.maxZ
      then
        for k = 1, #pl - 1 do
          local c, d = pl[k], pl[k + 1]
          local t = intersect(ax, az, bx, bz, c.x, c.z, d.x, d.z)
          if t then
            hits[#hits + 1] = { s = L.s[i] + (L.s[i + 1] - L.s[i]) * t, x = ax + (bx - ax) * t, z = az + (bz - az) * t }
          end
        end
      end
    end
    table.sort(hits, function(a, b)
      return a.s < b.s
    end)
    -- Regroupement des franchissements proches (un sommet posé sur la ligne compte pour deux segments).
    local groups = {}
    for _, h in ipairs(hits) do
      local g = groups[#groups]
      if g and h.s - g.last.s <= M.MERGE_M then
        g.last = h
        g.count = g.count + 1
      else
        groups[#groups + 1] = { first = h, last = h, count = 1 }
      end
    end
    for _, g in ipairs(groups) do
      local h = g.first
      out[#out + 1] = {
        severity = 'grave',
        file = 'pit_lane',
        where = {
          sFrom = math.max(0, h.s - M.HALF_WINDOW_M),
          sTo = math.min(length, g.last.s + M.HALF_WINDOW_M),
          line = 'pit',
        },
        metrics = { s = h.s, x = h.x, z = h.z, whiteLine = wline.which, crossings = g.count },
        fixId = 'F08',
        safe = true,
        title = { key = 'diag.D08.title', params = {} },
        detail = { key = 'diag.D08.detail.' .. wline.which, params = { at = h.s } },
      }
    end
  end
  return out
end

return M
