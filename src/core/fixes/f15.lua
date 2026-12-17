-- F15 Recalculer les bords (PDR §9, v1.2, problème D15) : sideLeft / sideRight du passage aberrant = distances aux
-- bords réels mesurés sur les maillages physiques du tracé (src/core/track_edges.lua). Jamais sûre : les IA
-- disposent ensuite de la vraie largeur de piste, à vérifier par le test en piste.
--
-- Refus, sans aucune valeur inventée :
--   * bords réels pas encore calculés, indisponibles, ou trop éloignés des bords du fichier sur la partie saine ;
--   * aux deux extrémités du passage (END_CHECK_M de chaque côté), écart médian entre bords réels et bords du
--     fichier au-dessus de END_MEDIAN_MAX_M : la mesure ne raccorde pas au reste de la ligne ;
--   * un seul point du passage sans mesure (aucune interpolation).
-- Seuls sideLeft et sideRight des points du passage changent ; tout le reste du fichier est identique.
local spline = require('src/core/spline_io')
local edit = require('src/core/edit')
local platform = require('src/core/platform')
local te = require('src/core/track_edges')
local hedit = require('src/core/fixes/hints_edit')

local M = {}
local F = spline.F

M.END_CHECK_M = 50 -- m, longueur contrôlée de chaque côté du passage
M.END_MEDIAN_MAX_M = 0.5 -- m, écart médian maximal aux extrémités
M.CHANGE_EPS_M = 1e-4 -- m, en dessous un bord n'est pas modifié
M.YIELD_EVERY = 8 -- points mesurés entre deux points de reprise (chaque mesure sonde deux rayons)

-- Écart médian entre bords réels et bords du fichier sur des points donnés (nil si aucun point comparable).
local function endMedian(re, line, src, list)
  local d = {}
  for q, i in ipairs(list) do
    if q % M.YIELD_EVERY == 0 then
      platform.yield()
    end
    local x, y, z = line:pos(i)
    local nx, nz = line:leftNormal(i)
    local l, r = te.measureAt(re, x, y, z, nx, nz)
    local fl, fr = src[i].v[F.sideLeft], src[i].v[F.sideRight]
    -- Les NaN sont écartés avant le tri (un NaN rend l'ordre incohérent).
    if l and fl == fl then
      d[#d + 1] = math.abs(l - fl)
    end
    if r and fr == fr then
      d[#d + 1] = math.abs(r - fr)
    end
  end
  if #d == 0 then
    return nil
  end
  table.sort(d)
  return d[math.floor(#d / 2) + 1]
end

---Applique F15 (contrat docs/interfaces.md).
---@param bundle table
---@param p table        -- problème D15
---@param ctx table
---@param intensity number?
---@return table? newBundle, table diffOrError
function M.apply(bundle, p, ctx, intensity)
  local rs = ctx.realEdges
  if not rs or rs.state == 'loading' then
    return nil, { key = 'fix.F15.loading' }
  end
  if rs.state ~= 'ready' or not rs.result then
    return nil, rs.err or { key = 'fix.F15.unavailable' }
  end
  local re = rs.result
  if not re.usable then
    return nil, { key = 'fix.F15.poorMatch', params = { median = re.median } }
  end
  local line = ctx.fast
  if not bundle.fast or not line or not p.where then
    return nil, { key = 'fix.F15.noFast' }
  end
  local src = bundle.fast.extra
  local idx = edit.window(line, p.where.sFrom, p.where.sTo)
  if #idx == 0 or #idx >= line.n then
    return nil, { key = 'fix.F15.unavailable' }
  end
  local inside = {}
  for _, i in ipairs(idx) do
    inside[i] = true
  end
  local function outside(list)
    local out = {}
    for _, i in ipairs(list) do
      if not inside[i] then
        out[#out + 1] = i
      end
    end
    return out
  end
  local before = outside(edit.window(line, p.where.sFrom - M.END_CHECK_M, p.where.sFrom))
  local after = outside(edit.window(line, p.where.sTo, p.where.sTo + M.END_CHECK_M))
  local mb, ma = endMedian(re, line, src, before), endMedian(re, line, src, after)
  if not mb or not ma or mb > M.END_MEDIAN_MAX_M or ma > M.END_MEDIAN_MAX_M then
    return nil,
      {
        key = 'fix.F15.endsDisagree',
        params = { before = mb or 0 / 0, after = ma or 0 / 0, max = M.END_MEDIAN_MAX_M },
      }
  end
  local k = math.max(0, math.min(1, intensity or 1))
  local values, missing = {}, 0
  for q, i in ipairs(idx) do
    local x, y, z = line:pos(i)
    local nx, nz = line:leftNormal(i)
    local l, r = te.measureAt(re, x, y, z, nx, nz)
    if not l or not r then
      missing = missing + 1
    else
      values[i] = { l, r }
    end
    if q % M.YIELD_EVERY == 0 then
      platform.yield()
    end
  end
  if missing > 0 then
    return nil, { key = 'fix.F15.unmeasured', params = { n = missing } }
  end
  local doc, first, last
  for _, i in ipairs(idx) do
    local ev0 = src[i].v
    local l0, r0 = ev0[F.sideLeft], ev0[F.sideRight]
    local l1 = l0 + k * (values[i][1] - l0)
    local r1 = r0 + k * (values[i][2] - r0)
    -- Ancienne valeur non finie : remplacée telle quelle (le mélange donnerait NaN).
    if l0 ~= l0 then
      l1 = values[i][1]
    end
    if r0 ~= r0 then
      r1 = values[i][2]
    end
    local changed = math.abs(l1 - l0) > M.CHANGE_EPS_M or math.abs(r1 - r0) > M.CHANGE_EPS_M or l0 ~= l0 or r0 ~= r0
    if changed then
      doc = doc or spline.clone(bundle.fast)
      local ev = doc.extra[i].v
      ev[F.sideLeft], ev[F.sideRight] = l1, r1
      first = first or i
      last = i
    end
  end
  if not doc then
    return nil, { key = 'fix.F15.nothing' }
  end
  local out = hedit.shallow(bundle)
  out.fast = doc
  return out,
    {
      files = { 'fast_lane' },
      sFrom = line.s[first],
      sTo = line.s[last],
      geometryChanged = false,
      pointCountChanged = false,
    }
end

return M
