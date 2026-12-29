-- Liaison avec les apps de la suite VC (contrat « AILineStudio », décision de l'utilisateur du 30/11/2026 ; côté
-- lecture : AdvancedIA/src/ails.lua, SpotterEngineer/src/markers.lua, SetupLab/src/companion.lua) :
--   canal ac.broadcastSharedEvent « VC_SUITE_SYNC_V1 » : « v=1;type=hello;from=AILineStudio;release=<version> » au
--     lancement, puis toutes les M.HELLO_EVERY_S s tant qu'aucune app n'a répondu ; réponses
--     « v=1;type=ack;from=<app>;release=<version> » notées au journal de l'app ;
--   clé ac.store « AILineStudio.reload.suite » = v=1;what=spline;key=<clé>;serial=<n> quand l'app donne une ligne
--     modifiée aux IA (physics.setAISpline, en mémoire) : SetupLab le note à son journal. Clé du circuit selon SetupLab
--     (M.setupLabKey : « track » ou « track__layout », caractères hors [%w_-] remplacés par « _ ») ;
--   marqueurs de vigilance (src/core/spotter_markers.lua) publiés pour le circuit chargé.
-- Les identifiants gardent l'ancien nom de l'app, « AILineStudio » : c'est celui que lisent les autres apps.
-- L'accès au jeu est injecté (sim.listenShared, sim.broadcastShared, sim.storeText, sim.loadText).
local markers = require('src/core/spotter_markers')

local M = {}

M.CHANNEL = 'VC_SUITE_SYNC_V1'
M.FROM = 'AILineStudio'
M.RELOAD_KEY = 'AILineStudio.reload.suite'
M.HELLO_EVERY_S = 10 -- s : contrat (AdvancedIA/src/ails.lua, en-tête)
M.TEXT_MAX = 240 -- octets d'un texte de la suite (SetupLab, K.companionStateMax ; SpotterEngineer, clé des marqueurs)
M.NAME_MAX = 24 -- caractères gardés du nom d'une app qui répond (SetupLab garde 24)
M.KEY_MAX = 96 -- caractères d'une clé de circuit (SetupLab, SpotterEngineer, AdvancedIA)

-- Champs « k=v » d'un texte de la suite (v=1 en tête), ou nil.
function M.fields(text)
  if type(text) ~= 'string' or #text == 0 or #text > M.TEXT_MAX or text:sub(1, 4) ~= 'v=1;' then return nil end
  local t = {}
  for k, v in text:gmatch('([%w_]+)=([^;]*)') do t[k] = v end
  return t
end

local function clean(v)
  return (tostring(v or ''):gsub('[;=%c]', '_'))
end

function M.helloText(release)
  return 'v=1;type=hello;from=' .. M.FROM .. ';release=' .. clean(release)
end

---@return table
function M.new(release)
  return { release = release, helloIn = 0, apps = {}, answered = false, serial = 0 }
end

---Message reçu sur le canal : réponse d'une autre app notée.
function M.onMessage(s, text)
  local t = M.fields(text)
  if not t or t.type ~= 'ack' or type(t.from) ~= 'string' or t.from == '' or t.from == M.FROM then return end
  local name = t.from:sub(1, M.NAME_MAX)
  local fresh = s.apps[name] == nil
  s.apps[name] = { release = (t.release or ''):sub(1, M.NAME_MAX) }
  s.answered = true
  if fresh and s.onApp then s.onApp(name, s.apps[name].release) end
end

---Une image : écoute ouverte une fois, bonjour au lancement puis toutes les M.HELLO_EVERY_S s sans réponse.
function M.tick(s, sim, dt)
  if not sim then return end
  if s.listener == nil then
    s.listener = sim.listenShared and sim.listenShared(M.CHANNEL, function(data) M.onMessage(s, data) end) or false
    M.baseline(sim)
  end
  if s.answered or not sim.broadcastShared then return end
  s.helloIn = s.helloIn - (type(dt) == 'number' and dt > 0 and dt or 0)
  if s.helloIn <= 0 then
    s.helloIn = M.HELLO_EVERY_S
    sim.broadcastShared(M.CHANNEL, M.helloText(s.release))
  end
end

---Fermeture de l'app : écoute rendue.
function M.release(s, sim)
  if s.listener and sim and sim.disposeShared then sim.disposeShared(s.listener) end
  s.listener = nil
end

-- Les lecteurs acceptent au plus douze chiffres décimaux. Une clé abîmée ne doit
-- empoisonner ni le compteur local ni les publications suivantes.
function M.nextSerial(s, sim, key)
  local stored = sim.loadText and sim.loadText(key)
  local raw = type(stored) == 'string' and #stored <= 256
    and (';' .. stored .. ';'):match(';serial=(%d+);')
  local n = raw and #raw <= 12 and tonumber(raw) or 0
  local value = math.max(s.serial, n) + 1
  if value > 999999999999 then value = n == 1 and 2 or 1 end
  s.serial = value
  return value
end

---Clé du circuit telle que SetupLab la compare (SetupLab/src/companion.lua, M.trackKeys), ou nil.
---@param ids {track:string?, layout:string?}?
function M.setupLabKey(ids)
  local track = ids and ids.track
  if type(track) ~= 'string' or track == '' then return nil end
  local layout = type(ids.layout) == 'string' and ids.layout or ''
  local key = (layout == '' and track or track .. '__' .. layout):gsub('[^%w_%-]', '_')
  return #key <= M.KEY_MAX and key or nil
end

---Au lancement du jeu (clé absente) : série 0 posée pour le circuit chargé. SetupLab prend la première série qu'il lit
---comme point de départ sans la signaler ; sans elle, la première ligne donnée aux IA de la séance serait ce départ.
---Rien n'est écrit si la clé existe déjà (app rechargée en cours de séance).
function M.baseline(sim)
  local key = M.setupLabKey(sim.trackIds and sim.trackIds())
  if not (key and sim.storeText and sim.loadText) or sim.loadText(M.RELOAD_KEY) ~= nil then return false end
  return sim.storeText(M.RELOAD_KEY, 'v=1;what=spline;key=' .. key .. ';serial=0')
end

---Ligne modifiée donnée aux IA du circuit en jeu.
---@param ids {track:string?, layout:string?}?
function M.lineGiven(s, sim, ids)
  local trackKey = M.setupLabKey(ids)
  if not (s and sim and sim.storeText and trackKey) then return false end
  local serial = M.nextSerial(s, sim, M.RELOAD_KEY)
  local ok = sim.storeText(M.RELOAD_KEY, 'v=1;what=spline;key=' .. trackKey .. ';serial=' .. serial)
  if s.onPublish then s.onPublish('suite.line', { key = trackKey, serial = serial, ok = ok }) end
  return ok
end

---Publie les marqueurs d'un circuit : fichier déjà écrit, puis clé, puis message.
---@return boolean
function M.publishMarkers(s, sim, trackKey, list)
  if not (s and sim and sim.storeText and trackKey) then return false end
  local serial = M.nextSerial(s, sim, markers.KEY)
  local ok = sim.storeText(markers.KEY, (markers.keyText(trackKey, serial, list)))
  if ok and sim.broadcastShared then sim.broadcastShared(M.CHANNEL, markers.message(trackKey, serial)) end
  if s.onPublish then s.onPublish('suite.markers', { key = trackKey, serial = serial, n = #list, ok = ok }) end
  return ok
end


return M
