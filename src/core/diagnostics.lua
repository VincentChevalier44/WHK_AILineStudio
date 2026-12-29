-- Diagnostic (PDR §8, contrat docs/interfaces.md) : contexte, exécution des contrôles D01…D21, note.
-- Pur : aucune lecture ni écriture de fichier ; un contrôle qui échoue est signalé « non évalué », sans arrêter
-- les autres.
local geometry = require('src/core/geometry')
local spline = require('src/core/spline_io')

local M = {}
local F = spline.F

M.IDS = {
  'D01',
  'D02',
  'D03',
  'D04',
  'D05',
  'D06',
  'D07',
  'D08',
  'D09',
  'D10',
  'D11',
  'D12',
  'D13',
  'D14',
  'D15',
  'D16',
  'D17', 'D18', 'D19', 'D20', 'D21',
}
M.WEIGHTS = { grave = 12, review = 6, advice = 3, block = 0, info = 0 } -- points retirés à la note (§8)
M.SEVERITY_ORDER = { block = 1, grave = 2, review = 3, advice = 4, info = 5 }
M.EDGE_CHANGED_M = 0.5 -- m : écart de largeur (gauche ou droite) au-delà duquel les bords courants ont été changés
M.UID_ROUND_M = 10 -- m : l'identifiant stable d'un problème arrondit son abscisse (Ignorer survit aux retouches)

---Module d'un contrôle (nil si absent).
---@param id string
---@return table?
function M.module(id)
  local ok, mod = pcall(require, 'src/core/diagnostics/' .. id:lower())
  if ok and type(mod) == 'table' and type(mod.check) == 'function' then
    return mod
  end
  return nil
end

---Bords de piste de référence, d'après la ligne d'origine et ses champs sideLeft / sideRight (V-03 confirmé).
---margin(x, z) → s, mLeft, mRight : abscisse sur la ligne de référence et distance (m) au bord sideLeft et au
---bord sideRight ; une distance négative signifie « au-delà du bord ».
---@param ref geometry.Line  -- ligne d'origine (fast_lane)
---@return table?
function M.edgesFromSides(ref)
  if not ref or ref.n < 3 then
    return nil
  end
  local e = ref.doc.extra
  -- Bords nuls partout : pas d'information (pit_lane, ideal_line, ligne enregistrée).
  local any = false
  for i = 0, ref.n - 1 do
    if e[i].v[F.sideLeft] > 0 or e[i].v[F.sideRight] > 0 then
      any = true
      break
    end
  end
  if not any then
    return nil
  end
  local edges = { source = 'sides', ref = ref }
  function edges.widthAt(s)
    return ref:extraAt(s, F.sideLeft), ref:extraAt(s, F.sideRight)
  end
  function edges.margin(x, z, y)
    local pr = ref:project(x, z, nil, y)
    if not pr then
      return nil
    end
    local wl, wr = edges.widthAt(pr.s)
    return pr.s, wl - pr.lateral, wr + pr.lateral
  end
  return edges
end

---Contexte du diagnostic.
---@param bundle table                      -- { fast, pit, hints }
---@param loaded table?                     -- track_scan.load (erreurs de lecture, DRS, éléments du jeu)
---@param opts table?  -- origin, originLines, cats, game, edges, centre, calib
---  origin : { fast = doc, pit = doc } d'origine ; cats : catégories cochées ; edges/centre : fournis en jeu.
---@return table
function M.context(bundle, loaded, opts)
  opts = opts or {}
  loaded = loaded or {}
  local ctx = {}
  ctx.fast = bundle.fast and geometry.line(bundle.fast, true) or nil
  ctx.pit = bundle.pit and geometry.line(bundle.pit, false) or nil
  ctx.turns = ctx.fast and ctx.fast.total>0 and ctx.fast:turns() or {}
  ctx.drs = bundle.drs and require('src/core/drs_io').read(require('src/core/hints_io').write(bundle.drs))
    or loaded.drs or {}
  if bundle.drs then
    ctx.drsIssue=require('src/core/drs_io').inspect(require('src/core/ini_io').parse(
      require('src/core/hints_io').write(bundle.drs)))
  end
  ctx.ideal = loaded.ideal
  ctx.errors = {
    drs=loaded.drsError,
    fast = not bundle.fast and (loaded.fastError or { code = 'E_ABSENT' }) or nil,
    pit = not bundle.pit and loaded.pitError or nil,
  }
  local origin = opts.origin or {}
  -- Lignes d'origine : réutilise la vue courante si le document n'a pas changé, ou la vue gardée par l'appelant.
  local cache = opts.originLines or {}
  local function originLine(key, closed)
    local d = origin[key]
    if not d then
      return ctx[key]
    elseif d == bundle[key] then
      return ctx[key]
    elseif cache[key] and cache[key].doc == d then
      return cache[key]
    end
    return geometry.line(d, closed)
  end
  ctx.origin = { fast = originLine('fast', true), pit = originLine('pit', false) }
  -- Ligne d'origine sauvegardée au premier import (D21) : le document de travail part du fichier en jeu, qui peut
  -- déjà avoir été modifié (copie « Spa F1 2026 – WHK »).
  ctx.pristineFast = opts.pristineFast or loaded.pristineFast
  ctx.edges = opts.edges or M.edgesFromSides(ctx.origin.fast) or M.edgesFromSides(ctx.fast)
  -- Distances aux bords recalculées après un déplacement de points (edit.refresh, edges.sideMargin) : bords de
  -- l'origine, sauf là où ceux du document courant en diffèrent de plus de EDGE_CHANGED_M (gauche ou droite) : ils
  -- ont alors été corrigés (F15, F17, marges) et sont gardés. Sans cela, toute retouche ultérieure (F03 sur tout le
  -- tour, lissage, éditeur) défaisait la correction sans bruit : essai en jeu du 18/12/2026, F15 puis F03 sur
  -- Donington GP, bords de 393 m revenus sur 364 points. Dans un trou de la ligne courante (F01), les largeurs
  -- concordent et l'origine reste la référence. Les contrôles (D05, F05, F10, garde de l'éditeur) gardent
  -- edges.margin, d'après l'origine seule.
  if ctx.edges and ctx.edges.ref~=ctx.fast and ctx.edges.source == 'sides'
    and ctx.fast and ctx.fast ~= ctx.origin.fast then
    local cur = M.edgesFromSides(ctx.fast)
    if cur then
      local o = ctx.edges
      local e = {}
      for k, v in pairs(o) do
        e[k] = v
      end
      function e.sideMargin(x, z, y)
        local po, pc = o.ref:project(x, z, nil, y), cur.ref:project(x, z, nil, y)
        if pc then
          local cl, cr = cur.widthAt(pc.s)
          local ol, or_ = nil, nil
          if po then
            ol, or_ = o.widthAt(po.s)
          end
          if not po or math.abs(cl - ol) > M.EDGE_CHANGED_M or math.abs(cr - or_) > M.EDGE_CHANGED_M then
            return pc.s, cl - pc.lateral, cr + pc.lateral
          end
        end
        return o.margin(x, z, y)
      end
      ctx.edges = e
    end
  end
  ctx.centre = opts.centre
  ctx.calib = opts.calib
  -- Bords réels (PDR §7.1) : état de la mesure sur le modèle physique, distinct de ctx.edges (F02, F10).
  ctx.realEdges = opts.realEdges or loaded.realEdges
  local game = opts.game or loaded.game or {}
  local layout = loaded.layout
  ctx.game = {
    pits = game.pits,
    starts = game.starts,
    pitboxesDeclared = game.pitboxesDeclared or (layout and layout.ui and layout.ui.pitboxes) or nil,
    pitSpeedKmh = game.pitSpeedKmh or loaded.pitSpeedKmh
      or require('src/core/diagnostics/d13').DEFAULT_LIMIT_KMH,
    pitSpeedKnown = game.pitSpeedKnown or loaded.pitSpeedKnown or false,
    pitLimiter = game.pitLimiter,
    whiteLines = game.whiteLines,
  }
  ctx.cats = opts.cats or { f1 = false, gt3 = true, touring = false }
  return ctx
end

---Identifiant stable d'un problème.
---@param id string
---@param file string
---@param s number?
---@return string
function M.uid(id, file, s)
  local r = s and math.floor(s / M.UID_ROUND_M + 0.5) * M.UID_ROUND_M or 0
  return ('%s:%s:%d'):format(id, file, r)
end

---Nom du virage contenant s (ou nil).
---@param ctx table
---@param s number
---@return string?
function M.turnName(ctx, s)
  if not ctx.fast or #ctx.turns == 0 then
    return nil
  end
  local t = ctx.fast:turnAt(ctx.turns, s)
  return t and t.name or nil
end

---Fabrique un problème conforme au contrat (champs manquants complétés).
---@param p table
---@param ctx table
---@return table
function M.problem(p, ctx)
  p.where = p.where or {}
  p.where.line = p.where.line or (p.file == 'pit_lane' and 'pit' or 'fast')
  if not p.where.turn and p.where.line == 'fast' and p.where.sFrom then
    p.where.turn = M.turnName(ctx, p.where.sFrom)
  end
  p.uid = p.uid or M.uid(p.id, p.file, p.where.sFrom)
  p.title = p.title or { key = 'diag.' .. p.id .. '.title', params = {} }
  p.metrics = p.metrics or {}
  p.safe = p.safe == true
  return p
end

---Le problème concerne-t-il une des catégories cochées ? (sans catégorie : toujours)
---@param p table
---@param cats table
---@return boolean
function M.visible(p, cats)
  if not p.cats then
    return true
  end
  for _, c in ipairs(p.cats) do
    if cats[c] then
      return true
    end
  end
  return false
end

---Note qualité : 100 − Σ poids, bornée 0–100.
---@param problems table[]
---@return integer
function M.score(problems)
  local s = 100
  for _, p in ipairs(problems) do
    s = s - (M.WEIGHTS[p.severity] or 0)
  end
  return math.max(0, math.min(100, s))
end

---Tri : gravité, puis position.
local function order(a, b)
  local ga, gb = M.SEVERITY_ORDER[a.severity] or 9, M.SEVERITY_ORDER[b.severity] or 9
  if ga ~= gb then
    return ga < gb
  end
  local sa, sb = a.where.sFrom or 0, b.where.sFrom or 0
  if sa ~= sb then
    return sa < sb
  end
  return a.uid < b.uid
end

---Exécute les contrôles. ignored : ensemble d'uid ignorés par l'utilisateur.
---@param bundle table
---@param ctx table
---@param ignored table<string, boolean>?
---@param only string[]?   -- sous-ensemble d'identifiants (tests)
---@return {problems:table[], ignored:table[], skipped:table[], score:integer}
function M.run(bundle, ctx, ignored, only)
  local problems, hidden, skipped = {}, {}, {}
  for _, id in ipairs(only or M.IDS) do
    require('src/core/platform').yield()
    local mod = M.module(id)
    if not mod then
      skipped[#skipped + 1] = { id = id, reason = { key = 'diag.common.unavailable' } }
    else
      local ok, res, why = pcall(mod.check, bundle, ctx)
      if not ok then
        skipped[#skipped + 1] =
          { id = id, reason = { key = 'diag.common.error', params = { message = tostring(res) } } }
      elseif res == nil then
        skipped[#skipped + 1] = { id = id, reason = why or { key = 'diag.common.notEvaluated' } }
      else
        for _, p in ipairs(res) do
          p.id = p.id or id
          M.problem(p, ctx)
          if ignored and ignored[p.uid] then
            hidden[#hidden + 1] = p
          elseif M.visible(p, ctx.cats) then
            problems[#problems + 1] = p
          end
        end
      end
    end
  end
  table.sort(problems, order)
  local failed={}
  for _,q in ipairs(skipped) do
    local k=q.reason and q.reason.key
    if k=='diag.common.error' or k=='diag.common.unavailable' then failed[#failed+1]=q.id end
  end
  return {problems=problems,ignored=hidden,skipped=skipped,failed=failed,
    checked=#(only or M.IDS)-#skipped,score=#failed==0 and M.score(problems) or nil}
end

---Le diagnostic contient-il un problème bloquant pour l'enregistrement (§14 : D01, D05, D08, D14) ?
---@param result table
---@return table[]
function M.blocking(result)
  local out = {}
  local BLOCKING = { D01 = true, D05 = true, D08 = true, D14 = true }
  for _,id in ipairs(result.failed or {}) do
    if BLOCKING[id] then out[#out+1]={id=id,severity='block',title={key='studio.incomplete'}} end
  end
  for _, p in ipairs(result.problems) do
    if BLOCKING[p.id] and (p.id~='D14' or p.severity=='block') then
      out[#out + 1] = p
    end
  end
  return out
end

return M
