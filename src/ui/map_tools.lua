-- Navigation et poignées communes aux tracés de course, de stands et du Plan.
local draw = require('src/ui/draw')
local w = require('src/ui/widgets')
local c = require('src/ui/theme').c
local t = require('src/i18n/init').t
local course = require('src/core/course_tools')
local M = {}

function M.frame(view, line, x, y, width, height, id)
  local tilted = view.angle and view.angle > 0
  local function button(key, label, dx, size, active)
    return w.button('##view'..id..key, label, x+dx,y,size,24,active and 'gold' or 'dark',false,11)
  end
  if button('flat','2D',0,40,not tilted) then view.angle = 0 end
  if button('relief','3D',43,40,tilted) then view.angle = view.lastAngle or 52 end
  local offset = 91
  if view.angle and view.angle > 0 then
    if button('lower','−',89,24) then view.angle = math.max(10,view.angle-5) end
    if button('raise','+',155,24) then view.angle = math.min(70,view.angle+5) end
    draw.textBox(view.angle..'°','mono',11,x+113,y,42,24,'center','center',false,c.text)
    view.lastAngle, offset = view.angle, 187
  end
  view:relief(line,view.angle)
  if width-offset > 120 then
    local help = view.road and t('map.relief') or t('map.navigation')
    draw.textBox(help,'body',11,x+offset,y,width-offset,24,'start','center',false,c.text2)
    if not draw.inert and draw.hovered(x+offset,y,width-offset,24) then ui.setTooltip(help) end
  end
  view:frame(x,y+29,width,math.max(1,height-29))
end

function M.preview(view, layers, nodes, moving)
  if not nodes or #nodes==0 then return end
  local mx,my = draw.mouse()
  local last = nodes[#nodes]
  if not moving and mx and view:contains(mx,my) and not draw.inert then
    local x,z,y = view:toWorld(mx,my)
    local cursor = {x=x,z=z,y=y}
    layers.polylines[#layers.polylines+1] = {pts={last,cursor},color=c.accentTop,width=1.5}
    layers.dots[#layers.dots+1] = {x=x,z=z,y=y,r=3,color=c.accentTop}
  end
  for i,node in ipairs(nodes) do
    local col = (i==1 or (i==#nodes and node.i)) and c.ok or c.accent
    layers.dots[#layers.dots+1] = {x=node.x,z=node.z,y=node.y,r=i==moving and 7 or 5,color=col}
  end
end

function M.near(view,nodes,ptr)
  if not ptr.pressed or not ptr.x then return end
  local hit,d = nil,81
  for i,node in ipairs(nodes) do
    local x,y = view:toScreen(node.x,node.z,node.y)
    local r = (x-ptr.x)^2+(y-ptr.y)^2
    if r<d then hit,d=i,r end
  end
  return hit
end

-- Le premier point reste attaché à la ligne. Les points intérieurs sont libres.
function M.drag(view, stroke, ptr, mode, line, side, pick)
  local nodes = stroke.nodes
  if not nodes then return false end
  if ptr.pressed then stroke.moving = M.near(view,nodes,ptr) end
  local index = stroke.moving
  if not index then return false end
  if ptr.dragging and ptr.hovered and ptr.wx then
    local i
    if index==1 or index==#nodes or side~=0 then i=pick(ptr.x,ptr.y) end
    if index~=1 or i then
      local x,y,z = ptr.wx,ptr.height,ptr.wz
      if i then x,y,z=course.pos(line,i,side) end
      nodes[index]={x=x,y=y,z=z,i=i}
      stroke.iA=nodes[1].i
      stroke.path=course.trace(nodes,mode)
    end
  end
  if ptr.released or not (ptr.down or ptr.pressed) then stroke.moving=nil end
  return true
end
return M
