-- Taille de la fenêtre principale (PDR §15.1) : bornes 0,70–1,60 de la taille de référence 1440 × 900, et
-- retour à une taille donnée (« 100 % »). ac.setWindowSizeConstraints « peut servir à changer la taille en
-- direct » (SDK) : on fixe min = max = la taille voulue pendant une frame, puis on remet les bornes.
local scale = require('src/ui/scale')

local M = {}

-- Deux fenêtres pour la même app : « main » dans l'écran Setup du menu d'AC, « game » dans la barre d'apps de CSP
-- (une fenêtre SETUP n'y figure pas). Une seule est dessinée par frame (voir WHK_AILineStudio.lua).
M.IDS = { 'main', 'game' }
M.ID = 'game' -- fenêtre du raccourci global (en jeu)

local pending = false

local function constraints(minW, minH, maxW, maxH)
  if not (ac and ac.setWindowSizeConstraints and vec2) then
    return false
  end
  local ok = true
  for _, id in ipairs(M.IDS) do
    ok = pcall(ac.setWindowSizeConstraints, id, vec2(minW, minH), vec2(maxW, maxH)) and ok
  end
  return ok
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

local drawnFrame, drawnId = nil, nil

---Une seule fenêtre dessine l'app par frame : si les deux sont ouvertes en même temps, la seconde n'affiche qu'un
---message (deux dessins dans une frame traiteraient deux fois clics et touches).
---@param id string
---@param frame number
---@return boolean   -- vrai : cette fenêtre dessine l'app
function M.claim(id, frame)
  if drawnFrame == frame and drawnId ~= id then
    return false
  end
  drawnFrame, drawnId = frame, id
  return true
end

M.SETUP_ID = 'main' -- fenêtre de l'écran Setup : aucun moyen de la rouvrir depuis cet écran, jamais fermée

---Ferme la fenêtre en jeu (bouton de fermeture de l'app ; elle se rouvre par la barre d'apps). La fenêtre de
---l'écran Setup n'est jamais fermée : essai en jeu du 18/12/2026, fermée une fois, elle avait disparu de l'écran
---Setup sans moyen de la rouvrir.
---@param id string   -- fenêtre où le bouton a été cliqué
---@return boolean closed
function M.close(id)
  if id == M.SETUP_ID or not (ac and ac.setWindowOpen) then
    return false
  end
  return (pcall(ac.setWindowOpen, id, false))
end

---Rouvre la fenêtre de l'écran Setup (au démarrage) : rattrape une fenêtre fermée par une version précédente.
function M.ensureSetupOpen()
  if ac and ac.setWindowOpen then
    pcall(ac.setWindowOpen, M.SETUP_ID, true)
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
