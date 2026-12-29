-- Clé partagée « AILineStudio.lines » (ac.store), convenue avec AdvancedIA le 22/12/2026 et validée par
-- l'utilisateur : une seule app à la fois donne des lignes aux IA (physics.setAISpline). Pendant notre test en piste,
-- la clé porte active=1 : AdvancedIA rend alors la ligne d'origine à ses IA et ne leur en donne plus aucune. Elle
-- repasse à active=0 dès que les lignes d'origine sont rendues, si le test est interrompu ou si l'app se ferme.
-- Format, sur une seule ligne :
--   v=1;key=<clé du circuit>;active=1;ai=<nombre d'IA>;source=track-test;maxdev=<m>;meandev=<m>;serial=<n>
--   v=1;key=<clé du circuit>;active=0;serial=<n>
-- L'accès au jeu est injecté (sim.storeText, sim.loadText) : le module se teste hors jeu.
local geometry = require('src/core/geometry')
local platform = require('src/core/platform')

local M = {}

M.KEY = 'AILineStudio.lines'
M.VERSION = 1
M.SOURCE = 'track-test'
M.TRACK_KEY_MAX = 96 -- caractères : K.trackKeyMax d'AdvancedIA (src/config.lua)
-- AdvancedIA relit la clé une fois par seconde (K.linePoll = 1 s, src/applier.lua, M.linesTick) ; la voiture n'est
-- alors plus autorisée et sa ligne d'origine lui est rendue à l'image suivante (src/lineuse.lua, M.convert et M.drop :
-- ni K.lineDwell ni lineHold dans ce cas). Charger nos lignes avant cette remise les ferait effacer : 2 s couvrent la
-- relecture, la remise et 1 s de marge. Comptées en temps de jeu hors pause (src/core/track_test.lua, M.tick) : sa
-- relecture suit le temps de son moteur, arrêté pendant la pause.
M.CLAIM_WAIT_S = 2
M.YIELD_EVERY = 512 -- points projetés entre deux reprises de la tâche

local function plain(s, allowEmpty)
  if type(s) ~= 'string' or #s > M.TRACK_KEY_MAX then return false end
  if s == '' then return allowEmpty == true end
  return s:match('^[%w_%-]+$') ~= nil
end

---Clé du circuit, même règle qu'AdvancedIA (src/trackfile.lua, M.key) : « monza », « spa__layout_f1_2026 » ;
---tracé avec espaces : « -sp- » devant, « _ » doublé, espace écrit « _s ». nil si l'un des identifiants contient un
---autre caractère (point, accent, barre) : rien n'est alors écrit.
---@param track string   -- ac.getTrackID()
---@param layout string? -- ac.getTrackLayout(), '' sans tracé
---@return string?
function M.trackKey(track, layout)
  if not plain(track, false) then return nil end
  if layout ~= nil and not plain(layout, true) then
    if type(layout) ~= 'string' or #layout > M.TRACK_KEY_MAX or not layout:match('^[%w_%-][%w_ %-]*[%w_%-]$') then
      return nil
    end
    layout = '-sp-' .. layout:gsub('_', '__'):gsub(' ', '_s')
  elseif layout and layout:sub(1, 4):lower() == '-sp-' then
    layout = '-sp-' .. layout:gsub('_', '__')
  end
  local key = (layout == nil or layout == '') and track or track .. '__' .. layout
  if #key > M.TRACK_KEY_MAX then return nil end
  return key
end

-- Mètres avec un point décimal, quelle que soit la langue du système.
local function meters(v)
  return (string.format('%.2f', v):gsub(',', '.'))
end

---Écart horizontal de la ligne de test à la ligne du circuit, en mètres (max, moyen). nil sans ligne comparable.
---@param testDoc table     -- document de la copie de test
---@param circuitDoc table? -- fast_lane du circuit, celle que les IA suivent sans nos lignes
---@return number? maxdev, number? meandev
function M.deviation(testDoc, circuitDoc)
  if not testDoc or not circuitDoc then return nil end
  local test, circuit = geometry.line(testDoc, true), geometry.line(circuitDoc, true)
  local most, sum, n = 0, 0, 0
  for i = 0, test.n - 1 do
    local x, y, z = test:pos(i)
    local p = circuit:project(x, z, nil, y)
    if p then
      most, sum, n = math.max(most, p.dist), sum + p.dist, n + 1
    end
    if i % M.YIELD_EVERY == M.YIELD_EVERY - 1 then platform.yield() end
  end
  if n == 0 then return nil end
  return most, sum / n
end

local sequence = { serial = 0 }
local pending

local function nextSerial(sim)
  return require('src/core/suite').nextSerial(sequence, sim, M.KEY)
end

---Texte active=1. maxdev et meandev omis s'ils sont inconnus (circuit sans ligne) : AdvancedIA se retire quand même.
function M.activeText(key, ai, maxdev, meandev, serial)
  local t = { 'v=' .. M.VERSION, 'key=' .. key, 'active=1', 'ai=' .. math.floor(ai), 'source=' .. M.SOURCE }
  if maxdev and meandev then
    t[#t + 1] = 'maxdev=' .. meters(maxdev)
    t[#t + 1] = 'meandev=' .. meters(meandev)
  end
  t[#t + 1] = 'serial=' .. serial
  return table.concat(t, ';')
end

---Texte active=0.
function M.inactiveText(key, serial)
  return 'v=' .. M.VERSION .. ';key=' .. key .. ';active=0;serial=' .. serial
end

---Sans identifiant partageable, le mode local reste utilisable. Une écriture
---refusée, elle, laisse potentiellement une autre app aux commandes des IA.
function M.claim(sim, ids, ai, dev)
  if not (sim and ids) then return nil end
  local key = M.trackKey(ids.track, ids.layout)
  if not key then return nil end
  local text = M.activeText(key, ai, dev and dev.max, dev and dev.mean, nextSerial(sim))
  if not sim.storeText or not sim.storeText(M.KEY, text) then
    return nil, { key = 'ontrack.test.claimFailed' }
  end
  pending = nil
  return { key = key, text = text, released = false }
end

---Relire juste avant de charger, une autre instance a pu prendre la main entre-temps.
function M.owns(sim, claim)
  return not claim or (not claim.released and (not sim.loadText or sim.loadText(M.KEY) == claim.text))
end

function M.release(sim, claim)
  if not claim or claim.released or not (sim and sim.storeText) then return end
  local current = sim.loadText and sim.loadText(M.KEY)
  if current and current ~= claim.text then
    claim.released = true
  else
    claim.released = sim.storeText(M.KEY, M.inactiveText(claim.key, nextSerial(sim))) == true
  end
  if not claim.released then
    pending = { sim = sim, claim = claim, wait = 1 }
  elseif pending and pending.claim == claim then
    pending = nil
  end
end

---Une seule libération en attente pour la clé commune. Aucun appel CSP au repos.
function M.retry(sim, dt)
  if not pending or pending.sim ~= sim then return end
  pending.wait = pending.wait - dt
  if pending.wait <= 0 then M.release(sim, pending.claim) end
end

return M
