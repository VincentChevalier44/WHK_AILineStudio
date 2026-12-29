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

local function readField(obj, k)
  return obj[k]
end

-- Le même accesseur est réutilisé pour tous les champs et toutes les voitures.
local function field(obj, k)
  return try(readField, obj, k)
end

---État de la simulation (nil hors jeu).
---@return table?
function M.sim()
  return try(ac.getSim)
end

-- Mesure du jeu fournie par CSP. Une valeur indisponible reste inconnue.
function M.fps()
  local s = M.sim()
  local fps = s and field(s, 'fps')
  if type(fps)=='number' and fps>0 and fps<math.huge then return fps end
end

-- Les modes gérés par un autre script peuvent simuler une course en ligne.
-- Ne jamais y envoyer de commande de course, même si le serveur est local.
function M.offline(state)
  return state~=nil and field(state,'isOnlineRace')==false and field(state,'isAltOnlineRace')~=true
end

function M.live(state)
  return M.offline(state) and field(state,'isReplayActive')==false
    and field(state,'isShowroomMode')~=true and field(state,'isPreviewsGenerationMode')~=true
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
  if not car or field(car,'physicsAvailable')==false then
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
    lastLapValid = field(car,'isLastLapValid'),
    dt = dt,
  }
end

-- CSP signale également l'autopilote local comme une IA.
local function competitor(i,car)
  return i>0 and car and field(car,'isAIControlled')==true
    and field(car,'isUserControlled')~=true and field(car,'isActive')~=false
    and field(car,'isConnected')~=false and field(car,'physicsAvailable')~=false
end

local function driverName(i)
  local name=try(ac.getDriverName,i)
  if type(name)=='string' and name~='' then return name end
end

---Lecture légère pour le ruban, sans construire la télémétrie de course.
---@return number?
function M.progress()
  local car = try(ac.getCar, 0)
  local f = car and field(car, 'splinePosition')
  if type(f) == 'number' and f >= 0 and f <= 1 then return f end
end

---Mesures d'une voiture pour le test en piste.
---@param i integer
---@param out table? -- stockage réutilisable quand plusieurs IA sont suivies
---@return table?
function M.carStats(i, out)
  local car = try(ac.getCar, i)
  if not car then
    return nil
  end
  out = out or {}
  out.ai = competitor(i,car) == true
  out.driver = out.ai and driverName(i) or nil
  out.lap = field(car, 'lapCount') or 0
  out.outside = field(car, 'wheelsOutside') or 0
  out.collidedWith = field(car, 'collidedWith') or -1
  out.cuts = field(car, 'lapCutsCount') or 0
  out.position = field(car, 'racePosition') or 0
  out.lapMs = field(car, 'lapTimeMs') or 0
  out.previousLapMs = field(car,'previousLapTimeMs')
  out.lastLapValid = field(car,'isLastLapValid')
  out.lastCuts = field(car,'lastLapCutsCount')
  out.speed = (field(car, 'speedKmh') or 0) / KMH
  out.inPit = field(car, 'isInPit') == true
  out.inPitlane = field(car, 'isInPitlane') == true
  out.spline = field(car, 'splinePosition') or 0
  return out
end

---Identité de l'IA sélectionnée pour un essai.
---@param i integer
---@return string?
function M.driver(i)
  if i<1 then return nil end
  local car=try(ac.getCar,i)
  if not competitor(i,car) then return nil end
  return driverName(i)
end

local currentAPI
local function supportsReset()
  if currentAPI==nil then
    local version=tostring(try(ac.getPatchVersion) or '')
    local major,minor=version:match('^[vV]?(%d+)%.(%d+)%.%d+')
    currentAPI=major~=nil and (tonumber(major)>0 or tonumber(minor)>=3)
  end
  return currentAPI
end

function M.splineSupport(withHints,hasOriginal)
  if not (physics and physics.setAISpline) then return 'studio.splineUnavailable' end
  local sim=try(ac.getSim)
  if not M.live(sim) or field(sim,'customAISplinesAllowed')~=true then return 'studio.splineUnavailable' end
  if not supportsReset() then
    if withHints then return 'studio.hintsVersion' end
    if hasOriginal==false then return 'studio.originalRequired' end
  end
end

---Le SDK 0.2.11 demande le chemin complet, même pour rétablir la ligne d'origine.
local function originalLine(dir)
  if not dir then return nil end
  local paths=require('src/core/paths')
  local path=paths.join(dir,'ai','fast_lane.ai')
  if path and paths.checkInside(dir,path) and require('src/core/platform').exists(path) then return path end
end

---Charge une copie sur une IA confirmée. Aucune valeur nil envoyée au SDK 0.2.11.
function M.setAISpline(i,path,hintsPath,layoutDir)
  if M.splineSupport(hintsPath~=nil) or not M.driver(i) then return false end
  if not supportsReset() then
    local original=originalLine(layoutDir)
    if not original then return false end
    path=path or original
  end
  if not hintsPath then return try(physics.setAISpline,i,path)==true end
  return try(physics.setAISpline,i,path,hintsPath)==true
end

---Mémoire partagée de la partie (ac.store / ac.load), lue par les autres apps (src/core/lines_key.lua).
---@return boolean
function M.storeText(key,value)
  if not ac.store then return false end
  local ok,result=pcall(ac.store,key,value)
  return ok and result~=false
end

---@return string?
function M.loadText(key)
  local v=try(ac.load,key)
  return type(v)=='string' and v or nil
end

---Canal partagé entre apps (ac.onSharedEvent) : renvoie de quoi se désabonner, ou false.
function M.listenShared(channel,fn)
  if not ac.onSharedEvent then return false end
  local ok,d=pcall(ac.onSharedEvent,channel,fn)
  return ok and d or false
end

function M.disposeShared(d)
  if type(d)=='function' then pcall(d) end
end

---@return boolean
function M.broadcastShared(channel,text)
  if not ac.broadcastSharedEvent then return false end
  local ok,result=pcall(ac.broadcastSharedEvent,channel,text)
  return ok and result~=false
end

---Partie en pause.
---@return boolean
function M.paused()
  local s=try(ac.getSim)
  return s~=nil and field(s,'isPaused')==true
end

---Identifiants du circuit en jeu, tels qu'AdvancedIA les lit (ac.getTrackID, ac.getTrackLayout).
---@return {track:string?, layout:string}
function M.trackIds()
  local layout=try(ac.getTrackLayout)
  return {track=try(ac.getTrackID),layout=type(layout)=='string' and layout or ''}
end

---Relance la session (hors ligne uniquement, V-11, T-11).
---@return boolean
function M.restartSession()
  local state = M.sim()
  if not ac.tryToRestartSession or not M.live(state) then
    return false
  end
  local ok,result=pcall(ac.tryToRestartSession)
  return ok and result~=false
end

---Limite de vitesse des stands (V-08).
---@return number? kmh, boolean? forced
function M.pitsSpeedLimit()
  local s = M.sim()
  if not s then return nil end
  local forced = field(s, 'isPitsSpeedLimiterForced')
  if type(forced)~='boolean' then forced=nil end
  local v = field(s, 'pitsSpeedLimit')
  if type(v) ~= 'number' or not (v>0 and v<math.huge) then v=field(s, 'speedLimitKmh') end
  return type(v) == 'number' and v > 0 and v < math.huge and v or nil, forced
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
  for i = 1, M.carsCount() - 1 do
    if competitor(i,try(ac.getCar,i)) then
      n = n + 1
    end
  end
  return n
end

-- Ruban 3D : un quadrilatère par segment de la ligne, posé un peu au-dessus de la route.
local LIFT_M = 0.05 -- m au-dessus de la ligne (évite le scintillement avec la route)
local v1, v2, v3, v4 = nil, nil, nil, nil
local col = nil

local function border(e,opacity,half,a,b,ax,ay,az,bx,by,bz,nax,naz,nbx,nbz,side,sign)
  local l,r=e[a].v[side],e[b].v[side]
  if not (l>0 and r>0 and l<=40 and r<=40) then return end
  l,r=l*sign,r*sign
  local h=math.min(0.10,half)
  v1:set(ax+nax*(l+h),ay+LIFT_M,az+naz*(l+h))
  v2:set(bx+nbx*(r+h),by+LIFT_M,bz+nbz*(r+h))
  v3:set(bx+nbx*(r-h),by+LIFT_M,bz+nbz*(r-h))
  v4:set(ax+nax*(l-h),ay+LIFT_M,az+naz*(l-h))
  col.r,col.g,col.b,col.mult=sign==1 and 0.1 or 1,0.8,sign==1 and 1 or 0.15,opacity
  render.quad(v1,v2,v3,v4,col)
end

---Dessine la ligne devant la voiture (fonction de rendu transparent).
---@param line geometry.Line
---@param opts {s0:number, ahead:number, width:number, opacity:number, mode:string,
---  center:boolean?, left:boolean?, right:boolean?}
function M.drawLine(line, opts)
  if not line or line.n < 2 or not render or not render.quad then
    return
  end
  local first, count = line:segmentsAhead(opts.s0, opts.ahead)
  if count == 0 then return end
  v1 = v1 or vec3()
  v2 = v2 or vec3()
  v3 = v3 or vec3()
  v4 = v4 or vec3()
  col = col or rgbm(1, 1, 1, 1)
  if render.BlendMode then pcall(render.setBlendMode, render.BlendMode.AlphaBlend) end
  if render.DepthMode then pcall(render.setDepthMode, render.DepthMode.ReadOnlyLessEqual) end
  if render.CullMode then pcall(render.setCullMode, render.CullMode.None) end
  local half = opts.width / 2
  local e = line.doc.extra
  local a = first
  local ax, ay, az = line:pos(a)
  local nax, naz = line:leftNormal(a)
  local opacity, mode = opts.opacity, opts.mode
  for _ = 1, count do
    local b = (a + 1) % line.n
    local bx, by, bz = line:pos(b)
    local nbx, nbz = line:leftNormal(b)
    if opts.left then border(e,opacity,half,a,b,ax,ay,az,bx,by,bz,nax,naz,nbx,nbz,F.sideLeft,1) end
    if opts.right then border(e,opacity,half,a,b,ax,ay,az,bx,by,bz,nax,naz,nbx,nbz,F.sideRight,-1) end
    if opts.center~=false then
      v1:set(ax + nax * half, ay + LIFT_M, az + naz * half)
      v2:set(bx + nbx * half, by + LIFT_M, bz + nbz * half)
      v3:set(bx - nbx * half, by + LIFT_M, bz - nbz * half)
      v4:set(ax - nax * half, ay + LIFT_M, az - naz * half)
      local c
      if mode == 'speed' then
        c = theme.speedColor(e[a].v[F.speed] * KMH, col)
      elseif e[a].v[F.brake] > 0.05 then
        c = theme.c.brake
      elseif mode == 'gold' then
        c = theme.c.accent
      else
        c = theme.c.text
      end
      col.r, col.g, col.b, col.mult = c.r, c.g, c.b, opacity
      render.quad(v1, v2, v3, v4, col)
    end
    a, ax, ay, az, nax, naz = b, bx, by, bz, nbx, nbz
  end
end

local function sideDistance(a,b)
  return math.sqrt((a.x-b.x)^2+(a.z-b.z)^2)
end

function M.generateLine(open)
  if not ac or not ac.trackCoordinateToWorld or not vec3 then return nil, 'maj.genUnavailable' end
  local ok, sim = pcall(ac.getSim)
  local length = ok and sim and sim.trackLengthM
  return require('src/core/line_generate').fromSampler(length, function(f)
    if open and f==1 then f=1-1e-7 end -- éviter un retour à zéro sur les versions qui bouclent
    local p = ac.trackCoordinateToWorld(vec3(0, 0, f))
    local l = ac.trackCoordinateToWorld(vec3(-1, 0, f))
    local r = ac.trackCoordinateToWorld(vec3(1, 0, f))
    return p.x, p.y, p.z, sideDistance(p,l), sideDistance(p,r)
  end,open)
end
return M
