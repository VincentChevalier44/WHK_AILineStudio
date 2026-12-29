-- Structure des sections et géométrie des zones, y compris au passage de la ligne.
local drs=require('src/core/drs_io')
local M={}
function M.check(_,ctx)
  local z=ctx.drs or {}
  local why=ctx.errors and ctx.errors.drs and 'read' or ctx.drsIssue
  if not why and not drs.valid(z,ctx.fast and ctx.fast.closed) then why='span' end
  if not why then
    for i,v in ipairs(z) do
      if v.index and v.index~=i-1 then why='number';break end
    end
  end
  if not why then return {} end
  return {{file='drs_zones',severity='review',detail={key='diag.D18.'..why},metrics={count=#z}}}
end
return M
