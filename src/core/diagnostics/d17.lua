-- D17 Bords faux sur tout le tour (PDR §8, v1.2, 18/12/2026) : les bords du fichier ne correspondent à la piste
-- réelle nulle part. Cas signalé : bords constants de 1,5 m de chaque côté sur un tracé de 33 km (les IA ne
-- s'écartent que d'un demi-mètre et ne cèdent pas le passage). La largeur seule ne suffit pas à juger (un tracé de
-- rallye fait 4 m) : le contrôle compare aux vrais bords mesurés sur le modèle physique (src/core/track_edges.lua).
-- Signalé quand aucun ensemble de surfaces ne reproduit les bords du fichier (base « piste ») et que l'écart médian
-- du fichier aux vrais bords atteint FILE_MEDIAN_MIN_M. Correction F17.
local spline = require('src/core/spline_io')
local platform = require('src/core/platform')

local M = {}
local F = spline.F

M.FILE_MEDIAN_MIN_M = 1.0 -- m, écart médian minimal entre bords du fichier et vrais bords
M.YIELD_EVERY = 8000 -- itérations entre deux points de reprise

local function median(t)
  if #t == 0 then
    return nil
  end
  table.sort(t)
  return t[math.floor(#t / 2) + 1]
end

-- Largeur médiane des vrais bords (points mesurés des deux côtés), calculée une fois par mesure.
local function realWidth(re)
  if re.widthMedian == nil then
    local w = {}
    local n = re.origin and re.origin.n or 0
    for i = 0, n - 1 do
      local l, r = re.left[i], re.right[i]
      if l == l and r == r then
        w[#w + 1] = l + r
      end
      if i % M.YIELD_EVERY == 0 then
        platform.yield()
      end
    end
    re.widthMedian = median(w) or false
  end
  return re.widthMedian or nil
end

---Contrôle D17.
---@param bundle table
---@param ctx table
---@return table[]? problems
---@return table? skipReason
function M.check(bundle, ctx)
  local line = ctx.fast
  if not bundle.fast or not line then
    return nil, { key = 'diag.common.noFast' }
  end
  local rs = ctx.realEdges
  if not rs or rs.state == 'loading' then
    return nil, { key = 'diag.D17.skip.loading' }
  end
  local re = rs.state == 'ready' and rs.result
  if not re or not re.usable then
    return nil, { key = 'diag.D17.skip.unavailable' }
  end
  if re.basis ~= 'track' or not re.median or re.median < M.FILE_MEDIAN_MIN_M then
    return {}
  end
  local fw = {}
  local e = bundle.fast.extra
  for i = 0, bundle.fast.n - 1 do
    fw[#fw + 1] = e[i].v[F.sideLeft] + e[i].v[F.sideRight]
    if i % M.YIELD_EVERY == 0 then
      platform.yield()
    end
  end
  local fileWidth = median(fw) or 0
  local width = realWidth(re) or 0
  return {
    {
      severity = 'grave',
      file = 'fast_lane',
      where = { sFrom = 0, sTo = line.total },
      title = { key = 'diag.D17.title' },
      detail = {
        key = 'diag.D17.detail',
        params = { fileWidth = fileWidth, realWidth = width, gap = re.median },
      },
      metrics = { fileWidth = fileWidth, realWidth = width, edgeGap = re.median },
      fixId = 'F17',
      safe = false,
    },
  }
end

return M
