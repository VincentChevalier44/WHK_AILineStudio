-- Windows, LuaJIT. Lit l’installation réelle, sans API d’écriture ni modification des tracés.
-- luajit tests/diagnose_readonly.lua "D:\...\assettocorsa\content\tracks"
package.path = './?.lua;' .. package.path
local scan = require('src/core/track_scan')
local diagnostics = require('src/core/diagnostics')
local workspace = require('src/core/workspace')
local realfs = require('tests/realfs')
local root = assert(arg[1], 'content/tracks')
realfs.install()
local layouts = scan.listAll(root)
assert(#layouts > 0, 'aucun tracé')
local failures, count, complete, lines, worst = 0, {}, 0, 0, 0
local routes = 0
local function analyse(layout)
  local loaded = scan.load(layout)
  local ws = workspace.new({ loaded = loaded, layout = layout, readOnly = true },
    { f1 = true, gt3 = true, touring = true })
  local result = workspace.analyse(ws)
  if loaded.fast and loaded.fast.pointToPoint then
    local line = result.ctx.fast
    assert(not line.closed and line.total == line.s[line.n - 1])
    for _, p in ipairs(result.problems) do assert(p.id ~= 'D01', 'raccord fictif') end
    routes = routes + 1
    print('A2B', layout.circuit, layout.layout, math.floor(line.total + 0.5))
  end
  local missing = {}
  for _, item in ipairs(result.skipped) do
    local reason = item.reason
    assert(reason and reason.key, item.id)
    if reason.key == 'diag.common.error' or reason.key == 'diag.common.unavailable' then
      error(item.id .. ' ' .. (reason.params and reason.params.message or reason.key))
    end
    missing[item.id] = true
  end
  assert(result.checked + #result.skipped == #diagnostics.IDS and #result.failed == 0)
  assert(result.score and result.score >= 0 and result.score <= 100, 'score incorrect')
  for _, p in ipairs(result.problems) do
    assert(p.id and p.uid and (not p.s or math.abs(p.s) < math.huge), 'problème invalide')
  end
  for _, id in ipairs(diagnostics.IDS) do
    count[id] = (count[id] or 0) + (missing[id] and 0 or 1)
  end
  if loaded.fast and loaded.pit then complete = complete + 1 end
  if loaded.fast then lines = lines + 1 end
  return result.checked, #result.problems, result.score
end
for _, layout in ipairs(layouts) do
  local start = os.clock()
  local ok, checked, findings, score = xpcall(function() return analyse(layout) end, debug.traceback)
  local elapsed = os.clock() - start
  local key = layout.circuit .. '/' .. layout.layout
  if not ok then
    failures = failures + 1
    print('FAIL', key, checked)
  else
    print('OK', key, checked, findings, score, ('%.3f'):format(elapsed))
  end
  worst = math.max(worst, elapsed)
  collectgarbage('collect')
  io.flush()
end
for _, id in ipairs(diagnostics.IDS) do print(id, count[id] or 0) end
print('A2B total', routes)
print('layouts', #layouts, 'fast', lines, 'fast+pit', complete, 'failures', failures, 'max', worst)
assert(failures == 0, 'diagnostics incomplets')
