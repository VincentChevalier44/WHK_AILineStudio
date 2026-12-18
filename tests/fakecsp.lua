-- Faux environnement CSP minimal pour dessiner les écrans hors jeu (tests de fumée : aucune erreur Lua,
-- aucun texte manquant). Ne simule ni le rendu ni la souris : tous les clics valent « non ».
local M = {}

local Vec2 = {}
Vec2.__index = Vec2
local function vec2(x, y)
  return setmetatable({ x = x or 0, y = y or 0 }, Vec2)
end
Vec2.__add = function(a, b)
  return vec2(a.x + b.x, a.y + b.y)
end
Vec2.__sub = function(a, b)
  return vec2(a.x - b.x, a.y - b.y)
end
Vec2.__mul = function(a, k)
  return vec2(a.x * k, a.y * k)
end
function Vec2:set(x, y)
  self.x, self.y = x, y
  return self
end

local rgbm = setmetatable({}, {
  __call = function(_, r, g, b, m)
    return { r = r or 0, g = g or 0, b = b or 0, mult = m or 1 }
  end,
})
rgbm.colors = { white = rgbm(1, 1, 1, 1), black = rgbm(0, 0, 0, 1), transparent = rgbm(0, 0, 0, 0) }

-- Objet « chaînable » (polices DWrite) : toute méthode le renvoie.
local chain = setmetatable({}, {
  __index = function(self)
    return function()
      return self
    end
  end,
})

M.calls = {}
M.texts = {}

---@param clicks table<string, boolean>?   -- identifiants de ui.invisibleButton qui renvoient « cliqué » une fois
function M.install(clicks)
  M.clicks = clicks or {}
  local FALSE = {
    invisibleButton = true,
    itemHovered = true,
    itemActive = true,
    mouseClicked = true,
    mouseDoubleClicked = true,
    mouseReleased = true,
    mouseDown = true,
    isMouseDragging = true,
    rectHovered = true,
    keyPressed = true,
  }
  local lastId
  local uiT = setmetatable({
    MouseButton = { Left = 0, Right = 1, Middle = 2 },
    KeyIndex = {
      Tab = 9,
      Return = 13,
      Shift = 16,
      Control = 17,
      Escape = 27,
      Left = 37,
      Right = 39,
      Delete = 46,
      D0 = 48,
      B = 66,
      D = 68,
      E = 69,
      L = 76,
      M = 77,
      S = 83,
      T = 84,
      V = 86,
      X = 88,
      Z = 90,
    },
    MouseCursor = { Hand = 7, Arrow = 0 },
    Alignment = { Start = -1, Center = 0, End = 1 },
    InputTextFlags = { Placeholder = 1, ClearButton = 2 },
    StyleColor = { FrameBg = 1, FrameBgHovered = 2, FrameBgActive = 3, Text = 4 },
    DWriteFont = function()
      return chain
    end,
    windowPos = function()
      return vec2(0.3, 0.6)
    end,
    mouseLocalPos = function()
      return vec2(-1, -1)
    end,
    mouseDelta = function()
      return vec2(0, 0)
    end,
    mouseWheel = function()
      return 0
    end,
    measureDWriteText = function(text, size)
      return vec2(#tostring(text) * size * 0.5, size)
    end,
    invisibleButton = function(id)
      lastId = id
      if M.clicks[id] then
        M.clicks[id] = nil
        return true
      end
      return false
    end,
    inputText = function(_, value)
      return value, false
    end,
    dwriteDrawText = function(text)
      M.texts[#M.texts + 1] = text
    end,
    dwriteDrawTextClipped = function(text)
      M.texts[#M.texts + 1] = text
    end,
  }, {
    __index = function(_, k)
      return function()
        M.calls[k] = (M.calls[k] or 0) + 1
        if FALSE[k] then
          return false
        end
        return nil
      end
    end,
  })
  rawset(_G, 'vec2', vec2)
  rawset(_G, 'rgbm', rgbm)
  rawset(_G, 'ui', uiT)
  M.lastId = function()
    return lastId
  end
end

function M.uninstall()
  rawset(_G, 'vec2', nil)
  rawset(_G, 'rgbm', nil)
  rawset(_G, 'ui', nil)
end

return M
