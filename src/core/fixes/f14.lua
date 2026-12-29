-- Demander la reconstruction au moment de la sérialisation. Un aperçu
-- ou un clic dans le diagnostic ne lance jamais un calcul de grille complet.
local M={}
function M.apply(bundle,p)
  local key=p.file=='pit_lane' and 'pit' or 'fast'
  local doc=bundle[key]
  if not require('src/core/grid').issue(doc) then return nil end
  local out=require('src/core/fixes/hints_edit').shallow(bundle)
  local copy=require('src/core/spline_io').clone(doc)
  copy.gridSrc,copy.gridOffset=nil,nil
  out[key]=copy
  return out,{files={p.file},geometryChanged=false,pointCountChanged=false}
end
return M
