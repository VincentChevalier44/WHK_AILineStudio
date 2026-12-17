-- F04 Lisser (PDR §9) : lissage laplacien (k = 0,35, 6 itérations, edit.SMOOTH_K / SMOOTH_ITERS) sur la fenêtre du
-- problème D04 ± MARGIN_M, extrémités de la fenêtre figées ; intensity (0–1) multiplie k.
--
-- Écart au PDR, borné : une passe de 6 itérations ne suffit pas à effacer une cassure forte (point écarté de 2 à
-- 3 m au pas de 1,5 m : écart à la tendance encore 8 à 13° après une passe, mesuré hors jeu). La passe du PDR est
-- donc répétée, au plus MAX_PASSES fois, tant que le critère de D04 trouve encore une cassure dans la fenêtre.
--
-- Ce module porte aussi les utilitaires communs aux corrections de fast_lane (F01…F05) : vue géométrique de la
-- ligne d'entrée, fenêtre d'indices, construction du nouveau bundle et du diff.
local binio = require('src/core/binio')
local spline = require('src/core/spline_io')
local geometry = require('src/core/geometry')
local edit = require('src/core/edit')
local d01 = require('src/core/diagnostics/d01')
local d04 = require('src/core/diagnostics/d04')

local M = {}

M.MARGIN_M = 15 -- m, fenêtre du problème élargie de part et d'autre (PDR §9)
M.MAX_PASSES = 4 -- passes du lissage du PDR au plus, tant qu'une cassure reste dans la fenêtre
M.WHOLE_EPS_M = 1e-6 -- m, tolérance pour reconnaître un passage qui couvre tout le tour

---Vue géométrique (boucle) du fast_lane d'entrée : celle du contexte si elle porte bien sur ce document.
---@param bundle table
---@param ctx table?
---@return geometry.Line
function M.lineOf(bundle, ctx)
  if ctx and ctx.fast and ctx.fast.doc == bundle.fast then
    return ctx.fast
  end
  return geometry.line(bundle.fast, true)
end

---Le passage couvre-t-il tout le tour ? (D02 : sFrom = 0, sTo = total ; D03/D04 global : sTo = dernier point)
---@param line geometry.Line
---@param where table
---@return boolean
function M.isWhole(line, where)
  if where.sFrom > where.sTo then
    return false
  end
  return where.sFrom <= M.WHOLE_EPS_M and where.sTo >= line.s[line.n - 1] - M.WHOLE_EPS_M
end

---Indices (sens de marche) du passage élargi de margin ; tout le tour pour un problème global.
---edit.window ne reconnaît pas sTo = total (ramené à 0 par wrapS) : ce cas est traité ici.
---@param line geometry.Line
---@param where table
---@param margin number
---@return integer[]
function M.indices(line, where, margin)
  if M.isWhole(line, where) then
    local all = {}
    for i = 0, line.n - 1 do
      all[#all + 1] = i
    end
    return all
  end
  return edit.window(line, where.sFrom, where.sTo, margin)
end

---Le problème porte-t-il une fenêtre exploitable ?
---@param p table
---@return boolean
function M.validWhere(p)
  local w = type(p) == 'table' and p.where or nil
  return type(w) == 'table'
    and type(w.sFrom) == 'number'
    and type(w.sTo) == 'number'
    and w.sFrom == w.sFrom
    and w.sTo == w.sTo
end

---Fenêtre réellement touchée (abscisses de la ligne d'entrée) après edit.smooth / edit.refresh sur idx[1]…idx[m] :
---forward et radius sont recalculés jusqu'au point qui précède idx[1] et à celui qui suit idx[m].
---@param line geometry.Line
---@param idx integer[]
---@return number sFrom, number sTo
function M.span(line, idx)
  if #idx + 2 >= line.n then
    return 0, line.total
  end
  return line.s[line:wrap(idx[1] - 1)], line.s[line:wrap(idx[#idx] + 1)]
end

---Nouveau bundle (fast remplacé, le reste partagé) et diff conforme au contrat (docs/interfaces.md).
---geometryChanged suit la règle de spline_io.gridStillValid : octets des points différents ou nombre changé.
---Une grille recalculée (gridRaw) devenue périmée est retirée : spline_io.write refusera alors d'écrire tant que la
---grille n'aura pas été recalculée (§14), au lieu d'écrire une grille qui indexe des points qui ont bougé.
---@param bundle table
---@param doc table   -- nouveau document fast (copie, jamais bundle.fast)
---@param sFrom number
---@param sTo number
---@return table newBundle, table diff
function M.finish(bundle, doc, sFrom, sTo)
  local src = bundle.fast
  local countChanged = doc.n ~= src.n
  local moved = countChanged or not binio.memeq(doc.points, src.points, src.n * spline.POINT_SIZE)
  if moved then
    doc.gridRaw = nil
  end
  local out = {}
  for k, v in pairs(bundle) do
    out[k] = v
  end
  out.fast = doc
  return out,
    {
      files = { 'fast_lane' },
      sFrom = sFrom,
      sTo = sTo,
      geometryChanged = moved,
      pointCountChanged = countChanged,
    }
end

---Reste-t-il une cassure (critère de D04) parmi les points idx ?
---@param line geometry.Line
---@param idx integer[]
---@return boolean
function M.kinked(line, idx)
  -- Variations de cap calculées à la demande (fenêtre et voisins seulement).
  local h = setmetatable({}, {
    __index = function(tab, i)
      local v = line:headingChange(i)
      rawset(tab, i, v)
      return v
    end,
  })
  local open = d01.isOpen(line)
  local n = line.n
  for _, i in ipairs(idx) do
    if not (open and (i == 0 or i == n - 1)) and math.abs(h[i]) > d04.HEADING_MAX_RAD then
      if math.abs(d04.deviation(line, h, i)) > d04.DEVIATION_MAX_RAD then
        return true
      end
    end
  end
  return false
end

---Lissage du PDR sur les points idx (extrémités figées), répété tant qu'une cassure reste (MAX_PASSES au plus).
---Modifie doc (déjà copié par l'appelant) ; edges : distances aux bords recalculées pour les points déplacés.
---@param doc table
---@param idx integer[]
---@param intensity number
---@param edges table?
function M.smoothWindow(doc, idx, intensity, edges)
  local passes = intensity > 0 and M.MAX_PASSES or 1
  for _ = 1, passes do
    edit.smooth(doc, true, idx, intensity, edit.SMOOTH_K, edit.SMOOTH_ITERS, edges)
    if not M.kinked(geometry.line(doc, true), idx) then
      return
    end
  end
end

---Applique F04 au problème p (D04) ; ne modifie jamais bundle.
---@param bundle table
---@param p table
---@param ctx table
---@param intensity number?
---@return table? newBundle, table diffOrReason
function M.apply(bundle, p, ctx, intensity)
  if not bundle or not bundle.fast then
    return nil, { key = 'diag.common.noFast' }
  end
  if not M.validWhere(p) then
    return nil, { key = 'fix.F04.noWindow' }
  end
  intensity = math.max(0, math.min(1, intensity or 1))
  local line = M.lineOf(bundle, ctx)
  local idx = M.indices(line, p.where, M.MARGIN_M)
  if #idx < 3 then
    return nil, { key = 'fix.F04.noWindow' }
  end
  local doc = spline.clone(bundle.fast)
  M.smoothWindow(doc, idx, intensity, ctx and ctx.edges or nil)
  local sFrom, sTo = M.span(line, idx)
  return M.finish(bundle, doc, sFrom, sTo)
end

return M
