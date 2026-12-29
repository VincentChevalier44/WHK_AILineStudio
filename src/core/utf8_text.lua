-- Manipulations de texte communes à LuaJIT et à CSP.
local M = {}

---Coupe à une limite en octets, en gardant le dernier caractère entier.
function M.cut(s, limit)
  if limit < 1 then return '' end
  local last = math.min(#s, limit)
  if last > 0 and s:byte(last) >= 0x80 then
    local i = last
    while i > 1 and s:byte(i) >= 0x80 and s:byte(i) < 0xC0 do i = i - 1 end
    local b = s:byte(i)
    local need = b >= 0xF0 and 4 or b >= 0xE0 and 3 or b >= 0xC0 and 2 or 1
    if last - i + 1 < need then last = i - 1 end
  end
  return last == #s and s or s:sub(1, last)
end

-- Les anciens ui_track.json peuvent mélanger des octets Windows-1252 et de l'UTF-8.
-- La conversion ne concerne que l'affichage, jamais les chemins ou les fichiers source.
local cp1252 = { '€','�','‚','ƒ','„','…','†','‡','ˆ','‰','Š','‹','Œ','�','Ž','�',
  '�','‘','’','“','”','•','–','—','˜','™','š','›','œ','�','ž','Ÿ' }

local function fixByte(c)
  local v = c:byte()
  if v < 160 then return cp1252[v - 127] end
  if v == 173 then return '' end -- trait d'union conditionnel
  return string.char(0xC0 + math.floor(v / 64), 0x80 + v % 64)
end

local function fixRun(s)
  local lead = s:byte()
  if #s == 2 and lead >= 194 and lead <= 223 then return s end
  local second = s:byte(2)
  if #s == 3 and lead >= 224 and lead <= 239
      and (lead ~= 224 or second >= 160) and (lead ~= 237 or second < 160) then return s end
  if #s == 4 and lead >= 240 and lead <= 244
      and (lead ~= 240 or second >= 144) and (lead ~= 244 or second < 144) then return s end
  return (s:gsub('.', fixByte))
end

function M.display(s, limit)
  if type(s) ~= 'string' then return nil end
  s = s:sub(1, limit + 4):gsub('%c', ' ')
  return M.cut(s:gsub('[\128-\255][\128-\191]*', fixRun), limit)
end

return M
