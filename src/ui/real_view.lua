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
local atomic = require('src/core/atomic')
local log = require('src/core/log')
local paths = require('src/core/paths')
local platform = require('src/core/platform')
local scale = require('src/ui/scale')
local ts = require('src/core/track_surfaces')

local M = {}

M.OVERVIEW_MAX_PX = 4096 -- px, grand côté de la vue d'ensemble
M.OVERVIEW_MAX_AREA = 12e6 -- px², surface de la vue d'ensemble au plus
M.OVERVIEW_MIN_MPP = 0.1 -- m/px
M.OVERVIEW_MIPS = 5
M.DETAIL_MAX_PX = 4096 -- px, grand côté de la texture de détail (écran 4K couvert à sa résolution)
M.DETAIL_GAIN = 1.5 -- détail dès que l'écran est 1,5 fois plus fin que la vue d'ensemble
M.DETAIL_MARGIN = 0.1 -- part de la zone visible ajoutée de chaque côté
M.COVER_TOL = 1.25
M.SETTLE_S = 0.3 -- s sans mouvement avant de reprendre le détail
M.TILE_MAX_M = 64 -- m, côté d'une tuile au plus (coupe au-dessus de la piste assez locale)
M.TILE_MAX_PX = 256 -- px, côté d'une tuile dans la texture au plus
M.SUPERSAMPLE = 2 -- prise de vue à 2 fois la résolution de la texture (bords plus lisses), 512 px au plus
M.SHOT_MAX_PX = 512
M.PAD_PX = 2 -- px de marge prise autour de chaque tuile (pas de bord échantillonné)
M.TILES_PER_FRAME = 16 -- tuiles par image au plus
-- s de prises par image au plus (temps processeur ; le rendu GPU n'y est pas compté). Mesuré en jeu (18/12/2026,
-- Nordschleife) : 1 à 2,5 ms par tuile ; à 3 ms, un détail de 170 tuiles prenait 2,4 s. Le détail n'est pris que
-- vue immobile : budget plus large.
M.TILES_S = 0.005
M.DETAIL_TILES_S = 0.010
M.CLEAR_M = 3 -- m gardés au-dessus du haut des surfaces de piste de la tuile (arbres masqués)
M.CLEAR_TREES_M = 60 -- m gardés quand les arbres sont affichés
M.TREE_FILTERS = { 'shader:ksTree', 'shader:ksGrass', 'tree?', 'TREE?', 'Tree?' }
M.NEAR_M = 0.5 -- m entre la caméra et le plan de coupe
M.BELOW_M = 40 -- m gardés sous le bas des surfaces de la tuile
M.LOG_DETAILS = 5
-- Zones sans surface de piste (infield, parkings) : photographiées aussi, à la hauteur de la tuile de piste la plus
-- proche ; toutes si la texture compte peu de tuiles, sinon jusqu'à FILL_RING tuiles de la piste.
M.FILL_ALL_TILES = 2500
M.FILL_RING = 3
-- Exposition automatique : prise sous éclairage neutre faible (rien ne sature), puis luminosité mesurée sur
-- CALIB_TILES tuiles de piste et courbe douce à la pose (gain, compression des hautes lumières, gamma).
M.AMBIENT = 1 -- éclairage neutre de la prise (CSP : 3 par défaut, sable et peinture saturés)
M.CALIB_TILES = 8
M.CALIB_GRID = 32 -- points lus par côté de prise
M.CALIB_TIMEOUT_S = 2 -- s d'attente d'une lecture de pixels
M.TONE_MID = 0.32 -- luminosité visée de la médiane (herbe, asphalte), 0 à 1
M.TONE_GAMMA = 1.6
M.TONE_WHITE = 2.5 -- valeur après gain rendue blanche (au-delà, saturée)
M.GAIN_MIN = 0.5
M.GAIN_MAX = 12
M.GAIN_DEFAULT = 3 -- sans mesure : équivalent de l'éclairage par défaut de CSP
-- Courbe de pose : x = couleur × gain ; Reinhard étendu (blanc à gWhite) puis gamma.
M.SHADER = [[float4 main(PS_IN pin) {
  float4 c = txShot.SampleLevel(samLinear, pin.Tex, 0);
  float3 x = c.rgb * gGain;
  float3 t = x * (1 + x / gWhite2) / (1 + x);
  return float4(pow(saturate(t), gInvGamma.xxx), c.a);
}]]

local clock = (os.preciseClock and function()
  return os.preciseClock()
end) or os.clock

local S = {}

-- Garde du shader de pose : un shader qui ne compile pas arrête le script sans erreur rattrapable (CSP). Fichier
-- marqué « trial » avant le premier usage de la session, « ok » après ; « trial » trouvé au lancement = arrêt
-- pendant l'essai précédent, pose sans shader désormais (éclairage par défaut de CSP).
M.GUARD_FILE = 'real_view_shader.txt'
local G = { dir = nil, blocked = false, checked = false }

---Dossier des réglages de l'app, où est noté l'essai du shader (nil : pas de garde, shader permis).
---@param dir string?
function M.setGuardDir(dir)
  G.dir = dir and paths.normalize(dir) or nil
  G.blocked, G.checked = false, false
  local path = G.dir and paths.join(G.dir, M.GUARD_FILE)
  local text = path and platform.exists(path) and platform.readFile(path) or nil
  if text and text:match('^trial') then
    G.blocked = true
    log.warn('realView.shaderDisabled', {})
  end
end

local function guardWrite(state)
  if G.dir and platform.dirExists(G.dir) then
    return atomic.write(G.dir, paths.join(G.dir, M.GUARD_FILE), state .. '\n')
  end
  return true
end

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
  for _, k in ipairs({ 'ov', 'det', 'pending', 'old' }) do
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
  local ok, ref = pcall(function()
    -- Toujours des maillages (le nœud racine du circuit, essayé avec les arbres affichés, ne rendait presque rien).
    local all = root:findMeshes('?')
    if trees then
      return all:size() > 0 and all or nil
    end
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
      function()
        if S.shade then
          sh:setAmbientColor(rgbm(M.AMBIENT, M.AMBIENT, M.AMBIENT, 1))
        end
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
  if S.shade == nil then
    S.shade = cv.updateWithShader ~= nil and not G.blocked
  end
  local tpx = math.max(8, math.min(M.TILE_MAX_PX, math.floor(M.TILE_MAX_M / mpp)))
  local spx = math.min(M.SHOT_MAX_PX, (tpx + 2 * M.PAD_PX) * M.SUPERSAMPLE)
  local shot = newShot(spx)
  if not shot then
    dispose(cv)
    return nil
  end
  local tiles = M.tiles(map, x0, z0, w, h, mpp, tpx)
  -- Tuiles de piste d'abord (vue utile au plus tôt), zones remplies ensuite.
  table.sort(tiles, function(a, b)
    if a.surf ~= b.surf then
      return a.surf
    end
    return a.i < b.i
  end)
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

---Tuiles d'une texture de w × h px à mpp m/px : celles où le modèle physique a des surfaces (surf = true), puis
---les autres, à la hauteur de la tuile de piste la plus proche (parcours en largeur sur la grille des tuiles).
---@param map track_surfaces.Map
---@param x0 number
---@param z0 number
---@param w integer
---@param h integer
---@param mpp number
---@param tpx integer  -- côté d'une tuile, px
---@return table[]     -- {tx, ty, tw, th, top, bot, surf, i}
function M.tiles(map, x0, z0, w, h, mpp, tpx)
  local nx, ny = math.ceil(w / tpx), math.ceil(h / tpx)
  local grid, queue = {}, {}
  for j = 0, ny - 1 do
    for i = 0, nx - 1 do
      local tx, ty = i * tpx, j * tpx
      local tw, th = math.min(tpx, w - tx), math.min(tpx, h - ty)
      local wx0, wz0 = x0 + tx * mpp, z0 + ty * mpp
      local top, bot = ts.heightRange(map, wx0, wz0, wx0 + tw * mpp, wz0 + th * mpp)
      local t = { tx = tx, ty = ty, tw = tw, th = th, top = top, bot = bot, surf = top ~= nil, i = j * nx + i, d = 0 }
      grid[t.i] = t
      if top then
        queue[#queue + 1] = t
      end
    end
  end
  local ring = nx * ny <= M.FILL_ALL_TILES and math.huge or M.FILL_RING
  local head = 1
  while head <= #queue do
    local t = queue[head]
    head = head + 1
    if t.d < ring then
      local i, j = t.i % nx, math.floor(t.i / nx)
      for _, o in ipairs({ { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 } }) do
        local a, b = i + o[1], j + o[2]
        local n = a >= 0 and a < nx and b >= 0 and b < ny and grid[b * nx + a] or nil
        if n and not n.top then
          n.top, n.bot, n.d = t.top, t.bot, t.d + 1
          queue[#queue + 1] = n
        end
      end
    end
  end
  local out = {}
  for k = 0, nx * ny - 1 do
    if grid[k].top then
      out[#out + 1] = grid[k]
    end
  end
  return out
end

---Gain d'exposition d'après les luminosités mesurées (0 à 1, prises sous éclairage faible) : médiane amenée à
---TONE_MID après la courbe, hautes lumières (98e centile) jamais au-delà du blanc. Trie lums sur place.
---@param lums number[]
---@return number
function M.exposure(lums)
  if #lums == 0 then
    return M.GAIN_DEFAULT
  end
  table.sort(lums)
  local function q(f)
    return lums[math.max(1, math.min(#lums, math.floor(f * #lums + 0.5)))]
  end
  local p50, p98 = q(0.5), q(0.98)
  -- Valeur linéaire visée : inverse du gamma puis de Reinhard (terme de blanc négligé).
  local y = M.TONE_MID ^ M.TONE_GAMMA
  local g = p50 > 1e-4 and (y / (1 - y)) / p50 or M.GAIN_MAX
  if p98 > 1e-4 then
    g = math.min(g, M.TONE_WHITE / p98)
  end
  return math.max(M.GAIN_MIN, math.min(M.GAIN_MAX, g))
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

-- Photographie une tuile (sans la poser) ; renvoie le succès, puis le côté pris et le centre.
local function aim(p, t)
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
  return ok, side, cx, cz
end

-- Photographie une tuile et la pose dans la texture.
local function shootTile(p, t)
  local mpp = p.mpp
  local wx0, wz0 = p.x0 + t.tx * mpp, p.z0 + t.ty * mpp
  local tw, th = t.tw * mpp, t.th * mpp
  local ok, side, cx, cz = aim(p, t)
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
  if m then
    S.basis = { m[3] * side, m[4] * side, m[5] * side, m[6] * side }
  else
    -- Repli : dernière orientation mesurée valable, sinon droite = +x, bas = +z (mesuré en jeu à Donington),
    -- prise centrée couvrant « side » mètres.
    local b = S.basis or { 1, 0, 0, 1 }
    m = { 0.5, 0.5, b[1] / side, b[2] / side, b[3] / side, b[4] / side }
    S.fallbackUv = true
  end
  if not S.loggedUv then
    S.loggedUv = true
    log.info('realView.uv', {
      dudx = m[3] * side,
      dvdx = m[4] * side,
      dudz = m[5] * side,
      dvdz = m[6] * side,
      fallback = S.fallbackUv == true,
    })
  end
  local function uv(x, z)
    local dx, dz = x - cx, z - cz
    return vec2(m[1] + m[3] * dx + m[5] * dz, m[2] + m[4] * dx + m[6] * dz)
  end
  local px0, py0, px1, py1 = t.tx, t.ty, t.tx + t.tw, t.ty + t.th
  local ex, ez = wx0 + tw, wz0 + th
  -- Pose avec la courbe d'exposition : rectangle de la prise aligné sur les axes (cas d'une caméra verticale).
  local axis = math.abs(m[4]) <= 1e-3 * math.abs(m[3]) and math.abs(m[5]) <= 1e-3 * math.abs(m[6])
  if S.shade and axis then
    if not G.checked then
      -- Essai noté avant la première compilation (sans dossier de réglages inscriptible : essai sans garde).
      local okw, e = guardWrite('trial')
      if not okw then
        log.warn('realView.guardWrite', { detail = tostring(e) })
      end
    end
    p.cv:updateWithShader({
      p1 = vec2(px0, py0),
      p2 = vec2(px1, py1),
      uv1 = uv(wx0, wz0),
      uv2 = uv(ex, ez),
      textures = { txShot = p.shot },
      values = {
        gGain = S.gain or M.GAIN_DEFAULT,
        gWhite2 = M.TONE_WHITE * M.TONE_WHITE,
        gInvGamma = 1 / M.TONE_GAMMA,
      },
      shader = M.SHADER,
    })
    if not G.checked then
      G.checked = true
      guardWrite('ok')
    end
    return true
  end
  if S.shade and not S.loggedRotated then
    S.loggedRotated = true
    log.warn('realView.rotated', { dvdx = m[4] * side, dudz = m[5] * side })
  end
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

-- Luminosités (0 à 1) d'une grille de points opaques de la prise.
local function sample(data, lums)
  local size = data:size()
  local col = rgbm(0, 0, 0, 0)
  local n = M.CALIB_GRID
  for j = 0, n - 1 do
    for i = 0, n - 1 do
      data:colorTo(col, math.floor((i + 0.5) * size.x / n), math.floor((j + 0.5) * size.y / n))
      if col.mult >= 0.5 then
        lums[#lums + 1] = 0.2126 * col.r + 0.7152 * col.g + 0.0722 * col.b
      end
    end
  end
end

-- Étalonnage de l'exposition sur des tuiles de piste réparties sur le circuit, une lecture de pixels à la fois ;
-- vrai quand le gain est fixé.
local function calibrate(p)
  local c = S.calib
  if not c then
    c = { lums = {}, picks = {}, idx = 0 }
    local surf = {}
    for _, t in ipairs(p.tiles) do
      if t.surf then
        surf[#surf + 1] = t
      end
    end
    local n = math.min(M.CALIB_TILES, #surf)
    for i = 1, n do
      c.picks[i] = surf[math.floor((i - 0.5) * #surf / n) + 1]
    end
    S.calib = c
  end
  if c.waiting then
    if clock() - c.since > M.CALIB_TIMEOUT_S then
      c.waiting, c.idx = false, #c.picks
    end
    return false
  end
  if c.idx < #c.picks and p.shot.accessData then
    c.idx = c.idx + 1
    if aim(p, c.picks[c.idx]) then
      c.waiting, c.since = true, clock()
      local ok = pcall(function()
        p.shot:accessData(function(err, data)
          c.waiting = false
          if not err and data then
            pcall(sample, data, c.lums)
            dispose(data)
          end
        end)
      end)
      if not ok then
        c.waiting, c.idx = false, #c.picks
      end
    end
    return false
  end
  local n = #c.lums
  S.gain = M.exposure(c.lums)
  log.info('realView.exposure', {
    gain = S.gain,
    samples = n,
    p50 = n > 0 and c.lums[math.max(1, math.floor(n * 0.5 + 0.5))] or -1,
    p98 = n > 0 and c.lums[math.max(1, math.floor(n * 0.98 + 0.5))] or -1,
  })
  return true
end

-- Prend les tuiles suivantes ; vrai quand la texture est complète.
local function step(p)
  if p.done then
    return true
  end
  if S.shade and not S.gain and not calibrate(p) then
    return false
  end
  local last = math.min(#p.tiles, p.pos + M.TILES_PER_FRAME)
  local t0 = clock()
  for i = p.pos + 1, last do
    if not shootTile(p, p.tiles[i]) then
      p.failed = true
      return true
    end
    if clock() - t0 > (p.budget or M.TILES_S) then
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
  for _, k in ipairs({ 'ov', 'det', 'pending', 'old' }) do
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
  if S.map ~= map then
    M.reset()
    S.map, S.trees = map, trees
  elseif S.trees ~= trees then
    -- Arbres affichés ou masqués : nouvelle prise ; l'ancienne vue d'ensemble reste affichée jusque-là.
    local old = (S.ov and S.ov.done) and S.ov or S.old
    for _, k in ipairs({ 'ov', 'det', 'pending', 'old' }) do
      if S[k] ~= old then
        disposePainter(S[k])
      end
      S[k] = nil
    end
    S.old, S.trees, S.loggedTrees, S.viewKey = old, trees, nil, nil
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
    if S.old then
      blit(view, S.old)
    end
    step(S.ov)
    if S.ov.failed then
      S.failed = true
      log.warn('realView.shotFailed', {})
      return
    end
    if S.ov.done then
      disposePainter(S.old)
      S.old = nil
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
    if S.pending then
      S.pending.budget = M.DETAIL_TILES_S
    end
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
