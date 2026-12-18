-- Vue réelle de la carte 2D (PDR §10.2c, v1.2) : photo du circuit vu d'en haut, prise dans la scène que le jeu a
-- déjà chargée (ac.GeometryShot, caméra orthogonale verticale), avec ses propres matières. Lecture seule : rien
-- n'est lu sur disque ni écrit. Les lignes de l'app sont dessinées par-dessus.
--
-- Arbres masqués par défaut (demande de l'utilisateur, 18/12/2026 ; case « Arbres » de l'éditeur) : les maillages
-- de végétation (shader ksTree ou ksGrass, ou nom commençant par « tree ») sont retirés de la scène photographiée,
-- et le plan de coupe proche est placé à CLEAR_M au-dessus des surfaces de piste de chaque tuile
-- (track_surfaces.heightRange) : toits, ponts et passerelles au-dessus de la piste sont coupés aussi ; dessous, le
-- fond généré (surface_map) reste visible. Arbres affichés : scène entière, coupe à CLEAR_TREES_M.
-- Prise de vue par tuiles de TILE_MAX_M au plus (coupe assez locale sur un circuit en pente).
-- L'orientation de l'image n'est pas supposée : chaque tuile est replacée d'après les matrices de vue et de
-- projection de la prise (coordonnées de texture de trois points du monde), donc sans erreur de sens ni miroir.
--
-- Deux textures, comme le fond généré : vue d'ensemble (OVERVIEW_MAX_PX), et au zoom une texture de la zone visible
-- à la résolution de l'écran, reprise SETTLE_S après le dernier mouvement. TILES_PER_FRAME tuiles par image.
-- Sans ac.GeometryShot (tests hors jeu, anciennes versions de CSP), le calque est indisponible.
local draw = require('src/ui/draw')
local log = require('src/core/log')
local scale = require('src/ui/scale')
local ts = require('src/core/track_surfaces')

local M = {}

M.OVERVIEW_MAX_PX = 4096 -- px, grand côté de la vue d'ensemble
M.OVERVIEW_MAX_AREA = 12e6 -- px², surface de la vue d'ensemble au plus
M.OVERVIEW_MIN_MPP = 0.1 -- m/px
M.OVERVIEW_MIPS = 5
M.DETAIL_MAX_PX = 2048 -- px, grand côté de la texture de détail
M.DETAIL_GAIN = 1.5 -- détail dès que l'écran est 1,5 fois plus fin que la vue d'ensemble
M.DETAIL_MARGIN = 0.25 -- part de la zone visible ajoutée de chaque côté
M.COVER_TOL = 1.25
M.SETTLE_S = 0.3 -- s sans mouvement avant de reprendre le détail
M.TILE_MAX_M = 64 -- m, côté d'une tuile au plus (coupe au-dessus de la piste assez locale)
M.TILE_MAX_PX = 256 -- px, côté d'une tuile dans la texture au plus
M.SUPERSAMPLE = 2 -- prise de vue à 2 fois la résolution de la texture (bords plus lisses), 512 px au plus
M.SHOT_MAX_PX = 512
M.PAD_PX = 2 -- px de marge prise autour de chaque tuile (pas de bord échantillonné)
M.TILES_PER_FRAME = 8 -- tuiles par image au plus
M.TILES_S = 0.003 -- s de prises par image au plus (temps processeur ; le rendu GPU n'y est pas compté)
M.CLEAR_M = 3 -- m gardés au-dessus du haut des surfaces de piste de la tuile (arbres masqués)
M.CLEAR_TREES_M = 60 -- m gardés quand les arbres sont affichés
M.TREE_FILTERS = { 'shader:ksTree', 'shader:ksGrass', 'tree?', 'TREE?', 'Tree?' }
M.NEAR_M = 0.5 -- m entre la caméra et le plan de coupe
M.BELOW_M = 40 -- m gardés sous le bas des surfaces de la tuile
M.LOG_DETAILS = 5

local clock = (os.preciseClock and function()
  return os.preciseClock()
end) or os.clock

local S = {}

local function dispose(o)
  if o then
    pcall(function()
      o:dispose()
    end)
  end
end

local function disposePainter(p)
  if p then
    dispose(p.cv)
    dispose(p.shot)
  end
end

---Libère les textures et la prise de vue (changement de tracé, fermeture de l'app).
function M.reset()
  for _, k in ipairs({ 'ov', 'det', 'pending' }) do
    disposePainter(S[k])
  end
  S = {}
end

---La vue réelle est-elle possible dans ce jeu ?
---@return boolean
function M.available()
  return rawget(_G, 'ac') ~= nil
    and ac.GeometryShot ~= nil
    and ac.findNodes ~= nil
    and ui ~= nil
    and ui.ExtraCanvas ~= nil
    and ui.drawImageQuad ~= nil
end

-- Scène photographiée : le circuit entier, ou ses maillages moins la végétation. Si le retrait échoue ou ne laisse
-- rien, le circuit entier (la coupe en hauteur masque encore les arbres au-dessus de CLEAR_M).
local function scene(trees)
  local root = ac.findNodes('trackRoot:yes')
  if trees then
    return root
  end
  local ok, ref = pcall(function()
    local all = root:findMeshes('?')
    local before = all:size()
    for _, f in ipairs(M.TREE_FILTERS) do
      pcall(function()
        all:subtract(root:findMeshes(f))
      end)
    end
    if not S.loggedTrees then
      S.loggedTrees = true
      log.info('realView.trees', { meshes = before, kept = all:size() })
    end
    return all:size() > 0 and all or nil
  end)
  return ok and ref or root
end

-- Prise de vue réutilisée pour toutes les tuiles d'une texture.
local function newShot(px)
  local ok, shot = pcall(function()
    local sh = ac.GeometryShot(scene(S.trees), vec2(px, px), 1, false)
    for _, f in ipairs({
      function()
        sh:setClearColor(rgbm(0, 0, 0, 0))
      end,
      function()
        sh:setOpaqueAlphaFix(true)
      end,
      function()
        sh:setTransparentPass(true)
      end,
      function()
        sh:setMaxLayer(5)
      end,
    }) do
      pcall(f)
    end
    return sh
  end)
  return ok and shot or nil
end

-- Texture et liste des tuiles d'une zone monde, à mpp m/px. Seules les tuiles où le modèle physique a des surfaces
-- sont photographiées.
local function painter(map, x0, z0, x1, z1, mpp, mips)
  local w = math.max(1, math.ceil((x1 - x0) / mpp))
  local h = math.max(1, math.ceil((z1 - z0) / mpp))
  local okc, cv = pcall(ui.ExtraCanvas, vec2(w, h), mips or 1)
  if not okc or not cv then
    return nil
  end
  pcall(function()
    cv:clear(rgbm(0, 0, 0, 0))
  end)
  local tpx = math.max(8, math.min(M.TILE_MAX_PX, math.floor(M.TILE_MAX_M / mpp)))
  local spx = math.min(M.SHOT_MAX_PX, (tpx + 2 * M.PAD_PX) * M.SUPERSAMPLE)
  local shot = newShot(spx)
  if not shot then
    dispose(cv)
    return nil
  end
  local tiles = {}
  for ty = 0, h - 1, tpx do
    for tx = 0, w - 1, tpx do
      local tw, th = math.min(tpx, w - tx), math.min(tpx, h - ty)
      local wx0, wz0 = x0 + tx * mpp, z0 + ty * mpp
      local top, bot = ts.heightRange(map, wx0, wz0, wx0 + tw * mpp, wz0 + th * mpp)
      if top then
        tiles[#tiles + 1] = { tx = tx, ty = ty, tw = tw, th = th, top = top, bot = bot }
      end
    end
  end
  return {
    cv = cv,
    shot = shot,
    w = w,
    h = h,
    x0 = x0,
    z0 = z0,
    x1 = x0 + w * mpp,
    z1 = z0 + h * mpp,
    mpp = mpp,
    tpx = tpx,
    spx = spx,
    tiles = tiles,
    pos = 0,
    t0 = clock(),
  }
end

-- Coordonnées de texture de la prise pour un point du monde : affine en (x, z) pour une caméra orthogonale,
-- tirée des matrices de la dernière prise. nil si les matrices sont inutilisables.
local function uvMap(shot, cx, y, cz)
  local ok, m = pcall(function()
    local view, proj = shot:viewMatrix(), shot:projectionMatrix()
    local function uv(x, z)
      local p = proj:transformPoint(view:transformPoint(vec3(x, y, z)))
      return (p.x + 1) / 2, (1 - p.y) / 2
    end
    local u0, v0 = uv(cx, cz)
    local u1, v1 = uv(cx + 1, cz)
    local u2, v2 = uv(cx, cz + 1)
    return { u0, v0, u1 - u0, v1 - v0, u2 - u0, v2 - v0 }
  end)
  if not ok or not m then
    return nil
  end
  local det = m[3] * m[6] - m[5] * m[4]
  for i = 1, 6 do
    if m[i] ~= m[i] or math.abs(m[i]) == math.huge then
      return nil
    end
  end
  if math.abs(det) < 1e-12 then
    return nil
  end
  return m
end

-- Photographie une tuile et la pose dans la texture.
local function shootTile(p, t)
  local mpp, pad = p.mpp, M.PAD_PX * p.mpp
  local wx0, wz0 = p.x0 + t.tx * mpp, p.z0 + t.ty * mpp
  local tw, th = t.tw * mpp, t.th * mpp
  -- Zone carrée prise (la prise est carrée), centrée sur la tuile, marge comprise.
  local side = math.max(tw, th) + 2 * pad
  local cx, cz = wx0 + tw / 2, wz0 + th / 2
  local top = t.top + (S.trees and M.CLEAR_TREES_M or M.CLEAR_M)
  local camY = top + M.NEAR_M
  local depth = camY - (t.bot - M.BELOW_M)
  local ok = pcall(function()
    p.shot:setClippingPlanes(M.NEAR_M, depth)
    p.shot:setOrthogonalParams(vec2(side, side), depth)
    p.shot:update(vec3(cx, camY, cz), vec3(0, -1, 0), vec3(0, 0, -1), 0)
  end)
  if not ok then
    return false
  end
  local m = uvMap(p.shot, cx, t.top, cz)
  -- Contrôle : le centre de la tuile doit tomber au centre de la prise, et un mètre y valoir entre 0,4 et 1,1 fois
  -- 1/side (taille orthogonale donnée en largeur entière ou en demi-largeur) ; sinon, matrices mal comprises.
  if m then
    local k1 = math.sqrt(m[3] * m[3] + m[4] * m[4]) * side
    local k2 = math.sqrt(m[5] * m[5] + m[6] * m[6]) * side
    if math.abs(m[1] - 0.5) > 0.05 or math.abs(m[2] - 0.5) > 0.05 or k1 < 0.4 or k1 > 1.1 or k2 < 0.4 or k2 > 1.1 then
      if not S.loggedBadUv then
        S.loggedBadUv = true
        log.warn('realView.uvRejected', { u0 = m[1], v0 = m[2], k1 = k1, k2 = k2 })
      end
      m = nil
    end
  end
  if not m then
    -- Repli : image haut = −z, droite = +x, prise couvrant « side » mètres.
    m = { 0.5, 0.5, 1 / side, 0, 0, 1 / side }
    S.fallbackUv = true
  end
  if not S.loggedUv then
    S.loggedUv = true
    log.info('realView.uv', {
      dudx = m[3] * side,
      dvdx = m[4] * side,
      dudz = m[5] * side,
      dvdz = m[6] * side,
      fallback = m[3] == 1 / side,
    })
  end
  local function uv(x, z)
    local dx, dz = x - cx, z - cz
    return vec2(m[1] + m[3] * dx + m[5] * dz, m[2] + m[4] * dx + m[6] * dz)
  end
  local px0, py0, px1, py1 = t.tx, t.ty, t.tx + t.tw, t.ty + t.th
  local ex, ez = wx0 + tw, wz0 + th
  p.cv:update(function()
    ui.drawImageQuad(
      p.shot,
      vec2(px0, py0),
      vec2(px1, py0),
      vec2(px1, py1),
      vec2(px0, py1),
      rgbm(1, 1, 1, 1),
      uv(wx0, wz0),
      uv(ex, wz0),
      uv(ex, ez),
      uv(wx0, ez)
    )
  end)
  return true
end

-- Prend les tuiles suivantes ; vrai quand la texture est complète.
local function step(p)
  if p.done then
    return true
  end
  local last = math.min(#p.tiles, p.pos + M.TILES_PER_FRAME)
  local t0 = clock()
  for i = p.pos + 1, last do
    if not shootTile(p, p.tiles[i]) then
      p.failed = true
      return true
    end
    if clock() - t0 > M.TILES_S then
      last = i
      break
    end
  end
  p.pos = last
  if last >= #p.tiles then
    pcall(function()
      p.cv:mipsUpdate()
    end)
    disposePainter({ shot = p.shot })
    p.shot = nil
    p.done = true
    return true
  end
  return false
end

local function blit(view, p)
  local ax, ay = view:toScreen(p.x0, p.z0)
  local bx, by = view:toScreen(p.x1, p.z0)
  local cx, cy = view:toScreen(p.x1, p.z1)
  local dx, dy = view:toScreen(p.x0, p.z1)
  ui.drawImageQuad(
    p.cv,
    draw.vf(ax, ay),
    draw.vf(bx, by),
    draw.vf(cx, cy),
    draw.vf(dx, dy),
    rgbm(1, 1, 1, 1),
    vec2(0, 0),
    vec2(1, 0),
    vec2(1, 1),
    vec2(0, 1)
  )
end

local function visible(view)
  local x0, z0, x1, z1 = math.huge, math.huge, -math.huge, -math.huge
  local xs, ys = { view.x, view.x + view.w }, { view.y, view.y + view.h }
  for k = 0, 3 do
    local wx, wz = view:toWorld(xs[k % 2 + 1], ys[math.floor(k / 2) + 1])
    x0, z0, x1, z1 = math.min(x0, wx), math.min(z0, wz), math.max(x1, wx), math.max(z1, wz)
  end
  return x0, z0, x1, z1
end

---Arrête la vue réelle après une erreur (le fond généré reprend sa place) ; notée une fois dans le journal.
---@param err any
function M.fail(err)
  if not S.failed then
    log.warn('realView.error', { detail = tostring(err) })
  end
  for _, k in ipairs({ 'ov', 'det', 'pending' }) do
    disposePainter(S[k])
    S[k] = nil
  end
  S.failed = true
end

---État de la vue réelle : 'loading', 'ready' ou 'none'.
---@param map track_surfaces.Map?  -- triangles classés (hauteurs), nil tant qu'ils ne sont pas prêts
---@return string
function M.state(map)
  if not M.available() or S.failed then
    return 'none'
  end
  if S.map == map and S.ov and S.ov.done then
    return 'ready'
  end
  return 'loading'
end

---Dessine la vue réelle dans la vue (après le fond généré, avant les lignes).
---@param view view2d.View
---@param map track_surfaces.Map  -- triangles classés du circuit (hauteurs, emprise)
---@param trees boolean?           -- arbres affichés (par défaut masqués)
function M.draw(view, map, trees)
  trees = trees == true
  if S.map ~= map or S.trees ~= trees then
    M.reset()
    S.map, S.trees = map, trees
  end
  if not M.available() or not map or map.n == 0 or S.failed then
    return
  end
  if not S.ov then
    local m = 20
    local x0, z0, x1, z1 = map.x0 - m, map.z0 - m, map.x1 + m, map.z1 + m
    local ext = math.max(x1 - x0, z1 - z0)
    local mpp =
      math.max(M.OVERVIEW_MIN_MPP, ext / M.OVERVIEW_MAX_PX, math.sqrt((x1 - x0) * (z1 - z0) / M.OVERVIEW_MAX_AREA))
    S.ov = painter(map, x0, z0, x1, z1, mpp, M.OVERVIEW_MIPS)
    if not S.ov then
      S.failed = true
      log.warn('realView.failed', { mpp = mpp })
      return
    end
    log.info('realView.overview', { mpp = mpp, tiles = #S.ov.tiles, tilePx = S.ov.tpx, shotPx = S.ov.spx })
  end
  if not S.ov.done then
    step(S.ov)
    if S.ov.failed then
      S.failed = true
      log.warn('realView.shotFailed', {})
      return
    end
    if S.ov.done then
      log.info('realView.overviewDone', {
        s = clock() - S.ov.t0,
        tiles = #S.ov.tiles,
        msPerTile = #S.ov.tiles > 0 and (clock() - S.ov.t0) * 1000 / #S.ov.tiles or 0,
      })
    end
    return
  end
  blit(view, S.ov)
  -- Détail au zoom, vue immobile.
  local pxPerM = view.k * scale.k
  local key = ('%.3f|%.3f|%.5f|%.4f|%.1f|%.1f'):format(view.cx, view.cz, view.k, view.rot or 0, view.w, view.h)
  local now = clock()
  if key ~= S.viewKey then
    S.viewKey, S.viewSince = key, now
  end
  if S.detFailed or pxPerM <= M.DETAIL_GAIN / S.ov.mpp then
    return
  end
  local vx0, vz0, vx1, vz1 = visible(view)
  local mw, mz = (vx1 - vx0) * M.DETAIL_MARGIN, (vz1 - vz0) * M.DETAIL_MARGIN
  local x0, z0, x1, z1 = vx0 - mw, vz0 - mz, vx1 + mw, vz1 + mz
  local mpp = math.max(1 / pxPerM, math.max(x1 - x0, z1 - z0) / M.DETAIL_MAX_PX)
  local d = S.det
  local covers = d
    and d.x0 <= vx0
    and d.z0 <= vz0
    and d.x1 >= vx1
    and d.z1 >= vz1
    and d.mpp <= mpp * M.COVER_TOL
    and d.mpp >= mpp / M.COVER_TOL
  if not covers and not S.pending and now - S.viewSince >= M.SETTLE_S then
    S.pending = painter(map, x0, z0, x1, z1, mpp, 1)
    S.detFailed = S.pending == nil
    S.logged = (S.logged or 0) + 1
    if S.detFailed then
      log.warn('realView.detailFailed', { mpp = mpp })
    elseif S.logged <= M.LOG_DETAILS then
      log.info('realView.detail', { mpp = mpp, tiles = #S.pending.tiles })
    end
  end
  if S.pending and step(S.pending) then
    if S.pending.failed then
      disposePainter(S.pending)
      S.detFailed = true
    else
      if S.logged and S.logged <= M.LOG_DETAILS then
        log.info('realView.detailDone', { s = clock() - S.pending.t0 })
      end
      disposePainter(S.det)
      S.det = S.pending
    end
    S.pending = nil
  end
  if S.det then
    blit(view, S.det)
  end
end

return M
