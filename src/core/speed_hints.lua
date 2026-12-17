-- Consignes de vitesse HINT_n de l'éditeur (outil Vitesse cible, stepper de l'inspecteur, consigne liée au
-- freinage). START / END sont des fractions du tour (0–1, V-04), VALUE un coefficient de la vitesse calculée
-- par le jeu (1 = inchangée). Les fonctions rendent un nouveau document : jamais de modification en place
-- (l'historique d'annulation garde les anciens par référence).
local hints = require('src/core/hints_io')

local M = {}

M.UI_MIN = hints.UI_VALUE_MIN
M.UI_MAX = hints.UI_VALUE_MAX
M.LINKED_VALUE = 0.96 -- coefficient de la consigne posée sur une zone de freinage avancée (PDR §9.7, F07)
M.NEUTRAL_EPS = 0.005 -- |VALUE − 1| en dessous : pas de consigne (100 % = vitesse du jeu)
M.MIN_FRAC = 1e-6 -- longueur minimale d'une zone (fraction du tour)

---Copie indépendante d'un document de consignes (relu depuis son texte : commentaires et ordre gardés).
---@param hd hints.Doc
---@return hints.Doc
function M.clone(hd)
  local c = hints.read(hints.write(hd))
  c.existed = hd.existed
  return c
end

---Les consignes HINT existantes sont-elles toutes exploitables (bornes lues, ordre, valeur dans le fichier) ?
---Sinon l'éditeur refuse de les réécrire (F12 « Réparer les consignes » d'abord) : rien n'est perdu en silence.
---@param hd hints.Doc
---@return boolean
function M.usable(hd)
  for _, z in ipairs(hints.zonesOf(hd, 'HINT')) do
    if not (z.start and z.finish and z.value) then
      return false
    end
    if z.start < 0 or z.finish > 1 or z.start >= z.finish then
      return false
    end
    if z.value < hints.FILE_VALUE_MIN or z.value > hints.FILE_VALUE_MAX then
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
    if z.start and z.finish and z.value and f >= z.start and f <= z.finish then
      v = z.value
    end
  end
  return v
end

-- Retire [a, b] (fractions, a < b) d'une liste de zones, en coupant celles qui chevauchent.
local function cut(list, a, b)
  local out = {}
  for _, h in ipairs(list) do
    if h.finish <= a or h.start >= b then
      out[#out + 1] = h
    else
      if h.start < a and a - h.start > M.MIN_FRAC then
        out[#out + 1] = { start = h.start, finish = a, value = h.value }
      end
      if h.finish > b and h.finish - b > M.MIN_FRAC then
        out[#out + 1] = { start = b, finish = h.finish, value = h.value }
      end
    end
  end
  return out
end

-- Intervalles (fractions) d'un passage [sFrom, sTo] parcouru dans le sens de marche ; deux s'il franchit le départ.
local function spans(line, sFrom, sTo)
  local total = line.total
  local a = line:wrapS(sFrom) / total
  local len = line:forward(line:wrapS(sFrom), line:wrapS(sTo)) / total
  if len <= 0 then
    return {}
  end
  if a + len <= 1 then
    return { { a, a + len } }
  end
  return { { a, 1 }, { 0, a + len - 1 } }
end

---Pose une consigne value sur le passage [sFrom, sTo] (m, sens de marche), en remplaçant ce qui s'y trouvait.
---transition (m) : de part et d'autre, une zone à la valeur moyenne adoucit le passage. value ≈ 1 efface.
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
  local list = {}
  for _, z in ipairs(hints.zonesOf(hd, 'HINT')) do
    list[#list + 1] = { start = z.start, finish = z.finish, value = z.value }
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
  for _, p in ipairs(pieces) do
    for _, sp in ipairs(spans(line, p[1], p[2])) do
      list = cut(list, sp[1], sp[2])
    end
  end
  for _, p in ipairs(pieces) do
    if math.abs(p[3] - 1) >= M.NEUTRAL_EPS then
      for _, sp in ipairs(spans(line, p[1], p[2])) do
        if sp[2] - sp[1] > M.MIN_FRAC then
          list[#list + 1] = { start = sp[1], finish = sp[2], value = p[3] }
        end
      end
    end
  end
  table.sort(list, function(x, y)
    return x.start < y.start
  end)
  local nd = M.clone(hd)
  hints.setHints(nd, list)
  return nd
end

return M
