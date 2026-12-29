-- Fond de la carte 2D (PDR §10.2b) : route, vibreurs, dégagements, herbe, sable, peints dans des textures CSP
-- (ui.ExtraCanvas) puis posés sous les lignes. Les triangles viennent de src/core/track_surfaces.lua.
--
-- Couche douce (herbe en halo autour du circuit) : une texture peinte une fois, puis floutée
-- (gaussianBlurFrom) ; son contenu n'a pas de bord net, elle reste lisse même très agrandie.
-- Couche nette (route, vibreurs, dégagements verts, sable), deux niveaux selon le zoom :
--   * vue d'ensemble : tout le circuit dans une texture de OVERVIEW_MAX_PX au plus sur le grand côté, peinte une
--     fois, réduite avec ses mipmaps (plus fine que l'écran : bords lisses) ;
--   * détail : la zone visible (plus une marge) dans une texture à la résolution de l'écran, repeinte quand la vue
--     ne bouge plus depuis SETTLE_S et que la vue d'ensemble est trop grossière pour le zoom ;
-- La peinture se fait par lots de BATCH triangles par image pour ne
-- pas figer le jeu. Chaque triangle est élargi de SEAM_PX autour de son centre : sans cela, le lissage des bords
-- d'ImGui laisse des fils clairs entre deux triangles voisins.
-- Sans ui.ExtraCanvas (anciennes versions de CSP, tests hors jeu), le calque ne dessine rien.
local jobs = require('src/core/jobs')
local raster = require('src/ui/map_canvas')
local blit = raster.blit
local log = require('src/core/log')
local scale = require('src/ui/scale')
local theme = require('src/ui/theme')
local ts = require('src/core/track_surfaces')

local M = {}
local c = theme.c

M.OVERVIEW_MAX_PX = 3072 -- px, grand côté de la vue d'ensemble
M.OVERVIEW_MAX_AREA = 6e6 -- px², surface de la vue d'ensemble au plus (mémoire : 4 octets par px, plus les mips)
M.OVERVIEW_MIN_MPP = 0.1 -- m/px, finesse maximale de la vue d'ensemble (petits circuits)
M.DETAIL_MAX_PX = 2048 -- px, grand côté de la texture de détail
M.DETAIL_GAIN = 1.5 -- détail dès que l'écran est 1,5 fois plus fin que la vue d'ensemble
M.DETAIL_MARGIN = 0.25 -- part de la zone visible ajoutée de chaque côté
M.SETTLE_S = 0.18 -- s sans mouvement de la vue avant de repeindre le détail
M.BATCH = 1800 -- triangles peints par image au plus
M.BATCH_S = 0.001 -- s de peinture par image au plus (contrôlé tous les BATCH_CHECK triangles)
M.BATCH_CHECK = 128
M.OVERVIEW_MIPS = 5 -- niveaux de réduction de la vue d'ensemble (bandes de 1 m sans scintillement)
M.COVER_TOL = 1.25 -- écart de finesse accepté entre la texture de détail et celle qu'il faudrait
M.SEAM_PX = 0.5 -- px d'élargissement des triangles
M.JOB_SLICE_S = 0.0012 -- s de construction par image
M.LOG_DETAILS = 5 -- textures de détail notées dans le journal par circuit (essais en jeu)
M.SOFT_MAX_PX = 2048 -- px, grand côté de la couche douce
M.SOFT_MAX_AREA = 4e6 -- px², surface de la couche douce au plus
M.SOFT_MIN_MPP = 0.25 -- m/px, finesse maximale de la couche douce
M.SOFT_BLUR = 15 -- px, noyau du flou (7, 15, 23, 35, 63 ou 127)
M.SOFT_MARGIN_M = 10 -- m ajoutés autour de la couche douce (le flou déborde)
M.HALO_RINGS = 5 -- anneaux du dégradé de l'herbe, du fond vers l'herbe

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
local function painter(x0, z0, x1, z1, mpp, mips)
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

-- CSP rend parfois le canevas sans appeler la fonction de dessin. Garder le
-- même lot pour l'image suivante, puis se rabattre sur le fond disponible.
local function commitBatch(p, drawn, last)
  if drawn then
    p.pos, p.skips = last, nil
    return true
  end
  p.skips = (p.skips or 0) + 1
  if p.skips >= 3 then p.failed = true end
  return false
end

-- Peint le lot suivant ; renvoie vrai quand tout est peint.
local function step(p, map)
  local total = p.total or map.n
  if p.pos >= total then
    return true
  end
  S.cols = S.cols or palette()
  local X, C, cols = map.X, map.C, S.cols
  local x0, z0, k = p.x0, p.z0, 1 / p.mpp
  v1, v2, v3 = v1 or vec2(), v2 or vec2(), v3 or vec2()
  local last = math.min(total, p.pos + M.BATCH)
  local t0 = clock()
  local drawn = false
  local applied = p.cv:update(function()
    for j = p.pos + 1, last do
      if (j - p.pos) % M.BATCH_CHECK == 0 and clock() - t0 > raster.budget(M.BATCH_S) then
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
    drawn = true
  end)
  if not commitBatch(p, drawn and applied ~= false, last) then return false end
  if last >= total then
    pcall(function()
      p.cv:mipsUpdate()
    end)
    return true
  end
  return false
end


local function ringColors(K)
  local a, b = c.bgField, c.surfGrass
  local cols = {}
  for k = 1, K do
    local t = (k / K) ^ 0.8
    cols[k] = rgbm(a.r + (b.r - a.r) * t, a.g + (b.g - a.g) * t, a.b + (b.b - a.b) * t, 1)
  end
  return cols
end

-- Couche douce : peintre (emprise du halo, plus une marge pour le flou).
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

-- Peint le lot suivant de la couche douce (anneaux du halo, du plus large au plus étroit) ; à la
-- fin, remplace la texture par sa version floutée. Renvoie vrai quand tout est fait.
local function stepSoft(p, map)
  if p.done then
    return true
  end
  local halo = map.halo
  local K = M.HALO_RINGS
  local nh = halo and halo.n or 0
  local total = K * nh
  local band, k = ts.HALO_BAND_M, 1 / p.mpp
  local x0, z0 = p.x0, p.z0
  v1 = v1 or vec2()
  if p.pos < total then
    local last = math.min(total, p.pos + M.BATCH)
    local t0 = clock()
    local drawn = false
    local applied = p.cv:update(function()
      for j = p.pos, last - 1 do
        if (j - p.pos) % M.BATCH_CHECK == M.BATCH_CHECK - 1 and clock() - t0 > raster.budget(M.BATCH_S) then
          last = j
          break
        end
        local ring, b = math.floor(j / nh), j % nh
        local o = b * 3
        local r = (halo.X[o + 2] + band * (K - ring) / K) * k
        v1:set((halo.X[o] - x0) * k, (halo.X[o + 1] - z0) * k)
        ui.drawCircleFilled(v1, r, p.cols[ring + 1], math.max(12, math.min(48, math.ceil(r * 0.5))))
      end
      drawn = true
    end)
    if not commitBatch(p, drawn and applied ~= false, last) then return false end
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
    if S.map.n==0 then return 'none' end
    local softDone = not S.soft or S.soft.done
    return (softDone and (S.map.n == 0 or (S.ov and S.ov.pos >= S.map.n))) and 'ready' or 'loading'
  end
  return 'loading'
end

---Triangles classés du circuit (track_surfaces.build), construits en tâche de fond à la première demande ; nil tant
---qu'ils ne sont pas prêts. Sert aussi à la vue réelle (hauteurs).
---@param re table?
---@return track_surfaces.Map?
local frame
function M.beginFrame(dt)
  frame=(frame or 0)+1
  raster.beginFrame(dt)
end
function M.map(re, photo)
  if not re or not re.index then
    return nil
  end
  if S.re ~= re then
    M.reset()
    S.re = re
    S.job = jobs.start('surfaces', function()
      return ts.build(re.index, re.keys or {}, re.origin)
    end)
    S.build = { frames=0, activeMs=0, peakMs=0, source=re.index.n }
  end
  local job = S.job
  if job and (not frame or S.frame~=frame) then
    S.frame=frame
    if photo and not raster.claim(false, true) then return nil end
    local start = clock()
    local finished = job:step(clock, raster.budget(M.JOB_SLICE_S))
    local ms = math.max(0, clock() - start) * 1000
    local build = S.build
    build.frames = build.frames + 1
    build.activeMs, build.peakMs = build.activeMs + ms, math.max(build.peakMs,ms)
    if finished then
      S.job = nil
      if job.ok then
        S.map, build.triangles = job.result, job.result.n
        log.info('surfaces.build', build)
      else
        S.failed = true
        log.warn('surfaces.buildFailed', { detail=job.error })
      end
    end
  end
  return S.map
end

-- Lecture sans démarrer une tâche ni consommer le budget de l'image.
function M.prepared(re)
  if re and S.re==re then return S.map end
end

function M.metrics()
  return S.build
end

---Dessine le fond de carte dans la vue (à appeler après le fond uni, avant les lignes).
---@param view view2d.View
---@param re table   -- résultat de track_edges.compute (index, keys, origin)
---@param softOnly boolean?  -- couche douce seulement (la vue réelle couvre la couche nette)
-- Additional views share the overview. Never advance the painter or
-- invalidate the main map's high-resolution crop for these panels.
function M.cached(view,re,opacity)
  if S.re~=re or not S.ov or S.failed then return end
  blit(view,S.ov,opacity)
  if view.k*scale.k > M.DETAIL_GAIN/S.ov.mpp then
    if S.det then blit(view,S.det,opacity) end
    if S.pending and S.pending.pos>0 then blit(view,S.pending,opacity) end
  end
end

function M.draw(view, re, softOnly, photo)
  if not (ui and ui.ExtraCanvas and ui.drawImageQuad) or not re or not re.index then
    return
  end
  local map = M.map(re, photo)
  if S.failed or not map then
    return
  end
  -- Une texture stable ne réserve pas de temps de peinture. La photo peut alors
  -- avancer même sur une image lente, sans dépasser une capture par image.
  local settled = S.ov and S.ov.pos >= map.n and (S.soft == false or S.soft and S.soft.done)
    and raster.settled(S, view)
  if settled or not raster.claim(false, photo) then
    if S.soft and S.soft.done then blit(view,S.soft) end
    if not softOnly then M.cached(view,re) end
    return
  end
  -- Couche douce d'abord (herbe, sable), sous tout le reste.
  if S.soft == nil and (softOnly or map.n==0 or (S.ov and S.ov.pos>=map.n)) then
    S.soft = softPainter(map) or false
    S.softT0 = clock()
  end
  local paintingHalo = S.soft and not S.soft.done
  if S.soft then
    if paintingHalo then
      local ok,done=pcall(stepSoft,S.soft,map)
      if not ok or S.soft.failed then
        dispose(S.soft.cv)
        S.soft=false
        log.warn('surfaces.haloSkipped',{detail=tostring(done)})
      elseif done then
        log.info('surfaces.soft',{s=clock()-S.softT0,mpp=S.soft.mpp})
      end
    end
    if S.soft and S.soft.done then blit(view,S.soft) end
  end
  if map.n == 0 or softOnly then
    return
  end
  -- Vue d'ensemble.
  if not S.ov then
    local ext = math.max(map.x1 - map.x0, map.z1 - map.z0)
    local area = math.max(1, (map.x1 - map.x0) * (map.z1 - map.z0))
    local mpp = math.max(M.OVERVIEW_MIN_MPP, ext / M.OVERVIEW_MAX_PX, math.sqrt(area / M.OVERVIEW_MAX_AREA))
    S.ov = painter(map.x0, map.z0, map.x1, map.z1, mpp, M.OVERVIEW_MIPS)
    if not S.ov then S.ov=painter(map.x0,map.z0,map.x1,map.z1,mpp*2,1) end
    if not S.ov then
      S.failed = true
      log.warn('surfaces.overviewFailed', { mpp = mpp })
      return
    end
    S.ov.t0 = clock()
    log.info('surfaces.overview', { mpp = mpp, tris = map.n })
  end
  -- Le halo et le détail se partagent le même budget de dessin.
  if paintingHalo and S.ov.pos >= map.n then
    M.cached(view,re)
    return
  end
  local busy = not step(S.ov, map)
  if S.ov.failed then
    dispose(S.ov.cv)
    S.ov, S.failed = nil, true
    log.warn('surfaces.overviewFailed', { detail = 'canvas unavailable' })
    return
  end
  if busy and (not S.ov.mip or S.ov.pos-S.ov.mip>15000) then
    pcall(function() S.ov.cv:mipsUpdate() end)
    S.ov.mip=S.ov.pos
  end
  if not busy and S.ov.t0 then
    log.info('surfaces.overviewDone', { s = clock() - S.ov.t0 })
    S.ov.t0 = nil
  end
  blit(view, S.ov)
  -- Détail : seulement si la vue d'ensemble est trop grossière pour le zoom, et vue immobile.
  local create, keep, x0, z0, x1, z1, mpp, now = raster.crop(S, view, M)
  if S.pending and not keep then dispose(S.pending.cv); S.pending=nil end
  if not busy and create ~= nil then
    if create and not S.pending then
      local p = painter(x0, z0, x1, z1, mpp)
      S.pending, S.detFailed = p, p == nil
      if not p then
        log.warn('surfaces.detailFailed', { mpp = mpp })
      else
        S.logged = (S.logged or 0) + 1
        if S.logged <= M.LOG_DETAILS then p.t0 = now end
        p.selection = jobs.start('surfaceQuery', function()
          -- L'agrandissement anti-fissures déborde d'une fraction de pixel.
          local pad = M.SEAM_PX * mpp
          p.list, p.total = ts.query(map, p.x0 - pad, p.z0 - pad, p.x1 + pad, p.z1 + pad, true)
        end)
      end
    end
    local pending = S.pending
    if pending and pending.selection then
      local selection = pending.selection
      if selection:step(clock, raster.budget(M.BATCH_S)) then
        pending.selection = nil
        if not selection.ok then
          log.warn('surfaces.queryFailed', { message = selection.error })
          dispose(pending.cv)
          S.detFailed, S.pending = true, nil
        elseif pending.t0 then
          log.info('surfaces.detail', { mpp = mpp, tris = pending.total })
        end
      end
    elseif pending and step(pending, map) then
      pending.list = nil
      if S.pending.t0 then
        log.info('surfaces.detailDone', { s = clock() - S.pending.t0 })
      end
      dispose(S.det and S.det.cv)
      S.det, S.pending = S.pending, nil
    elseif pending and pending.failed then
      dispose(pending.cv)
      S.pending, S.detFailed = nil, true
      log.warn('surfaces.detailFailed', { detail = 'canvas unavailable' })
    end
    if S.det then blit(view,S.det) end
    if S.pending and S.pending.pos > 0 then blit(view,S.pending) end
  elseif S.pending then
    dispose(S.pending.cv); S.pending=nil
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
