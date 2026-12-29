-- Inventaire à la demande. Aucune écriture ni parcours récursif des contenus de mods.
local paths=require('src/core/paths')
local platform=require('src/core/platform')
local ini=require('src/core/ini_io')
local M={}
local function inspect(text,name)
  if not text then return false end
  local doc=ini.parse(text)
  local n,keys=0,{}
  if name=='surfaces.ini' then
    for _,s in ipairs(ini.sections(doc)) do
      if s.name:upper():match('^SURFACE_%d+$') then
        local k=(ini.get(doc,s.name,'KEY') or ''):upper()
        local v=tonumber(ini.get(doc,s.name,'IS_VALID_TRACK') or '')
        local friction=tonumber(ini.get(doc,s.name,'FRICTION') or '')
        if k=='' or keys[k] or not friction or friction<0 or (v~=1 and v~=0) then return false end
        keys[k]=true
        n=n+1
      end
    end
  elseif name=='map.ini' then
    return (tonumber(ini.get(doc,'PARAMETERS','SCALE_FACTOR') or '') or 0)>0
      and tonumber(ini.get(doc,'PARAMETERS','X_OFFSET') or '')~=nil
      and tonumber(ini.get(doc,'PARAMETERS','Z_OFFSET') or '')~=nil
  elseif name=='sections.ini' then
    for _,s in ipairs(ini.sections(doc)) do
      local a=tonumber(ini.get(doc,s.name,'IN') or '')
      local b=tonumber(ini.get(doc,s.name,'OUT') or '')
      if a or b then
        if not (a and b and a>=0 and a<=1 and b>=0 and b<=1 and a~=b) then return false end
        n=n+1
      end
    end
  else
    for _,s in ipairs(ini.sections(doc)) do
      if s.name:upper():match('^MODEL_%d+$') and ini.get(doc,s.name,'FILE') then n=n+1 end
    end
  end
  return n>0
end
-- Fractional IN/OUT intervals can cross the timing line.
function M.sections(layout)
  local path=paths.join(layout.dir,'data','sections.ini')
  local size=path and platform.fileSize(path)
  if not size and layout.layout and layout.layout~='' then
    path=paths.join(paths.dirname(layout.dir),'data','sections.ini')
    size=path and platform.fileSize(path)
  end
  local result={}
  if not size or size>1048576 then return result end
  local doc=ini.parse(platform.readFile(path) or '')
  for i,s in ipairs(ini.sections(doc)) do
    if i>2048 then break end
    local a,b=tonumber(ini.get(doc,s.name,'IN') or ''),tonumber(ini.get(doc,s.name,'OUT') or '')
    local name=ini.get(doc,s.name,'NAME') or ini.get(doc,s.name,'TEXT')
    if a and b and a>=0 and a<=1 and b>=0 and b<=1 and a~=b and name and #name>0 and #name<=120 then
      result[#result+1]={a=a,b=b,name=name:gsub('%c',' ')}
    end
  end
  return result
end

function M.nameAt(sections,f)
  for _,s in ipairs(sections or {}) do
    if s.a<s.b and f>=s.a and f<s.b or s.a>s.b and (f>=s.a or f<s.b) then return s.name end
  end
end

function M.inventory(layout,loaded)
  local dir=layout.dir
  local id=layout.layout or ''
  local root=id=='' and dir or paths.dirname(dir)
  local rows={}
  local function add(name,path,err,check)
    platform.yield()
    local size=path and platform.fileSize(path)
    local bad=size==0 or err and err~='E_ABSENT'
    if size and check then
      if size>1048576 then bad=true
      else
        local ok,valid=pcall(inspect,platform.readFile(path),name)
        if not ok or not valid then bad=true end
      end
    end
    rows[#rows+1]=(bad and '! ' or (size and '+ ' or '— '))..name
  end
  for _,pair in ipairs({{'fast_lane','fastError'},{'pit_lane','pitError'},{'ideal_line','idealError'},
    {'ai_hints','hintsError'},{'drs_zones','drsError'}}) do
    local f=layout.files[pair[1]]
    local err=loaded[pair[2]]
    local closed=not (loaded.fast and loaded.fast.pointToPoint)
    if pair[1]=='drs_zones' and (not require('src/core/drs_io').valid(loaded.drs or {},closed) or
      (loaded.drsDoc and require('src/core/drs_io').inspect(ini.parse(require(
        'src/core/hints_io').write(loaded.drsDoc))))) then err='format' end
    if f then add(paths.basename(f.path),f.path,type(err)=='table' and err.code or err) end
  end
  for _,name in ipairs({'surfaces.ini','map.ini','sections.ini','overlays.ini','cameras.ini',
    'groove.ini','lighting.ini','audio_sources.ini','camera_facing.ini','crowds.ini',
      'reverb.ini','grass_fx.ini','crew.ini'}) do
    local file=paths.join(dir,'data',name)
    local shared=false
    if id~='' and not platform.fileSize(file) then
      local other=paths.join(root,'data',name)
      if platform.fileSize(other) then file,shared=other,true end
    end
    add(name,file,nil,name=='map.ini' or name=='surfaces.ini' or name=='sections.ini')
    if shared then rows[#rows]=rows[#rows]..' (*)' end
  end
  local model='models_'..id..'.ini'
  if id=='' or not platform.fileSize(paths.join(root,model)) then model='models.ini' end
  add(model,paths.join(root,model),nil,true)
  add('map.png',paths.join(dir,'map.png'))
  add('ui_track.json',id=='' and paths.join(root,'ui','ui_track.json') or paths.join(root,'ui',id,'ui_track.json'))
  local uiDir=id=='' and paths.join(root,'ui') or paths.join(root,'ui',id)
  add('outline.png',paths.join(uiDir,'outline.png'))
  add('preview.png',paths.join(uiDir,'preview.png'))
  add('ext_config.ini',paths.join(root,'extension','ext_config.ini'))
  if id~='' then add(id..'/ext_config.ini',paths.join(dir,'extension','ext_config.ini')) end
  for _,file in ipairs(require('src/core/track_scan').AI_AUX) do
    local path=paths.join(dir,'ai',file)
    if path and platform.fileSize(path) then add(file,path) end
  end
  local files,skipped=require('src/core/track_edges').modelFiles(root,layout.circuit,id)
  local re=loaded.realEdges and loaded.realEdges.result
  local failed={}
  for _,name in ipairs(re and re.failedModels or {}) do failed[name]=true end
  for _,file in ipairs(files) do
    local name=paths.basename(file)
    add(name,file,failed[name] or not platform.fileSize(file))
  end
  for _,name in ipairs(skipped) do rows[#rows+1]='! '..name..' (POSITION / ROTATION)' end
  if re then
    local gates={}
    for name in pairs(re.anchors or {}) do
      local n,side=name:match('^AC_TIME_(%d+)_([LR])$')
      if n then gates[n]=gates[n] or {};gates[n][side]=true end
    end
    local total,incomplete=0,0
    for _,g in pairs(gates) do
      total=total+1
      if not g.L or not g.R then incomplete=incomplete+1 end
    end
    rows[#rows+1]=('AC_TIME · %d/%d'):format(total-incomplete,total)
    rows[#rows+1]=('KN5 · %d triangles'):format(re.index.n)
    if re.partial then rows[#rows+1]='! KN5 · '..require('src/i18n/init').t('audit.partial') end
  end
  rows[#rows+1]=('sections.ini · %d'):format(#(loaded.sections or {}))
  return rows
end
return M
