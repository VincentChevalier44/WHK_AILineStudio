-- Chemins Windows : normalisation et garde anti-sortie de dossier (PDR §3, §18).
-- Toute écriture de l'app passe par assertInside(base, cible). Sont refusés : '..', chemins UNC et préfixes
-- \\?\ \\.\, lecteurs différents, flux alternatifs (':' hors lettre de lecteur), caractères interdits ou de contrôle,
-- noms réservés (CON, NUL, COM1…), segments finissant par un point ou une espace, liens symboliques et jonctions.
-- La comparaison ignore la casse ASCII (les lettres accentuées sont comparées telles quelles : refus en cas de doute).
local platform = require('src/core/platform')

local M = {}

local RESERVED = {
  CON = true,
  PRN = true,
  AUX = true,
  NUL = true,
  ['CONIN$'] = true,
  ['CONOUT$'] = true,
}
for i = 0, 9 do
  RESERVED['COM' .. i] = true
  RESERVED['LPT' .. i] = true
end
-- Exposants ¹ ² ³ : aussi des périphériques pour Windows (J9 m2).
for _, sup in ipairs({ '\194\185', '\194\178', '\194\179' }) do
  RESERVED['COM' .. sup] = true
  RESERVED['LPT' .. sup] = true
end

local function fail(msg)
  return nil, msg
end

---Vérifie un nom de fichier ou de dossier isolé (un seul segment).
---@param seg string
---@return boolean ok, string? err
function M.checkSegment(seg)
  if seg == '' then
    return false, 'segment vide'
  end
  if seg == '.' or seg == '..' then
    return false, 'segment relatif interdit : ' .. seg
  end
  if seg:find('[%c<>:"/\\|%?%*]') then
    return false, 'caractère interdit dans « ' .. seg .. ' »'
  end
  if seg:find('[%. ]$') then
    return false, 'nom finissant par un point ou une espace : « ' .. seg .. ' »'
  end
  local stem = seg:match('^([^%.]*)'):upper():gsub('%s+$', '')
  if RESERVED[stem] then
    return false, 'nom réservé Windows : ' .. seg
  end
  if #seg > 255 then
    return false, 'nom trop long'
  end
  return true
end

---Normalise un chemin absolu Windows : séparateurs '\', pas de doublon ni de '\' final (sauf racine), segments '.'
---retirés. Renvoie nil, erreur pour tout chemin refusé.
---@param p string
---@return string?, string?
function M.normalize(p)
  if type(p) ~= 'string' or p == '' then
    return fail('chemin vide')
  end
  if p:find('%z') then
    return fail('octet nul dans le chemin')
  end
  local s = p:gsub('/', '\\')
  if s:sub(1, 2) == '\\\\' then
    return fail('chemin réseau ou préfixe \\\\?\\ refusé : ' .. p)
  end
  local drive, rest = s:match('^(%a):\\(.*)$')
  if not drive then
    return fail('chemin absolu avec lettre de lecteur attendu : ' .. p)
  end
  local out = { drive:upper() .. ':' }
  for seg in rest:gmatch('[^\\]+') do
    if seg ~= '.' then
      local ok, e = M.checkSegment(seg)
      if not ok then
        return fail(e)
      end
      out[#out + 1] = seg
    end
  end
  if #out == 1 then
    return out[1] .. '\\'
  end
  return table.concat(out, '\\')
end

---Assemble des segments (chacun vérifié) sous un chemin de base normalisé.
---@param base string
---@param ... string
---@return string?, string?
function M.join(base, ...)
  local b, e = M.normalize(base)
  if not b then
    return nil, e
  end
  local parts = { (b:gsub('\\$', '')) }
  for i = 1, select('#', ...) do
    local piece = select(i, ...)
    for seg in tostring(piece):gsub('/', '\\'):gmatch('[^\\]+') do
      local ok, err = M.checkSegment(seg)
      if not ok then
        return nil, err
      end
      parts[#parts + 1] = seg
    end
  end
  return table.concat(parts, '\\')
end

---Dossier parent ('C:\a\b' -> 'C:\a').
---@param p string
---@return string
function M.dirname(p)
  local d = p:match('^(.*)\\[^\\]+$') or p
  if d:match('^%a:$') then
    d = d .. '\\'
  end
  return d
end

---Dernier segment.
---@param p string
---@return string
function M.basename(p)
  return p:match('([^\\/]+)[\\/]*$') or p
end

---Vrai si a et b désignent le même chemin (normalisés, casse ASCII ignorée).
---@param a string
---@param b string
---@return boolean
function M.same(a, b)
  local na, nb = M.normalize(a), M.normalize(b)
  return na ~= nil and nb ~= nil and na:lower() == nb:lower()
end

---Vérifie que target est strictement sous base et qu'aucun segment entre les deux n'est un lien.
---@param base string
---@param target string
---@return string? normalizedTarget, string? err
function M.checkInside(base, target)
  local b, e1 = M.normalize(base)
  if not b then
    return nil, e1
  end
  local t, e2 = M.normalize(target)
  if not t then
    return nil, e2
  end
  local bl, tl = b:gsub('\\$', ''):lower(), t:lower()
  if #tl <= #bl + 1 or tl:sub(1, #bl + 1) ~= bl .. '\\' then
    return nil, ('écriture refusée hors de %s : %s'):format(b, t)
  end
  -- Liens symboliques et jonctions : la base elle-même et chaque segment sous la base.
  local cur = b:gsub('\\$', '')
  if platform.isLink(cur) then
    return nil, 'le dossier de base est un lien : ' .. cur
  end
  for seg in t:sub(#bl + 2):gmatch('[^\\]+') do
    cur = cur .. '\\' .. seg
    if platform.isLink(cur) then
      return nil, 'lien symbolique ou jonction refusé : ' .. cur
    end
  end
  return t
end

---Comme checkInside, mais lève une erreur en cas de refus.
---@param base string
---@param target string
---@return string normalizedTarget
function M.assertInside(base, target)
  local t, e = M.checkInside(base, target)
  if not t then
    error('paths.assertInside : ' .. e, 2)
  end
  return t
end

---Transforme un nom saisi par l'utilisateur (nom de version) en segment sûr, ou nil si rien n'en reste.
---@param name string
---@param maxLen integer?
---@return string?
function M.safeName(name, maxLen)
  if type(name) ~= 'string' then
    return nil
  end
  local s = name:gsub('[%c<>:"/\\|%?%*]', '_'):gsub('^[%s%.]+', ''):gsub('[%s%.]+$', '')
  s = s:sub(1, maxLen or 60):gsub('[%s%.]+$', '')
  -- Ne pas couper un caractère UTF-8 en deux : retire le dernier caractère s'il est incomplet.
  if #s > 0 and s:byte(#s) >= 0x80 then
    local i = #s
    while i > 1 and s:byte(i) >= 0x80 and s:byte(i) < 0xC0 do
      i = i - 1
    end
    local lead = s:byte(i)
    local need = lead >= 0xF0 and 4 or lead >= 0xE0 and 3 or lead >= 0xC0 and 2 or 1
    if #s - i + 1 < need then
      s = s:sub(1, i - 1):gsub('[%s%.]+$', '')
    end
  end
  if s == '' or not M.checkSegment(s) then
    return nil
  end
  return s
end

return M
