-- Ruptures de la voie ouverte. Ne jamais tester le raccord fictif entre sa fin et son début.
local M={}
function M.check(_,ctx)
  local pit=ctx.pit
  if not pit then return nil,{key='diag.common.noPit'} end
  local out={}
  local threshold=math.max(15,6*pit.total/math.max(1,pit.n-1))
  local n,a,b=0,nil,nil
  for i=0,pit.n-2 do
    local ds=pit:segLen(i)
    if ds<0.001 or ds>threshold then
      n=n+1
      if not a or ds>b then a,b=i,ds end
    end
  end
  if a then
    out[1]={file='pit_lane',severity='review',fixId='F20',safe=b<0.001,where={sFrom=pit.s[a],sTo=pit.s[a+1]},
      metrics={count=n,gap=b},detail={key='diag.D20.detail',params={n=n,gap=b}}}
  end
  return out
end
return M
