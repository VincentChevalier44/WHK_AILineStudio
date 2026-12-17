# Contrats internes (J3 → J7)

Document de référence pour les modules du noyau écrits en parallèle. Le PDR reste la source de vérité ; ce document fixe les **formes de données** entre modules. Toute évolution d'un contrat est faite ici d'abord.

## Règles communes

- Lua compatible LuaJIT, modules `local M = {} … return M`, aucune globale, annotations LuaLS sur toute fonction publique, commentaires en français.
- Constantes de seuils regroupées en tête de module, nommées, avec l'unité.
- `src/core/` est pur : aucun appel CSP (`ac.*`, `ui.*`, `physics.*`), aucune lecture ni écriture de fichier dans les diagnostics et corrections (PDR §4).
- Aucun texte d'interface en dur : chaque message est une **clé i18n** et des paramètres (`{ key = 'diag.D01.title', params = { gap = 7.2 } }`). Les textes anglais de chaque domaine sont dans `src/i18n/en/<domaine>.lua` (table plate `clé → texte`), les français dans `src/i18n/fr/<domaine>.lua`, avec les mêmes paramètres.
- **Paramètres typés** : les valeurs restent en unités SI dans `params`, et le texte dit comment les afficher : `{gap:m}` (mètres → « 7.2 m » ou « 24 ft »), `{len:km}`, `{v:kmh}` (m/s → « 90 km/h » ou « 56 mph »), `{a:mps2}`, `{value:pct}` (0,96 → « 96 % »), `{angle:deg}` (rad → degrés), `{t:s}`, `{n:int}`, `{x:n1}`. L'unité est écrite par le formateur : le texte n'ajoute jamais « m » ni « km/h ». Sans type, `{name}` affiche la valeur telle quelle (texte).
- Fichiers de textes par contrôle et par correction : `src/i18n/<en|fr>/diag/dNN.lua`, `src/i18n/<en|fr>/fix/fNN.lua` (chargés automatiquement).
- Indices de points 0-based (tableaux `ffi` des documents `spline_io`). Abscisses `s` en mètres depuis le point 0 (`geometry.Line.s`).
- Tests : un fichier `tests/test_<module>.lua` par module (découverte automatique par `tests/run.lua`), fonction `return function(test) … end`, assertions de `tests/lib.lua`. Données : `tests/synth.lua` (`doc`, `stadium`, `fromXZ`) et fixtures réelles (`t.fixtures()`, `t.readFile`).
- Contrôles avant de rendre la main, depuis le dossier de l'app :
  - `C:/Users/vince/AppData/Local/Programs/LuaJIT/bin/luajit.exe tests/run.lua` ;
  - `C:/Users/vince/AppData/Local/Programs/luacheck/luacheck.exe .` (zéro avertissement) ;
  - `C:/Users/vince/AppData/Local/Microsoft/WinGet/Packages/JohnnyMorganz.StyLua_Microsoft.Winget.Source_8wekyb3d8bbwe/stylua.exe --check .`.

## Modules existants (ne pas modifier sans nécessité, ajouter plutôt)

| Module | Rôle |
|---|---|
| `spline_io` | `read(bytes) → doc` / `write(doc) → bytes` / `clone(doc)` ; `doc = { version, n, lapTime, sampleCount, points (ffi whk_ai_point[n] : x,y,z,length,id), extra (ffi whk_ai_extra[n] : v[0..17]), hasGrid, grid, gridRaw?, gridSrc?, gridOffset? }` ; champs extra : `spline_io.F` |
| `geometry` | `geometry.line(doc, closed) → Line` : `s[]`, `total`, `pos`, `tangent`, `leftNormal`, `headingChange`, `curvature`, `curvatures`, `locate`, `pointAt`, `extraAt`, `indicesBetween`, `project(x, z)`, `turns()`, `turnAt`, `forward`, `wrapS`, `update()` après modification des points |
| `hints_io` | `read(text) → hd` ; `hd.zones` (kind `HINT`/`BRAKEHINT`/`DANGER`/`MAXSPEED`, `start`, `finish`, `value`) ; `zonesOf(hd, 'HINT')` ; `setHints(hd, list)` ; `write(hd)` ; bornes `FILE_VALUE_MIN/MAX` (0,5–1,2), `UI_VALUE_MIN/MAX` (0,80–1,10) |
| `drs_io` | `read(text) → zones { index, detection, start, finish }` en fraction du tour ; `span`, `contains` |
| `track_scan` | inventaire et chargement : `load(layout, game) → loaded` |

Côté : `geometry.SIDE_SIGN = −1`, établi sur les fixtures (voir le commentaire de `geometry.lua`). `lateral > 0` signifie « vers le bord `sideLeft` » ; c'est tout ce dont D05, F05 et F10 ont besoin. Que ce soit la gauche du pilote n'est confirmé qu'en jeu (T-06b) : aucun texte d'interface ne dit « gauche » ou « droite » à partir de ce signe tant que T-06b n'est pas validé.

## Document de travail (`bundle`)

```lua
bundle = {
  fast = doc | nil,   -- fast_lane.ai (boucle)
  pit = doc | nil,    -- pit_lane.ai (ouverte)
  hints = hd,         -- ai_hints.ini (toujours présent, éventuellement vide)
}
```

Les diagnostics lisent un `bundle` ; les corrections en renvoient un nouveau (les parties non modifiées sont partagées, les parties modifiées sont des copies `spline_io.clone` ou un nouveau `hd`).

## Contexte des diagnostics (`ctx`)

Construit par `diagnostics.context(bundle, loaded, opts)` :

```lua
ctx = {
  fast = Line | nil, pit = Line | nil,       -- geometry.line(bundle.fast, true), (bundle.pit, false)
  turns = Turn[],                            -- fast:turns()
  drs = drs.Zone[],
  errors = { fast = err | nil, pit = err | nil },   -- erreurs typées de spline_io (D14)
  origin = { fast = Line | nil, pit = Line | nil }, -- lignes d'origine (bords de référence, fantôme)
  edges = {                                  -- bords de piste de référence (nil si inconnus)
    margin = function(x, z) → s, mLeft, mRight,  -- distance (m) du point au bord sideLeft / sideRight,
                                                 -- négative au-delà du bord ; s : abscisse sur la ligne de référence
    widthAt = function(s) → wLeft, wRight,       -- largeurs de référence de part et d'autre de la ligne d'origine
    -- par défaut : origine ± normale × sideLeft/sideRight (champs extra de l'origine, aux points de l'origine)
    -- en jeu : remplacés par ac.trackCoordinateToWorld(vec3(±1, 0, p)) (plus fiables)
    left = function(s) → x, z, right = function(s) → x, z,   -- s : abscisse sur la ligne d'origine
    source = 'sides' | 'game',
  },
  centre = function(s) → x, z | nil,         -- centre de piste sondé en jeu (D02/F02) ; nil hors jeu → D02 « non évalué »
  game = {
    pits = { {x,y,z}… } | nil,               -- nœuds AC_PIT_n (V-05) ; nil = inconnu
    starts = { {x,y,z}… } | nil,             -- AC_START_n
    pitboxesDeclared = n | nil,              -- ui_track.json « pitboxes » (repli D11)
    pitSpeedKmh = number, pitSpeedKnown = boolean,
    pitLimiter = { sFrom, sTo } | nil,       -- zone limitée sur pit_lane (abscisses pit) ; défaut : voir D13
    whiteLines = { entry = { {x=, z=}… }, exit = { {x=, z=}… } } | nil,
                                             -- lignes blanches d'entrée et de sortie des stands, en polylignes XZ
                                             -- (V-07 : non détectées automatiquement ; tracées dans l'éditeur des
                                             -- stands). La voie des stands ne doit pas les franchir (D08).
  },
  cats = { f1 = boolean, gt3 = boolean, touring = boolean },  -- voitures de référence cochées
}
```

Un contrôle dont une donnée manque (pas de centre sondé, nœuds inconnus) ne fabrique **pas** de valeur : il renvoie un résultat `status = 'skipped'` avec une clé i18n expliquant pourquoi.

## Problème (sortie d'un diagnostic)

```lua
problem = {
  id = 'D07',                    -- identifiant du contrôle
  uid = 'D07:fast:1234.5',       -- identifiant stable (contrôle + fichier + abscisse arrondie), pour « Ignorer »
  severity = 'block' | 'grave' | 'review' | 'advice' | 'info',
  file = 'fast_lane' | 'pit_lane' | 'ai_hints',
  title = { key = 'diag.D07.title', params = {…} },
  detail = { key = 'diag.D07.detail', params = {…} } | nil,
  where = { sFrom = m, sTo = m, line = 'fast' | 'pit', turn = 'V3' | nil },
  metrics = { … },               -- valeurs mesurées, en unités SI (m, m/s, m/s², rad)
  fixId = 'F07' | nil,
  safe = boolean,                -- PDR §8 : correction locale, bornée, sans effet global ; D10 jamais sûre
  cats = { 'f1', 'gt3' } | nil,  -- catégories concernées (D06, D07, D10)
}
```

Note qualité : `100 − Σ poids` (grave 12, review 6, advice 3 ; `block` et `info` : 0), bornée 0–100 (`diagnostics.score(problems)`).

Le moteur (`src/core/diagnostics.lua`) complète `uid`, `where.line`, `where.turn`, `title` par défaut et `safe` : un contrôle renvoie au minimum `severity`, `file`, `where = { sFrom, sTo }`, `metrics`, `fixId`, `safe`, `title`, `detail`. `diagnostics.problem(p, ctx)`, `diagnostics.turnName(ctx, s)`, `diagnostics.uid(id, file, s)` sont disponibles.

Point d'entrée : `diagnostics.run(bundle, ctx) → { problems = problem[], skipped = { {id, reason = {key, params}} }, score }`. Un fichier par contrôle dans `src/core/diagnostics/dNN.lua`, interface `check(bundle, ctx) → problem[] | nil, skipReason`.

## Correction

Un fichier par correction dans `src/core/fixes/fNN.lua` :

```lua
fix.apply(bundle, problem, ctx, intensity) → newBundle, diff
-- intensity : 0–1 (défaut 1). Ne modifie jamais bundle (copie à écriture).
diff = {
  files = { 'fast_lane', … },    -- fichiers modifiés
  sFrom = m, sTo = m,            -- fenêtre réellement touchée (abscisses sur la ligne concernée, avant correction)
  geometryChanged = boolean,     -- points déplacés, ajoutés ou retirés : la grille de fin doit être recalculée
  pointCountChanged = boolean,
}
```

Toute correction est appliquée par une **commande annulable** (`src/core/commands.lua`) : pile de 200 niveaux, `push(cmd)`, `undo()`, `redo()`. Une commande garde de quoi revenir exactement (octets des points modifiés, ou documents entiers si le nombre de points change), avec un budget mémoire total borné (constante en Mo). Une commande trop ancienne est oubliée au-delà du budget, jamais au détriment de l'exactitude des autres.

## Modèle de vitesse (`src/core/speed_model.lua`, PDR §9.6)

`profile(line, cat, opts) → { v = double[n] (m/s), ax = double[n] (m/s², + accélération / − freinage) }` : `v = sqrt(a_lat × R)` borné, puis passes avant (a_long+) et arrière (d_max), boucle gérée. Catégories `f1`, `gt3`, `touring` avec les valeurs du §9.6 ; le bonus DRS ne s'applique qu'à `f1` dans les zones DRS. Toujours présenté comme « estimation ».

## Grille de fin (`src/core/grid.lua`)

`grid.build(doc) → bytes` : grille spatiale de fin de fichier, **variante imbriquée**, recalculée **uniquement au moment de l'enregistrement** (§14), jamais à chaque modification ; les commandes d'annulation ne gardent jamais d'octets de grille (celle de l'Isle of Man fait environ 147 Mo). `spline_io.write` refuse (`E_GRID_STALE`) une grille d'origine devenue périmée (PDR §22-6). Critère : sur chaque fixture à grille imbriquée, `grid.build(doc)` reproduit **exactement** les octets de la grille d'origine. Si la règle exacte ne peut pas être établie, le dire et ne rien livrer qui produise une grille approximative.
