-- Consignes de vitesse HINT_n de l'éditeur (outil Vitesse cible, stepper de l'inspecteur, consigne liée au
-- freinage). START / END sont des fractions du tour (0–1, V-04), VALUE un coefficient de la vitesse calculée
-- par le jeu (1 = inchangée). Les fonctions rendent un nouveau document : jamais de modification en place
-- (l'historique d'annulation garde les anciens par référence).
local hedit = require('src/core/fixes/hints_edit')
local hints = require('src/core/hints_io')

local M = {}

M.UI_MIN = hints.UI_VALUE_MIN
M.UI_MAX = hints.UI_VALUE_MAX
M.LINKED_VALUE = 0.96 -- coefficient de la consigne posée sur une zone de freinage avancée (PDR §9.7, F07)
M.NEUTRAL_EPS = 0.005 -- |VALUE − 1| en dessous : pas de consigne (100 % = vitesse du jeu)

---Les consignes HINT existantes sont-elles toutes exploitables ? Les zones neutralisées (START = END = 0) sont
---admises et gardées telles quelles ; une zone illisible ou hors bornes fait refuser l'édition (F12 « Réparer les
---consignes » d'abord) : rien n'est perdu en silence.
---@param hd hints.Doc
---@return boolean
function M.usable(hd)
  for _, e in ipairs(hedit.load(hd).entries) do
    if not e.neutral and not hedit.wellFormed(e) then
      return false
    end
  end
  return true
end

---Coefficient de consigne à l'abscisse s (1 hors consigne). La dernière zone du fichier l'emporte.
---@param hd hints.Doc
---@param line geometry.Line
---@param s number
---@return number
function M.valueAt(hd, line, s)
  if not hd or line.total <= 0 then
    return 1
  end
  local f = line:wrapS(s) / line.total
  local v = 1
  for _, z in ipairs(hints.zonesOf(hd, 'HINT')) do
    if z.start and z.finish and z.value and z.start < z.finish and f >= z.start and f <= z.finish then
      v = z.value
    end
  end
  return v
end

---Pose une consigne value sur le passage [sFrom, sTo] (m, sens de marche), en remplaçant ce qui s'y trouvait.
---transition (m) : de part et d'autre, une zone à la valeur moyenne adoucit le passage. value ≈ 1 efface.
---Seules les clés modifiées sont réécrites (hints_edit) ; les autres sections restent identiques octet pour octet.
---@param hd hints.Doc
---@param line geometry.Line
---@param sFrom number
---@param sTo number
---@param value number
---@param transition number?
---@return hints.Doc? doc, string? reasonKey
function M.paint(hd, line, sFrom, sTo, value, transition)
  if not M.usable(hd) then
    return nil, 'editor.paint.badHints'
  end
  if value ~= value or value < M.UI_MIN - 1e-9 or value > M.UI_MAX + 1e-9 then
    return nil, 'editor.paint.range'
  end
  if line.total <= 0 or line:forward(line:wrapS(sFrom), line:wrapS(sTo)) <= 0 then
    return nil, 'editor.paint.empty'
  end
  local tr = math.max(0, transition or 0)
  local pieces = {}
  local neutral = math.abs(value - 1) < M.NEUTRAL_EPS
  if tr > 0 and not neutral then
    -- Valeurs de part et d'autre, lues avant la modification.
    local vIn = (M.valueAt(hd, line, sFrom - tr) + value) / 2
    local vOut = (M.valueAt(hd, line, sTo + tr) + value) / 2
    pieces[#pieces + 1] = { sFrom - tr, sFrom, vIn }
    pieces[#pieces + 1] = { sTo, sTo + tr, vOut }
  end
  pieces[#pieces + 1] = { sFrom, sTo, value }
  local ed = hedit.load(hd)
  local minLen = hedit.MIN_PIECE_M / line.total
  for _, p in ipairs(pieces) do
    local v = math.abs(p[3] - 1) >= M.NEUTRAL_EPS and hedit.roundValue(p[3]) or nil
    for _, fr in ipairs(hedit.fractions(line, p[1], p[2])) do
      hedit.replace(ed, fr[1], fr[2], v, minLen)
    end
  end
  return (hedit.commit(ed))
end

return M
