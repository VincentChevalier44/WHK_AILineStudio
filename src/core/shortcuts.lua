-- Raccourcis clavier (PDR §15.6) : table des raccourcis de l'app, touches interdites, lecture de controls.ini
-- (Assetto Corsa, Content Manager `__CM_*`, CSP `__EXT_*`, boutons `ac.ControlButton` des autres apps), choix de
-- l'utilisateur, résolution des états et détection des appuis. Module pur : fichiers lus via platform uniquement,
-- clavier injecté par l'interface ; aucune écriture.
local ini = require('src/core/ini_io')
local paths = require('src/core/paths')
local platform = require('src/core/platform')

local M = {}

-- Bornes des lectures (le controls.ini de l'installation de référence fait 24 Ko et 434 sections).
M.MAX_CONTROLS_BYTES = 512 * 1024 -- octets : au-delà, controls.ini n'est pas lu
M.MAX_SECTIONS = 5000 -- sections de controls.ini examinées au plus
M.MAX_APPS = 500 -- dossiers d'apps examinés au plus
M.MAX_USER_TEXT = 1024 -- octets : choix de l'utilisateur sérialisés (réglage `shortcuts`)
M.MAX_NAME = 64 -- octets : nom de section ou d'app gardé pour l'affichage
M.MAX_MODIFIER_BOUND = 5 -- sections « touche de modification seule » listées (les autres comptées)

-- Codes de touches : valeurs de `ui.KeyIndex` du SDK de CSP (lua-sdk/ac_apps/lib.lua), recopiées telles quelles.
M.KEY = {
  Tab = 9,
  Return = 13,
  Shift = 16,
  Control = 17,
  Menu = 18, -- Alt
  Escape = 27,
  Space = 32,
  Prior = 33, -- Page précédente
  Next = 34, -- Page suivante
  End = 35,
  Home = 36,
  Left = 37,
  Up = 38,
  Right = 39,
  Down = 40,
  Insert = 45,
  Delete = 46,
  D0 = 48,
  D1 = 49,
  D2 = 50,
  D3 = 51,
  D4 = 52,
  D5 = 53,
  D6 = 54,
  D7 = 55,
  D8 = 56,
  D9 = 57,
  A = 65,
  B = 66,
  C = 67,
  D = 68,
  E = 69,
  F = 70,
  G = 71,
  H = 72,
  I = 73,
  J = 74,
  K = 75,
  L = 76,
  M = 77,
  N = 78,
  O = 79,
  P = 80,
  Q = 81,
  R = 82,
  S = 83,
  T = 84,
  U = 85,
  V = 86,
  W = 87,
  X = 88,
  Y = 89,
  Z = 90,
  NumPad0 = 96,
  NumPad1 = 97,
  NumPad2 = 98,
  NumPad3 = 99,
  NumPad4 = 100,
  NumPad5 = 101,
  NumPad6 = 102,
  NumPad7 = 103,
  NumPad8 = 104,
  NumPad9 = 105,
  F1 = 112,
  F2 = 113,
  F3 = 114,
  F4 = 115,
  F5 = 116,
  F6 = 117,
  F7 = 118,
  F8 = 119,
  F9 = 120,
  F10 = 121,
  F11 = 122,
  F12 = 123,
  LeftShift = 160,
  RightShift = 161,
  LeftControl = 162,
  RightControl = 163,
  LeftMenu = 164,
  RightMenu = 165,
}
local K = M.KEY

-- Nom de chaque code (le premier nom rencontré dans l'ordre alphabétique, pour un résultat stable).
local NAME = {}
do
  local names = {}
  for name in pairs(K) do
    names[#names + 1] = name
  end
  table.sort(names)
  for _, name in ipairs(names) do
    NAME[K[name]] = NAME[K[name]] or name
  end
end

-- Codes de modificateurs dans KEY_MODIFICATOR (gauche / droite ramenés au code générique).
local MODIFIER = {
  [K.Shift] = 'shift',
  [K.LeftShift] = 'shift',
  [K.RightShift] = 'shift',
  [K.Control] = 'ctrl',
  [K.LeftControl] = 'ctrl',
  [K.RightControl] = 'ctrl',
  [K.Menu] = 'alt',
  [K.LeftMenu] = 'alt',
  [K.RightMenu] = 'alt',
}

-- Touches proposées par portée. Les outils de l'éditeur sont des lettres seules (§15.6).
local LETTERS = {}
for c = K.A, K.Z do
  LETTERS[c] = true
end
local function keySet(extra)
  local s = {}
  for c in pairs(LETTERS) do
    s[c] = true
  end
  for c = K.D0, K.D9 do
    s[c] = true
  end
  for c = K.F1, K.F12 do
    s[c] = true
  end
  for _, c in ipairs(extra) do
    s[c] = true
  end
  return s
end
local GLOBAL_KEYS = keySet({
  K.NumPad0,
  K.NumPad1,
  K.NumPad2,
  K.NumPad3,
  K.NumPad4,
  K.NumPad5,
  K.NumPad6,
  K.NumPad7,
  K.NumPad8,
  K.NumPad9,
})
local WINDOW_KEYS = keySet({
  K.Left,
  K.Up,
  K.Right,
  K.Down,
  K.Return,
  K.Tab,
  K.Space,
  K.Home,
  K.End,
  K.Prior,
  K.Next,
  K.Insert,
  K.Delete,
})

---@class shortcuts.Combo
---@field key integer        -- ui.KeyIndex
---@field ctrl boolean
---@field alt boolean
---@field shift boolean

---@class shortcuts.Source
---@field kind 'ac'|'cm'|'csp'|'app'|'ui'|'self'
---@field name string        -- section de controls.ini, nom de l'app ou identifiant du raccourci en double
---@field fixed boolean?     -- vient de la liste des touches interdites (§15.6), pas de controls.ini

---@class shortcuts.Taken
---@field combo shortcuts.Combo
---@field source shortcuts.Source

---Combinaison.
---@param key integer
---@param ctrl boolean?
---@param alt boolean?
---@param shift boolean?
---@return shortcuts.Combo
function M.combo(key, ctrl, alt, shift)
  return { key = key, ctrl = ctrl == true, alt = alt == true, shift = shift == true }
end
local combo = M.combo

---Identifiant canonique d'une combinaison (comparaisons, index).
---@param c shortcuts.Combo
---@return integer
function M.id(c)
  return c.key * 8 + (c.ctrl and 1 or 0) + (c.alt and 2 or 0) + (c.shift and 4 or 0)
end
local cid = M.id

---Texte stable (réglages) : « Ctrl+Alt+Shift+W ». Les noms de touches sont ceux de ui.KeyIndex.
---@param c shortcuts.Combo
---@return string
function M.format(c)
  local parts = {}
  if c.ctrl then
    parts[#parts + 1] = 'Ctrl'
  end
  if c.alt then
    parts[#parts + 1] = 'Alt'
  end
  if c.shift then
    parts[#parts + 1] = 'Shift'
  end
  parts[#parts + 1] = NAME[c.key] or tostring(c.key)
  return table.concat(parts, '+')
end

---Lit un texte « Ctrl+Alt+W » (modificateurs une fois chacun, touche connue en dernier). nil si illisible.
---@param text string
---@return shortcuts.Combo?
function M.parse(text)
  if type(text) ~= 'string' or #text > 64 then
    return nil
  end
  local tokens = {}
  for tok in text:gmatch('[^+]+') do
    tokens[#tokens + 1] = tok
  end
  if #tokens == 0 or #tokens > 4 or text:find('++', 1, true) or text:sub(1, 1) == '+' or text:sub(-1) == '+' then
    return nil
  end
  local c = combo(K[tokens[#tokens]] or -1)
  if c.key < 0 or MODIFIER[c.key] then
    return nil
  end
  for i = 1, #tokens - 1 do
    local m = ({ Ctrl = 'ctrl', Alt = 'alt', Shift = 'shift' })[tokens[i]]
    if not m or c[m] then
      return nil
    end
    c[m] = true
  end
  return c
end

-- Table des raccourcis de l'app (§15.6, plus les outils des stands et Ctrl+Tab de J6). scope : 'global' (jeu entier,
-- exige T-16), 'window' (fenêtre de l'app active), 'editor' / 'pits' (fenêtre de l'éditeur active, clavier capturé,
-- exige T-15). fixed : non modifiable par l'utilisateur.
---@class shortcuts.Def
---@field id string
---@field combo shortcuts.Combo
---@field scope 'global'|'window'|'editor'|'pits'
---@field label string       -- clé i18n
---@field fixed boolean?
M.SHORTCUTS = {
  { id = 'toggleApp', combo = combo(K.W, true, true), scope = 'global', label = 'shortcuts.action.toggleApp' },
  { id = 'toggleLine', combo = combo(K.Z, true, true), scope = 'global', label = 'shortcuts.action.toggleLine' },
  { id = 'record', combo = combo(K.F6, true, true), scope = 'global', label = 'shortcuts.action.record' },
  { id = 'keepLap', combo = combo(K.F7, true, true), scope = 'global', label = 'shortcuts.action.keepLap' },
  { id = 'dropLap', combo = combo(K.F9, true, true), scope = 'global', label = 'shortcuts.action.dropLap' },
  { id = 'undo', combo = combo(K.Z, true), scope = 'window', label = 'shortcuts.action.undo' },
  { id = 'redo', combo = combo(K.Z, true, false, true), scope = 'window', label = 'shortcuts.action.redo' },
  { id = 'prevTurn', combo = combo(K.Left, true), scope = 'window', label = 'shortcuts.action.prevTurn' },
  { id = 'nextTurn', combo = combo(K.Right, true), scope = 'window', label = 'shortcuts.action.nextTurn' },
  { id = 'fitView', combo = combo(K.D0, true), scope = 'window', label = 'shortcuts.action.fitView' },
  { id = 'save', combo = combo(K.Return, true), scope = 'window', label = 'shortcuts.action.save' },
  {
    id = 'switchMode',
    combo = combo(K.Tab, true),
    scope = 'window',
    label = 'shortcuts.action.switchMode',
    fixed = true,
  },
  { id = 'toolSelect', combo = combo(K.V), scope = 'editor', label = 'shortcuts.action.toolSelect', fixed = true },
  { id = 'toolDraw', combo = combo(K.D), scope = 'editor', label = 'shortcuts.action.toolDraw', fixed = true },
  { id = 'toolSmooth', combo = combo(K.S), scope = 'editor', label = 'shortcuts.action.toolSmooth', fixed = true },
  { id = 'toolBrake', combo = combo(K.B), scope = 'editor', label = 'shortcuts.action.toolBrake', fixed = true },
  { id = 'toolSpeed', combo = combo(K.T), scope = 'editor', label = 'shortcuts.action.toolSpeed', fixed = true },
  { id = 'toolWidth', combo = combo(K.M), scope = 'editor', label = 'shortcuts.action.toolWidth', fixed = true },
  { id = 'pitsSelect', combo = combo(K.V), scope = 'pits', label = 'shortcuts.action.toolSelect', fixed = true },
  { id = 'pitsGates', combo = combo(K.E), scope = 'pits', label = 'shortcuts.action.pitsGates', fixed = true },
  { id = 'pitsLimiter', combo = combo(K.L), scope = 'pits', label = 'shortcuts.action.pitsLimiter', fixed = true },
  { id = 'pitsBoxes', combo = combo(K.X), scope = 'pits', label = 'shortcuts.action.pitsBoxes', fixed = true },
}
M.BY_ID = {}
for _, d in ipairs(M.SHORTCUTS) do
  M.BY_ID[d.id] = d
end

-- Vérification en jeu exigée par portée (PDR §21, docs/verifications.md).
M.NEEDS = { global = 'T-16', editor = 'T-15', pits = 'T-15' }
local NEEDS_MSG = { ['T-15'] = 'shortcuts.state.needsT15', ['T-16'] = 'shortcuts.state.needsT16' }

-- Touches interdites (§15.6), avec la section de controls.ini qui les porte sur l'installation de référence.
-- Toujours appliquées : elles couvrent ce qui ne se lit pas de façon fiable (touches codées en dur dans les apps).
local FORBIDDEN_SPEC = {
  { 'Ctrl+Y', 'csp', '__EXT_TC2_UP' },
  { 'Ctrl+S', 'ac', 'SLOWMO' },
  { 'Ctrl+T', 'ac', 'TRACTION_CONTROL' },
  { 'Ctrl+A', 'ac', 'ABS' },
  { 'Ctrl+I', 'ac', 'IDEAL_LINE' },
  { 'Ctrl+L', 'ac', 'DRIVER_NAMES' },
  { 'Ctrl+H', 'ac', 'HIDE_APPS' },
  { 'Ctrl+M', 'ac', 'MOUSE_STEERING' },
  { 'Ctrl+C', 'ac', 'ACTIVATE_AI' },
  { 'Ctrl+G', 'ac', 'AUTO_SHIFTER' },
  { 'Ctrl+J', 'ac', 'SHOW_DAMAGE' },
  { 'Ctrl+Q', 'ac', 'HIDE_DAMAGE' },
  { 'Ctrl+N', 'ac', 'NEXT_LAP' },
  { 'Ctrl+P', 'ac', 'PREVIOUS_LAP' },
  { 'Ctrl+R', 'ac', 'START_REPLAY' },
  { 'Ctrl+D', 'ac', 'REV' },
  { 'Ctrl+F', 'ac', 'FFWD' },
  { 'Ctrl+E', 'csp', '__EXT_ENGINEMAP_UP' },
  { 'Ctrl+Alt+H', 'app', 'SuperHUD / WHK Ultime MFD' },
  { 'Ctrl+Alt+G', 'app', 'SuperHUD / WHK Ultime MFD' },
  { 'Ctrl+Alt+J', 'app', 'SpotterEngineer' },
  { 'Ctrl+Alt+K', 'app', 'SpotterEngineer' },
  { 'Ctrl+Alt+M', 'app', 'SpotterEngineer / WHK Ultime MFD' },
  { 'Ctrl+Alt+Shift+H', 'csp', '__EXT_HIDE_UI' },
  { 'Ctrl+Alt+NumPad7', 'csp', '__EXT_LIGHT_E' },
  { 'Ctrl+Alt+NumPad8', 'csp', '__EXT_LIGHT_F' },
  { 'Alt+F8', 'csp', '__EXT_SCREENSHOT_ALT' },
  { 'Alt+H', 'csp', '__EXT_TOGGLE_TASKBAR' },
  { 'Alt+L', 'csp', '__EXT_LOW_BEAM' },
  { 'Alt+R', 'csp', '__EXT_TELLTALE_RESET' },
  { 'Alt+Left', 'csp', '__EXT_TURNSIGNAL_LEFT' },
  { 'Alt+Right', 'csp', '__EXT_TURNSIGNAL_RIGHT' },
  { 'Alt+Up', 'csp', 'Alt+Up' }, -- « Alt+flèches » (§15.6) : pas de section relevée pour ↑
  { 'Alt+Down', 'csp', '__EXT_HAZARDS' },
  { 'Alt+Return', 'csp', '__EXT_TOGGLE_FULLSCREEN' },
  { 'F11', 'csp', '__EXT_VIRTUAL_MIRROR' },
  { 'Tab', 'ui', 'Tab' },
}
-- WHK Ultime MFD (maquette) : Ctrl+Alt+V D B E C R, chiffres 1–0 et F1–F5.
for _, k in ipairs({ 'V', 'D', 'B', 'E', 'C', 'R', 'D1', 'D2', 'D3', 'D4', 'D5', 'D6', 'D7', 'D8', 'D9', 'D0' }) do
  FORBIDDEN_SPEC[#FORBIDDEN_SPEC + 1] = { 'Ctrl+Alt+' .. k, 'app', 'WHK Ultime MFD' }
end
for i = 1, 5 do
  FORBIDDEN_SPEC[#FORBIDDEN_SPEC + 1] = { 'Ctrl+Alt+F' .. i, 'app', 'WHK Ultime MFD' }
  -- CSP : points de caméra libre (enregistrer / appliquer).
  FORBIDDEN_SPEC[#FORBIDDEN_SPEC + 1] = { 'Ctrl+Alt+Shift+D' .. i, 'csp', '__EXT_FREECAM_POINT_RECORD_' .. (i - 1) }
  FORBIDDEN_SPEC[#FORBIDDEN_SPEC + 1] = { 'Alt+Shift+D' .. i, 'csp', '__EXT_FREECAM_POINT_APPLY_' .. (i - 1) }
end

---@type shortcuts.Taken[]
M.FORBIDDEN = {}
local FORBIDDEN_BY_ID = {}
for _, f in ipairs(FORBIDDEN_SPEC) do
  local c = assert(M.parse(f[1]), f[1])
  local t = { combo = c, source = { kind = f[2], name = f[3], fixed = true } }
  M.FORBIDDEN[#M.FORBIDDEN + 1] = t
  FORBIDDEN_BY_ID[cid(c)] = FORBIDDEN_BY_ID[cid(c)] or t
end

---Message d'un conflit : { key, params }.
---@param source shortcuts.Source
---@param shadow boolean?    -- la même touche avec Ctrl seul (risque de double action si le jeu ignore Alt)
---@return {key:string, params:table}
local function conflictMsg(source, shadow)
  return { key = 'shortcuts.conflict.' .. (shadow and 'shadow' or source.kind), params = { name = source.name } }
end

---Vérifie une combinaison pour un raccourci (saisie de l'utilisateur). Refuse les touches interdites du §15.6.
---@param id string
---@param c shortcuts.Combo?
---@return boolean ok, {key:string, params:table}? err
function M.validate(id, c)
  local def = M.BY_ID[id]
  if not def then
    return false, { key = 'shortcuts.err.unknown', params = {} }
  end
  if def.fixed then
    return false, { key = 'shortcuts.err.fixed', params = {} }
  end
  if type(c) ~= 'table' or type(c.key) ~= 'number' or not NAME[c.key] or MODIFIER[c.key] then
    return false, { key = 'shortcuts.err.key', params = {} }
  end
  if def.scope == 'global' then
    -- Raccourcis globaux : toujours Ctrl+Alt (§15.6, V-16).
    if not (c.ctrl and c.alt) or not GLOBAL_KEYS[c.key] then
      return false, { key = 'shortcuts.err.global', params = {} }
    end
  elseif def.scope == 'window' then
    -- Fenêtre : Ctrl sans Alt, pour ne jamais rencontrer un raccourci global.
    if not c.ctrl or c.alt or not WINDOW_KEYS[c.key] then
      return false, { key = 'shortcuts.err.window', params = {} }
    end
  end
  local f = FORBIDDEN_BY_ID[cid(c)]
  if f then
    return false, conflictMsg(f.source)
  end
  return true
end

-- Catégorie d'une section de controls.ini.
local function sectionKind(name)
  name = name:sub(1, M.MAX_NAME)
  if name:find('/', 1, true) then
    return 'app', name:match('^([^/]*)')
  elseif name:sub(1, 5) == '__CM_' then
    return 'cm', name
  elseif name:sub(1, 6) == '__EXT_' then
    return 'csp', name
  end
  return 'ac', name
end

-- Code de touche de KEY= : « 0x41 » ou décimal ; -1 ou hors 1–254 = pas de touche.
local function keyCode(v)
  if not v then
    return nil
  end
  local n
  if v:match('^0[xX]%x%x?%x?$') then
    n = tonumber(v:sub(3), 16)
  elseif v:match('^%d%d?%d?$') then
    n = tonumber(v)
  end
  if n and n >= 1 and n <= 254 then
    return n
  end
  return nil
end

-- Modificateurs de KEY_MODIFICATOR (« 17,18,16 », ordre libre ; vide ou -1 = aucun, comme BUTTON_MODIFICATOR=-1).
-- nil si un code est inconnu.
local function modifiers(v)
  local m = { ctrl = false, alt = false, shift = false }
  if v:match('^%s*%-1%s*$') then
    return m
  end
  for part in v:gmatch('[^,]+') do
    local n = tonumber((part:match('^%s*(%d+)%s*$')))
    local name = n and MODIFIER[n]
    if not name then
      return nil
    end
    m[name] = true
  end
  return m
end

---@class shortcuts.ControlsInfo
---@field status 'ok'|'missing'|'tooBig'|'unreadable'
---@field sections integer   -- sections examinées
---@field truncated boolean  -- plus de MAX_SECTIONS sections : le reste est ignoré
---@field ignored integer    -- liaisons illisibles ignorées
---@field modifierBound string[] -- sections liées à une touche Ctrl / Alt / Maj seule (ex. GEARDN = Ctrl gauche).
---                              -- Effet en jeu non confirmé (à observer pendant T-16) : signalées par le message
---                              -- shortcuts.controls.modifierBound, jamais un conflit

---Lit controls.ini et renvoie les combinaisons clavier prises. Ne lève jamais d'erreur.
---Règles (structure constatée sur l'installation de référence) :
---  * KEY_MODIFICATOR présent : modificateurs exacts (vide = aucun) ;
---  * absent, section native d'AC avec BUTTON_MODIFICATOR : Ctrl+touche (ABS, SLOWMO, HIDE_APPS… = liste §15.6) ;
---  * absent, section native d'AC sans BUTTON_MODIFICATOR (conduite : GLANCEBACK, ACTION_HORN…) : touche seule ;
---  * absent ailleurs (`__CM_*`, `__EXT_*`, autres apps) : sens non confirmé, la touche seule et Ctrl+touche sont
---    toutes deux comptées prises ;
---  Ces deux règles sur les sections natives sont déduites de la structure (elles redonnent exactement la liste
---  « Ctrl+lettre : Assetto Corsa » du §15.6), pas d'une documentation.
---  * section « espace/nom » : bouton `ac.ControlButton` d'une autre app (selfNamespace : la nôtre, ignorée) ;
---  * ENABLED=0 : liaison désactivée, ignorée.
---@param path string
---@param selfNamespace string?
---@return shortcuts.Taken[], shortcuts.ControlsInfo
function M.readControls(path, selfNamespace)
  local taken = {}
  local info = { status = 'ok', sections = 0, truncated = false, ignored = 0, modifierBound = {} }
  local okSize, size = pcall(platform.fileSize, path)
  if okSize and type(size) == 'number' and size > M.MAX_CONTROLS_BYTES then
    info.status = 'tooBig'
    return taken, info
  end
  local okRead, text = pcall(platform.readFile, path)
  if not okRead or type(text) ~= 'string' then
    local okEx, exists = pcall(platform.exists, path)
    info.status = (okEx and exists) and 'unreadable' or 'missing'
    return taken, info
  end
  if #text > M.MAX_CONTROLS_BYTES then
    info.status = 'tooBig'
    return taken, info
  end
  local okParse, doc = pcall(ini.parse, text)
  if not okParse then
    info.status = 'unreadable'
    return taken, info
  end
  local function add(c, source)
    taken[#taken + 1] = { combo = c, source = source }
  end
  for _, sec in ipairs(ini.sections(doc)) do
    if sec.first > 0 then
      if info.sections >= M.MAX_SECTIONS then
        info.truncated = true
        break
      end
      info.sections = info.sections + 1
      local kv = {}
      for _, e in ipairs(ini.entries(doc, sec)) do
        kv[e.key:upper()] = e.value
      end
      local rawKey = kv.KEY
      local code = keyCode(rawKey)
      local kind, name = sectionKind(sec.name)
      if kv.ENABLED == '0' or (kind == 'app' and name == selfNamespace) then
        code = nil
      elseif rawKey and not code and rawKey ~= '-1' and rawKey ~= '' then
        info.ignored = info.ignored + 1
      end
      if code and MODIFIER[code] then
        -- Gardés pour l'affichage : nombre et longueur bornés (J9 m7), le reste seulement compté.
        if #info.modifierBound < M.MAX_MODIFIER_BOUND then
          info.modifierBound[#info.modifierBound + 1] = sec.name:sub(1, M.MAX_NAME)
        else
          info.modifierBoundMore = (info.modifierBoundMore or 0) + 1
        end
      elseif code then
        local source = { kind = kind, name = name }
        local mods = kv.KEY_MODIFICATOR
        if mods then
          local m = modifiers(mods)
          if m then
            add(combo(code, m.ctrl, m.alt, m.shift), source)
          else
            info.ignored = info.ignored + 1
          end
        elseif kind == 'ac' and kv.BUTTON_MODIFICATOR then
          add(combo(code, true), source)
        elseif kind == 'ac' then
          add(combo(code), source)
        else
          add(combo(code), source)
          add(combo(code, true), source)
        end
      end
    end
  end
  return taken, info
end

---Liste les autres apps Lua installées (noms de dossiers, bornés). Aucun manifeste ne déclare de raccourcis :
---la liste sert à l'affichage (« comparé à … ») ; les raccourcis lisibles viennent de controls.ini
---(ac.ControlButton) et le reste de la liste interdite.
---@param appsDir string
---@param selfDir string?    -- nom du dossier de cette app (exclu)
---@return string[] names, string? err
function M.readApps(appsDir, selfDir)
  local ok, names, err = pcall(platform.listDir, appsDir)
  if not ok then
    return {}, tostring(names)
  elseif type(names) ~= 'table' then
    return {}, err or 'listDir'
  end
  local out = {}
  for _, name in ipairs(names) do
    if #out >= M.MAX_APPS then
      break
    end
    local own = selfDir and type(name) == 'string' and name:lower() == selfDir:lower()
    if type(name) == 'string' and #name <= 128 and name:match('^[%w_%-%. ]+$') and not own then
      local okM, has = pcall(platform.exists, paths.join(paths.join(appsDir, name), 'manifest.ini'))
      if okM and has then
        out[#out + 1] = name
      end
    end
  end
  table.sort(out)
  return out
end

---Toutes les combinaisons prises : liste interdite (§15.6) puis controls.ini.
---@param controlsPath string?
---@param selfNamespace string?
---@return shortcuts.Taken[], shortcuts.ControlsInfo
function M.collectTaken(controlsPath, selfNamespace)
  local taken = {}
  for _, f in ipairs(M.FORBIDDEN) do
    taken[#taken + 1] = f
  end
  local fromIni, info
  if controlsPath then
    fromIni, info = M.readControls(controlsPath, selfNamespace)
  else
    fromIni, info = {}, { status = 'missing', sections = 0, truncated = false, ignored = 0, modifierBound = {} }
  end
  for _, t in ipairs(fromIni) do
    taken[#taken + 1] = t
  end
  return taken, info
end

---Choix de l'utilisateur, depuis le réglage `shortcuts` : « id:Ctrl+Alt+F8,id2:none ». Les entrées inconnues,
---fixes ou refusées par validate sont ignorées (la combinaison par défaut s'applique).
---@param text string?
---@return table<string, shortcuts.Combo|false> user, integer rejected
function M.decodeUser(text)
  local user, rejected = {}, 0
  if type(text) ~= 'string' or #text > M.MAX_USER_TEXT then
    return user, (type(text) == 'string') and 1 or 0
  end
  for entry in text:gmatch('[^,]+') do
    local id, value = entry:match('^([%w_]+):([%w+]+)$')
    local def = id and M.BY_ID[id]
    if not def or def.fixed or user[id] ~= nil then
      rejected = rejected + 1
    elseif value == 'none' then
      user[id] = false
    else
      local c = M.parse(value)
      if c and M.validate(id, c) then
        user[id] = c
      else
        rejected = rejected + 1
      end
    end
  end
  return user, rejected
end

---Sérialise les choix de l'utilisateur (seuls ceux qui diffèrent du défaut), dans l'ordre de la table.
---@param user table<string, shortcuts.Combo|false>
---@return string
function M.encodeUser(user)
  local parts = {}
  for _, d in ipairs(M.SHORTCUTS) do
    local v = user[d.id]
    if v == false then
      parts[#parts + 1] = d.id .. ':none'
    elseif type(v) == 'table' and cid(v) ~= cid(d.combo) and M.validate(d.id, v) then
      parts[#parts + 1] = d.id .. ':' .. M.format(v)
    end
  end
  return table.concat(parts, ',')
end

-- Deux portées peuvent-elles être actives en même temps ? (éditeur et stands sont deux modes exclusifs)
local function overlap(a, b)
  if a == b or a == 'global' or b == 'global' then
    return true
  end
  local inner = { window = true, editor = true, pits = true }
  return inner[a] and inner[b] and not ((a == 'editor' and b == 'pits') or (a == 'pits' and b == 'editor'))
end

---@class shortcuts.Entry
---@field id string
---@field scope string
---@field label string
---@field fixed boolean
---@field default shortcuts.Combo
---@field combo shortcuts.Combo?     -- combinaison effective (nil : aucune)
---@field custom boolean             -- choisie par l'utilisateur
---@field state 'active'|'conflict'|'disabled'|'unbound'
---@field source shortcuts.Source?   -- état 'conflict'
---@field needs string?              -- état 'disabled' : T-15 ou T-16
---@field msg {key:string, params:table}

---@class shortcuts.State
---@field entries shortcuts.Entry[]
---@field byId table<string, shortcuts.Entry>
---@field active shortcuts.Entry[]

---Résout chaque raccourci : combinaison effective et état. Ordre de priorité : aucune touche > conflit (signalé
---même si la vérification en jeu manque) > désactivé faute de T-15 / T-16 > actif.
---Portées éditeur / stands : clavier capturé (V-15), les liaisons d'AC, CM et CSP ne reçoivent pas les touches ;
---seules la liste interdite et les autres apps comptent.
---Portée globale : la même touche avec Ctrl seul ne doit être prise par personne (double action si le jeu ignore
---Alt, §15.6).
---@param defaults shortcuts.Def[]?                         -- nil : M.SHORTCUTS
---@param user table<string, shortcuts.Combo|false>?
---@param taken shortcuts.Taken[]?
---@param passed table<string, boolean>?                     -- vérifications en jeu validées : ['T-15'] = true…
---@return shortcuts.State
function M.resolve(defaults, user, taken, passed)
  defaults, user, taken, passed = defaults or M.SHORTCUTS, user or {}, taken or {}, passed or {}
  local index = {}
  for _, t in ipairs(taken) do
    local k = cid(t.combo)
    index[k] = index[k] or {}
    local l = index[k]
    l[#l + 1] = t.source
  end
  local function takenBy(c, scope)
    for _, s in ipairs(index[cid(c)] or {}) do
      if not ((scope == 'editor' or scope == 'pits') and (s.kind == 'ac' or s.kind == 'cm' or s.kind == 'csp')) then
        return s
      end
    end
    return nil
  end

  local state = { entries = {}, byId = {}, active = {} }
  for _, d in ipairs(defaults) do
    local e = { id = d.id, scope = d.scope, label = d.label, fixed = d.fixed == true, default = d.combo }
    local u = user[d.id]
    if u == false and not e.fixed then
      e.combo, e.custom = nil, true
    elseif type(u) == 'table' and not e.fixed and M.validate(d.id, u) then
      e.combo, e.custom = u, true
    else
      e.combo, e.custom = d.combo, false
    end
    state.entries[#state.entries + 1] = e
    state.byId[d.id] = e
  end

  for i, e in ipairs(state.entries) do
    if not e.combo then
      e.state, e.msg = 'unbound', { key = 'shortcuts.state.unbound', params = {} }
    else
      local s = takenBy(e.combo, e.scope)
      local shadow = false
      if not s and e.scope == 'global' and e.combo.alt then
        s = takenBy(combo(e.combo.key, e.combo.ctrl, false, e.combo.shift), e.scope)
        shadow = s ~= nil
      end
      if not s then
        for j, o in ipairs(state.entries) do
          if j ~= i and o.combo and cid(o.combo) == cid(e.combo) and overlap(e.scope, o.scope) then
            s = { kind = 'self', name = o.id }
            break
          end
        end
      end
      local needs = M.NEEDS[e.scope]
      if s then
        e.state, e.source, e.msg = 'conflict', s, conflictMsg(s, shadow)
      elseif needs and not passed[needs] then
        e.state, e.needs = 'disabled', needs
        e.msg = { key = NEEDS_MSG[needs], params = {} }
      else
        e.state, e.msg = 'active', { key = 'shortcuts.state.active', params = {} }
        state.active[#state.active + 1] = e
      end
    end
  end
  return state
end

-- Appel protégé d'une fonction du clavier injectée : seul `true` compte.
local function call(f, key)
  local ok, v = pcall(f, key)
  return ok and v == true
end

-- Toutes les commandes globales exigent Ctrl+Alt. En roulant sans modificateur,
-- une seule lecture du clavier suffit et il n'y a pas de liste à construire.
function M.globalHeld(keyboard)
  return call(keyboard.down, K.Control) and call(keyboard.down, K.Menu)
end

---Raccourcis déclenchés cette frame. keyboard = { down(key), pressed(key) } fourni par l'interface
---(ac.isKeyDown / ac.isKeyPressed pour la portée globale, ui.keyboardButtonDown / ui.keyboardButtonPressed pour la
---fenêtre). Les modificateurs doivent correspondre exactement : Ctrl+F7 ne déclenche pas Ctrl+Alt+F7, et
---Ctrl+Alt+Z ne déclenche pas Ctrl+Z.
---@param state shortcuts.State
---@param keyboard {down:fun(key:integer):boolean, pressed:fun(key:integer):boolean}
---@param scopes table<string, boolean>?   -- portées à examiner (nil : toutes)
---@return string[] ids
function M.pressed(state, keyboard, scopes)
  local out = {}
  if type(state) ~= 'table' or type(keyboard) ~= 'table' then
    return out
  end
  local down, press = keyboard.down, keyboard.pressed
  if type(down) ~= 'function' or type(press) ~= 'function' then
    return out
  end
  local ctrl, alt, shift = call(down, K.Control), call(down, K.Menu), call(down, K.Shift)
  for _, e in ipairs(state.active or {}) do
    local c = e.combo
    if
      (not scopes or scopes[e.scope])
      and c.ctrl == ctrl
      and c.alt == alt
      and c.shift == shift
      and call(press, c.key)
    then
      out[#out + 1] = e.id
    end
  end
  return out
end

-- Noms affichés des touches qui ne sont pas une lettre, un chiffre ou F1–F12.
local KEY_LABEL = {
  [K.Left] = 'shortcuts.key.left',
  [K.Right] = 'shortcuts.key.right',
  [K.Up] = 'shortcuts.key.up',
  [K.Down] = 'shortcuts.key.down',
  [K.Return] = 'shortcuts.key.return',
  [K.Tab] = 'shortcuts.key.tab',
  [K.Space] = 'shortcuts.key.space',
  [K.Home] = 'shortcuts.key.home',
  [K.End] = 'shortcuts.key.end',
  [K.Prior] = 'shortcuts.key.pageUp',
  [K.Next] = 'shortcuts.key.pageDown',
  [K.Insert] = 'shortcuts.key.insert',
  [K.Delete] = 'shortcuts.key.delete',
}

---Texte affiché d'une combinaison (« Ctrl+Maj+Z », « Ctrl+← »), traduit par t (i18n.t).
---@param c shortcuts.Combo?
---@param t fun(key:string, params:table?):string
---@return string
function M.label(c, t)
  if not c then
    return t('shortcuts.none')
  end
  local parts = {}
  if c.ctrl then
    parts[#parts + 1] = t('shortcuts.mod.ctrl')
  end
  if c.alt then
    parts[#parts + 1] = t('shortcuts.mod.alt')
  end
  if c.shift then
    parts[#parts + 1] = t('shortcuts.mod.shift')
  end
  local name = NAME[c.key] or tostring(c.key)
  local key
  if KEY_LABEL[c.key] then
    key = t(KEY_LABEL[c.key])
  elseif c.key >= K.NumPad0 and c.key <= K.NumPad9 then
    key = t('shortcuts.key.numpad', { n = tostring(c.key - K.NumPad0) })
  elseif c.key >= K.D0 and c.key <= K.D9 then
    key = tostring(c.key - K.D0)
  else
    key = name
  end
  parts[#parts + 1] = key
  return table.concat(parts, '+')
end

return M
