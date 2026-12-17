-- D03 Espacement (PDR §8) : écart entre points consécutifs de fast_lane hors SEG_MIN_M–SEG_MAX_M → conseil, F03.
--
-- Règle appliquée (mesures sur les fixtures, détail dans le compte rendu du jalon) :
--   1. Un segment est fautif s'il sort de [SEG_MIN_M − SEG_TOL_M, SEG_MAX_M + SEG_TOL_M]. Sans tolérance, la ligne
--      Kunos de Silverstone (pas enregistré à 1,45–1,50 m) serait fautive sur 2 723 segments sur 3 870, et chaque
--      ligne Kunos a 17 à 48 segments à 1,40–1,50 m.
--   2. Les segments fautifs distants de moins de PASSAGE_MERGE_M forment un passage (boucle gérée).
--   3. Un passage n'est signalé que s'il compte au moins PASSAGE_MIN_SEGS segments fautifs, ou s'il contient un trou
--      (> SEG_HOLE_M) ou un quasi-doublon (< SEG_DUP_M). Toutes les lignes Kunos ont un segment isolé de 4,5 à 4,9 m
--      vers s ≈ 35 m (enregistreur du jeu), et Silverstone deux segments de 0,78 m à la fermeture : non signalés.
--   4. Trop de passages, ou des passages couvrant l'essentiel du tour : un seul problème sur tout le tour, non sûr.
-- Le segment de fermeture est laissé à D01 quand la ligne est ouverte (écart > d01.GAP_MAX_M).
local platform = require('src/core/platform')
local d01 = require('src/core/diagnostics/d01')

local M = {}

M.SEG_MIN_M = 1.5 -- m, écart minimal entre points (PDR §8)
M.SEG_MAX_M = 4.0 -- m, écart maximal entre points (PDR §8)
M.SEG_TOL_M = 0.25 -- m, tolérance de part et d'autre des bornes (pas Kunos mesuré : 1,28–4,92 m, segments isolés)
M.SEG_HOLE_M = 8.0 -- m, trou : un seul segment plus long suffit à signaler le passage (2 × SEG_MAX_M)
M.SEG_DUP_M = 0.5 -- m, quasi-doublon : un seul segment plus court suffit à signaler le passage (SEG_MIN_M / 3)
M.PASSAGE_MERGE_M = 20 -- m, deux segments fautifs plus proches appartiennent au même passage
M.PASSAGE_MIN_SEGS = 3 -- segments fautifs minimum pour signaler un passage sans trou ni quasi-doublon
M.LOCAL_MAX_M = 200 -- m, au-delà un passage n'est plus local : correction non sûre
M.GLOBAL_FRACTION = 0.5 -- part du tour couverte par les passages au-delà de laquelle un seul problème est donné
M.MAX_PASSAGES = 10 -- passages signalés au-delà desquels un seul problème est donné
M.YIELD_EVERY = 2000 -- itérations entre deux points de reprise

-- Regroupe des éléments triés par abscisse ({s0, s1}) en passages ; fusion à travers la ligne de départ.
local function group(line, items, mergeM)
  local out = {}
  for _, it in ipairs(items) do
    local cur = out[#out]
    if cur and it.s0 - cur.s1 < mergeM then
      cur.s1 = it.s1
      cur.items[#cur.items + 1] = it
    else
      out[#out + 1] = { s0 = it.s0, s1 = it.s1, items = { it } }
    end
  end
  if line.closed and #out > 1 then
    local first, last = out[1], out[#out]
    if line:forward(last.s1, first.s0) < mergeM then
      for _, it in ipairs(first.items) do
        last.items[#last.items + 1] = it
      end
      last.s1 = first.s1
      table.remove(out, 1)
    end
  end
  return out
end

-- Mesures d'un ensemble de segments fautifs.
local function measure(items)
  local mn, mx = math.huge, 0
  local hole, dup = false, false
  for _, it in ipairs(items) do
    mn, mx = math.min(mn, it.len), math.max(mx, it.len)
    hole = hole or it.len > M.SEG_HOLE_M
    dup = dup or it.len < M.SEG_DUP_M
  end
  return mn, mx, hole, dup
end

-- Longueur d'un passage ; s1 < s0 : passage à cheval sur la ligne de départ. Un passage qui fait tout le tour
-- (s0 = 0, s1 = total) vaut total, pas 0.
local function spanOf(line, p)
  if p.s1 >= p.s0 then
    return p.s1 - p.s0
  end
  return p.s1 + line.total - p.s0
end

local function params(count, mn, mx, span)
  return { n = count, min = mn, max = mx, len = span, lo = M.SEG_MIN_M, hi = M.SEG_MAX_M }
end

---@param bundle table
---@param ctx table
---@return table[]?, table?
function M.check(bundle, ctx)
  local line = ctx.fast
  if not bundle.fast or not line then
    return nil, { key = 'diag.common.noFast' }
  end
  local n = line.n
  local lo, hi = M.SEG_MIN_M - M.SEG_TOL_M, M.SEG_MAX_M + M.SEG_TOL_M
  local segs = d01.isOpen(line) and n - 1 or n
  local items = {}
  for i = 0, segs - 1 do
    if i % M.YIELD_EVERY == 0 then
      platform.yield()
    end
    local d = line:segLen(i)
    if d < lo or d > hi then
      items[#items + 1] = { i = i, s0 = line.s[i], s1 = line.s[i + 1], len = d }
    end
  end
  if #items == 0 then
    return {}
  end
  local reported, covered = {}, 0
  for _, p in ipairs(group(line, items, M.PASSAGE_MERGE_M)) do
    local mn, mx, hole, dup = measure(p.items)
    if #p.items >= M.PASSAGE_MIN_SEGS or hole or dup then
      p.min, p.max = mn, mx
      p.span = spanOf(line, p)
      covered = covered + p.span
      reported[#reported + 1] = p
    end
  end
  if #reported == 0 then
    return {}
  end
  local out = {}
  if #reported > M.MAX_PASSAGES or covered > M.GLOBAL_FRACTION * line.total then
    -- Espacement fautif sur l'essentiel du tour : un problème, rééchantillonnage complet (non sûr).
    local all = {}
    for _, p in ipairs(reported) do
      for _, it in ipairs(p.items) do
        all[#all + 1] = it
      end
    end
    local mn, mx = measure(all)
    local pr = params(#all, mn, mx, covered)
    out[1] = {
      severity = 'advice',
      file = 'fast_lane',
      where = { sFrom = 0, sTo = line.s[n - 1] },
      metrics = { count = #all, minSeg = mn, maxSeg = mx, length = covered, passages = #reported },
      fixId = 'F03',
      safe = false,
      title = { key = 'diag.D03.title', params = pr },
      detail = { key = 'diag.D03.global.detail', params = pr },
    }
    return out
  end
  for _, p in ipairs(reported) do
    local pr = params(#p.items, p.min, p.max, p.span)
    out[#out + 1] = {
      severity = 'advice',
      file = 'fast_lane',
      where = { sFrom = p.s0, sTo = p.s1 },
      metrics = { count = #p.items, minSeg = p.min, maxSeg = p.max, length = p.span },
      fixId = 'F03',
      safe = p.span <= M.LOCAL_MAX_M,
      title = { key = 'diag.D03.title', params = pr },
      detail = { key = 'diag.D03.detail', params = pr },
    }
  end
  return out
end

return M
