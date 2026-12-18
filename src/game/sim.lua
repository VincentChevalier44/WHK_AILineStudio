-- Accès à la simulation en jeu (CSP) pour l'écran En piste et le test en piste : état des voitures, ligne IA
-- chargée par voiture, relance de session, ligne en 3D. Chaque appel est protégé : une API absente ou en erreur
-- rend nil / false, jamais une exception. Hors jeu (tests), ce module n'est pas chargé.
local spline = require('src/core/spline_io')
local theme = require('src/ui/theme')

local M = {}
local F = spline.F
local KMH = 3.6

-- Appel protégé. Pas de contrôle de type : dans CSP, ac.getCar est une table appelable (__call, avec
-- ac.getCar.ordered…) ; l'ancien contrôle type(f) == 'function' la refusait et l'app voyait 0 voiture, 0 IA
-- (essai en jeu du 18/12/2026). pcall couvre aussi un objet non appelable.
local function try(f, ...)
  if f == nil then
    return nil
  end
  local ok, a = pcall(f, ...)
  if ok then
    return a
  end
  return nil
end

local function field(obj, k)
  local ok, v = pcall(function()
    return obj[k]
  end)
  return ok and v or nil
end

---État de la simulation (nil hors jeu).
---@return table?
function M.sim()
  return try(ac.getSim)
end

---Nombre de voitures de la session.
---@return integer
function M.carsCount()
  local s = M.sim()
  return s and field(s, 'carsCount') or 0
end

---Image de l'état d'une voiture pour lap_record (nil si la voiture n'existe pas).
---@param i integer   -- index 0…
---@param dt number
---@return lap_record.Frame?
function M.frame(i, dt)
  local car = try(ac.getCar, i)
  if not car then
    return nil
  end
  local p = field(car, 'position')
  if not p then
    return nil
  end
  local lock = field(car, 'steerLock')
  local steer = field(car, 'steer') or 0
  return {
    x = p.x,
    y = p.y,
    z = p.z,
    speed = (field(car, 'speedKmh') or 0) / KMH,
    gas = field(car, 'gas') or 0,
    brake = field(car, 'brake') or 0,
    -- Volant normalisé (−1…1) ; sans butée connue, pas de contrôle d'à-coup (volant figé à 0).
    steer = (type(lock) == 'number' and lock > 0) and steer / lock or 0,
    lap = field(car, 'lapCount') or 0,
    outside = field(car, 'wheelsOutside') or 0,
    cuts = field(car, 'lapCutsCount') or 0,
    valid = field(car, 'isLapValid') ~= false,
    dt = dt,
  }
end

---Mesures d'une voiture pour le test en piste.
---@param i integer
---@return table?
function M.carStats(i)
  local car = try(ac.getCar, i)
  if not car then
    return nil
  end
  return {
    ai = field(car, 'isAIControlled') == true,
    lap = field(car, 'lapCount') or 0,
    outside = field(car, 'wheelsOutside') or 0,
    collidedWith = field(car, 'collidedWith') or -1,
    cuts = field(car, 'lapCutsCount') or 0,
    position = field(car, 'racePosition') or 0,
    lapMs = field(car, 'lapTimeMs') or 0,
    speed = (field(car, 'speedKmh') or 0) / KMH,
    inPit = field(car, 'isInPit') == true,
    inPitlane = field(car, 'isInPitlane') == true,
    spline = field(car, 'splinePosition') or 0,
  }
end

---Charge une ligne IA (et ses consignes) pour une voiture ; nil remet la ligne du circuit (V-10, T-10).
---@param i integer
---@param path string?
---@param hintsPath string?
---@return boolean
function M.setAISpline(i, path, hintsPath)
  if not (physics and physics.setAISpline) then
    return false
  end
  return try(physics.setAISpline, i, path, hintsPath) == true or false
end

---Relance la session (hors ligne uniquement, V-11, T-11).
---@return boolean
function M.restartSession()
  if not ac.tryToRestartSession then
    return false
  end
  return try(ac.tryToRestartSession) ~= false
end

---Limite de vitesse des stands (V-08).
---@return number?
function M.pitsSpeedLimit()
  local s = M.sim()
  local v = s and field(s, 'pitsSpeedLimit')
  return type(v) == 'number' and v > 0 and v or nil
end

local KEY_SHIFT, KEY_CTRL, KEY_ALT = 16, 17, 18 -- ui.KeyIndex.Shift, Control, Menu (Alt)

---Ctrl+Alt+touche (sans Maj) appuyée cette frame, fenêtre ouverte ou non : sert à l'Auto-test T-16 pour montrer
---que l'app voit la combinaison (les raccourcis eux-mêmes passent par src/core/shortcuts.lua).
---@param key integer   -- ui.KeyIndex
---@return boolean
function M.ctrlAltPressed(key)
  if not (ac.isKeyDown and ac.isKeyPressed) then
    return false
  end
  return try(ac.isKeyDown, KEY_CTRL) == true
    and try(ac.isKeyDown, KEY_ALT) == true
    and try(ac.isKeyDown, KEY_SHIFT) ~= true
    and try(ac.isKeyPressed, key) == true
end

---Nombre d'IA dans la session (grille réglée dans le jeu ou Content Manager, §13).
---@return integer
function M.aiCount()
  local n = 0
  for i = 0, M.carsCount() - 1 do
    local s = M.carStats(i)
    if s and s.ai then
      n = n + 1
    end
  end
  return n
end

-- Ruban 3D : un quadrilatère par segment de la ligne, posé un peu au-dessus de la route.
local LIFT_M = 0.05 -- m au-dessus de la ligne (évite le scintillement avec la route)
local v1, v2, v3, v4 = nil, nil, nil, nil
local col = nil

---Dessine la ligne devant la voiture (fonction de rendu transparent).
---@param line geometry.Line
---@param opts {s0:number, ahead:number, width:number, opacity:number, mode:string, ghost:geometry.Line?}
function M.drawLine(line, opts)
  if not line or line.n < 2 or not render or not render.quad then
    return
  end
  v1 = v1 or vec3()
  v2 = v2 or vec3()
  v3 = v3 or vec3()
  v4 = v4 or vec3()
  col = col or rgbm(1, 1, 1, 1)
  pcall(render.setBlendMode, render.BlendMode.AlphaBlend)
  pcall(render.setDepthMode, render.DepthMode.ReadOnlyLessEqual)
  pcall(render.setCullMode, render.CullMode.None)
  local idx = line:indicesBetween(line:wrapS(opts.s0), line:wrapS(opts.s0 + opts.ahead))
  local half = opts.width / 2
  local e = line.doc.extra
  for k = 1, #idx - 1 do
    local a, b = idx[k], idx[k + 1]
    local ax, ay, az = line:pos(a)
    local bx, by, bz = line:pos(b)
    local nax, naz = line:leftNormal(a)
    local nbx, nbz = line:leftNormal(b)
    v1:set(ax + nax * half, ay + LIFT_M, az + naz * half)
    v2:set(bx + nbx * half, by + LIFT_M, bz + nbz * half)
    v3:set(bx - nbx * half, by + LIFT_M, bz - nbz * half)
    v4:set(ax - nax * half, ay + LIFT_M, az - naz * half)
    local c
    if opts.mode == 'gold' then
      c = theme.c.accent
    elseif opts.mode == 'white' then
      c = theme.c.text
    else
      c = theme.speedColor(e[a].v[F.speed] * KMH)
    end
    local braking = e[a].v[F.brake] > 0.05
    if braking and opts.mode ~= 'speed' then
      c = theme.c.brake
    end
    col.r, col.g, col.b, col.mult = c.r, c.g, c.b, opts.opacity
    render.quad(v1, v2, v3, v4, col)
  end
end

return M
