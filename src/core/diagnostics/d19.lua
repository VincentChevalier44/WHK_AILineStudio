-- Données de conduite physiquement impossibles, indépendamment du profil de vitesse théorique.
local F=require('src/core/spline_io').F
local platform=require('src/core/platform')
local M={}
function M.check(_,ctx)
  local out={}
  for _,key in ipairs({'fast','pit'}) do
    local l=ctx[key]
    if l then
      local first,n=nil,0
      for i=0,l.n-1 do
        local v=l.doc.extra[i].v
        local a,b,s=v[F.gas],v[F.brake],v[F.speed]
        if not (a>=0 and a<=1 and b>=0 and b<=1 and s>=0 and s<math.huge) then
          first=first or i
          n=n+1
        end
        if i%2048==0 then platform.yield() end
      end
      if first then
        out[#out+1]={fixId='F19',safe=false,severity='review',file=key..'_lane',
          where={sFrom=l.s[first],sTo=l.s[first+1]},
          detail={key='diag.D19.detail',params={n=n}},metrics={count=n}}
      end
    end
  end
  if not ctx.fast and not ctx.pit then return nil,{key='diag.common.noFast'} end
  return out
end
return M
