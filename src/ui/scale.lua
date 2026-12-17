-- Mise à l'échelle proportionnelle (PDR §15.1) : taille logique 1440 × 900, k = clamp(min(W/1440, H/900), 0,70, 1,60).
-- Toute dimension d'écran passe par px() : multipliée par k puis arrondie au pixel, au moins 1 px si non nulle.
local M = {}

M.BASE_W = 1440 -- px logiques
M.BASE_H = 900 -- px logiques
M.MIN = 0.70
M.MAX = 1.60
M.COMPACT = 0.85 -- en dessous : libellés secondaires en infobulle

M.k = 1

---Calcule k pour une fenêtre de W × H pixels.
---@param w number
---@param h number
---@return number
function M.compute(w, h)
  local k = math.min(w / M.BASE_W, h / M.BASE_H)
  return math.max(M.MIN, math.min(M.MAX, k))
end

---Fixe k pour la frame.
---@param w number
---@param h number
function M.set(w, h)
  M.k = M.compute(w, h)
end

---Dimension logique → pixels.
---@param v number
---@return number
function M.px(v)
  if v == 0 then
    return 0
  end
  local r = math.floor(v * M.k + 0.5)
  if r == 0 then
    return v > 0 and 1 or -1
  end
  return r
end

---Taille de police logique → pixels (non arrondie au-dessous de 8 px).
---@param size number
---@return number
function M.font(size)
  return math.max(8, math.floor(size * M.k + 0.5))
end

---L'interface est-elle en mode compact ?
---@return boolean
function M.compact()
  return M.k < M.COMPACT
end

return M
