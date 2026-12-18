-- Fond de la carte 2D (PDR §10.2b) : route, vibreurs, dégagements, herbe, sable, peints dans des textures CSP
-- (ui.ExtraCanvas) puis posés sous les lignes. Les triangles viennent de src/core/track_surfaces.lua.
--
-- Deux textures :
--   * vue d'ensemble : tout le circuit, OVERVIEW_MAX_PX au plus sur le grand côté, peinte une fois ;
--   * détail : la zone visible (plus une marge) à la résolution de l'écran, repeinte quand la vue ne bouge plus
--     depuis SETTLE_S et que la vue d'ensemble est trop grossière pour le zoom.
-- Le peinture se fait par lots de BATCH triangles par image (une texture n'est pas effacée par update()), pour ne
-- pas figer le jeu. Chaque triangle est élargi de SEAM_PX autour de son centre : sans cela, le lissage des bords
-- d'ImGui laisse des fils clairs entre deux triangles voisins.
-- Sans ui.ExtraCanvas (anciennes versions de CSP, tests hors jeu), le calque ne dessine rien.
local draw = require('src/ui/draw')
local jobs = require('src/core/jobs')
local scale = require('src/ui/scale')
local theme = require('src/ui/theme')
local ts = require('src/core/track_surfaces')

local M = {}
local c = theme.c

M.OVERVIEW_MAX_PX = 2048 -- px, grand côté de la vue d'ensemble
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
  for _, k in ipairs({ 'ov', 'det', 'pending' }) do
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
  return { cv = cv, x0 = x0, z0 = z0, x1 = x0 + w * mpp, z1 = z0 + h * mpp, mpp = mpp, list = list, pos = 0 }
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
  local t0 = os.clock()
  p.cv:update(function()
    for j = p.pos + 1, last do
      if (j - p.pos) % M.BATCH_CHECK == 0 and os.clock() - t0 > M.BATCH_S then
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
    return (S.map.n == 0 or (S.ov and S.ov.pos >= S.map.n)) and 'ready' or 'loading'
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
  if S.failed or not map or map.n == 0 then
    return
  end
  -- Vue d'ensemble.
  if not S.ov then
    local ext = math.max(map.x1 - map.x0, map.z1 - map.z0)
    local mpp = math.max(M.OVERVIEW_MIN_MPP, ext / M.OVERVIEW_MAX_PX)
    S.ov = painter(map.x0, map.z0, map.x1, map.z1, mpp, nil, M.OVERVIEW_MIPS)
    if not S.ov then
      S.failed = true
      return
    end
  end
  local busy = not step(S.ov, map)
  blit(view, S.ov)
  -- Détail : seulement si la vue d'ensemble est trop grossière pour le zoom, et vue immobile.
  local pxPerM = view.k * scale.k
  local key = ('%.3f|%.3f|%.5f|%.4f|%.1f|%.1f'):format(view.cx, view.cz, view.k, view.rot or 0, view.w, view.h)
  local now = os.clock()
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
    end
    if S.pending and step(S.pending, map) then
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
