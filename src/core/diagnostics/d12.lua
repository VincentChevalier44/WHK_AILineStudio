-- D12 Consignes incohérentes (PDR §5.2, §8 ; V-04 : seules les sections HINT_n sont jugées).
-- Fautes d'une zone : START, END ou VALUE absent ou illisible ; START ou END hors 0–1 ; START > END (zone qui
-- traverse la ligne de départ : à découper en deux) ; START = END (zone vide) ; VALUE hors 0,5–1,2.
-- Chevauchement : deux zones bien formées dont les intervalles se recouvrent (bornes qui se touchent : permis).
-- Les sections neutralisées START = 0 et END = 0 (observées dans de vrais fichiers) sont ignorées.
local hints = require('src/core/hints_io')

local M = {}

M.FRACTION_MIN = 0 -- fraction du tour, borne basse de START et END
M.FRACTION_MAX = 1 -- fraction du tour, borne haute de START et END
M.VALUE_MIN = hints.FILE_VALUE_MIN -- coefficient (0,5), borne incluse
M.VALUE_MAX = hints.FILE_VALUE_MAX -- coefficient (1,2), borne incluse

-- Ordre de priorité des fautes : la première trouvée donne le texte du problème, toutes sont dans metrics.faults.
local PRIORITY = { 'missing', 'range', 'crossesStart', 'empty', 'value' }

local function clamp01(v)
  return math.max(M.FRACTION_MIN, math.min(M.FRACTION_MAX, v))
end

local function inRange(v)
  return v >= M.FRACTION_MIN and v <= M.FRACTION_MAX
end

-- Texte d'une valeur telle qu'écrite dans le fichier (affichage), ou '?' si la clé est absente.
local function rawOf(z, key)
  local v = z.raw and z.raw[key]
  if v == nil then
    return '?'
  end
  return (tostring(v):gsub('^%s+', ''):gsub('%s+$', ''))
end

local function faultsOf(z)
  local f = {}
  if z.start == nil or z.finish == nil then
    f.missing = true
  else
    if not inRange(z.start) or not inRange(z.finish) then
      f.range = true
    elseif z.start > z.finish then
      f.crossesStart = true
    elseif z.start == z.finish then
      f.empty = true
    end
  end
  if z.value == nil then
    f.missing = true
  elseif z.value < M.VALUE_MIN or z.value > M.VALUE_MAX then
    f.value = true
  end
  local list = {}
  for _, k in ipairs(PRIORITY) do
    if f[k] then
      list[#list + 1] = k
    end
  end
  return list
end

---Contrôle D12.
---@param bundle table
---@param ctx table
---@return table[]?, table?
function M.check(bundle, ctx)
  local hd = bundle.hints
  if type(hd) ~= 'table' or type(hd.zones) ~= 'table' then
    return {}
  end
  local total = ctx.fast and ctx.fast.total or nil
  local function where(a, b)
    if not total then
      return { sFrom = 0, sTo = 0, line = 'fast' }
    end
    return { sFrom = clamp01(a or 0) * total, sTo = clamp01(b or a or 0) * total, line = 'fast' }
  end

  -- Identifiant stable par section (une section en double reçoit un suffixe d'occurrence).
  local seen, nameOf = {}, {}
  local zones = {}
  for _, z in ipairs(hints.zonesOf(hd, 'HINT')) do
    if not (z.start == 0 and z.finish == 0) then
      local name = z.section
      seen[name] = (seen[name] or 0) + 1
      nameOf[z] = name .. (seen[name] > 1 and ('#' .. seen[name]) or '')
      zones[#zones + 1] = z
    end
  end

  local out = {}
  local valid = {}
  for order, z in ipairs(zones) do
    local faults = faultsOf(z)
    if #faults > 0 then
      local main = faults[1]
      out[#out + 1] = {
        uid = 'D12:ai_hints:' .. nameOf[z],
        severity = 'review',
        file = 'ai_hints',
        where = where(z.start, z.finish),
        metrics = { section = z.section, start = z.start, finish = z.finish, value = z.value, faults = faults },
        fixId = 'F12',
        safe = true,
        title = { key = 'diag.D12.title', params = { section = z.section } },
        detail = {
          key = 'diag.D12.detail.' .. main,
          params = {
            section = z.section,
            start = rawOf(z, 'START'),
            finish = rawOf(z, 'END'),
            value = z.value,
            min = M.VALUE_MIN,
            max = M.VALUE_MAX,
          },
        },
      }
    end
    -- Le chevauchement n'est jugé qu'entre zones bien placées (une zone fautive est déjà signalée).
    if z.start and z.finish and inRange(z.start) and inRange(z.finish) and z.start < z.finish then
      valid[#valid + 1] = { z = z, order = order }
    end
  end

  -- Balayage trié : chaque zone qui commence avant la fin la plus lointaine des précédentes forme une paire avec
  -- la zone qui atteint cette fin (O(k log k), un problème par zone chevauchante).
  table.sort(valid, function(a, b)
    if a.z.start ~= b.z.start then
      return a.z.start < b.z.start
    end
    return a.order < b.order
  end)
  local reach
  for _, v in ipairs(valid) do
    local z = v.z
    if reach and z.start < reach.z.finish then
      local a = reach.z
      local overlapTo = math.min(a.finish, z.finish)
      out[#out + 1] = {
        uid = 'D12:ai_hints:' .. nameOf[a] .. '+' .. nameOf[z],
        severity = 'review',
        file = 'ai_hints',
        where = where(z.start, overlapTo),
        metrics = {
          section = a.section,
          other = z.section,
          start = z.start,
          finish = overlapTo,
          overlap = overlapTo - z.start,
          faults = { 'overlap' },
        },
        fixId = 'F12',
        safe = true,
        title = { key = 'diag.D12.title', params = { section = a.section } },
        detail = {
          key = 'diag.D12.detail.overlap',
          params = {
            section = a.section,
            other = z.section,
            start = rawOf(a, 'START'),
            finish = rawOf(a, 'END'),
            otherStart = rawOf(z, 'START'),
            otherFinish = rawOf(z, 'END'),
          },
        },
      }
    end
    if not reach or z.finish > reach.z.finish then
      reach = v
    end
  end
  return out
end

return M
