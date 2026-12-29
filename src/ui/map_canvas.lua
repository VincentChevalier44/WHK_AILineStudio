-- Projection et budget communs aux fonds physiques et photographiques.
local draw = require('src/ui/draw')
local scale = require('src/ui/scale')
local clock = os.preciseClock or os.clock
local M = { clock = clock }
local uv0, uv1, uv2, uv3
local frame, slow, surfaceUsed, photoUsed

function M.beginFrame(dt)
  frame = (frame or 0) + 1
  slow = (dt or 0) > 0.020
  surfaceUsed, photoUsed = false, false
end

-- Le lot de géométrie et la capture alternent en cas de retard.
-- Sans beginFrame (outils hors jeu), chaque appel est indépendant.
function M.claim(photo, both)
  if not frame then return true end
  if photo then
    if photoUsed or (slow and surfaceUsed) then return false end
    photoUsed = true
    return true
  end
  if surfaceUsed or (slow and both and frame % 2 == 0) then return false end
  surfaceUsed = true
  return true
end

-- Réduire les lots de calcul et de peinture si une image dure déjà plus de 20 ms.
function M.budget(seconds)
  return slow and seconds * 0.6 or seconds
end

function M.shots(limit)
  return slow and 1 or limit
end

function M.blit(view, p, opacity)
  if not uv0 then uv0, uv1, uv2, uv3 = vec2(0,0), vec2(1,0), vec2(1,1), vec2(0,1) end
  local ax, ay = view:toScreen(p.x0, p.z0)
  local bx, by = view:toScreen(p.x1, p.z0)
  local cx, cy = view:toScreen(p.x1, p.z1)
  local dx, dy = view:toScreen(p.x0, p.z1)
  ui.drawImageQuad(p.cv, draw.vf(ax, ay), draw.vf(bx, by), draw.vf(cx, cy), draw.vf(dx, dy),
    rgbm(1, 1, 1, opacity or 1), uv0, uv1, uv2, uv3)
end

function M.visible(v)
  local r = v.rot or 0
  local c, s = math.abs(math.cos(r)), math.abs(math.sin(r))
  local a, b = (c*v.w+s*v.h)/(2*v.k), (s*v.w+c*v.h)/(2*v.k)
  return v.cx-a, v.cz-b, v.cx+a, v.cz+b
end

-- Pas de formatage de clé ni de tables de coordonnées dans la boucle de rendu.
local function sameView(state, v, px)
  return state.cx == v.cx and state.cz == v.cz and state.px == px and state.rot == v.rot
    and state.w == v.w and state.h == v.h and state.zoom == v.k
end

function M.settled(state, v)
  return state.settled and sameView(state, v, v.k * scale.k)
end

local function covers(p, a, b, c, d, limit)
  return p and p.x0 <= a and p.z0 <= b and p.x1 >= c and p.z1 >= d and p.mpp <= limit
end

function M.crop(state, v, config)
  local px = v.k * scale.k
  if not sameView(state, v, px) then
    state.cx, state.cz, state.px, state.rot = v.cx, v.cz, px, v.rot
    state.w, state.h, state.zoom = v.w, v.h, v.k
    state.viewSince, state.detFailed, state.settled = clock(), false, nil
  elseif state.settled then
    if state.settled == 'detail' then return false end
    return
  end
  if state.detFailed then return end
  if px <= config.DETAIL_GAIN / state.ov.mpp then
    state.settled = 'overview'
    return
  end
  local a, b, c, d = M.visible(v)
  local mx, mz = (c-a)*config.DETAIL_MARGIN, (d-b)*config.DETAIL_MARGIN
  local mpp = math.max(1/px, math.max(c-a+2*mx, d-b+2*mz)/config.DETAIL_MAX_PX)
  local limit = mpp * config.COVER_TOL
  if covers(state.det, a, b, c, d, limit) then
    state.settled = 'detail'
    return false
  end
  local now = clock()
  return now-state.viewSince >= config.SETTLE_S, covers(state.pending, a, b, c, d, limit),
    a-mx, b-mz, c+mx, d+mz, mpp, now
end
return M
