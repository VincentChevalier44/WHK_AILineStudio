-- Jetons de design (PDR §15.2) et polices embarquées (assets/fonts, licences OFL, méthode de SuperHUD).
local M = {}

local function hex(s, a)
  return rgbm(tonumber(s:sub(1, 2), 16) / 255, tonumber(s:sub(3, 4), 16) / 255, tonumber(s:sub(5, 6), 16) / 255, a or 1)
end
M.hex = hex

M.c = {
  bgWindow = hex('0B0E11'),
  bgPanel = hex('0D1114'),
  bgField = hex('0A0D10'),
  bgButton = hex('151C21'),
  bgHeader = hex('080A0C'),
  bgHover = hex('12181C'),
  bgSelected = hex('141B20'),
  line = hex('1A2227'),
  line2 = hex('1E262C'),
  text = hex('E8EEF0'),
  text2 = hex('AEBBC2'),
  text2b = hex('8FA0A8'),
  text3 = hex('7F8E96'),
  textButton = hex('C9D3D7'),
  accentTop = hex('FFE38A'),
  accent = hex('F5C518'),
  accentBottom = hex('D9A400'),
  onAccent = hex('1A1300'),
  accentText = hex('FFD84D'),
  pit = hex('B98CFF'),
  brake = hex('FF5A65'),
  error = hex('FF5A65'),
  errorText = hex('FF8A92'),
  warn = hex('FFB020'),
  warnText = hex('FFC247'),
  ok = hex('5BE38D'),
  okTop = hex('74D99E'),
  okMid = hex('3FAE6B'),
  okBottom = hex('2E8A52'),
  fast = hex('5AA9FF'),
  drs = hex('2DD4BF'),
  edgeLeft = hex('E2E8EB'), -- bord gauche de la piste (carte)
  edgeRight = hex('FF7FD0'), -- bord droit de la piste (carte)
  realEdge = hex('5EE08A'), -- bords réels mesurés sur le modèle physique (carte)
  -- Fond de carte (PDR §10.2b), couleurs relevées dans les maquettes de l'utilisateur.
  surfRoad = hex('2F302C'),
  surfGreen = hex('3D6750'),
  surfGrass = hex('2A3115'),
  surfSand = hex('A99785'),
  surfOther = hex('45463F'),
  kerbRed = hex('AD262A'),
  kerbWhite = hex('DBDBDB'),
  marker = hex('6A7880'),
  amberTop = hex('FFC860'),
  amberBottom = hex('C98400'),
  redTop = hex('FF7A83'),
  redBottom = hex('C23642'),
  shade = rgbm(0, 0, 0, 0.55),
}

-- Échelle de vitesse 60 → 300 km/h : rouge → ambre → vert → bleu.
local SPEED = { { 60, M.c.brake }, { 140, M.c.warn }, { 220, M.c.ok }, { 300, M.c.fast } }

---Couleur de la ligne pour une vitesse (km/h).
---@param kmh number
---@return rgbm
function M.speedColor(kmh)
  if kmh <= SPEED[1][1] then
    return SPEED[1][2]
  end
  for i = 2, #SPEED do
    local a, b = SPEED[i - 1], SPEED[i]
    if kmh <= b[1] then
      local t = (kmh - a[1]) / (b[1] - a[1])
      local ca, cb = a[2], b[2]
      return rgbm(ca.r + (cb.r - ca.r) * t, ca.g + (cb.g - ca.g) * t, ca.b + (cb.b - ca.b) * t, 1)
    end
  end
  return SPEED[#SPEED][2]
end

-- Familles embarquées. k : hauteur de la boîte des glyphes rapportée à la taille de police.
local FAMILIES = {
  B = { name = 'Barlow', dir = './assets/fonts/barlow', k = 1.2 },
  BC = { name = 'Barlow Condensed', dir = './assets/fonts/barlow-condensed', k = 1.2 },
  JM = { name = 'JetBrains Mono', dir = './assets/fonts/jetbrains-mono', k = 1.32 },
}
-- Faces : texte (Barlow), libellés et titres (Barlow Condensed, italique pour titres et chiffres), fichiers (Mono).
local FACES = {
  body = { 'B', 'Regular', 'Normal' },
  bodySemi = { 'B', 'SemiBold', 'Normal' },
  bodyBold = { 'B', 'Bold', 'Normal' },
  label = { 'BC', 'SemiBold', 'Normal' },
  cond = { 'BC', 'Bold', 'Normal' },
  title = { 'BC', 'ExtraBold', 'Italic' },
  display = { 'BC', 'Black', 'Italic' },
  mono = { 'JM', 'Regular', 'Normal' },
  monoSemi = { 'JM', 'SemiBold', 'Normal' },
}

local cache = {}

---Police DirectWrite d'une face (construite une fois, réutilisée à chaque frame).
---@param name string
---@return any
function M.font(name)
  local hit = cache[name]
  if hit then
    return hit
  end
  local f = FACES[name] or FACES.body
  local fam = FAMILIES[f[1]]
  local font
  if ui.DWriteFont ~= nil then
    local ok, built = pcall(function()
      return ui.DWriteFont(fam.name, fam.dir):weight(f[2]):style(f[3])
    end)
    font = ok and built or nil
  end
  font = font or (fam.name .. ':' .. fam.dir .. ';Weight=' .. f[2] .. ';Style=' .. f[3])
  cache[name] = font
  return font
end

M.ASSETS = {
  logo = './assets/whk-ai-linestudio-logo.png',
  helmet = './assets/whk-ai-linestudio-casque.png',
  whk = './assets/whk-racing-logo.png',
  advancedia = './assets/apps/acadvancedia-logo.png',
  setuplab = './assets/apps/setuplab-logo.png',
  spotter = './assets/apps/spotterenginer-logo.png',
}

return M
