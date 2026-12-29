-- Écriture atomique d'un fichier du tracé (PDR §6 R6).
-- Ordre : <cible>.whk.tmp écrit -> relu en entier et validé -> cible renommée en <cible>.whk.old -> tmp renommé
-- en cible -> cible relue et comparée -> .whk.old supprimé. Les deux renommages se font dans le même dossier.
-- io.replaceFile de CSP n'est pas utilisé : il laisse ou écrase un <cible>.bak, qui peut appartenir à un autre outil.
-- Si le jeu se ferme entre les deux renommages, recover() remet le dossier dans un état cohérent au démarrage.
-- Les seuls fichiers que ce module supprime portent les suffixes .whk.tmp et .whk.old, propres à l'app.
local paths = require('src/core/paths')
local platform = require('src/core/platform')

local M = {}

M.TMP = '.whk.tmp'
M.OLD = '.whk.old'
M.KEEP = '.whk.keep' -- copie mise à l'abri après une double panne : jamais supprimée par l'app

---Remet en état une cible après une écriture interrompue. Renvoie une description de ce qui a été fait, ou nil.
---Chemin refusé par la garde : rien n'est fait.
---@param base string
---@param target string
---@return string?
function M.recover(base, target)
  local okPath, t = pcall(paths.assertInside, base, target)
  if not okPath then
    return nil
  end
  target = t
  local tmp, old = target .. M.TMP, target .. M.OLD
  if platform.isLink(old) or platform.isLink(tmp) then return nil end
  local action
  if platform.exists(old) then
    if platform.exists(target) then
      -- Le second renommage a eu lieu : la cible est la nouvelle version, vérifiée avant renommage.
      platform.deleteFile(old)
      action = 'ancienne copie de sécurité retirée'
    else
      -- Interruption entre les deux renommages : on remet l'ancien fichier.
      local ok = platform.moveFile(old, target, false)
      action = ok and 'fichier précédent remis en place' or 'échec de la remise en place'
    end
  end
  if platform.exists(tmp) then
    platform.deleteFile(tmp)
    action = action or 'fichier temporaire retiré'
  end
  return action
end

---Écrit data dans target de façon atomique. validate(relu) -> ok, err est appelé sur la relecture complète.
---En cas d'échec, la cible garde son contenu d'avant et la fonction renvoie false, message.
---@param base string                    -- dossier hors duquel rien n'est écrit (paths.assertInside)
---@param target string
---@param data string
---@param validate (fun(data:string):(boolean, string?))?
---@return boolean ok, string? err
function M.write(base, target, data, validate)
  local okPath, t = pcall(paths.assertInside, base, target)
  if not okPath then
    return false, tostring(t)
  end
  target = t
  local tmp, old = target .. M.TMP, target .. M.OLD
  M.recover(base, target)
  if platform.isLink(tmp) or platform.isLink(old) or platform.exists(old) or platform.exists(tmp) then
    return false, 'fichiers temporaires impossibles à retirer près de ' .. target
  end
  local function cleanup()
    if platform.exists(tmp) then
      platform.deleteFile(tmp)
    end
  end
  local ok, e = platform.writeFile(tmp, data)
  if not ok then
    cleanup()
    return false, 'écriture impossible (' .. tostring(e) .. ')'
  end
  local back = platform.readFile(tmp)
  if back ~= data then
    cleanup()
    return false, 'relecture du fichier temporaire différente (disque plein ?)'
  end
  if validate then
    local ran,v,ve=pcall(validate,back)
    if not ran or not v then
      if not ran then ve=v end
      cleanup()
      return false, 'validation refusée : ' .. tostring(ve)
    end
  end
  local hadTarget = platform.exists(target)
  if hadTarget then
    ok, e = platform.moveFile(target, old, false)
    if not ok then
      cleanup()
      return false, 'fichier en jeu verrouillé ou en lecture seule (' .. tostring(e) .. ')'
    end
  end
  ok, e = platform.moveFile(tmp, target, false)
  if not ok then
    if hadTarget then
      platform.moveFile(old, target, false)
    end
    cleanup()
    return false, 'remplacement impossible (' .. tostring(e) .. ')'
  end
  if platform.readFile(target) ~= data then
    -- Cas extrême : on remet l'ancien fichier. Si la cible fautive ne peut pas être retirée, .whk.old est gardé
    -- tel quel (jamais supprimé) et l'échec est dit tel qu'il est.
    local delOk, de = platform.deleteFile(target)
    if not delOk then
      -- .whk.old serait retiré par le prochain recover() (cible présente) : il est mis à l'abri sous .whk.keep,
      -- nom que ce module ne supprime jamais.
      local kept = hadTarget and platform.moveFile(old, target .. M.KEEP, false)
      return false,
        'relecture finale différente et fichier écrit impossible à retirer ('
          .. tostring(de)
          .. ') : '
          .. (
            hadTarget
              and ('le fichier précédent est gardé dans ' .. paths.basename(kept and (target .. M.KEEP) or old))
            or 'aucun fichier précédent'
          )
    end
    if hadTarget then
      local mvOk = platform.moveFile(old, target, false)
      if not mvOk then
        return false, 'relecture finale différente : fichier précédent gardé dans ' .. paths.basename(old)
      end
    end
    return false, 'relecture finale différente : fichier précédent remis en place'
  end
  if hadTarget then
    platform.deleteFile(old)
  end
  return true
end

---Supprime un fichier du tracé (restauration d'une origine où il était absent). L'appelant l'a archivé avant (R5).
---La suppression est directe : passer par .whk.old ferait revenir le fichier au prochain recover() si la
---suppression de .whk.old échouait.
---@param base string
---@param target string
---@return boolean ok, string? err
function M.remove(base, target)
  local okPath, t = pcall(paths.assertInside, base, target)
  if not okPath then
    return false, tostring(t)
  end
  target = t
  M.recover(base, target)
  if not platform.exists(target) then
    return true
  end
  local ok, e = platform.deleteFile(target)
  if not ok then
    return false, 'suppression impossible (' .. tostring(e) .. ')'
  end
  return true
end

---Crée un fichier qui ne doit pas exister (origine, archive) puis vérifie son empreinte.
---Ne remplace jamais un fichier existant.
---@param base string
---@param target string
---@param data string
---@return boolean ok, string? err
function M.create(base, target, data)
  local okPath, t = pcall(paths.assertInside, base, target)
  if not okPath then
    return false, tostring(t)
  end
  target = t
  if platform.exists(target) then
    return false, 'fichier déjà présent : ' .. target
  end
  local tmp = target .. M.TMP
  if platform.isLink(tmp) or (platform.exists(tmp) and not platform.deleteFile(tmp)) then
    return false, 'fichier temporaire inaccessible'
  end
  local ok, e = platform.writeFile(tmp, data)
  if not ok or platform.readFile(tmp) ~= data then
    if platform.exists(tmp) then
      platform.deleteFile(tmp)
    end
    return false, 'écriture impossible (' .. tostring(e or 'relecture différente') .. ')'
  end
  ok, e = platform.moveFile(tmp, target, false)
  if not ok then
    platform.deleteFile(tmp)
    return false, 'création impossible (' .. tostring(e) .. ')'
  end
  return true
end

return M
