-- Noyau et tests : LuaJIT pur, aucune globale CSP.
std = 'luajit'
max_line_length = 120
codes = true
exclude_files = { 'tests/fixtures/**', 'tools/**', 'tests/tmp/**' }

-- Globales de Custom Shaders Patch, autorisées seulement hors du noyau.
local csp = {
  read_globals = {
    'ac', 'ui', 'render', 'physics', 'web', 'os', 'io', 'JSON', 'stringify',
    'vec2', 'vec3', 'vec4', 'rgb', 'rgbm', 'mat4x4', 'quat', 'setInterval', 'setTimeout', 'clearInterval',
    'clearTimeout', 'table', 'math', 'string',
  },
  globals = { 'script' },
}
files['WHK_AILineStudio.lua'] = csp
files['src/ui/**'] = csp
files['src/render3d/**'] = csp
files['src/game/**'] = csp
files['src/core/platform_csp.lua'] = csp

-- Textes traduits : une phrase par ligne, la longueur n'est pas bornée.
files['src/i18n/en/**'] = { max_line_length = false }
files['src/i18n/fr/**'] = { max_line_length = false }
