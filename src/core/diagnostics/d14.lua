-- D14 Fichier absent ou illisible (PDR §8, §5.1, §17).
--   fast_lane absent ou illisible → bloquant (pas de correction automatique : « Créer la ligne en roulant »).
--   pit_lane présent mais illisible → bloquant ; pit_lane absent → info (les IA ne s'arrêtent pas aux stands).
-- Les erreurs typées viennent de spline_io.read / track_scan.load (ctx.errors). E_VERSION (autre format de
-- fichier) a son propre texte ; E_ABSENT aussi ; tout autre code est « illisible », avec le code affiché.
local M = {}

M.ABSENT = 'E_ABSENT' -- code d'erreur d'un fichier absent (track_scan)
M.VERSION = 'E_VERSION' -- code d'erreur d'un format non pris en charge (spline_io)

-- Cas de texte d'après le code d'erreur.
local function kind(err)
  local code = err and err.code
  if code == nil or code == M.ABSENT then
    return 'absent'
  elseif code == M.VERSION then
    return 'version'
  end
  return 'unreadable'
end

local function problem(file, key, severity, code)
  local pr = { code = code or M.ABSENT }
  return {
    severity = severity,
    file = file == 'fast' and 'fast_lane' or 'pit_lane',
    where = { sFrom = 0, sTo = 0, line = file },
    metrics = { code = pr.code },
    -- Pas de fixId : la solution est « Créer la ligne en roulant » (PDR §2.2), pas une correction.
    safe = false,
    title = { key = 'diag.D14.' .. file .. '.' .. key .. '.title', params = pr },
    detail = { key = 'diag.D14.' .. file .. '.' .. key .. '.detail', params = pr },
  }
end

---@param bundle table
---@param ctx table
---@return table[]
function M.check(bundle, ctx)
  local out = {}
  local errors = ctx.errors or {}
  if not bundle.fast then
    local e = errors.fast or { code = M.ABSENT }
    out[#out + 1] = problem('fast', kind(e), 'block', e.code)
  end
  if not bundle.pit then
    local e = errors.pit
    local k = kind(e)
    out[#out + 1] = problem('pit', k, k == 'absent' and 'info' or 'block', e and e.code)
  end
  local grid=require('src/core/grid')
  for _,key in ipairs({'fast','pit'}) do
    local issue=grid.issue(bundle[key])
    if issue then
      local file=key..'_lane'
      out[#out+1]={file=file, severity='review', fixId='F14', safe=false, metrics={issue=issue},
        where={line=key,sFrom=0,sTo=0}, uid='D14.grid.'..file,
        title={key='diag.D14.grid.title',params={file=file..'.ai'}},
        detail={key='diag.D14.grid.detail'}}
    end
  end
  if grid.issue(ctx.ideal) then
    out[#out+1]={file='ideal_line', severity='info', safe=false, where={line='fast',sFrom=0,sTo=0},
      uid='D14.grid.ideal_line', title={key='diag.D14.grid.title',params={file='ideal_line.ai'}},
      detail={key='diag.D14.grid.ideal'}}
  end
  return out
end

return M
