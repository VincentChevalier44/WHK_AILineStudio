-- Fond de la carte 2D (PDR §10.2b) : route, vibreurs, dégagements, herbe, sable, peints dans des textures CSP
-- (ui.ExtraCanvas) puis posés sous les lignes. Les triangles viennent de src/core/track_surfaces.lua.
--
-- Couche douce (herbe en halo autour du circuit, sable) : une texture peinte une fois, puis floutée
-- (gaussianBlurFrom) ; son contenu n'a pas de bord net, elle reste lisse même très agrandie.
-- Couche nette (route, vibreurs, dégagements verts), trois niveaux selon le zoom :
--   * vue d'ensemble : tout le circuit dans une texture de OVERVIEW_MAX_PX au plus sur le grand côté, peinte une
--     fois, réduite avec ses mipmaps (plus fine que l'écran : bords lisses) ;
--   * détail : la zone visible (plus une marge) dans une texture à la résolution de l'écran, repeinte quand la vue
--     ne bouge plus depuis SETTLE_S et que la vue d'ensemble est trop grossière pour le zoom ;
--   * tracé direct : quand la zone visible compte au plus VECTOR_MAX triangles, ils sont tracés à l'écran à chaque
--     image, nets à tout zoom. Si ce tracé dépasse VECTOR_BUDGET_S plusieurs images de suite, le seuil baisse.
-- Le peinture se fait par lots de BATCH triangles par image (une texture n'est pas effacée par update()), pour ne
-- pas figer le jeu. Chaque triangle est élargi de SEAM_PX autour de son centre : sans cela, le lissage des bords
-- d'ImGui laisse des fils clairs entre deux triangles voisins.
-- Sans ui.ExtraCanvas (anciennes versions de CSP, tests hors jeu), le calque ne dessine rien.
local draw = require('src/ui/draw')
local jobs = require('src/core/jobs')
local log = require('src/core/log')
local scale = require('src/ui/scale')
local theme = require('src/ui/theme')
local ts = require('src/core/track_surfaces')

local M = {}
local c = theme.c

M.OVERVIEW_MAX_PX = 4096 -- px, grand côté de la vue d'ensemble
M.OVERVIEW_MAX_AREA = 12e6 -- px², surface de la vue d'ensemble au plus (mémoire : 4 octets par px, plus les mips)
M.OVERVIEW_MIN_MPP = 0.1 -- m/px, finesse maximale de la vue d'ensemble (petits circuits)
M.DETAIL_MAX_PX = 2048 -- px, grand côté de la texture de détail
M.DETAIL_GAIN = 1.5 -- détail dès que l'écran est 1,5 fois plus fin que la vue d'ensemble
M.DETAIL_MARGIN = 0.25 -- part de la zone visible ajoutée de chaque côté
M.SETTLE_S = 0.3 -- s sans mouvement de la vue avant de repeindre le détail
M.BATCH = 6000 -- triangles peints par image au plus
M.BATCH_S = 0.004 -- s de peinture par image au plus (contrôlé tous les BATCH_CHECK triangles)
M.BATCH_CHECK = 500
M.OVERVIEW_MIPS = 5 -- niveaux de réduction de la vue d'ensemble (bandes de 1 m sans scintillement)
M.COVER_TOL = 1.25 -- écart de finesse accepté entre la texture de détail et celle qu'il faudrait
M.SEAM_PX = 0.5 -- px d'élargissement des triangles
M.VECTOR_MAX = 30000 -- triangles des cases visibles au plus pour le tracé direct (hors écran : non tracés)
M.VECTOR_MIN = 2000 -- seuil le plus bas après réglage automatique
M.VECTOR_BUDGET_S = 0.004 -- s de tracé direct par image au plus
M.VECTOR_SLOW_FRAMES = 5 -- images lentes de suite avant de baisser le seuil
M.VECTOR_SEAM_PX = 0.6 -- px d'élargissement en tracé direct
M.LOG_DETAILS = 5 -- textures de détail notées dans le journal par circuit (essais en jeu)
M.SOFT_MAX_PX = 2048 -- px, grand côté de la couche douce
M.SOFT_MAX_AREA = 4e6 -- px², surface de la couche douce au plus
M.SOFT_MIN_MPP = 0.25 -- m/px, finesse maximale de la couche douce
M.SOFT_BLUR = 15 -- px, noyau du flou (7, 15, 23, 35, 63 ou 127)
M.SOFT_MARGIN_M = 10 -- m ajoutés autour de la couche douce (le flou déborde)
M.HALO_RINGS = 8 -- anneaux du dégradé de l'herbe, du fond vers l'herbe

local clock = (os.preciseClock and function()
  return os.preciseClock()
end) or os.clock

local S = { re = nil }
local v1, v2, v3 = nil, nil, nil

local function palette()
  return {
    c.surfGrass,
    c.surfSand,
    c.surfOther,
    c.surfGreen,
    c.surfRoad,
    c.kerbRed,
    c.kerbWhite,
  }
end

local function dispose(cv)
  if cv then
    pcall(function()
      cv:dispose()
    end)
  end
end

---Libère les textures et oublie le circuit (changement de tracé, fermeture de l'app).
function M.reset()
  if S.job then
    S.job:cancel()
  end
  for _, k in ipairs({ 'ov', 'det', 'pending', 'soft' }) do
    dispose(S[k] and S[k].cv)
  end
  S = { re = nil }
end

-- Nouvelle texture transparente w × h (nil si CSP n'en fournit pas).
local function canvas(w, h, mips)
  if not (ui and ui.ExtraCanvas) then
    return nil
  end
  local ok, cv = pcall(ui.ExtraCanvas, vec2(w, h), mips or 1)
  if not ok or not cv then
    return nil
  end
  pcall(function()
    cv:clear(rgbm(0, 0, 0, 0))
  end)
  return cv
end

-- Peintre : texture, coin monde (x0, z0), m/px, triangles à peindre (list : indices ; nil : tous), avancement.
local function painter(x0, z0, x1, z1, mpp, list, mips)
  local w = math.max(1, math.ceil((x1 - x0) / mpp))
  local h = math.max(1, math.ceil((z1 - z0) / mpp))
  local cv = canvas(w, h, mips)
  if not cv then
    return nil
  end
  return {
    cv = cv,
    w = w,
    h = h,
    x0 = x0,
    z0 = z0,
    x1 = x0 + w * mpp,
    z1 = z0 + h * mpp,
    mpp = mpp,
    list = list,
    pos = 0,
  }
end

-- Un sommet élargi de SEAM_PX à partir du centre (gx, gy) du triangle.
local function out(v, x, y, gx, gy)
  local dx, dy = x - gx, y - gy
  local d = math.sqrt(dx * dx + dy * dy)
  if d > 1e-6 then
    x, y = x + dx / d * M.SEAM_PX, y + dy / d * M.SEAM_PX
  end
  v:set(x, y)
end

-- Peint le lot suivant ; renvoie vrai quand tout est peint.
local function step(p, map)
  local total = p.list and #p.list or map.n
  if p.pos >= total then
    return true
  end
  local X, C, cols = map.X, map.C, palette()
  local x0, z0, k = p.x0, p.z0, 1 / p.mpp
  v1, v2, v3 = v1 or vec2(), v2 or vec2(), v3 or vec2()
  local last = math.min(total, p.pos + M.BATCH)
  local t0 = clock()
  p.cv:update(function()
    for j = p.pos + 1, last do
      if (j - p.pos) % M.BATCH_CHECK == 0 and clock() - t0 > M.BATCH_S then
        last = j - 1
        break
      end
      local t = p.list and p.list[j] or (j - 1)
      local o = t * 6
      local ax, ay = (X[o] - x0) * k, (X[o + 1] - z0) * k
      local bx, by = (X[o + 2] - x0) * k, (X[o + 3] - z0) * k
      local cx, cy = (X[o + 4] - x0) * k, (X[o + 5] - z0) * k
      local gx, gy = (ax + bx + cx) / 3, (ay + by + cy) / 3
      out(v1, ax, ay, gx, gy)
      out(v2, bx, by, gx, gy)
      out(v3, cx, cy, gx, gy)
      ui.drawTriangleFilled(v1, v2, v3, cols[C[t]])
    end
  end)
  p.pos = last
  if last >= total then
    pcall(function()
      p.cv:mipsUpdate()
    end)
    return true
  end
  return false
end

-- Pose une texture sous la vue : ses quatre coins monde passent par view:toScreen (rotation et zoom compris).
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

-- Zone monde visible (emprise des quatre coins de la vue).
local function visible(view)
  local x0, z0, x1, z1 = math.huge, math.huge, -math.huge, -math.huge
  local xs, ys = { view.x, view.x + view.w }, { view.y, view.y + view.h }
  for k = 0, 3 do
    local wx, wz = view:toWorld(xs[k % 2 + 1], ys[math.floor(k / 2) + 1])
    x0, z0, x1, z1 = math.min(x0, wx), math.min(z0, wz), math.max(x1, wx), math.max(z1, wz)
  end
  return x0, z0, x1, z1
end

-- Tracé direct des triangles visibles. Renvoie faux si la zone en compte trop (on garde les textures).
local function vector(view, map, vx0, vz0, vx1, vz1)
  local cell = ts.CELL_M
  local ckey = ('%d|%d|%d|%d'):format(
    math.floor(vx0 / cell),
    math.floor(vz0 / cell),
    math.floor(vx1 / cell),
    math.floor(vz1 / cell)
  )
  if ckey ~= S.vecKey then
    -- Estimation avant de construire la liste : nombre de triangles des cases touchées.
    local n = #map.big
    for ix = math.floor(vx0 / cell), math.floor(vx1 / cell) do
      for iz = math.floor(vz0 / cell), math.floor(vz1 / cell) do
        local list = map.cells[ts.cellKey(ix, iz)]
        n = n + (list and #list or 0)
      end
    end
    S.vecKey = ckey
    S.vecList = n <= M.VECTOR_MAX * 2 and ts.query(map, vx0, vz0, vx1, vz1) or nil
  end
  local list = S.vecList
  if not list or #list > M.VECTOR_MAX then
    return false
  end
  local t0 = clock()
  local sk, ox, oy = draw.transform()
  local rot = view.rot or 0
  local co, si = math.cos(rot) * view.k * sk, math.sin(rot) * view.k * sk
  local bx, by = (view.x + view.w / 2) * sk + ox, (view.y + view.h / 2) * sk + oy
  local cx, cz = view.cx, view.cz
  local X, C, cols = map.X, map.C, palette()
  local e = M.VECTOR_SEAM_PX
  local l, r = view.x * sk + ox - 2, (view.x + view.w) * sk + ox + 2
  local top, bot = view.y * sk + oy - 2, (view.y + view.h) * sk + oy + 2
  v1, v2, v3 = v1 or vec2(), v2 or vec2(), v3 or vec2()
  for j = 1, #list do
    local t = list[j]
    local o = t * 6
    local dx, dz = X[o] - cx, X[o + 1] - cz
    local ax, ay = bx + dx * co - dz * si, by + dx * si + dz * co
    dx, dz = X[o + 2] - cx, X[o + 3] - cz
    local px, py = bx + dx * co - dz * si, by + dx * si + dz * co
    dx, dz = X[o + 4] - cx, X[o + 5] - cz
    local qx, qy = bx + dx * co - dz * si, by + dx * si + dz * co
    -- Hors de l'écran : pas tracé.
    if
      not (
        (ax < l and px < l and qx < l)
        or (ax > r and px > r and qx > r)
        or (ay < top and py < top and qy < top)
        or (ay > bot and py > bot and qy > bot)
      )
    then
      local gx, gy = (ax + px + qx) / 3, (ay + py + qy) / 3
      local d = math.sqrt((ax - gx) ^ 2 + (ay - gy) ^ 2)
      if d > 1e-6 then
        ax, ay = ax + (ax - gx) / d * e, ay + (ay - gy) / d * e
      end
      d = math.sqrt((px - gx) ^ 2 + (py - gy) ^ 2)
      if d > 1e-6 then
        px, py = px + (px - gx) / d * e, py + (py - gy) / d * e
      end
      d = math.sqrt((qx - gx) ^ 2 + (qy - gy) ^ 2)
      if d > 1e-6 then
        qx, qy = qx + (qx - gx) / d * e, qy + (qy - gy) / d * e
      end
      v1:set(ax, ay)
      v2:set(px, py)
      v3:set(qx, qy)
      ui.drawTriangleFilled(v1, v2, v3, cols[C[t]])
    end
  end
  -- Garde-fou : tracé trop lent plusieurs images de suite → seuil abaissé pour la session.
  if clock() - t0 > M.VECTOR_BUDGET_S then
    S.slow = (S.slow or 0) + 1
    if S.slow >= M.VECTOR_SLOW_FRAMES and M.VECTOR_MAX > M.VECTOR_MIN then
      M.VECTOR_MAX = math.max(M.VECTOR_MIN, math.floor(#list * 0.7))
      S.slow = 0
      log.info('surfaces.vectorMax', { max = M.VECTOR_MAX })
    end
  else
    S.slow = 0
  end
  return true
end

-- Couleurs des anneaux du halo : du fond de la carte (extérieur) à l'herbe (intérieur).
local function ringColors(K)
  local a, b = c.bgField, c.surfGrass
  local cols = {}
  for k = 1, K do
    local t = (k / K) ^ 0.8
    cols[k] = rgbm(a.r + (b.r - a.r) * t, a.g + (b.g - a.g) * t, a.b + (b.b - a.b) * t, 1)
  end
  return cols
end

-- Couche douce : peintre (emprise du halo et du sable, plus une marge pour le flou).
local function softPainter(map)
  local box = map.softBox
  if not box or box[1] > box[3] or box[2] > box[4] then
    return nil
  end
  local m = M.SOFT_MARGIN_M
  local x0, z0, x1, z1 = box[1] - m, box[2] - m, box[3] + m, box[4] + m
  local ext = math.max(x1 - x0, z1 - z0)
  local area = (x1 - x0) * (z1 - z0)
  local mpp = math.max(M.SOFT_MIN_MPP, ext / M.SOFT_MAX_PX, math.sqrt(area / M.SOFT_MAX_AREA))
  local p = painter(x0, z0, x1, z1, mpp, nil)
  if p then
    p.cols = ringColors(M.HALO_RINGS)
  end
  return p
end

-- Peint le lot suivant de la couche douce (anneaux du halo, du plus large au plus étroit, puis sable) ; à la
-- fin, remplace la texture par sa version floutée. Renvoie vrai quand tout est fait.
local function stepSoft(p, map)
  if p.done then
    return true
  end
  local halo, soft = map.halo, map.soft
  local K = M.HALO_RINGS
  local nh = halo and halo.n or 0
  local nr = K * nh
  local total = nr + (soft and soft.n or 0)
  local band, k = ts.HALO_BAND_M, 1 / p.mpp
  local x0, z0 = p.x0, p.z0
  local sand = c.surfSand
  v1, v2, v3 = v1 or vec2(), v2 or vec2(), v3 or vec2()
  if p.pos < total then
    local last = math.min(total, p.pos + M.BATCH)
    local t0 = clock()
    p.cv:update(function()
      for j = p.pos, last - 1 do
        if (j - p.pos) % M.BATCH_CHECK == M.BATCH_CHECK - 1 and clock() - t0 > M.BATCH_S then
          last = j
          break
        end
        if j < nr then
          local ring, b = math.floor(j / nh), j % nh
          local o = b * 3
          local r = (halo.X[o + 2] + band * (K - ring) / K) * k
          v1:set((halo.X[o] - x0) * k, (halo.X[o + 1] - z0) * k)
          ui.drawCircleFilled(v1, r, p.cols[ring + 1], math.max(12, math.min(48, math.ceil(r * 0.5))))
        else
          local o = (j - nr) * 6
          local X = soft.X
          local ax, ay = (X[o] - x0) * k, (X[o + 1] - z0) * k
          local bx, by = (X[o + 2] - x0) * k, (X[o + 3] - z0) * k
          local cx, cy = (X[o + 4] - x0) * k, (X[o + 5] - z0) * k
          local gx, gy = (ax + bx + cx) / 3, (ay + by + cy) / 3
          out(v1, ax, ay, gx, gy)
          out(v2, bx, by, gx, gy)
          out(v3, cx, cy, gx, gy)
          ui.drawTriangleFilled(v1, v2, v3, sand)
        end
      end
    end)
    p.pos = last
    if last < total then
      return false
    end
  end
  -- Flou : nouvelle texture remplie par la version floutée de la première, qui est libérée.
  local blurred = canvas(p.w, p.h, M.OVERVIEW_MIPS)
  local ok = blurred
    and pcall(function()
      blurred:gaussianBlurFrom(p.cv, M.SOFT_BLUR)
      blurred:mipsUpdate()
    end)
  if ok then
    dispose(p.cv)
    p.cv = blurred
  else
    dispose(blurred)
    pcall(function()
      p.cv:mipsUpdate()
    end)
  end
  p.done = true
  return true
end

---État du fond pour un résultat de mesure des bords réels : 'loading', 'ready' ou 'none'.
---@param re table?
---@return string
function M.state(re)
  if not re or not re.index then
    return 'none'
  end
  if S.re == re and S.failed then
    return 'none'
  elseif S.re == re and S.map then
    local softDone = not S.soft or S.soft.done
    return (softDone and (S.map.n == 0 or (S.ov and S.ov.pos >= S.map.n))) and 'ready' or 'loading'
  end
  return 'loading'
end

---Dessine le fond de carte dans la vue (à appeler après le fond uni, avant les lignes).
---@param view view2d.View
---@param re table   -- résultat de track_edges.compute (index, keys, origin)
function M.draw(view, re)
  if not (ui and ui.ExtraCanvas and ui.drawImageQuad) or not re or not re.index then
    return
  end
  if S.re ~= re then
    M.reset()
    S.re = re
    S.job = jobs.start('surfaces', function()
      return ts.build(re.index, re.keys or {}, re.origin)
    end)
    S.job.onDone = function(j)
      if j.ok then
        S.map = j.result
      else
        S.failed = true
      end
      S.job = nil
    end
  end
  if S.job then
    jobs.stepAll({ S.job })
    return
  end
  local map = S.map
  if S.failed or not map then
    return
  end
  -- Couche douce d'abord (herbe, sable), sous tout le reste.
  if S.soft == nil then
    S.soft = softPainter(map) or false
    S.softT0 = clock()
  end
  if S.soft then
    if not S.soft.done then
      if not stepSoft(S.soft, map) then
        return
      end
      log.info('surfaces.soft', { s = clock() - S.softT0, mpp = S.soft.mpp })
    end
    blit(view, S.soft)
  end
  if map.n == 0 then
    return
  end
  -- Vue d'ensemble.
  if not S.ov then
    local ext = math.max(map.x1 - map.x0, map.z1 - map.z0)
    local area = math.max(1, (map.x1 - map.x0) * (map.z1 - map.z0))
    local mpp = math.max(M.OVERVIEW_MIN_MPP, ext / M.OVERVIEW_MAX_PX, math.sqrt(area / M.OVERVIEW_MAX_AREA))
    S.ov = painter(map.x0, map.z0, map.x1, map.z1, mpp, nil, M.OVERVIEW_MIPS)
    if not S.ov then
      S.failed = true
      log.warn('surfaces.overviewFailed', { mpp = mpp })
      return
    end
    S.ov.t0 = clock()
    log.info('surfaces.overview', { mpp = mpp, tris = map.n })
  end
  local busy = not step(S.ov, map)
  if not busy and S.ov.t0 then
    log.info('surfaces.overviewDone', { s = clock() - S.ov.t0 })
    S.ov.t0 = nil
  end
  -- Tracé direct dès que la vue d'ensemble serait agrandie et que la zone visible est assez petite.
  local pxPerM0 = view.k * scale.k
  if not busy and pxPerM0 > 1 / S.ov.mpp then
    local vx0, vz0, vx1, vz1 = visible(view)
    if vector(view, map, vx0, vz0, vx1, vz1) then
      return
    end
  end
  blit(view, S.ov)
  -- Détail : seulement si la vue d'ensemble est trop grossière pour le zoom, et vue immobile.
  local pxPerM = view.k * scale.k
  local key = ('%.3f|%.3f|%.5f|%.4f|%.1f|%.1f'):format(view.cx, view.cz, view.k, view.rot or 0, view.w, view.h)
  local now = clock()
  if key ~= S.viewKey then
    S.viewKey, S.viewSince = key, now
  end
  if not busy and not S.detFailed and pxPerM > M.DETAIL_GAIN / S.ov.mpp then
    local vx0, vz0, vx1, vz1 = visible(view)
    local mw, mz = (vx1 - vx0) * M.DETAIL_MARGIN, (vz1 - vz0) * M.DETAIL_MARGIN
    local x0, z0, x1, z1 = vx0 - mw, vz0 - mz, vx1 + mw, vz1 + mz
    -- Finesse visée, même règle pour décider de repeindre et pour peindre (texture plafonnée à DETAIL_MAX_PX).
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
      S.pending = painter(x0, z0, x1, z1, mpp, ts.query(map, x0, z0, x1, z1))
      S.detFailed = S.pending == nil
      S.logged = (S.logged or 0) + 1
      if S.detFailed then
        log.warn('surfaces.detailFailed', { mpp = mpp })
      elseif S.logged <= M.LOG_DETAILS then
        S.pending.t0 = now
        log.info('surfaces.detail', { mpp = mpp, tris = #S.pending.list })
      end
    end
    if S.pending and step(S.pending, map) then
      if S.pending.t0 then
        log.info('surfaces.detailDone', { s = clock() - S.pending.t0 })
      end
      dispose(S.det and S.det.cv)
      S.det, S.pending = S.pending, nil
    end
    if S.det then
      blit(view, S.det)
    end
  end
end

---Éléments de légende du fond ({ couleur, libellé, épaisseur }).
---@param t fun(key:string):string
---@return table[]
function M.legend(t)
  return {
    { c.kerbRed, t('map.legend.kerb'), 4 },
    { c.surfGreen, t('map.legend.runoff'), 6 },
  }
end

return M
