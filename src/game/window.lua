-- Taille de la fenêtre principale (PDR §15.1) : bornes 0,70–1,60 de la taille de référence 1440 × 900, et
-- retour à une taille donnée (« 100 % »). ac.setWindowSizeConstraints « peut servir à changer la taille en
-- direct » (SDK) : on fixe min = max = la taille voulue pendant une frame, puis on remet les bornes.
local scale = require('src/ui/scale')

local M = {}

M.ID = 'main'

local pending = false

local function constraints(minW, minH, maxW, maxH)
  if not (ac and ac.setWindowSizeConstraints and vec2) then
    return false
  end
  return pcall(ac.setWindowSizeConstraints, M.ID, vec2(minW, minH), vec2(maxW, maxH))
end

---Bornes normales de la fenêtre (à appeler au démarrage).
function M.limits()
  constraints(scale.BASE_W * scale.MIN, scale.BASE_H * scale.MIN, scale.BASE_W * scale.MAX, scale.BASE_H * scale.MAX)
end

---Demande la taille k × (1440 × 900). Les bornes reviennent à la frame suivante (M.update).
---@param k number
---@return boolean
function M.setScale(k)
  k = math.max(scale.MIN, math.min(scale.MAX, k))
  local w, h = scale.BASE_W * k, scale.BASE_H * k
  if constraints(w, h, w, h) then
    pending = true
    return true
  end
  return false
end

---Ouvre ou ferme la fenêtre principale (raccourci global, §15.6).
function M.toggle()
  if ac and ac.isWindowOpen and ac.setWindowOpen then
    local ok, open = pcall(ac.isWindowOpen, M.ID)
    pcall(ac.setWindowOpen, M.ID, not (ok and open))
  end
end

---À appeler à chaque frame : remet les bornes après un changement de taille.
function M.update()
  if pending then
    pending = false
    M.limits()
  end
end

return M
