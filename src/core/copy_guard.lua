-- A missing read must never become a deletion. A copy is published only
-- after its selected layout and its managed documents can be reopened.
local fs=require('src/core/platform')
local paths=require('src/core/paths')
local backup=require('src/core/backup')
local versions=require('src/core/versions')
local M={}

local function snapshot(dir)
  local ctx=backup.layout(dir)
  if not ctx then return nil,dir end
  local out={}
  for _,f in ipairs(backup.FILES) do
    local path=ctx.path[f.key]
    local state,err=backup.fileState(path,nil,true)
    if not state or (state.absent and fs.exists(path)) then return nil,err or path end
    out[f.key]=state.data or false
  end
  return out
end

local function models(root,id,sub)
  local ui=sub=='' and paths.join(root,'ui','ui_track.json') or paths.join(root,'ui',sub,'ui_track.json')
  local raw=fs.readFile(ui)
  if not raw or not require('src/core/json').trackName(raw) then return nil,ui end
  local ini=require('src/core/ini_io')
  local config=paths.join(root,sub=='' and 'models.ini' or 'models_'..sub..'.ini')
  if not fs.exists(config) then config=paths.join(root,'models.ini') end
  if not fs.exists(config) then
    local main=paths.join(root,id..'.kn5')
    return (fs.fileSize(main) or 0)>0,main
  end
  local data=fs.readFile(config)
  if not data then return nil,config end
  local doc=ini.parse(data)
  local count=0
  for _,sec in ipairs(ini.sections(doc)) do
    local file=ini.get(doc,sec.name,'FILE')
    if file then
      file=file:gsub('^%s*"',''):gsub('"%s*$',''):gsub('^%.[/\\]','')
      if file:lower():match('%.kn5$') then
        if file:find('^[/\\]') then return nil,file end
        local p=root
        for part in file:gmatch('[^/\\]+') do
          if not paths.checkSegment(part) then return nil,file end
          p=paths.join(p,part)
          if not p or fs.isLink(p) then return nil,file end
        end
        if not paths.checkInside(root,p) or (fs.fileSize(p) or 0)<=0 then return nil,file end
        count=count+1
      end
    end
  end
  return count>0,config
end

function M.save(layout,target,circuit,created,contents,opts,create)
  local dir=circuit and target.layoutDir or target.dir
  local root=circuit and target.dir or target.circuitDir
  local sub=circuit and layout.layout or target.id
  local id=circuit and target.id or layout.circuit
  local function failure(message,key)
    return {ok=false,target=target,error={key=key or 'save.copy.err.write',params={message=tostring(message),left=''}}}
  end
  local src,e=snapshot(layout.dir)
  if not src then return failure(e,'save.copy.err.read') end
  local wanted={}
  for _,f in ipairs(backup.FILES) do
    local v=contents[f.key]
    if v==nil then v=src[f.key] end
    wanted[f.key]=v
  end
  local result
  local function publish()
    if not fs.dirExists(dir) then return failure(dir) end
    local good,why=models(root,id,sub)
    if not good then return failure(why) end
    local current,err=snapshot(dir)
    if not current then return failure(err,'save.copy.err.read') end
    local delta,extras={},{}
    for _,f in ipairs(backup.FILES) do
      local k=f.key
      if current[k]~=wanted[k] then
        if wanted[k]==false and contents[k]~=false then
          if created or not opts.removeExtra or opts.removeExtra[k]~=fs.sha256(current[k]) then
            extras[#extras+1]=f.name
          end
        end
        delta[k]=wanted[k]
      end
    end
    if #extras>0 then
      local r=failure(table.concat(extras,', '),'studio.extraFiles')
      if not created then
        r.extra={}
        for k,v in pairs(delta) do if v==false then r.extra[k]=fs.sha256(current[k]) end end
      end
      return r
    end
    if not created and not next(delta) and not next(contents) and not opts.resetSource then
      return failure('', 'save.err.nothing')
    end
    if opts.active and not opts.active() then return failure('','course.changed') end
    local st,be=backup.open(dir)
    if not st then return failure(be and be.message,'save.copy.err.backup') end
    local res={ok=true,written={}}
    if next(delta) then
      res=versions.save(st,delta,{mode='version',name=opts.name or target.name or target.displayName,
        validate=opts.validate,active=opts.active})
      if not res.ok then return failure(res.error) end
    end
    local actual,err2=snapshot(dir)
    local bad=not actual and (err2 or dir)
    if actual then
      for k,v in pairs(wanted) do if actual[k]~=v then bad=k;break end end
    end
    if not bad and opts.bundle and not require('src/core/save_plan').matchLines(actual,opts.bundle) then
      bad='fast_lane / pit_lane'
    end
    if bad then
      if not created and res.archived then
        local back=versions.restore(st,{id=res.archived.id})
        if not back.ok then bad=tostring(bad)..' / '..tostring(back.error) end
      end
      return failure(bad)
    end
    return {ok=true,created=created,target=target,written=res.written,warn=res.error}
  end
  if created then
    local ok,err=create(function()
      local ran,r=pcall(publish)
      result=ran and r or failure(r)
      return result.ok,result.error
    end)
    if not ok then return {ok=false,error=err,target=target} end
  else result=publish() end
  if not result or not result.ok then return result or failure(dir) end
  if opts.resetSource then
    local fresh=snapshot(layout.dir)
    local safe=fresh and (not opts.active or opts.active())
    for k,v in pairs(src) do if not fresh or fresh[k]~=v then safe=false end end
    if safe then result.reset=versions.restore(opts.resetSource,{origin='latest'})
    else result.reset={ok=false,error=require('src/i18n/init').t('course.changed')} end
  end
  return result
end
return M
