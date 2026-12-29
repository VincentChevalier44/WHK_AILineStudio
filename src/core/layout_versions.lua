local paths=require('src/core/paths')
local fs=require('src/core/platform')
local atomic=require('src/core/atomic')
local M={}
local function read(p)
  if not fs.exists(p) then return false end
  return fs.readFile(p)
end
function M.attach(st,l)
  local sub=l.layout or ''
  local root=sub=='' and l.dir or paths.dirname(l.dir)
  local m=paths.join(root,sub=='' and 'models.ini' or 'models_'..sub..'.ini')
  local u=sub=='' and paths.join(root,'ui','ui_track.json') or paths.join(root,'ui',sub,'ui_track.json')
  if not m or not u or not paths.checkInside(root,m) or not paths.checkInside(root,u) then return end
  st.whk={root=root,m=m,u=u,layout=l}
  for _,k in ipairs({'m','u'}) do
    atomic.recover(root,st.whk[k])
    st.whk['old'..k]=read(st.whk[k])
  end
end
local function fingerprint(data)
  if data==false then return 'absent' end
  if data then return fs.sha256(data) end
end
local function privateModels(root,text,expected,restore)
  local refs={}
  if not text then return refs end
  for name in text:gmatch('[%w_%.%-]+') do
    if name:lower():match('^whkgrid_[%w_%-]+%.kn5$') and not refs[name] then
      if not paths.checkSegment(name) then return nil,name end
      local p=paths.join(root,name)
      if not p or fs.isLink(p) then return nil,name end
      local size=fs.fileSize(p)
      if not size or size<10 or size>192*1024*1024 then return nil,name end
      local data=fs.readFile(p)
      local hash=data and #data==size and fs.sha256(data)
      local old=expected and expected[name]
      if not hash or (expected and (type(old)~='table' or old.size~=size or old.sha~=hash)) then return nil,name end
      if restore then
        local model=require('src/core/kn5_io').load(p,function() return false end)
        if not model or model.partial then return nil,name end
      end
      refs[name]={sha=hash,size=size}
      fs.yield()
    end
  end
  return refs
end

function M.capture(st)
  local w=st.whk
  if not w then return nil end
  local ref={}
  for _,k in ipairs({'m','u'}) do
    local data=read(w[k])
    if data==nil or data~=w['old'..k] then
      return nil,'Configuration du tracé modifiée ailleurs ou illisible. Réimportez.'
    end
    local sha=fingerprint(data)
    ref[k]=sha
    if data then
      local p=paths.join(st.ctx.whk,'layout_'..sha..'.bak')
      if fs.exists(p) then
        if fs.readFile(p)~=data then return nil,'Archive du tracé corrompue. Enregistrement annulé.' end
      else
        local ok,err=atomic.create(st.ctx.base,p,data)
        if not ok then return nil,err end
      end
    end
  end
  local refs,err=privateModels(w.root,w.oldm)
  if not refs then return nil,'KN5 illisible / '..tostring(err) end
  if next(refs) then ref.models=refs end
  w.ref=ref
  return ref
end
function M.same(a,b)
  return not a or (b and a.m==b.m and a.u==b.u)
end
function M.current(st)
  local w=st.whk
  if not w then return end
  w.ref=w.ref or {m=fingerprint(w.oldm),u=fingerprint(w.oldu)}
  return w.ref
end
function M.restore(st,ref)
  if not st.whk then return nil,'Tracé indisponible' end
  local out={}
  for _,k in ipairs({'m','u'}) do
    local sha=ref[k]
    if sha=='absent' then out[k]=false
    elseif type(sha)=='string' and #sha==64 and sha:match('^%x+$') then
      local data=fs.readFile(paths.join(st.ctx.whk,'layout_'..sha..'.bak'))
      if not data or fingerprint(data)~=sha then return nil,'Archive de grille illisible' end
      out[k]=data
    else return nil,'Archive invalide' end
  end
  local ok,err=privateModels(st.whk.root,out.m,ref.models,true)
  if not ok then return nil,'KN5 absent ou altéré / '..tostring(err) end
  return out
end
function M.prepare(st,plan,re)
  local w=st.whk
  if not w then return nil,'Dossier de tracé indisponible' end
  local id='v'..tostring(fs.now())..'_'..fs.sha256(w.m):sub(1,8)
  local base,n=id,0
  while fs.exists(paths.join(w.root,'whkgrid_'..id..'.kn5')) do n=n+1;id=base..'_'..n end
  local g,e=require('src/core/start_grid').prepare(w.layout,id,plan.starts,re,plan.objects)
  if not g then return nil,require('src/i18n/init').t(e.key,e.params) end
  local u=w.oldu
  if g.pitCount and u then
    u=require('src/core/pit_boxes').withCount(u,g.pitCount)
    if not u then return nil,'ui_track.json illisible' end
  end
  return {m=g.ini,u=u,files=g.files}
end
function M.write(st,target,fn)
  if not target then return fn() end
  local w=st.whk
  local made,changed={},{}
  local function put(k,d)
    if d==false then return atomic.remove(w.root,w[k]) end
    return atomic.write(w.root,w[k],d)
  end
  local function fail(res)
    local function retained(path)
      res.notRestored=res.notRestored or {}
      table.insert(res.notRestored,path)
    end
    for i=#changed,1,-1 do
      local k=changed[i]
      if fs.isLink(w[k]) or read(w[k])~=target[k] or not put(k,w['old'..k]) then retained(w[k]) end
    end
    if not res.notRestored then
      for _,entry in ipairs(made) do
        local p=entry.path
        if fs.isLink(p) or read(p)~=entry.data or not fs.deleteFile(p) then retained(p) end
      end
    end
    return res
  end
  local function commit()
    for name,bytes in pairs(target.files or {}) do
      local p=paths.join(w.root,name)
      local ok,e=atomic.create(w.root,p,bytes)
      if not ok then return {ok=false,error=e} end
      made[#made+1]={path=p,data=bytes}
      local model=require('src/core/kn5_io').load(p,function() return false end)
      if not model or model.partial then return {ok=false,error='KN5 / '..name} end
    end
    for _,k in ipairs({'u','m'}) do
      if fs.isLink(w[k]) or read(w[k])~=w['old'..k] then return {ok=false,error='Tracé modifié ailleurs'} end
      if target[k]~=w['old'..k] then
        local ok,e=put(k,target[k])
        if not ok then return {ok=false,error=e} end
        changed[#changed+1]=k
      end
    end
    return fn()
  end
  local ok,res=pcall(commit)
  if not ok or type(res)~='table' then return fail({ok=false,error=tostring(res)}) end
  if not res.ok then return fail(res) end
  res.written=res.written or {}
  for _,k in ipairs(changed) do
    w['old'..k]=target[k];res.written[#res.written+1]=paths.basename(w[k])
  end
  w.ref=nil
  return res
end
return M
