-- Document de travail d'un tracé importé : bundle courant, origine lue à l'import, pile d'annulation,
-- diagnostic et états « corrigé / ignoré ». Pur : rien n'est écrit sur disque avant l'enregistrement (§14).
local binio = require('src/core/binio')
local commands = require('src/core/commands')
local spline = require('src/core/spline_io')
local diagnostics = require('src/core/diagnostics')
local platform = require('src/core/platform')

local M = {}

---@class workspace.State
---@field layout table
---@field loaded table           -- track_scan.load
---@field origin table           -- bundle tel que lu à l'import
---@field bundle table           -- bundle courant { fast, pit, hints }
---@field stack commands.Stack
---@field ignored table<string, boolean>
---@field fixed table[]          -- problèmes corrigés pendant la session (affichés « Corrigé »)
---@field cats table<string, boolean>
---@field result table?          -- dernier diagnostic
---@field resultVersion integer
---@field version integer        -- incrémenté à chaque modification du bundle
---@field game table
---@field readOnly boolean

---Ouvre le document de travail d'un import réussi.
---@param current table   -- session.current
---@param cats table<string, boolean>?
---@return workspace.State
function M.new(current, cats)
  local l = current.loaded
  local bundle = { fast = l.fast, pit = l.pit, hints = l.hints }
  return {
    layout = current.layout,
    loaded = l,
    origin = { fast = l.fast, pit = l.pit, hints = l.hints },
    bundle = bundle,
    stack = commands.stack(),
    ignored = {},
    fixed = {},
    cats = cats or { f1 = false, gt3 = true, touring = false },
    result = nil,
    resultVersion = -1,
    version = 0,
    game = l.game or {},
    readOnly = current.readOnly,
  }
end

---Applique les réglages propres au tracé (track_prefs) : problèmes ignorés, lignes blanches, zone du limiteur.
---Le contexte de jeu reçoit une copie : les données lues en jeu (l.game) ne sont jamais modifiées.
---@param ws workspace.State
---@param prefs track_prefs.Prefs
function M.applyPrefs(ws, prefs)
  ws.prefs = prefs
  local game = {}
  for k, v in pairs(ws.loaded.game or {}) do
    game[k] = v
  end
  game.whiteLines = prefs.respectWhite ~= false and prefs.whiteLines or nil
  game.pitLimiter = prefs.pitLimiter
  ws.game = game
  ws.ignored = {}
  for uid in pairs(prefs.ignored or {}) do
    ws.ignored[uid] = true
  end
  ws.resultVersion = -1
end

---Contexte du diagnostic pour le bundle courant.
---@param ws workspace.State
---@return table
function M.context(ws)
  local ctx = diagnostics.context(ws.bundle, ws.loaded, {
    origin = ws.origin,
    originLines = ws.originLines,
    cats = ws.cats,
    game = ws.game,
    calib = ws.prefs and ws.prefs.calib,
  })
  ws.originLines = ctx.origin
  return ctx
end

---Lance le diagnostic (dans une tâche : les contrôles cèdent la main par platform.yield).
---@param ws workspace.State
---@return table result
function M.analyse(ws)
  local version = ws.version
  local ctx = M.context(ws)
  platform.yield()
  local r = diagnostics.run(ws.bundle, ctx, ws.ignored)
  r.ctx = ctx
  -- Un problème corrigé qui réapparaît (annulation, autre retouche) quitte la liste « corrigés ».
  local present = {}
  for _, p in ipairs(r.problems) do
    present[p.uid] = true
  end
  local keep = {}
  for _, p in ipairs(ws.fixed) do
    if not present[p.uid] then
      keep[#keep + 1] = p
    end
  end
  ws.fixed = keep
  ws.result, ws.resultVersion = r, version
  return r
end

---Le diagnostic est-il à jour ?
---@param ws workspace.State
---@return boolean
function M.fresh(ws)
  return ws.result ~= nil and ws.resultVersion == ws.version
end

-- Deux documents spline aux contenus identiques (points, extra et champs Lua) ?
local function sameDoc(a, b)
  if a == b then
    return true
  end
  if not a or not b or a.n ~= b.n then
    return false
  end
  if not binio.memeq(a.points, b.points, a.n * spline.POINT_SIZE) then
    return false
  end
  if not binio.memeq(a.extra, b.extra, a.n * spline.EXTRA_SIZE) then
    return false
  end
  for k, v in pairs(a) do
    if k ~= 'points' and k ~= 'extra' and b[k] ~= v then
      return false
    end
  end
  for k, v in pairs(b) do
    if k ~= 'points' and k ~= 'extra' and a[k] ~= v then
      return false
    end
  end
  return true
end
M.sameDoc = sameDoc

-- Un fichier revenu à l'identique de l'origine (annulation, retouche inverse) reprend la référence d'origine :
-- il n'est plus « modifié » et ne sera pas réécrit.
local function normalize(ws)
  for _, k in ipairs({ 'fast', 'pit' }) do
    if ws.bundle[k] ~= ws.origin[k] and sameDoc(ws.bundle[k], ws.origin[k]) then
      local b = {}
      for key, v in pairs(ws.bundle) do
        b[key] = v
      end
      b[k] = ws.origin[k]
      ws.bundle = b
    end
  end
end

---Remplace le bundle courant par une version modifiée, par une commande annulable.
---@param ws workspace.State
---@param label table          -- { key, params }
---@param after table
---@return boolean changed
function M.commit(ws, label, after)
  local b, changed = ws.stack:push(label, ws.bundle, after)
  if changed then
    ws.bundle = b
    normalize(ws)
    ws.version = ws.version + 1
  end
  return changed
end

---@param ws workspace.State
---@return commands.Command?
function M.undo(ws)
  local b, cmd = ws.stack:undo(ws.bundle)
  if cmd then
    ws.bundle = b
    normalize(ws)
    ws.version = ws.version + 1
  end
  return cmd
end

---@param ws workspace.State
---@return commands.Command?
function M.redo(ws)
  local b, cmd = ws.stack:redo(ws.bundle)
  if cmd then
    ws.bundle = b
    normalize(ws)
    ws.version = ws.version + 1
  end
  return cmd
end

---Le document diffère-t-il de l'origine lue à l'import ?
---@param ws workspace.State
---@return boolean
function M.dirty(ws)
  local b, o = ws.bundle, ws.origin
  return b.fast ~= o.fast or b.pit ~= o.pit or b.hints ~= o.hints
end

---Fichiers modifiés depuis l'import (noms courts).
---@param ws workspace.State
---@return string[]
function M.changedFiles(ws)
  local out = {}
  for _, k in ipairs({ { 'fast', 'fast_lane' }, { 'pit', 'pit_lane' }, { 'hints', 'ai_hints' } }) do
    if ws.bundle[k[1]] ~= ws.origin[k[1]] then
      out[#out + 1] = k[2]
    end
  end
  return out
end

---Ignore (ou réactive) un problème.
---@param ws workspace.State
---@param uid string
---@param on boolean
function M.ignore(ws, uid, on)
  ws.ignored[uid] = on or nil
  if ws.prefs then
    ws.prefs.ignored[uid] = on or nil
  end
  ws.resultVersion = -1
end

---Retient un problème corrigé (affichage « Corrigé » jusqu'à ce qu'il réapparaisse).
---@param ws workspace.State
---@param p table
function M.markFixed(ws, p)
  for _, q in ipairs(ws.fixed) do
    if q.uid == p.uid then
      return
    end
  end
  ws.fixed[#ws.fixed + 1] = p
end

---Change les catégories de référence (le diagnostic est à refaire).
---@param ws workspace.State
---@param cat string
---@param on boolean
function M.setCat(ws, cat, on)
  ws.cats[cat] = on
  ws.resultVersion = -1
end

return M
