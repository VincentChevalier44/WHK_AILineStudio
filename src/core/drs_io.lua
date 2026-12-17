-- data/drs_zones.ini, en lecture seule (PDR §5.3). Positions en fraction du tour (0–1).
local ini = require('src/core/ini_io')

local M = {}

---@class drs.Zone
---@field index integer
---@field detection number?
---@field start number
---@field finish number

---Zones DRS valides, triées par numéro. Une zone aux valeurs illisibles ou hors 0–1 est ignorée.
---@param text string?
---@return drs.Zone[]
function M.read(text)
  local out = {}
  if not text then
    return out
  end
  local doc = ini.parse(text)
  -- Sections calculées une seule fois (ini.get les recalcule à chaque appel : quadratique sur un fichier de mod
  -- à milliers de sections, J9 B2). Même règle que ini.get : la première section d'un nom, la dernière clé.
  local secs = ini.sections(doc)
  local first = {}
  for _, sec in ipairs(secs) do
    local up = sec.name:upper()
    first[up] = first[up] or sec
  end
  for _, sec in ipairs(secs) do
    local idx = sec.name:upper():match('^ZONE_(%d+)$')
    if idx then
      local own = first[sec.name:upper()]
      local function num(key)
        local i = ini.findKeyLine(doc, own, key)
        local v = tonumber(i and ini.lineValue(doc.lines[i]) or nil)
        if v and v == v and v >= 0 and v <= 1 then
          return v
        end
        return nil
      end
      local s, e = num('START'), num('END')
      if s and e then
        out[#out + 1] = { index = tonumber(idx), detection = num('DETECTION'), start = s, finish = e }
      end
    end
  end
  table.sort(out, function(a, b)
    return a.index < b.index
  end)
  return out
end

---Longueur d'une zone en fraction du tour (une zone peut passer la ligne : END < START).
---@param z drs.Zone
---@return number
function M.span(z)
  return (z.finish - z.start) % 1
end

---La fraction p du tour est-elle dans la zone ?
---@param z drs.Zone
---@param p number
---@return boolean
function M.contains(z, p)
  return (p - z.start) % 1 <= M.span(z)
end

return M
