-- Pile d'annulation (PDR §10.5, contrat docs/interfaces.md) : 200 niveaux, budget mémoire borné.
-- Une commande garde, pour chaque partie du bundle (fast, pit, hints) qui a changé, de quoi revenir exactement :
--   même nombre de points : les octets avant/après de la plage modifiée (points + bloc extra) ;
--   nombre de points changé : les deux documents entiers (références) ;
--   consignes : les deux documents hints (petits).
-- Jamais d'octets de grille : la grille n'est recalculée qu'à l'enregistrement (§14).
local binio = require('src/core/binio')
local ffi = require('ffi')
local spline = require('src/core/spline_io')

local M = {}

M.MAX_LEVELS = 200
M.BUDGET_BYTES = 256 * 1024 * 1024 -- octets gardés au plus par la pile (annuler + rétablir)

-- Première et dernière différence (octets) entre deux zones de même taille, ou nil si identiques.
local function diffRange(a, b, size)
  if binio.memeq(a, b, size) then
    return nil
  end
  local pa, pb = ffi.cast('const uint8_t*', a), ffi.cast('const uint8_t*', b)
  local lo, hi = 0, size - 1
  while pa[lo] == pb[lo] do
    lo = lo + 1
  end
  while pa[hi] == pb[hi] do
    hi = hi - 1
  end
  return lo, hi
end

-- Différence entre deux documents spline (ou nil).
local function diffDoc(before, after)
  if before == after then
    return nil
  end
  if not before or not after or before.n ~= after.n then
    local size = 0
    for _, d in pairs({ before, after }) do
      if d then
        size = size + d.n * (spline.POINT_SIZE + spline.EXTRA_SIZE)
      end
    end
    return { kind = 'whole', before = before, after = after, bytes = size }
  end
  local n = before.n
  local out = { kind = 'range', bytes = 0, meta = {} }
  for _, part in ipairs({ { 'points', spline.POINT_SIZE }, { 'extra', spline.EXTRA_SIZE } }) do
    local name, size = part[1], part[2]
    local lo, hi = diffRange(before[name], after[name], n * size)
    if lo then
      local len = hi - lo + 1
      local base = ffi.cast('const uint8_t*', before[name])
      local baseAfter = ffi.cast('const uint8_t*', after[name])
      out[name] = { off = lo, old = ffi.string(base + lo, len), new = ffi.string(baseAfter + lo, len) }
      out.bytes = out.bytes + 2 * len
    end
  end
  -- Champs Lua du document (version, en-tête, grille recalculée…) : gardés par référence.
  for k, v in pairs(before) do
    if k ~= 'points' and k ~= 'extra' and after[k] ~= v then
      out.meta[k] = { old = v, new = after[k] }
    end
  end
  for k, v in pairs(after) do
    if k ~= 'points' and k ~= 'extra' and before[k] == nil then
      out.meta[k] = { old = nil, new = v }
    end
  end
  if not out.points and not out.extra and next(out.meta) == nil then
    return nil
  end
  return out
end

-- Applique une différence à un document (copie, jamais en place) ; dir = 'old' (annuler) ou 'new' (rétablir).
local function applyDoc(cur, d, dir)
  if d.kind == 'whole' then
    if dir == 'old' then return d.before end
    return d.after
  end
  local doc = spline.clone(cur)
  for _, name in ipairs({ 'points', 'extra' }) do
    local r = d[name]
    if r then
      local bytes = r[dir]
      ffi.copy(ffi.cast('uint8_t*', doc[name]) + r.off, bytes, #bytes)
    end
  end
  for k, m in pairs(d.meta) do
    doc[k] = m[dir]
  end
  return doc
end

---@class commands.Command
---@field label table          -- { key, params } i18n
---@field parts table          -- fast/pit : diff ; hints : { before, after }
---@field bytes integer

---Commande qui fait passer de before à after (bundles), ou nil si rien n'a changé.
---@param label table
---@param before table
---@param after table
---@return commands.Command?
function M.diff(label, before, after)
  local parts, bytes = {}, 0
  for _, key in ipairs({ 'fast', 'pit' }) do
    local d = diffDoc(before[key], after[key])
    if d then
      parts[key] = d
      bytes = bytes + d.bytes
    end
  end
  if before.objects~=after.objects then
    parts.objects={before=before.objects,after=after.objects}
    bytes=bytes+2048+160*(#(before.objects and before.objects.manual
      or {})+#(after.objects and after.objects.manual or {}))
  end
  if before.starts~=after.starts then
    parts.starts={before=before.starts,after=after.starts}
    bytes=bytes+512*((before.starts and #before.starts or 0)+(after.starts and #after.starts or 0))
  end
  if before.hints ~= after.hints then
    parts.hints = { before = before.hints, after = after.hints }
    bytes = bytes + 4096
  end
  if before.drs ~= after.drs then
    parts.drs = { before = before.drs, after = after.drs }
    local h = require('src/core/hints_io')
    bytes = bytes + (before.drs and #h.write(before.drs) or 0) + (after.drs and #h.write(after.drs) or 0)
  end
  if next(parts) == nil then
    return nil
  end
  return { label = label, parts = parts, bytes = bytes }
end

local function apply(cmd, bundle, dir)
  local out = {}
  for k, v in pairs(bundle) do
    out[k] = v
  end
  for _, key in ipairs({ 'fast', 'pit' }) do
    local d = cmd.parts[key]
    if d then
      out[key] = applyDoc(bundle[key], d, dir)
    end
  end
  if cmd.parts.objects then
    if dir=='old' then out.objects=cmd.parts.objects.before else out.objects=cmd.parts.objects.after end
  end
  if cmd.parts.starts then
    if dir=='old' then out.starts=cmd.parts.starts.before else out.starts=cmd.parts.starts.after end
  end
  if cmd.parts.hints then
    if dir == 'old' then out.hints = cmd.parts.hints.before else out.hints = cmd.parts.hints.after end
  end
  if cmd.parts.drs then
    if dir == 'old' then out.drs = cmd.parts.drs.before else out.drs = cmd.parts.drs.after end
  end
  return out
end

---@class commands.Stack
---@field undoList commands.Command[]
---@field redoList commands.Command[]
---@field bytes integer
local Stack = {}
Stack.__index = Stack

---Nouvelle pile vide.
---@return commands.Stack
function M.stack()
  return setmetatable({ undoList = {}, redoList = {}, bytes = 0 }, Stack)
end

-- Oublie les commandes les plus anciennes au-delà des limites (jamais la plus récente).
function Stack:trim()
  while #self.undoList > M.MAX_LEVELS or (self.bytes > M.BUDGET_BYTES and #self.undoList > 1) do
    local old = table.remove(self.undoList, 1)
    self.bytes = self.bytes - old.bytes
  end
end

---Enregistre le passage de before à after. Renvoie after (le nouveau bundle courant).
---@param label table
---@param before table
---@param after table
---@return table bundle, boolean changed
function Stack:push(label, before, after)
  local cmd = M.diff(label, before, after)
  if not cmd then
    return before, false
  end
  for _, c in ipairs(self.redoList) do
    self.bytes = self.bytes - c.bytes
  end
  self.redoList = {}
  self.undoList[#self.undoList + 1] = cmd
  self.bytes = self.bytes + cmd.bytes
  self:trim()
  return after, true
end

---Annule la dernière commande. Renvoie le bundle obtenu et la commande, ou le bundle inchangé.
---@param bundle table
---@return table, commands.Command?
function Stack:undo(bundle)
  local cmd = table.remove(self.undoList)
  if not cmd then
    return bundle, nil
  end
  self.redoList[#self.redoList + 1] = cmd
  return apply(cmd, bundle, 'old'), cmd
end

---Rétablit la dernière commande annulée.
---@param bundle table
---@return table, commands.Command?
function Stack:redo(bundle)
  local cmd = table.remove(self.redoList)
  if not cmd then
    return bundle, nil
  end
  self.undoList[#self.undoList + 1] = cmd
  return apply(cmd, bundle, 'new'), cmd
end

function Stack:canUndo()
  return #self.undoList > 0
end

function Stack:canRedo()
  return #self.redoList > 0
end

---Libellé de la prochaine commande à annuler / rétablir.
function Stack:peek()
  return self.undoList[#self.undoList], self.redoList[#self.redoList]
end

return M
