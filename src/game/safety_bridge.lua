-- AdvancedIA v2. ac.connect exige le schéma complet, y compris les champs
-- qui ne sont pas consommés. Aucune écriture dans les deux structures.
local session = require('src/core/session')
local log = require('src/core/log')
local M = {}
local port,lastBeat,lastSerial,aliveAt,lastRead,sample,lastLogged
local seenSession
local inactive={state='track'}
local clock = os.preciseClock or os.clock
local MAX_CARS = 61
local function struct(key, schema)
  local S = ac.StructItem
  local factory = {int=S.int32, uint=S.uint32, bool=S.boolean, float=S.float, double=S.double}
  local fields = {}
  if key then fields.key=S.key(key) end
  for name, kind, size in schema:gmatch('(%w+):(%a+)(%d*)') do
    if kind=='string' then fields[name]=S.string(tonumber(size))
    else fields[name]=factory[kind]() end
  end
  return fields
end

local function connect()
  local hello = ac.connect(struct('ACAdvancedIA.Bridge.Hello', [[
  bridgeVersion:int release:string24 heartbeat:uint closed:bool
  ]]))
  local data = struct('ACAdvancedIA.Bridge.Data.v2', [[
  serial:uint enabled:bool ready:bool panic:bool online:bool
  replay:bool paused:bool guard:string16 profile:string4 language:string4
  session:int sessionType:int clock:double player:int carCount:int
  flagOwned:bool lightsValue:int lightsReason:string16 nativeFlag:int panelDecided:string16
  panelKind:string16 panelSerial:uint panelTitle:string64 panelShort:string128 panelDouble:bool
  panelBlueGap:float panelNoPass:bool panelLit:int panelInfractions:int panelInfractionMax:int
  warnLeft:float neutral:bool neutralMode:string8 neutralFor:float escalated:bool
  relaunch:bool ending:bool endingLeft:float safetyPhase:string12 safetyFailed:bool
  safetyCar:int red:bool reds:int greenLeft:float restart:bool
  playerRestart:bool standing:string8 gridLit:int gridSlot:int gridGap:float
  gridPlaced:bool gridPassed:bool jumpLeft:float pitsClosed:bool slipperyLeft:float
  zone:bool zoneInside:bool zoneDouble:bool zoneCar:int zoneDistance:float
  incidentDistance:float noPass:bool yellow:bool zoneCount:int drsReason:string8
  drsLapsLeft:int pitDue:int pitRemind:bool slowCar:int slowGap:float
  meatballLeft:float damaged:bool messageId:uint messageKind:string16 messageValue:float
  messageExtra:float messageTitle:string64 messageText:string160 deltaOn:bool deltaValue:float
  deltaKind:string8 deltaInfraction:uint deltaInfractionKind:string12 deltaInfractionValue:float deltaBeep:uint
  penaltyId:uint penaltyReason:string8 penaltyCount:int penaltySeconds:float penaltyKind:string4
  disqualified:bool penaltyPassed:int giveBack:int giveBackLeft:float redPending:bool
  stopPending:bool jumpPending:bool penaltyLimit:int nativePenalty:int nativePenaltyParam:int
  drsBeep:uint playerDrs:int drsBlocked:bool flashId:uint flashHeard:int
  pitState:string8 pitClosedSerial:uint pitCsp:bool pitPosition:double pitOpen:double
  pitClose:double pitDone:int pitTotal:int mandatoryStops:int maxStintMin:float
  minPitTime:float playerStops:int playerStintFor:float pitWaived:bool raceProgress:float
  raceLapsLeft:float raceKnown:bool wet:bool wetSerial:uint finished:bool
  dnf:bool dq:bool finalPosition:int gridPosition:int correctedPosition:int
  aiSerial:uint aiCode:string8 aiTitle:string48 aiShort:string128 aiBlack:bool
  trackWarnings:int serveLaps:int
  ]])
  local car = struct(nil, [[
  valid:bool safety:bool pit:bool incident:bool onTrack:bool
  still:float halt:bool spin:bool wrong:bool strikes:int
  sanctions:int timeAdded:float pending:int pendingLaps:int cutLeft:float
  sanctionDq:bool owedTo:int flagOffences:int flagDq:bool planned:bool
  plannedStops:int nextStopLap:int stopCause:int stopLimit:int failure:int
  critical:bool called:bool stops:int boxed:bool stintFor:float
  mistakeId:uint mistakeKind:int overtake:bool retired:bool lastReason:int
  ]])
  data.cars = ac.StructItem.array(ac.StructItem.struct(car),MAX_CARS)
  return {hello=hello, data=ac.connect(data)}
end

local function forget()
  lastBeat,lastSerial,aliveAt=nil,nil,nil
end

local function finite(n)
  return type(n)=='number' and n==n and math.abs(n)<math.huge
end

local function available(d,sim)
  return d.enabled and d.ready and not (d.online or d.panic or d.replay or d.paused)
    and sim and not sim.isPaused and require('src/game/sim').live(sim)
    and sim.currentSessionIndex==d.session and sim.carsCount==d.carCount
    and (d.sessionType==nil or sim.raceSessionType==nil or sim.raceSessionType==d.sessionType)
end

local function read(now)
  if not (ac and ac.connect and ac.StructItem) then return {state='absent'} end
  port = port or connect()
  local h,d = port.hello,port.data
  if not h or h.closed or h.heartbeat==0 then
    forget()
    return {state='absent'}
  end
  if tonumber(h.bridgeVersion)~=2 or not d then forget();return {state='version'} end
  local beat,serial=tonumber(h.heartbeat),tonumber(d.serial)
  if not finite(beat) or not finite(serial) or beat<=0 or serial<=0 then forget();return {state='waiting'} end
  if lastBeat and lastBeat~=beat and lastSerial~=serial then aliveAt=now end
  lastBeat,lastSerial=beat,serial
  if not aliveAt or now-aliveAt>2 then return {state='waiting'} end
  local sim = ac.getSim()
  if not available(d,sim) then
    return {state='paused',simPaused=sim and sim.isPaused==true}
  end
  local i,player = tonumber(d.safetyCar),tonumber(d.player)
  local count,sessionId = tonumber(d.carCount),d.session
  if not finite(count) or count%1~=0 or count<1 or count>MAX_CARS then return {state='invalid'} end
  if not finite(player) or player%1~=0 or player<0 or player>=count
      or not finite(i) or i%1~=0 or i< -1 or i>=count or i==0 or i==player then return {state='invalid'} end
  -- Pendant un changement de rôle, attendre un seul emplacement cohérent.
  for j=0,count-1 do
    if j~=i and d.cars[j].valid and d.cars[j].safety then return {state='waiting'} end
  end
  local sc
  if i==-1 then
    if d.safetyFailed then return {state='invalid'} end
    sc={state='none'}
  else
    local slot = d.cars[i]
    local car = ac.getCar(i)
    if not slot.valid or not slot.safety or not car or not car.isAIControlled
        or car.isUserControlled or car.isActive==false or car.isConnected==false or car.physicsAvailable==false then
      return {state='invalid'}
    end
    sc = {state='live',index=i,model=ac.getCarID(i),phase=d.safetyPhase,failed=d.safetyFailed}
    local ok,p = pcall(function() return car.pitTransform.position end)
    if ok and p and finite(p.x) and finite(p.y) and finite(p.z) and (p.x~=0 or p.y~=0 or p.z~=0) then
      sc.x,sc.y,sc.z=p.x,p.y,p.z
    end
  end
  -- Les deux structures partagées sont publiées séparément. La réponse « aucune »
  -- est soumise aux mêmes contrôles de cohérence que l'identification d'une voiture.
  if not available(d,sim) or d.session~=sessionId or tonumber(d.carCount)~=count
      or tonumber(d.player)~=player or tonumber(d.safetyCar)~=i
      or (i>=0 and (not d.cars[i].valid or not d.cars[i].safety or d.safetyFailed~=sc.failed))
      or serial~=tonumber(d.serial) or beat~=tonumber(h.heartbeat) or h.closed or tonumber(h.bridgeVersion)~=2 then
    return {state='waiting'}
  end
  return sc
end

-- Appelé uniquement dans le volet SC et sur la page d'essai en piste.
function M.current(st,ws,force)
  if st.session.online or not session.isInGame(st.session,ws.layout) then
    forget()
    lastRead,sample=nil,nil
    if lastLogged and lastLogged~='track' then
      lastLogged='track'
      log.info('bridge.state',{state='track'})
    end
    return inactive
  end
  local now=clock()
  if force or not lastRead or now<lastRead or now-lastRead>=0.2 or sample.layout~=ws.layout then
    if not lastRead or now-lastRead>2 or now<lastRead or sample.layout~=ws.layout then forget() end
    lastRead=now
    local ok,res=pcall(read,now)
    if not ok then forget();port=nil end
    sample=ok and res or {state='invalid'}
    if sample.state=='live' or sample.state=='none' then seenSession=st.session end
    if sample.state=='absent' and (seenSession==st.session
        or st.suite and st.suite.apps and st.suite.apps.AdvancedIA) then
      sample.state='lost'
    end
    sample.layout=ws.layout
    -- Preuve en jeu, recoupable avec AdvancedIA.log : une ligne à chaque changement d'état ou de voiture de sécurité.
    local key=('%s|%s|%s|%s'):format(sample.state,tostring(sample.index),tostring(sample.phase),tostring(sample.failed))
    if key~=lastLogged then
      lastLogged=key
      log.info('bridge.state',{state=sample.state,safetyCar=sample.index,phase=sample.phase,failed=sample.failed,
        model=sample.model,error=not ok and tostring(res) or nil})
    end
  end
  return sample
end

function M.uncertain(sc)
  return sc.state~='none' and sc.state~='live' and sc.state~='absent' and sc.state~='track'
end

-- L'indice de la voiture n'est pas le numéro du box. Seule une correspondance
-- spatiale unique avec le transform de stand autorise la proposition.
function M.box(sc,list)
  if sc.state~='live' or not sc.x or sc.failed then return nil end
  local found
  for i,q in ipairs(list) do
    if not (finite(q.x) and finite(q.y) and finite(q.z)) then return nil end
    if (q.x-sc.x)^2+(q.z-sc.z)^2<=1.5^2 and math.abs(q.y-sc.y)<=1 then
      if found then return nil end
      found=i
    end
  end
  return found
end
return M
