-- AC uses the pit index assigned to the session car. The WHK marker
-- remembers which AC_PIT the user chose without adding a second vehicle.
local calc=require('src/core/garage_capacity')
local manual=require('src/ui/manual_pits')
local draw=require('src/ui/draw')
local widgets=require('src/ui/widgets')
local t=require('src/i18n/init').t
local c=require('src/ui/theme').c
local bridge=require('src/game/safety_bridge')
local M={}
local function reset(a)
  a.set,a.box=nil,nil
  a.pitDrag,a.placePit,a.deg,a.scDelete,a.scSwap,a.scPlace=nil,nil,nil,nil,nil,nil
  a.moveAll=false
end
local function focus(a,q,i)
  a.car=i
  if a.view.road then a.view.elevation=q.y or a.view:height(q.x,q.z);a.view.hit=nil end
  a.view.cx,a.view.cz,a.view.k=q.x,q.z,math.max(14,a.view.k)
end
function M.tabs(a,cap,x,y,w)
  local sw=w/3
  for i,key in ipairs({'manual','auto','title'}) do
    local on=(a.safety and 3 or a.manualMode and 1 or 2)==i
    if widgets.button('##pitView'..i,t('sc.'..key),x+(i-1)*sw,y,sw-2,27,on and 'gold' or 'dark',false,11) then
      reset(a)
      a.safety,a.manualMode=i==3,i~=2
      if a.safety then
        local sc=calc.safetyIndex(cap.row)
        a.moving=true
        if sc then focus(a,cap.row[sc],sc) else a.car=nil end
      end
    end
  end
  return y+33
end
local function commit(ws,a,list,i)
  reset(a)
  a.moving=true
  manual.save(ws,a,list,i)
end
function M.panel(a,ws,plan,locked,x,y,w,st,L)
  local list=calc.snapshot(plan)
  local sc=calc.safetyIndex(list)
  local q=sc and list[sc]
  local pick=a.car and list[a.car] and a.car or nil
  if a.scVersion~=ws.version then
    a.scVersion=ws.version
    a.scDelete,a.scSwap,a.scPlace=nil,nil,nil
  end
  local function line(s,h,col)
    draw.textBox(s,'body',12,x,y,w,h,'start','center',true,col or c.text2)
    y=y+h+4
  end
  local function button(id,key,style,disabled,params)
    local hit=widgets.button('##scBox'..id,t(key,params),x,y,w,27,style or 'dark',locked or disabled,11.5)
    y=y+31
    return hit
  end
  local function reserve(index)
    list[index].sc='PIT'
    commit(ws,a,list,index)
    focus(a,list[index],index)
  end
  local live=bridge.current(st,ws)
  local match=bridge.box(live,list)
  if live.state=='live' then
    local phase=live.failed and 'failed' or live.phase
    if phase~='parked' and phase~='out' and phase~='in' and phase~='call' and phase~='parking' and phase~='failed' then
      phase='standby'
    end
    line('AdvancedIA  ·  '..t('sc.phase.'..phase),20,live.failed and c.warnText or c.ok)
    line(('#%d  ·  %s'):format(live.index,live.model or 'SC'),20,c.text)
    if match and match~=sc then
      local p=list[match]
      L.markers=L.markers or {}
      L.markers[#L.markers+1]={x=p.x,y=p.y,z=p.z,num='IA',color=c.ok,id='scBox'}
      if not sc and not a.scPlace then
        if button('link','sc.assign','green',false,{n=match-1}) then
          local fresh=bridge.current(st,ws,true)
          if fresh.index==live.index and fresh.model==live.model and bridge.box(fresh,list)==match then
            reserve(match)
          else a.err='autotest.changed' end
          return y
        end
      else line(t('sc.other',{n=match-1}),34,c.warnText) end
    elseif not match then line(t('sc.unmatched'),32,c.warnText) end
  else
    line('AdvancedIA  ·  '..t('sc.link.'..live.state),38,c.text2)
  end
  if q then
    line(('AC_PIT_%d   ·   %.1f°'):format(sc-1,q.yaw),20,c.accentText)
    line(('X %.2f   Y %.2f   Z %.2f'):format(q.x,q.y,q.z),22,c.text)
    if a.scSwap then
      line(t('sc.choose'),40)
      if button('switch','sc.switch','gold',not pick or pick==sc,{n=(pick or sc)-1}) then
        list[sc],list[pick]=list[pick],list[sc]
        commit(ws,a,list,pick)
        return y
      end
      if button('cancel','common.cancel') then reset(a);a.car=sc end
    elseif a.scPlace then
      line(t('sc.click'),42)
      if button('cancel','common.cancel') then reset(a) end
    else
      if button('center','sc.center') then focus(a,q,sc) end
      if button('move','sc.move') then reset(a);a.scPlace=true;a.moving=true end
      if button('swap','sc.swap','dark',#list<2) then reset(a);a.scSwap=true end
      if button('remove',a.scDelete and 'sc.confirm' or 'sc.delete','red') then
        if a.scDelete then
          if q.sc=='ADD' and #list>1 then table.remove(list,sc) else q.sc=nil end
          commit(ws,a,list,math.min(sc,#list))
          return y
        end
        a.scDelete=true
      end
      if a.scDelete then
        line(t(q.sc=='ADD' and #list>1 and 'sc.removeSlot' or 'sc.release'),42,c.warnText)
        if button('cancel','common.cancel') then a.scDelete=nil end
      else
        line(t('sc.help'),40)
      end
    end
    line(t('sc.capacity',{n=#list-1}),26,c.accentText)
    if plan.conflict then
      line(t(plan.noFloor and 'move.floor' or 'move.risk')..' AC_PIT_'..(plan.conflict-1),36,c.warnText)
    end
  else
    line(t('sc.none'),26,c.text)
    if pick and not a.scPlace and pick~=match and button('reserve','sc.assign','dark',false,{n=pick-1}) then
      reserve(pick)
      return y
    end
    if button('new',a.scPlace and 'common.cancel' or 'sc.new','gold',#list>=256) then
      local create=not a.scPlace
      reset(a);a.scPlace=create;a.moving=true
    end
    line(t(a.scPlace and 'sc.click' or 'sc.pick'),54)
  end
  if not q and not match then line(t('sc.session'),44,c.text2) end
  return y
end
function M.place(a,ws,plan,ptr,locked,d)
  if locked or not plan or plan.failed or not ptr.pressed or ptr.doubleClicked or not ptr.wx then return end
  local list=calc.snapshot(plan)
  local sc=calc.safetyIndex(list)
  if not sc and #list>=256 then return end
  local x,z=ptr.wx,ptr.wz
  local ref=d.pit and d.pit.n>1 and d.pit or d.line
  local pr=ref:project(x,z)
  local _,y=ref:pointAt(pr.s)
  local tx,tz=ref:tangent(pr.i)
  local i=sc or #list+1
  local q=list[i] or {base=0,sc='ADD',yaw=math.deg(math.atan2(tz,tx))%360}
  q.x,q.z,q.y=x,z,y
  list[i]=q
  commit(ws,a,list,i)
end
return M
