-- Relit les grilles signalées, exerce F14 dans la mémoire du processus et vérifie
-- la relecture. Le dossier du jeu et les fichiers sources restent en lecture seule.
local grid=require('src/core/grid')
local spline=require('src/core/spline_io')
local d14=require('src/core/diagnostics/d14')
local fix=require('src/core/fixes/init')
local plan=require('src/core/save_plan')
local hints=require('src/core/hints_io')
local workspace=require('src/core/workspace')

local file=assert(io.open(assert(arg[1]),'rb'))
local raw=file:read('*a')
file:close()
local doc=assert(spline.read(raw))
local k=arg[1]:match('pit_lane') and 'pit' or 'fast'
local ws=workspace.new({layout={},loaded={[k]=doc,hints=hints.read(nil),game={}}})
local reason=assert(grid.issue(doc))
local p
for _,candidate in ipairs(d14.check(ws.bundle,{})) do
  if candidate.fixId=='F14' then p=candidate end
end
assert(p and grid.issue(doc)==reason)
local after=assert(fix.apply(p,ws.bundle,{}))
assert(workspace.commit(ws,{key='F14'},after))
assert(not grid.issue(ws.bundle[k]))
assert(workspace.undo(ws))
assert(spline.write(ws.bundle[k])==raw)
assert(workspace.redo(ws))
local t=os.clock()
print('repair',doc.n,reason,#raw)
io.flush()
local out=plan.plan(ws,{passed=function() return true end})
assert(not out.error and #out.gates==0)
local bytes=assert(out.contents[k..'_lane'])
local back=assert(spline.read(bytes))
assert(back.hasGrid==1 and not grid.issue(back))
assert(back.gridOffset==doc.gridOffset)
assert(bytes:sub(1,back.gridOffset)==raw:sub(1,doc.gridOffset))
assert(bytes~=raw and spline.write(doc)==raw)
print('repaired',doc.n,#bytes,os.clock()-t)
