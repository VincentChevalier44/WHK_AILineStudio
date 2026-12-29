-- Réglages › Versions et restauration (PDR §15.4, R5, R7 ; maquette « Versions ») : pour le tracé importé, les
-- origines verrouillées et les versions archivées, comparées aux fichiers en jeu (empreintes du manifeste).
-- Restaurer archive d'abord l'état en jeu (versions.restore), après confirmation ; renommer, épingler,
-- supprimer une version (jamais une origine) ; rétention.
local backup = require('src/core/backup')
local draw = require('src/ui/draw')
local i18n = require('src/i18n/init')
local jobs = require('src/core/jobs')
local theme = require('src/ui/theme')
local versions = require('src/core/versions')
local widgets = require('src/ui/widgets')
local upper = require('src/i18n/init').upper

local M = {}
local c = theme.c
local t = i18n.t

M.PAD = 28 -- px logiques
M.LIST_SHARE = 0.52 -- part de la largeur pour la liste
M.ROW_H = 48 -- px logiques

local function fmtDate(sec)
  return os.date('%d/%m/%Y %H:%M', sec or 0)
end

-- Lignes de la liste : origines (premier import, dernière mise à jour du mod si elle diffère), puis versions.
local function rows(st)
  local out = {}
  local latestDiffers = false
  for _, f in ipairs(backup.FILES) do
    if #st.manifest.files[f.key].origins > 1 then
      latestDiffers = true
    end
  end
  local function originDate(which)
    local d = 0
    for _, f in ipairs(backup.FILES) do
      local o = st.manifest.files[f.key].origins
      local e = which == 'latest' and o[#o] or o[1]
      d = math.max(d, e.date or 0)
    end
    return d
  end
  local list = versions.list(st) or {}
  for _, e in ipairs(list) do
    out[#out + 1] = { kind = 'version', entry = e, spec = { id = e.id }, name = e.name, date = e.date }
  end
  if latestDiffers then
    out[#out + 1] =
      { kind = 'origin', spec = { origin = 'latest' }, name = t('versions.originLatest'), date = originDate('latest') }
  end
  out[#out + 1] =
    { kind = 'origin', spec = { origin = 'first' }, name = t('versions.originFirst'), date = originDate('first') }
  return out
end

local function sizeText(r)
  if not r or r.absent then
    return t('versions.absent')
  end
  return i18n.format(r.size / 1024, 'int') .. ' Ko'
end

local function restore(app, st, row, u)
  local cur = app.state().session.current
  local ws=app.state().ws
  local version=ws and ws.version
  app.dialog({
    title = t('versions.restoreTitle'),
    body = t('versions.restoreBody', { name = row.name }),
    color = c.warn,
    buttons = {
      { label = t('common.cancel') },
      {
        label = t('versions.restore'),
        style = 'amber',
        action = function()
          u.busy = true
          local job = jobs.start('restore', function()
            return versions.restore(st, row.spec)
          end)
          job.onDone = function(j)
            u.busy = false
            local res = j.ok and j.result or { ok = false, error = tostring(j.error) }
            if res.ok and (app.state().ws~=ws or (ws and ws.version~=version) or app.state().session.current~=cur) then
              u.msg={key='studio.previous',color=c.warnText}
            elseif res.ok then
              u.msg = { key = 'versions.restored', color = c.ok }
              require('src/ui/screens/import').startImport(app, cur.layout)
            elseif res.newOrigin then
              u.msg = {
                key = 'verify.newOriginBody',
                params = { files = table.concat(res.newOrigin, ', ') },
                color = c.warnText,
              }
            else
              u.msg =
                { key = 'versions.restoreFailed', params = { message = tostring(res.error) }, color = c.errorText }
            end
          end
          app.run(job)
        end,
      },
    },
  })
end

local function detail(app, st, row, x, y, w, h, u, canWrite)
  local cx = x + 20
  local cw = w - 40
  draw.rect(x, y, w, h, c.bgPanel)
  draw.frame(x, y, w, h, c.line)
  local tag = row.kind == 'origin' and t('versions.tag.origin') or t('versions.tag.' .. (row.entry.kind or 'save'))
  widgets.caption(tag, cx, y + 16, row.kind == 'origin' and c.accentText or c.text3, 10.5)
  draw.textBox(row.name, 'title', 18, cx, y + 32, cw, 26, 'start', 'center', false, c.text)
  draw.textBox(fmtDate(row.date), 'mono', 11, cx, y + 60, cw, 18, 'start', 'center', false, c.text2)
  -- Comparaison avec les fichiers en jeu (empreintes).
  local files = versions.target(st, row.spec) or {}
  local ty = y + 92
  widgets.caption(t('versions.compare'), cx, ty, c.text3, 10)
  ty = ty + 20
  local c1, c2, c3 = cx, cx + cw * 0.42, cx + cw * 0.72
  draw.textBox(t('versions.col.version'), 'label', 10, c2, ty, cw * 0.3, 16, 'start', 'center', false, c.text3)
  draw.textBox(t('versions.col.game'), 'label', 10, c3, ty, cw * 0.28, 16, 'start', 'center', false, c.text3)
  ty = ty + 20
  local lv=require('src/core/layout_versions')
  local same = lv.same(files.whk,lv.current(st))
  for _, f in ipairs(backup.FILES) do
    local a, b = files[f.key], st.current and st.current[f.key]
    local eq = a and b and ((a.absent and b.absent) or (not a.absent and not b.absent and a.sha256 == b.sha256))
    same = same and eq
    draw.textBox(f.name, 'mono', 11.5, c1, ty, cw * 0.42, 20, 'start', 'center', false, c.text)
    draw.textBox(sizeText(a), 'mono', 11.5, c2, ty, cw * 0.3, 20, 'start', 'center', false, c.text2)
    draw.textBox(sizeText(b), 'mono', 11.5, c3, ty, cw * 0.2, 20, 'start', 'center', false, c.text2)
    draw.textBox(
      eq and '=' or '≠',
      'monoSemi',
      13,
      cx + cw - 16,
      ty,
      16,
      20,
      'end',
      'center',
      false,
      eq and c.ok or c.warn
    )
    ty = ty + 24
  end
  ty = ty + 10
  draw.textBox(
    same and t('versions.sameAsGame') or t('versions.differs'),
    'body',
    12,
    cx,
    ty,
    cw,
    20,
    'start',
    'center',
    false,
    same and c.ok or c.textButton
  )
  ty = ty + 34
  -- Actions.
  local rl = upper(t('versions.restore'))
  if widgets.button('##vrestore', rl, cx, ty, cw, 36, 'amber', same or not canWrite or u.busy, 12.5) then
    restore(app, st, row, u)
  end
  ty = ty + 44
  if row.kind == 'origin' then
    draw.textBox(t('versions.locked'), 'body', 11.5, cx, ty, cw, 34, 'start', 'start', true, c.text3)
    return
  end
  local e = row.entry
  -- Renommer : champ de saisie puis bouton.
  u.rename = u.rename or {}
  if u.rename.id ~= e.id then
    u.rename = { id = e.id, text = e.name }
  end
  u.rename.text = widgets.input('##vname', u.rename.text, t('versions.namePlaceholder'), cx, ty, cw - 130, 30)
  if widgets.button('##vrename', upper(t('versions.rename')), cx + cw - 120, ty, 120, 30, 'dark', u.busy, 11.5) then
    local ok, err = versions.rename(st, e.id, u.rename.text)
    u.msg = ok and { key = 'versions.renamed', color = c.ok }
      or { key = 'versions.error', params = { message = tostring(err) }, color = c.errorText }
  end
  ty = ty + 40
  local pl = upper(t(e.pinned and 'versions.unpin' or 'versions.pin'))
  local half = (cw - 8) / 2
  if widgets.button('##vpin', pl, cx, ty, half, 30, 'dark', u.busy, 11.5) then
    local ok, err = versions.setPinned(st, e.id, not e.pinned)
    if not ok then
      u.msg = { key = 'versions.error', params = { message = tostring(err) }, color = c.errorText }
    end
  end
  if widgets.button('##vdel', upper(t('versions.delete')), cx + half + 8, ty, half, 30, 'red', u.busy, 11.5) then
    local cap=require('src/core/layout_retention').estimate(st,e)
    local info=cap>0 and ('\n'..t('studio.gridSize',{mb=('%.2f'):format(cap/1048576)})) or ''
    app.dialog({
      title = t('versions.delete'),
      body = t('versions.deleteBody', { name = e.name })..info,
      color = c.error,
      buttons = {
        { label = t('common.cancel') },
        {
          label = t('versions.delete'),
          style = 'red',
          action = function()
            local ok, err = versions.remove(st, e.id)
            u.sel = nil
            u.msg = ok and ((st.reclaimedBytes or 0)>0 and
              {key='studio.gridFreed',params={mb=('%.2f'):format(st.reclaimedBytes/1048576)},color=c.ok}
              or {key='versions.deleted',color=c.ok})
              or { key = 'versions.error', params = { message = tostring(err) }, color = c.errorText }
          end,
        },
      },
    })
  end
end

function M.draw(app, x, y, w, h)
  local st = app.state()
  st.ui.versions = st.ui.versions or {}
  local u = st.ui.versions
  local x0, cw = x + M.PAD, w - 2 * M.PAD
  local cur = st.session.current
  draw.textBox(upper(t('versions.title')), 'title', 18, x0, y + 18, cw, 26, 'start', 'center', false, c.text)
  local bst = cur and cur.backup
  if not bst then
    local why = cur and cur.backupError and t('versions.noBackup') or t('versions.noTrack')
    draw.textBox(why, 'body', 13, x0, y + 56, cw, 60, 'start', 'start', true, c.text2)
    return
  end
  local name = cur.layout.name or ''
  draw.textBox(name, 'bodySemi', 13, x0, y + 46, cw, 20, 'start', 'center', false, c.accentText)
  local list = rows(bst)
  local lw = cw * M.LIST_SHARE
  local ly = y + 78
  u.sel = u.sel or 1
  if u.sel > #list then
    u.sel = 1
  end
  for i, row in ipairs(list) do
    local on = u.sel == i
    local clicked, hov = draw.hit('##vrow' .. i, x0, ly, lw, M.ROW_H - 4)
    draw.rect(x0, ly, lw, M.ROW_H - 4, on and c.bgSelected or (hov and c.bgHover or c.bgField))
    if on then
      draw.rect(x0, ly, 3, M.ROW_H - 4, c.accent)
    end
    local icon = row.kind == 'origin' and '◆' or (row.entry.pinned and '●' or '○')
    draw.textBox(
      icon,
      'body',
      12,
      x0 + 10,
      ly,
      18,
      M.ROW_H - 4,
      'center',
      'center',
      false,
      row.kind == 'origin' and c.accentText or c.text2
    )
    draw.textBox(row.name, 'bodySemi', 13, x0 + 34, ly + 4, lw - 200, 20, 'start', 'center', false, c.text)
    draw.textBox(fmtDate(row.date), 'mono', 10.5, x0 + 34, ly + 24, lw - 200, 16, 'start', 'center', false, c.text3)
    local tag = row.kind == 'origin' and t('versions.tag.origin') or t('versions.tag.' .. (row.entry.kind or 'save'))
    draw.textBox(upper(tag), 'cond', 10.5, x0 + lw - 160, ly, 150, M.ROW_H - 4, 'end', 'center', false, c.text3)
    if clicked then
      u.sel = i
    end
    ly = ly + M.ROW_H
    if ly > y + h - 140 then
      break
    end
  end
  -- Rétention (les origines ne comptent pas).
  local idx = versions.load(bst)
  local keep = idx and idx.retention or versions.RETENTION_DEFAULT
  local ry = y + h - 92
  draw.textBox(t('versions.retention'), 'body', 12, x0, ry, lw - 130, 30, 'start', 'center', true, c.text2)
  if
    widgets.button(
      '##vkeepMinus',
      '−',
      x0 + lw - 120,
      ry,
      34,
      30,
      'dark',
      keep <= versions.RETENTION_MIN or u.busy,
      14
    )
  then
    -- Baisser la rétention supprime aussitôt les plus anciennes versions non épinglées : confirmation d'abord.
    local n = versions.wouldDrop(bst, keep - 1)
    local function apply()
      local ok, err = versions.setRetention(bst, keep - 1)
      if not ok then
        u.msg = { key = 'versions.error', params = { message = tostring(err) }, color = c.errorText }
      end
    end
    if n > 0 then
      app.dialog({
        title = t('versions.retention'),
        body = t('versions.retentionDrop', { n = n }),
        color = c.error,
        buttons = {
          { label = t('common.cancel') },
          { label = t('versions.delete'), style = 'red', action = apply },
        },
      })
    else
      apply()
    end
  end
  draw.textBox(tostring(keep), 'monoSemi', 14, x0 + lw - 84, ry, 48, 30, 'center', 'center', false, c.text)
  if
    widgets.button('##vkeepPlus', '+', x0 + lw - 34, ry, 34, 30, 'dark', keep >= versions.RETENTION_MAX or u.busy, 14)
  then
    versions.setRetention(bst, keep + 1)
  end
  draw.textBox(t('versions.footer'), 'body', 11, x0, y + h - 50, cw, 20, 'start', 'center', false, c.text3)
  if u.msg then
    draw.textBox(
      t(u.msg.key, u.msg.params),
      'body',
      12,
      x0 + lw + 20,
      y + h - 50,
      cw - lw - 20,
      20,
      'start',
      'center',
      false,
      u.msg.color or c.text2
    )
  end
  local canWrite = not cur.readOnly and st.session.canWrite()
  detail(app, bst, list[u.sel], x0 + lw + 20, y + 78, cw - lw - 20, h - 140, u, canWrite)
end

return M
