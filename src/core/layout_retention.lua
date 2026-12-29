-- Nettoyage limité aux fichiers attribuables à une version supprimée.
local paths=require('src/core/paths')
local fs=require('src/core/platform')
local layouts=require('src/core/layout_versions')
local M={}

local function collect(st,removed,kept)
  local meta,models={},{}
  if not st.whk or not st.versions then return meta,models end
  local root=st.whk.root
  local function archive(hash)
    if type(hash)=='string' and #hash==64 and hash:match('^%x+$') then
      local p=paths.join(st.ctx.whk,'layout_'..hash..'.bak')
      if p and not fs.isLink(p) and paths.checkInside(st.ctx.whk,p) then
        local n=fs.fileSize(p)
        if n and n<=8*1024*1024 then
          meta[hash]={path=p,size=n,sha=hash}
          return p
        end
      end
    end
  end
  for _,e in ipairs(removed) do
    local ref=e.files.whk
    if ref then
      archive(ref.u)
      local ini=archive(ref.m)
      if ini and ref.models then
        local raw=fs.readFile(ini)
        if raw and fs.sha256(raw)==ref.m then
          for name,r in pairs(ref.models) do
            local file=name:lower()
            local owner=fs.sha256(st.whk.m)
            if owner and file:match('^whkgrid_v%d+_'..owner:sub(1,8)..'[_%d]*%.kn5$')
                and raw:lower():find(file,1,true) and r.size>0 and r.size<=192*1024*1024 then
              local p=paths.join(root,name)
              if p and paths.checkInside(root,p) and not fs.isLink(p) and fs.fileSize(p)==r.size then
                models[file]={path=p,size=r.size,sha=r.sha}
              end
            end
          end
        end
      end
    end
  end
  local function preserve(ref)
    if not ref then return end
    if ref.u then meta[ref.u]=nil end
    if ref.m then meta[ref.m]=nil end
    for name in pairs(ref.models or {}) do models[name:lower()]=nil end
  end
  preserve(st.versions.whkOrigin)
  preserve(layouts.current(st))
  for _,e in ipairs(kept) do preserve(e.files.whk) end
  return meta,models
end

-- Le circuit peut contenir plusieurs tracés et des archives antérieures aux
-- empreintes KN5. En cas de doute, tous les modèles restent sur disque.
local function references(st,models)
  local root=st.whk.root
  if fs.isLink(root) then return false end
  local function scan(p)
    local n=fs.fileSize(p)
    if fs.isLink(p) or not n or n>8*1024*1024 then return false end
    local raw=fs.readFile(p)
    if not raw or #raw~=n or raw:find('%z') then return false end
    raw=raw:lower()
    for name in pairs(models) do if raw:find(name,1,true) then models[name]=nil end end
    return true
  end
  local function other(base)
    local ai=paths.join(base,'ai')
    local dir=ai and paths.join(ai,'WHK_AILineStudio')
    if not dir or fs.isLink(ai) or fs.isLink(dir) then return false end
    if not fs.dirExists(dir) then return true end
    local names=fs.listDir(dir)
    if not names then return false end
    for _,name in ipairs(names) do
      local lower=name:lower()
      if lower:match('^layout_') or lower:match('^versions%.json') then
        local p=paths.join(dir,name)
        if not p or not scan(p) then return false end
      end
    end
    return true
  end
  if not other(root) then return false end
  local names=fs.listDir(root)
  if not names then return false end
  for _,name in ipairs(names) do
    local p=paths.join(root,name)
    local a=p and fs.attributes(p)
    if not a or a.isLink then return false end
    if a.isDirectory then
      if not other(p) then return false end
    elseif name:lower():match('^models.*%.ini') and not scan(p) then return false end
  end
  return true
end

local function remove(r)
  if fs.isLink(r.path) or fs.fileSize(r.path)~=r.size then return 0 end
  local data=fs.readFile(r.path)
  if data and #data==r.size and fs.sha256(data)==r.sha and fs.deleteFile(r.path) then return r.size end
  return 0
end

function M.drop(st,removed,kept)
  local meta,models=collect(st,removed,kept)
  local n=0
  for _,r in pairs(meta) do n=n+remove(r) end
  if next(models) and references(st,models) then
    for _,r in pairs(models) do n=n+remove(r) end
  end
  return n
end

function M.estimate(st,entry)
  local keep={}
  for _,e in ipairs(st.versions.entries) do
    if e.id~=entry.id then keep[#keep+1]=e end
  end
  local meta,models=collect(st,{entry},keep)
  local n=0
  for _,r in pairs(meta) do n=n+r.size end
  for _,r in pairs(models) do n=n+r.size end
  return n
end
return M
