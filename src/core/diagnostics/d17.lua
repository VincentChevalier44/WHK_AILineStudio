-- D17 Bords faux sur tout le tour (PDR §8, v1.2, 18/12/2026) : les bords du fichier ne correspondent à la piste
-- réelle nulle part. Cas signalé : bords constants de 1,5 m de chaque côté sur un tracé de 33 km (les IA ne
-- s'écartent que d'un demi-mètre et ne cèdent pas le passage). La largeur seule ne suffit pas à juger (un tracé de
-- rallye fait 4 m) : le contrôle compare aux vrais bords mesurés sur le modèle physique (src/core/track_edges.lua).
-- Signalé quand aucun ensemble de surfaces ne reproduit les bords du fichier (base « piste ») et que le fichier est
-- plus ÉTROIT que la piste réelle : écart signé médian (vrai bord − bord du fichier) d'au moins NARROW_MEDIAN_MIN_M,
-- et au moins NARROW_SHARE_MIN des bords plus étroits de plus de 0,5 m. Des bords plus LARGES que la route mesurée
-- ne sont pas signalés : plusieurs mods y comptent vibreurs et dégagements (calibrage du 18/12/2026 sur les lignes
-- installées : Le Mans, Silverstone 2005, COTA… s'écartent de 1,3 à 3,2 m, toujours vers l'extérieur). Correction
-- F17. De plus, les bords doivent être constants (même paire sur CONSTANT_SHARE_MIN des points) ou bien plus
-- étroits que la piste (rapport des largeurs médianes ≤ WIDTH_RATIO_MAX) : des mods comptent dans la « route »
-- physique des dégagements de même surface (Le Mans, Silverstone 2005 : fichier 2 à 3 m plus étroit).
local spline = require('src/core/spline_io')
local platform = require('src/core/platform')

local M = {}
local F = spline.F

M.NARROW_MEDIAN_MIN_M = 1.0 -- m, écart signé médian minimal (vrai bord − bord du fichier)
M.NARROW_SHARE_MIN = 0.6 -- part minimale des bords du fichier plus étroits de plus de 0,5 m
M.CONSTANT_SHARE_MIN = 0.25 -- part des points portant la même paire de bords : bords « constants »
M.WIDTH_RATIO_MAX = 0.4 -- largeur du fichier / largeur réelle (médianes) en dessous : bords « trop étroits »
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

---Largeurs médianes (fichier, piste réelle), leur rapport, et part des points qui portent la paire de bords la
---plus fréquente (au centimètre près).
---@param doc table
---@param re table
---@return {fileWidth:number, realWidth:number, ratio:number, constShare:number}
function M.stats(doc, re)
  local fw, cnt, top = {}, {}, 0
  local e = doc.extra
  for i = 0, doc.n - 1 do
    local l, r = e[i].v[F.sideLeft], e[i].v[F.sideRight]
    fw[#fw + 1] = l + r
    local k = ('%.2f|%.2f'):format(l, r)
    local c = (cnt[k] or 0) + 1
    cnt[k] = c
    if c > top then
      top = c
    end
    if i % M.YIELD_EVERY == 0 then
      platform.yield()
    end
  end
  local fileWidth = median(fw) or 0
  local width = realWidth(re) or 0
  return {
    fileWidth = fileWidth,
    realWidth = width,
    ratio = width > 0 and fileWidth / width or 1,
    constShare = doc.n > 0 and top / doc.n or 0,
  }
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
  if
    re.basis ~= 'track'
    or not re.narrowMedian
    or re.narrowMedian < M.NARROW_MEDIAN_MIN_M
    or (re.narrowShare or 0) < M.NARROW_SHARE_MIN
  then
    return {}
  end
  local s = M.stats(bundle.fast, re)
  if s.constShare < M.CONSTANT_SHARE_MIN and s.ratio > M.WIDTH_RATIO_MAX then
    return {}
  end
  local fileWidth, width = s.fileWidth, s.realWidth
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
