# WHK AI LineStudio — PDR v1.2 (dossier de développement)

> **v1.1 (17/12/2026)** : v1.0 + décisions issues de J0 (§22). Les passages modifiés portent la mention « (v1.1) ».

> **AI Line & Track Flow Studio for Assetto Corsa** — app Lua (Custom Shaders Patch), publiée par WHK Racing.
> Document de référence pour l'agent de développement. Toute fonction absente de ce document est **hors périmètre**.
> Maquette de référence (Claude Design) : canevas « WHK AI LineStudio — maquette In-Game Studio », 8 écrans.

Conventions : **DOIT** = obligatoire · **DEVRAIT** = attendu sauf raison documentée · **V-xx** = point technique à vérifier sur une installation réelle **avant** de coder la fonction concernée (liste en §21).

---

## 1. Objectif et périmètre

### 1.1 Objectif
Ouvrir **n'importe quel circuit**, détecter tout ce qui sert à la ligne IA, diagnostiquer la ligne, proposer des corrections ciblées, éditer, tester, valider, enregistrer. Rien d'autre.

Parcours unique, identique pour tous les circuits :
**Importer → Diagnostic → Éditer → Tester, valider, enregistrer.**

### 1.2 Dans le périmètre (v1)
- Import de tout circuit installé (Kunos et mods), tous tracés (layouts), y compris tracés inversés.
- Détection : ligne de course, voie des stands, entrée/sortie des stands et lignes blanches, boxes, places de grille, zones DRS (détection + activation), limites de piste et vibreurs, consignes `ai_hints.ini`, panneaux lumineux (repères visuels uniquement).
- Sauvegarde automatique et inviolable des fichiers IA d'origine.
- Diagnostic automatique + corrections ciblées (une par problème), avec aperçu avant/après.
- Éditeur 2D de la ligne de course et de la voie des stands, éditeur de consignes `ai_hints.ini`.
- Création d'une ligne en roulant (circuits sans ligne IA ou ligne inutilisable).
- Test en piste avec les IA de la session, mesures objectives.
- Enregistrement atomique, versions nommées, restauration.
- Fenêtre redimensionnable proportionnellement (poignée bas-droite).
- Multilingue : anglais par défaut, français, italien, espagnol, allemand.
- Section WHK Racing : soutien Patreon et liste des apps gratuites (§15.7).
- Mise à jour de l'app et journal de diagnostic (§15.8).

### 1.3 Hors périmètre (ne pas développer)
- Toute aide au pilotage du joueur (delta, coaching, messages « freinez », comparaison pilote/IA).
- Stratégie de course (arrêts décalés, carburant, pneus).
- Modification de la limite de vitesse des stands, des zones DRS, du modèle 3D ou des surfaces du circuit (lecture seule).
- Édition pendant une session en ligne (l'app passe en lecture seule, voir §6.6).
- Export/partage de packs de lignes.

---

## 2. Parcours utilisateur

### 2.1 Circuit avec ligne IA
1. **Importer** (écran `Accueil`) : liste des circuits installés avec statut (« Ligne IA saine », « N problèmes », « Ligne décalée », « Pas de ligne IA »). Choix du tracé. À l'import : sauvegarde de l'origine (§6), détection (§7), analyse (§8).
2. **Diagnostic** (écran `Diagnostic`) : note /100, liste des problèmes filtrable par gravité et par voitures de référence, carte avec repères numérotés, avant/après (vues liées, zoom à la molette, déplacement en glissant, double-clic pour recadrer), fichier modifié. Actions : *Appliquer*, *Ignorer*, *Corriger à la main* (ouvre l'éditeur sur le passage), *Appliquer les corrections sûres*.
3. **Éditer** (écran `Main`, onglet *Stands* = écran `Stands`) : outils, calques, inspecteur du virage, profil du tour.
4. **Tester, valider, enregistrer** (écran `Verifier`) : contrôles bloquants, comparaison origine/modifiée, test en piste, choix d'enregistrement.

### 2.2 Circuit sans ligne IA
Importer → « Créer la ligne en roulant » (écran `EnPiste`) → tour valide gardé → Diagnostic → suite identique.

### 2.3 Règle d'interface
À tout instant : 4 étapes visibles en haut, **un seul outil actif** (nommé + touche), **une astuce** en clair au-dessus de la vue, **Annuler** accessible (Ctrl+Z). Rien n'est écrit dans les fichiers du circuit avant l'étape 4, sauf la sauvegarde de l'origine.

---

## 3. Plateforme et contraintes

| Élément | Exigence |
|---|---|
| Moteur | Assetto Corsa + Custom Shaders Patch, app Lua (LuaJIT) chargée par CSP |
| Version CSP minimale | à fixer après **V-01** (API fenêtres redimensionnables, `io`, `ffi`, rendu 3D) |
| Lancement | Content Manager / CSP, raccourci par défaut `Ctrl+Alt+W` (vérifié, §15.6) |
| Mode | Solo hors ligne pour toute écriture ; en ligne : lecture seule |
| Dépendances | Aucune bibliothèque externe hors API CSP et LuaJIT `ffi` |
| Coût de rendu | Fenêtre fermée : **< 0,05 ms/frame**. Fenêtre ouverte : **< 0,6 ms/frame**. Ligne 3D en piste : **< 0,4 ms/frame** |
| Mémoire | (v1.1) Points et données par point en tableaux `ffi`, grille de fin gardée en octets bruts, jamais décodée en tables Lua. Budget mesuré à J8 sur Nordschleife (≈ 20 000 points) et Isle of Man (38 449 points, fichier de 150 Mo) ; refus au-delà de 200 000 points (§5.1) |
| Fichiers | Écriture **uniquement** sous le dossier du tracé courant et sous `Documents/Assetto Corsa/cfg/apps/whk_ailinestudio/`. (v1.2) Exceptions : l'enregistrement « Nouveau tracé » (§14.1), qui **crée** un tracé frère dans le même dossier de circuit, et « Nouveau circuit » (§14.2), qui **crée** une copie complète du circuit dans `content/tracks/<circuit>_whk_<nom>/` ; jamais d'écrasement d'un fichier que l'app n'a pas créé |

---

## 4. Architecture

```
apps/lua/WHK_AILineStudio/
├─ manifest.ini                 -- déclaration CSP, fenêtres, taille de base, drapeaux redimensionnables
├─ WHK_AILineStudio.lua             -- point d'entrée : cycle de vie, routeur d'écrans, raccourcis
├─ src/
│  ├─ core/
│  │  ├─ binio.lua              -- lecture/écriture binaire LuaJIT ffi (little-endian), sans perte
│  │  ├─ spline_io.lua          -- fast_lane.ai / pit_lane.ai / ideal_line.ai (§5.1)
│  │  ├─ ini_io.lua             -- INI tolérant (commentaires, ordre, clés inconnues préservés)
│  │  ├─ hints_io.lua           -- ai_hints.ini (§5.2)
│  │  ├─ drs_io.lua             -- drs_zones.ini (lecture seule)
│  │  ├─ paths.lua              -- résolution circuit/tracé, normalisation, garde anti-sortie de dossier
│  │  ├─ backup.lua             -- origine inviolable + manifeste SHA-256 (§6)
│  │  ├─ versions.lua           -- versions nommées, restauration, rétention
│  │  ├─ atomic.lua             -- écriture atomique tmp → vérification → remplacement
│  │  ├─ track_scan.lua         -- détection des éléments du circuit (§7)
│  │  ├─ geometry.lua           -- abscisse curviligne, normales, courbure, projection, polygones
│  │  ├─ speed_model.lua        -- profil de vitesse (limites lat./long. par catégorie, §9.6)
│  │  ├─ diagnostics/           -- un fichier par contrôle D01…D14 (§8), interface commune
│  │  ├─ fixes/                 -- un fichier par correction F01…F12 (§9), interface commune
│  │  ├─ commands.lua           -- pile d'annulation (pattern Command), 200 niveaux
│  │  ├─ session.lua            -- état de session : circuit, tracé, document en cours, sale/propre
│  │  └─ test_runner.lua        -- test en piste, mesures (§12)
│  ├─ render3d/line3d.lua       -- ligne IA, repères B, zones en 3D sur la piste
│  ├─ ui/
│  │  ├─ theme.lua              -- jetons de design (§15.2)
│  │  ├─ scale.lua              -- mise à l'échelle proportionnelle (§15.1)
│  │  ├─ widgets.lua            -- boutons inclinés, interrupteurs, steppers, curseurs, plaques
│  │  ├─ map2d.lua              -- carte du circuit (piste, ligne colorée, calques, repères)
│  │  ├─ chart.lua              -- profil du tour (vitesse, gaz/frein, écart au temps)
│  │  └─ screens/               -- import, diagnostic, editor, pits, save, ontrack, settings
│  └─ i18n/                     -- en.lua (intégré), autres langues en packs téléchargés
└─ tests/                       -- tests hors jeu (LuaJIT pur), fixtures, fichiers de référence
```

Règles :
- **DOIT** : `core/` n'appelle jamais l'UI ; l'UI ne lit/écrit jamais de fichier directement.
- **DOIT** : chaque module `core/` est testable hors jeu (les appels CSP sont isolés derrière `src/core/platform.lua`, simulé dans les tests).
- **DOIT** : diagnostics et corrections sont **purs** : entrée = document en mémoire, sortie = rapport ou nouveau document. Aucune écriture disque.

---

## 5. Formats de fichiers

### 5.1 `ai/fast_lane.ai`, `ai/pit_lane.ai`, `data/ideal_line.ai` (binaire)
(v1.1) `ideal_line.ai` est dans `data/` (140 cas observés, aucun dans `ai/`).
Structure **confirmée** (V-02, 573 fichiers sur 586 relus exactement jusqu'au dernier octet, voir `docs/verifications.md`) :

```
int32  version            -- attendu 7
int32  pointCount
int32  lapTime            -- ms (à confirmer)
int32  sampleCount
pointCount × {
  float32 x, y, z         -- position monde
  float32 length          -- abscisse curviligne (m)
  int32   id
}
int32  extraCount         -- = pointCount
extraCount × 18 float32 {
  speed, gas, brake, obsoleteLatG, radius,
  sideLeft, sideRight, camber, direction,
  normal.x, normal.y, normal.z,
  length, forward.x, forward.y, forward.z,
  tag, grade
}
int32  hasGrid            -- (v1.1) 0 : fin du fichier ; 1 : grille spatiale
si hasGrid = 1 : 6 float32 (max xyz, min xyz), int32 k (=10), float32 pas (=10 m), int32 nx, puis
  variante imbriquée : nx × { int32 nz ; nz × cellule }
  variante plate     : int32 nz ; nx·nz × cellule
  cellule = int32 count ; count × int32 index de point
```
(v1.1) `lapTime` et `sampleCount` valent 0 dans tous les fichiers observés : recopiés tels quels. Le champ `length` du bloc extra **n'est pas** l'abscisse cumulée (rôle inconnu) : recopié, jamais recalculé. La grille est conservée en octets bruts ; elle n'est décodée que pour la valider. Ses index désignant des numéros de point, une ligne dont la géométrie ou le nombre de points change est écrite avec une **grille recalculée** dans la variante imbriquée (k = 10, pas = 10 m) si T-02 n'a pas montré que `hasGrid = 0` suffit ; sinon `hasGrid = 0`.

Exigences :
- **DOIT** : tout octet non interprété (champs inconnus, blocs de fin) est conservé tel quel et réécrit à l'identique.
- **DOIT** : test aller-retour sur chaque fixture : `écrire(lire(f)) == f` **octet pour octet** avant toute modification.
- **DOIT** : refus de lecture propre (erreur typée, pas de plantage) si version inconnue, tailles incohérentes, NaN/Inf, nombre de points < 50 ou > 200 000.
- **DOIT** : après toute modification géométrique, recalcul cohérent de `point.length` (cumulée), `forward`, `radius`, `id` séquentiels (v1.1 : `direction` vaut ±1 et son rôle n'est pas confirmé, il est recopié). Les champs dont le rôle n'est pas confirmé (**V-03**) sont recopiés depuis le point d'origine le plus proche, jamais inventés.
- Unités supposées : mètres, m/s (**V-03**).

### 5.2 `data/ai_hints.ini`
Format attendu (**V-04**) :
```ini
[HINT_0]
START=0.105     ; position normalisée sur la ligne (0–1)
END=0.155
VALUE=0.96      ; coefficient de vitesse appliqué par le jeu
```
- **DOIT** : préserver commentaires, ordre et clés inconnues (`ini_io`) ; relecture-réécriture sans modification identique octet pour octet (BOM, fins de ligne, espaces).
- (v1.1) Sections observées : `HINT_n` (START, END, VALUE), `BRAKEHINT_n`, `DANGER_n` (START, END, LEFT, RIGHT), `MAXSPEED_n`. **Seules les sections `HINT_n` sont jugées (D12) et modifiées (F06, F07, F12, outils).** Les autres sont lues, affichées en lecture seule et conservées à l'identique.
- **DOIT** : zones sans chevauchement, `START < END` (zone traversant la ligne de départ découpée en deux), `VALUE` borné 0,80–1,10 dans l'UI.
- L'UI affiche des mètres et des pourcentages ; conversion via l'abscisse curviligne de `fast_lane.ai`.

### 5.3 `data/drs_zones.ini` — lecture seule
```ini
[ZONE_0]
DETECTION=0.880
START=0.912
END=0.050
```

### 5.4 Arborescence d'un circuit
- Tracé unique : `content/tracks/<circuit>/ai/`, `.../data/`.
- Plusieurs tracés : `content/tracks/<circuit>/<tracé>/ai/`, `.../<tracé>/data/` (le modèle reste à la racine).
- **DOIT** : chaque tracé est un document indépendant (fichiers, sauvegarde, versions, diagnostic).

---

## 6. Sauvegarde de l'origine et intégrité (bloquant, priorité absolue)

Dossier : `<tracé>/ai/WHK_AILineStudio/`

| Règle | Exigence |
|---|---|
| R1 | À la **première** ouverture d'un tracé : copie de `fast_lane.ai`, `pit_lane.ai`, `../data/ideal_line.ai` (si présent, v1.1), `../data/ai_hints.ini` (si présent) en `*.original.*` + `manifest.json` (SHA-256, taille, date, version de l'app). (v1.1) L'origine est **l'état au premier import** : l'app le dit à l'utilisateur, car le fichier en jeu peut déjà avoir été modifié par un autre outil. Les fichiers tiers (`*.bak`, `*.candidate`, dossiers de versions d'autres outils, `Documents/Assetto Corsa/AILineStudio/` de l'ancienne bêta) ne sont jamais touchés. |
| R2 | Une origine n'est **jamais** écrasée ni supprimée par l'app. Aucune option ne permet de désactiver R1/R2. |
| R3 | Réouverture : si le fichier en jeu diffère de l'origine **et** que la différence vient d'WHK AI LineStudio (empreinte présente dans `versions/`), rien ne change. |
| R4 | Si le fichier en jeu diffère et que l'empreinte est inconnue (mise à jour du mod par son auteur) : nouvelle origine datée `*.original.<AAAAMMJJ-HHMM>.*`, l'ancienne est gardée, l'utilisateur est informé. |
| R5 | Avant chaque enregistrement : la version courante est archivée dans `versions/<horodatage>_<nom>/` + entrée dans `versions.json`. Rétention réglable (10 par défaut), les origines ne comptent pas dans la rétention. |
| R6 | Écriture atomique : `*.tmp` → relecture complète + validation → remplacement. Échec = fichier en jeu intact + message. |
| R7 | Restauration : origine ou n'importe quelle version, en un clic, avec confirmation, et elle-même archivée avant écrasement. |
| R8 | Échec de R1 (disque plein, droits) : **l'édition est bloquée** pour ce tracé, message clair. |

---

## 7. Détection des éléments du circuit (`track_scan.lua`)

Uniquement ce qui sert à éditer ou valider la ligne IA.

| Élément | Source | Usage |
|---|---|---|
| Ligne de course | `ai/fast_lane.ai` | document principal |
| Voie des stands | `ai/pit_lane.ai` | document secondaire |
| Ligne idéale | `data/ideal_line.ai` (v1.1) | mise à jour optionnelle à l'enregistrement |
| Consignes IA | `data/ai_hints.ini` | éditeur de consignes |
| Zones DRS | `data/drs_zones.ini` | D07, D10, affichage |
| Boxes | nœuds `AC_PIT_n` du modèle (**V-05**) | D11, éditeur stands |
| Places de grille | nœuds `AC_START_n` (**V-05**) | D11 |
| Ligne de départ / chrono | `AC_TIME_0_L/R` (**V-05**) | origine de l'abscisse, affichage |
| Limites de piste | bords de la ligne (`sideLeft/sideRight`) recoupés par sondage de la surface physique (**V-06**) | D05, contraintes des corrections |
| Vibreurs | surfaces de type vibreur (**V-06**) | affichage, D05 |
| Entrée/sortie stands, lignes blanches | jonction géométrique `pit_lane` ↔ `fast_lane` + marquage détecté (**V-07**) ; à défaut, zone de raccord calculée et éditable | D08, D09 |
| Limite de vitesse stands | configuration circuit/session (**V-08**), 80 km/h par défaut | lecture seule, D13 |
| Panneaux lumineux | heuristique de noms de nœuds (**V-09**) | repères visuels seulement ; aucun diagnostic |
| Alignement ligne ↔ piste | écart des points IA au centre de piste sondé | D02 |

Le scan complet d'un circuit DOIT prendre < 2 s (Nordschleife < 6 s), exécuté par tranches sur plusieurs frames, avec barre de progression.

---

### 7.1 Bords réels (v1.2)
- Lecture seule des fichiers `.kn5` du tracé (`models_<tracé>.ini`, sinon `models.ini`, sinon `<circuit>.kn5`) : seuls les maillages physiques `<chiffres><CLÉ>` dont la CLÉ figure dans `system/data/surfaces.ini` ou `data/surfaces.ini` du tracé sont lus ; textures et autres maillages sont sautés (`seek`).
- Surfaces « route » choisies par circuit : parmi des ensembles candidats (friction ≥ 0,85, 0,90, 0,95, 0,97 ; avec ou sans `IS_VALID_TRACK` ; murs exclus), celui qui reproduit le mieux les bords du fichier sur la partie saine du tour (hors D15). Utilisables seulement si l'écart médian est ≤ 0,5 m. Validé hors jeu : Brands Hatch 0,05 m, Donington 0,07 m, Nordschleife 0,07 m, Vallelunga 0,11 m, Laguna Seca 0,20 m.
- Bord = première sortie des surfaces route le long de la normale, pas 0,1 m, portée 40 m. Au point sondé, surface du triangle dont la hauteur est la plus proche de celle de la ligne (6 m au plus).
- Point de la ligne posé sur une surface candidate hors de l'ensemble retenu (vibreur coupé) : cette surface compte comme route pour ce point.
- Modèle déclaré avec `POSITION` ou `ROTATION` non nulle dans `models*.ini` : écarté (convention non confirmée).
- Tâche de fond, budget de frame §3. Sans maillage physique trouvé : bords réels indisponibles (calque grisé, F15 indisponible).
- Calque « Bords réels » de l'éditeur (§10.2), distinct des bords du fichier.

## 8. Diagnostic

Interface commune : `check(doc, ctx) → { id, severity, title, where = {sFrom, sTo}, metrics = {...}, fixId, safe, info, cats }`.
`ctx` = éléments détectés + voitures de référence sélectionnées.

| ID | Contrôle | Règle de détection (seuils par défaut, réglables en constantes) | Gravité | Correction |
|---|---|---|---|---|
| D01 | Ligne bouclée | distance dernier→premier point > 5 m | Grave | F01 |
| D02 | Alignement sur la piste | écart moyen > 1,0 m ou max > 3,0 m sur 100 m | Grave | F02 |
| D03 | Espacement | écart entre points hors 1,5–4,0 m | Conseil | F03 |
| D04 | Cassure | variation de cap > 8° entre segments consécutifs | À revoir | F04 |
| D05 | Hors limites | point à moins de −0,1 m du bord (au-delà) | Grave | F05 |
| D06 | Accélération impossible | accél. demandée > a_max(catégorie) × 1,10 | À revoir | F06 |
| D07 | Freinage trop tardif | décél. requise > d_max(catégorie, DRS ouvert si zone DRS en amont) × 1,05 | Grave | F07 |
| D08 | Ligne blanche franchie (stands) | points de `pit_lane` dans la zone interdite avant la fin de la ligne blanche | Grave | F08 |
| D09 | Raccord stands | écart `pit_lane` ↔ `fast_lane` au raccord > 1,0 m | À revoir | F09 |
| D10 | Pas de marge en zone DRS | `sideLeft` ou `sideRight` < 1,0 m sur > 50 % d'une zone DRS | À revoir (à valider) | F10 |
| D11 | Boxes < places de grille | nb boxes < nb places | Conseil (info) | — |
| D12 | Consignes incohérentes | sections `HINT_n` seulement (v1.1) : chevauchement, hors 0–1, `VALUE` hors 0,5–1,2 | À revoir | F12 |
| D13 | Vitesse stands > limite | vitesse IA dans la zone limitée > limite − 1 km/h | Grave | F13 |
| D14 | Fichier absent ou illisible | §5.1 | Bloquant | création en roulant |
| D15 | (v1.2) Bords aberrants | `sideLeft + sideRight` > 80 m sur ≥ 100 m d'affilée ; passage étendu de part et d'autre tant que la largeur dépasse la médiane du tour + 10 m | Grave | F15 |
| D16 | (v1.2) Données de pilotage non calculées | vitesse, gaz, frein et rayon : ≤ 2 valeurs différentes chacun sur tout le tour | Conseil | — |
| D17 | (v1.2) Bords faux sur tout le tour | aucun ensemble de surfaces ne reproduit les bords du fichier (vrais bords en base « piste », §7.1), fichier plus étroit que la piste (écart signé médian ≥ 1,0 m sur ≥ 60 % des bords), et bords constants (même paire sur ≥ 25 % des points) ou largeur ≤ 40 % de la largeur réelle. Calibrage : 0 sur les 184 lignes installées mesurables. Tracés à adhérence réduite (route à 0,7–0,8, « 80 % grip ») : ensembles « route » ajoutés relativement à la friction des surfaces qui portent la ligne (0,93 à 1 fois la plus basse, plafond 1,1 fois la plus haute), et route qui continue au-delà de la portée de 40 m (tracés « freeroam ») comptée comme couverte ; mesuré le 18/12/2026 sur Nordschleife Tourist BTG et BTGW : bords constants de 1,5 m, route réelle de 8,3 m, D17 signalé ; six tracés ordinaires inchangés. F17 corrige chaque côté séparément, seulement s'il est mesuré et plausible (≤ 20 m et ≤ 3 fois le bord médian du tour) ; ailleurs le bord d'origine est gardé (zones ouvertes des tracés freeroam : nappe de route physique de 40 à 50 m sans herbe, 13 des 33 km sur BTGW) ; refus si plus de la moitié du tour n'est corrigée d'aucun côté | Grave | F17 |

- Note qualité : `100 − Σ poids` (Grave 12, À revoir 6, Conseil 3), bornée 0–100.
- Filtre **voitures de référence** (F1·DRS / GT3 / Tourisme, multi-sélection) : D06, D07 et D10 sont évalués par catégorie ; un problème n'apparaît que pour les catégories cochées.
- **Sûre** = correction locale, bornée au passage concerné, sans effet sur le comportement global des IA. D10 n'est jamais sûre.
- Coordonnées affichées en mètres depuis la ligne de départ + nom du virage (`V1…Vn`, virages détectés par maxima de courbure).

---

## 9. Corrections (`fixes/`)

Interface : `apply(doc, problem, intensity=1.0) → newDoc, diff`. Toujours via une commande annulable.

| ID | Correction | Algorithme | Fichier |
|---|---|---|---|
| F01 | Fermer la ligne | raccord par spline de Hermite sur les 20 derniers mètres | fast_lane |
| F02 | Recaler sur la piste | projection de chaque point sur le centre sondé en conservant son décalage latéral relatif ; lissage léger | fast_lane |
| F03 | Rééchantillonner | rééchantillonnage à abscisse constante 2,5 m (Catmull-Rom centripète), champs interpolés | fast_lane |
| F04 | Lisser | Laplacien itératif (k = 0,35, 6 itérations) sur la fenêtre du problème ± 15 m, extrémités figées | fast_lane |
| F05 | Ramener sur la piste | décalage latéral vers l'intérieur jusqu'à bord + 0,3 m, puis F04 sur la fenêtre | fast_lane |
| F06 | Vitesses réalistes | passe avant/arrière du modèle de vitesse (§9.6) sur la fenêtre + 140 m | ai_hints |
| F07 | Avancer le freinage | déplacement du point de freinage de la distance calculée + consigne de zone (ex. 96 %) | ai_hints + fast_lane |
| F08 | Respecter la ligne blanche | la ligne suit la voie jusqu'à la fin de la ligne blanche, raccord sur ≥ 60 m | pit_lane |
| F09 | Raccorder les stands | ajustement des 30 derniers mètres de `pit_lane` sur `fast_lane` | pit_lane |
| F10 | Ouvrir les marges | `sideLeft/Right` = distance au bord − 0,4 m sur la zone DRS | fast_lane |
| F12 | Réparer les consignes | fusion/découpe des zones, bornage | ai_hints |
| F13 | Vitesse stands | vitesse visée = limite − 2 km/h dans toute la zone limitée | pit_lane |
| F17 | (v1.2) Recalculer les bords sur tout le tour | `sideLeft/Right` de chaque point = vrais bords ; un point sans mesure garde ses bords (aucune interpolation) ; refus au-delà de 5 % de points sans mesure | fast_lane |
| F15 | (v1.2) Recalculer les bords | `sideLeft/Right` du passage D15 = distances aux bords réels (§7.1) ; autres points identiques octet pour octet. **Indisponible** sans modèle physique lisible, ou si les bords réels s'écartent de ceux du fichier aux deux extrémités saines du passage (médiane \|Δ\| > 0,5 m sur 50 m de chaque côté) : aucune valeur inventée | fast_lane |

### 9.6 Modèle de vitesse
- Vitesse latérale max : `v = sqrt(a_lat × R)` ; passes avant (accélération) et arrière (freinage).
- Paramètres par catégorie (valeurs initiales, ajustées par la télémétrie mesurée au test, §12) :

| Catégorie | a_lat (g) | a_long+ (m/s²) | d_max (m/s²) | Bonus DRS |
|---|---|---|---|---|
| F1 · DRS | 4,5 | 9,5 | 45 | +12 km/h en fin de zone |
| GT3 | 1,7 | 6,5 | 15 | — |
| Tourisme | 1,3 | 4,5 | 11 | — |

- **DOIT** : affiché comme « estimation » ; la vérité est le test en piste.

---

## 10. Éditeur (écran `Main`)

### 10.1 Outils (un seul actif, touche dédiée)
| Outil | Touche | Action | Fichier |
|---|---|---|---|
| Sélectionner | V | clic : point ; glisser : déplace avec atténuation (rayon réglable) ; Maj : multi | fast_lane |
| Redessiner | D | tracé libre entre deux points ancrés, remplace le segment | fast_lane |
| Lisser | S | pinceau F04, taille à la molette | fast_lane |
| Freinage | B | glisser un repère B le long de la ligne | ai_hints + fast_lane |
| Vitesse cible | T | peindre une consigne de vitesse sur un passage | ai_hints |
| Marges de piste | M | régler `sideLeft/Right` | fast_lane |

### 10.2 Calques (interrupteurs)
Ligne de course · Stands et lignes blanches · Zones de freinage · Zones DRS · Repères B · Ligne d'origine (fantôme). Les panneaux lumineux sont toujours affichés comme petits repères, sans calque.

### 10.2b Fond de carte : route, vibreurs, herbe (v1.2, 18/12/2026)
Calque *Route et vibreurs* (actif par défaut) de la carte 2D de l'éditeur, demandé par l'utilisateur d'après ses maquettes (`WHK-2D-Donington.png`, `WHK-2D-V11.png`) : la forme exacte des surfaces du **modèle physique** du circuit, sous les lignes.
- Source : les triangles physiques déjà lus pour les bords réels (§7.1, `loaded.realEdges`, lecture seule, aucune relecture des `.kn5`) ; murs exclus. Sans modèle physique lisible, pas de fond (le calque l'indique).
- Catégories (`src/core/track_surfaces.lua`), d'abord par le nom de la clé de surface, ensuite par ses valeurs physiques ; calibrage sur les 242 clés des 212 `surfaces.ini` installés (18/12/2026) :
  - vibreur : KERB, CURB, KURB, CRB, KRB, RUMBLE, RMBL ;
  - bac à sable : SAND, GRAVEL, GRV ;
  - dégagement vert : GREEN, CARPET, TURF ;
  - herbe : GRASS, GRS, GRA… (sauf si le nom contient ASPH) ;
  - sinon : amortissement ≥ 0,05 → bac à sable ; friction < 0,75 → herbe ; friction ≥ 0,85 → route ; reste → « autre » (couleur neutre, jamais une catégorie devinée).
- Couleurs relevées dans les maquettes : route `2F302C`, vibreur rouge `AD262A` / blanc `DBDBDB`, dégagement `3D6750`, herbe `2A3115`, sable `A99785`, autre `45463F`. Ordre de dessin : herbe, sable, autre, dégagement, route, vibreurs.
- Couche douce (retour en jeu du 18/12/2026 : contours d'herbe et de sable du modèle physique en marches de 1 à 2 m, jugés pixelisés ; maquettes WHK-2D : herbe en bande qui s'estompe) : l'herbe n'est plus tirée des triangles mais d'un halo, un disque tous les 4 m le long de la ligne d'origine couvrant l'étendue latérale des surfaces non herbe (lissée sur ±2 pas, 60 m au plus), élargi d'une bande de 22 m en 8 anneaux du fond vers l'herbe (un triangle de route sur quatre mesuré). Cette couche est peinte une fois dans une texture (2 048 px, 4 Mpx au plus) puis floutée (noyau de 15 px) : sans bord net, elle reste lisse agrandie. Route, sable (centre à 60 m au plus de la ligne, contours droits dans les modèles), autres surfaces, dégagements et vibreurs restent nets (couche nette). Construction : Donington 0,43 s, Nordschleife 1,19 s (mesures hors jeu).

#### 10.2c Vue réelle (v1.2, demandée par l'utilisateur le 18/12/2026)

- Calque « Vue réelle » de l'éditeur, actif par défaut : photo du circuit vu d'en haut, prise dans la scène déjà chargée par le jeu (`ac.GeometryShot`, caméra orthogonale verticale, éclairage neutre, détail maximal, passe transparente). Lecture seule : aucun fichier lu ni écrit. Indisponible sans `ac.GeometryShot` ; le fond généré (§10.2b) reste alors seul.
- Prise par tuiles de 64 m au plus, seulement là où le modèle physique a des surfaces. L'image de chaque tuile est replacée d'après les matrices de vue et de projection de la prise (aucune hypothèse de sens ni de miroir), avec contrôle (centre et échelle) et repli noté dans le journal.
- Case « Arbres », décochée par défaut (décision de l'utilisateur) : décochée, les maillages de végétation (shader `ksTree` ou `ksGrass`, nom commençant par « tree ») sont retirés de la scène photographiée, et tout ce qui dépasse de 3 m le haut des surfaces de piste de la tuile est coupé (toits, ponts, passerelles) ; cochée, scène entière, coupe à 60 m.
- Textures : vue d'ensemble 4 096 px (12 Mpx) au plus, 4 tuiles par image ; au zoom, zone visible reprise à la résolution de l'écran 0,3 s après le dernier mouvement. Sous une vue réelle prête, le fond généré ne garde que sa couche douce (zones coupées).
- Premier essai en jeu (18/12/2026, Donington) : orientation exacte, arbres retirés (3 988 maillages gardés sur 3 998), vue d'ensemble en 0,45 s (206 tuiles, 2,2 ms par tuile). Corrigé ensuite : image trop sombre et sable ou peinture saturés (éclairage neutre de CSP à 3), trous noirs dans l'infield, détail plafonné sous la résolution de l'écran.
- Exposition automatique, propre à chaque circuit : prise sous éclairage neutre faible (1, rien ne sature), luminosité lue sur 8 tuiles de piste réparties (1 024 points chacune), gain qui amène la médiane à 0,32 après la courbe, hautes lumières (98e centile) jamais au-delà du blanc ; pose par shader : gain, compression douce des hautes lumières (Reinhard, blanc à 2,5), gamma 1,6. Sans lecture possible, gain 3 (équivalent de l'éclairage par défaut).
- Zones sans surface (infield, parkings) photographiées aussi, à la hauteur de la tuile de piste la plus proche : toutes jusqu'à 2 500 tuiles, sinon jusqu'à 3 tuiles de la piste (Donington 264 tuiles, Nordschleife 2 495, piste d'abord). Détail jusqu'à 4 096 px, marge de 10 %. Arbres affichés ou masqués : l'ancienne vue reste affichée jusqu'à la nouvelle.
- Garde du shader de pose : `real_view_shader.txt` (dossier des réglages) marqué « trial » avant la première compilation de la session et « ok » après ; « trial » trouvé au lancement (script arrêté par un shader qui ne compile pas) = pose sans shader désormais. Shader compilé hors jeu (fxc, ps_4_0 et ps_5_0).
- Arbres affichés : mêmes maillages du circuit sans retrait (le nœud racine, essayé d'abord, ne rendait presque rien en jeu). Orientation : si les matrices d'une prise sont rejetées (vu sur un grand circuit), dernière orientation mesurée valable.
- À vérifier en jeu (V-xx) : collines autour de la Nordschleife (zones remplies coupées 3 m au-dessus de la piste voisine), exposition (`realView.exposure`), orientation (journal `realView.uv`), retrait des arbres (`realView.trees`), durée de la vue d'ensemble (`realView.overviewDone`), fluidité pendant les prises, rendu des circuits en pente.
