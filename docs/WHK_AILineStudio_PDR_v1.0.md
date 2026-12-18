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
2. **Diagnostic** (écran `Diagnostic`) : note /100, liste des problèmes filtrable par gravité et par voitures de référence, carte avec repères numérotés, avant/après, fichier modifié. Actions : *Appliquer*, *Ignorer*, *Corriger à la main* (ouvre l'éditeur sur le passage), *Appliquer les corrections sûres*.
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
| D17 | (v1.2) Bords faux sur tout le tour | aucun ensemble de surfaces ne reproduit les bords du fichier (vrais bords en base « piste », §7.1), fichier plus étroit que la piste (écart signé médian ≥ 1,0 m sur ≥ 60 % des bords), et bords constants (même paire sur ≥ 25 % des points) ou largeur ≤ 40 % de la largeur réelle. Calibrage : 0 sur les 184 lignes installées mesurables | Grave | F17 |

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
- Bandes des vibreurs : chaque triangle de vibreur est découpé en bandes de 1 m le long de la ligne d'origine (abscisse projetée), rouge et blanc alternés ; forme du vibreur exacte. Triangle dont l'abscisse s'étale sur plus de 200 bandes (projection ambiguë) : rouge uni.
- Rendu : peint une fois dans une texture (vue d'ensemble, 4096 px et 12 Mpx au plus, avec mipmaps), par lots de triangles répartis sur plusieurs images ; au zoom, quand les cases visibles comptent au plus 30 000 triangles, ceux qui sont à l'écran sont tracés directement à chaque image (nets à tout zoom ; seuil abaissé automatiquement si ce tracé dépasse 4 ms plusieurs images de suite) ; entre les deux, la zone visible est repeinte dans une seconde texture à la résolution de l'écran quand la vue ne bouge plus. Retour de l'utilisateur en jeu (18/12/2026) : rendu jugé trop pixelisé avec la seule texture de 2048 px, d'où le tracé direct.
- Mesures hors jeu (18/12/2026) : Donington GP 126 741 triangles physiques → 147 931 dessinés, 0,23 s, 24 Mo ; Nordschleife 813 028 → 938 532, 0,39 s, 27 Mo gardés. Peinture par lots de 6 000 triangles et 4 ms par image au plus (≈ 25 images à Donington, ≈ 160 à la Nordschleife). **À vérifier en jeu (V-xx)** : coût d'un lot par image, absence de fils entre triangles voisins, mémoire des textures.

### 10.3 Inspecteur du virage
Entrée / corde / sortie (km/h), rapport estimé, point de freinage (stepper ±5 m), **vitesse IA sur la zone** (`ai_hints.ini`, 80–110 %), placement à la corde (large ↔ vibreur, ±1,2 m), *Lisser ce virage*, *Revenir à l'origine* (ce virage seulement), liste de tous les virages avec marque « modifié ».

### 10.4 Vue et profil
Carte 2D : zoom, ajuster (Ctrl+0), suivre la voiture ; couleur de la ligne selon la vitesse (60 → 300 km/h). Profil : vitesse / gaz-frein / écart au temps, origine en pointillé, zones de freinage, virage sélectionné surligné. Tour IA estimé et écart à l'origine.

### 10.5 Annulation
Pile de commandes 200 niveaux, Ctrl+Z / Ctrl+Maj+Z, persistée dans la session de travail (récupération après plantage du jeu).

## 11. Éditeur des stands (écran `Stands`)
Outils : Sélectionner, Entrée/sortie, Limiteur (zone), Boxes (choix du box de référence), Redessiner. Réglages : vitesse IA dans la voie (≤ limite, défaut limite − 2), freinage avant l'entrée (40–200 m), approche du box (10–60 m), *Respecter les lignes blanches*, *Voie rapide libre devant les boxes*. Profil de vitesse de la voie. Limite affichée en lecture seule.

## 12. En piste : enregistrer une ligne (écran `EnPiste`)
- Modes : *Afficher la ligne* (rendu 3D de la ligne actuelle) · *Enregistrer*.
- Échantillonnage de la position voiture tous les 2,5 m (abscisse), vitesses/gaz/frein mesurés.
- Tour valide **uniquement** si : 0 avertissement limites de piste, 0 coupe, 0 sortie (4 roues dehors), tour complet sans arrêt, pas d'à-coup de volant (> seuil). Sinon le tour n'est pas proposé.
- Actions : *Garder ce tour* (Ctrl+Alt+F7), *Garder V… à V… seulement* (fusion sur un intervalle, raccords F04), *Jeter* (Ctrl+Alt+F9).
- Aucune donnée de coaching pilote.

## 13. Test en piste (écran `Verifier`)
- Préalable : écriture dans un **tracé de test** temporaire ou rechargement de la ligne en mémoire (**V-10** : méthode de rechargement de la ligne IA sans quitter le jeu ; à défaut, relance de session, **V-11**).
- IA et catégories : **décision** — l'app ne choisit ni le nombre d'IA ni les catégories ; le test utilise la grille de la session telle que l'utilisateur l'a configurée dans le jeu ou Content Manager, affichée en lecture seule.
- Mesures sur 3 tours : sorties (4 roues dehors), contacts, avertissements limites, dépassements, arrêts au stand corrects, meilleur tour, accélérations/décélérations max observées (réinjectées dans §9.6).

## 14. Enregistrement
Ordre strict :
1. Tous les contrôles bloquants OK (D01, D05, D08, D14) — sinon bouton « Enregistrer quand même » avec confirmation.
2. Archivage de la version courante (R5).
3. Écriture atomique (R6) : `fast_lane.ai`, `pit_lane.ai`, `ai_hints.ini` modifiés ; `data/ideal_line.ai` si l'option est cochée.
4. (v1.1) **Aucune purge de cache.** Les caches de CSP (`assettocorsa/cache/ai_grids`, `ai_payloads`, `ai_alt_lanes`) sont hors des zones d'écriture autorisées (§3, §18) : l'app n'y écrit jamais. Leurs noms portent une empreinte du contenu, CSP les régénère (à confirmer, T-13). Si T-13 montre le contraire, l'app affiche la marche à suivre à l'utilisateur au lieu d'écrire.
5. Option : relance de la session.
Modes : *Version dans ce tracé* (nommée ; libellé « Nouvelle version » jusqu’au 18/12/2026, pris à tort pour une copie lors des essais) ou *Écraser le fichier*. Dans les deux cas l'origine reste intacte (R2).

### 14.1 Nouveau tracé (v1.2)
Troisième mode : *Nouveau tracé*, copie du tracé courant visible dans Content Manager et dans le jeu, sous un nom choisi.
- **Circuits à plusieurs tracés seulement.** Sur un circuit à tracé unique, ajouter un tracé changerait la structure du circuit d'origine : mode indisponible, avec explication.
- Identifiant : `<tracé>_whk_<nom>` (minuscules, chiffres, `_`, 48 caractères au plus) ; nom affiché : `<nom d'origine> – <nom choisi>`.
- Copie : dossier du tracé (sans `ai/WHK_AILineStudio/`), `models_<tracé>.ini` → `models_<nouveau>.ini` s'il existe, `ui/<tracé>/` → `ui/<nouveau>/` avec le champ `name` de `ui_track.json` remplacé. Les fichiers modifiés (§14 étape 3) sont écrits dans la copie ; **le tracé d'origine n'est pas modifié**.
- Marqueur `<nouveau>/ai/WHK_AILineStudio/copy.json`. **Refus** si une cible existe déjà sans ce marqueur. Avec le marqueur : la copie est mise à jour comme un enregistrement normal (R5, R6).
- Toutes les écritures par `paths.assertInside(<circuit>)` et sous l'un des trois chemins ci-dessus.
- Visible après redémarrage du jeu (ou actualisation de Content Manager).
- (18/12/2026) **Sans modification en cours**, le mode reste possible à la création : la copie reprend les fichiers actuels du tracé (par exemple des corrections déjà enregistrées dans le tracé). Sur une copie existante, « rien à enregistrer ».
- (18/12/2026) Option **« Remettre le tracé d'origine à son origine après la copie »**, cochée par défaut et proposée seulement si le tracé n'y est pas déjà : une fois la copie réussie, restauration R7 de l'origine (la plus récente), l'état actuel étant archivé avant (R5). Échec : la copie reste faite, le message renvoie à Réglages › Versions.
- (18/12/2026) L'étape 04 affiche ce qui est en jeu dans le tracé : l'origine, la version enregistrée par l'app qui correspond (nom, date), ou des fichiers changés hors de l'app (comparaison par empreintes).

### 14.2 Nouveau circuit (v1.2, 18/12/2026)
Quatrième mode : *Nouveau circuit*, copie **complète** du circuit (tous les tracés, modèles compris) sous un nom choisi, visible comme un circuit à part dans Content Manager et dans le jeu ; décision de l'utilisateur, faute de moyen confirmé de partager les modèles entre deux circuits (Donington : 1,2 Go).
- Identifiant : `<circuit>_whk_<nom>` (64 caractères au plus). Noms affichés : le nom choisi remplace la partie commune des noms des tracés (« Donington Park 2026 GP » → « <nom> GP ») ; tracé unique : le nom choisi.
- Non copiés : versions de l'app (`ai/WHK_AILineStudio/` de chaque tracé), tracés et circuits créés par l'app (`_whk_`), fichiers temporaires.
- Le tracé courant reçoit les fichiers modifiés (ou, sans modification en cours, ses fichiers actuels) ; la copie a ses propres sauvegardes (R1 sur la copie).
- Marqueur `<copie>/whk_ailinestudio_circuit.json` ; refus si la cible existe sans lui. Avec lui : enregistrer depuis **un autre tracé** du circuit d'origine sous le même nom met à jour ce tracé dans la copie (sans rien recopier d'autre).
- Échec en cours de copie : tout ce qui a été créé est retiré. Option « remettre le tracé d'origine à son origine » comme au §14.1.
- Limite connue : les réglages CSP propres à l'identifiant du circuit d'origine (`extension/config/tracks/<circuit>.ini`) ne s'appliquent pas à la copie ; ceux du dossier du circuit (`extension/`) sont copiés.

### 14.3 Boxes ajoutés dans un nouveau circuit (v1.2, 18/12/2026)
Option du mode *Nouveau circuit* (cochée par défaut), en réponse à D11 : quand le modèle compte moins de boxes (`AC_PIT_n`) que de places de grille (`AC_START_n`), des boxes sont ajoutés **dans la copie seulement**.
- Emplacements dans le prolongement de la rangée existante, au pas médian des boxes, 12 au plus de chaque côté, retenus seulement si : sol mesuré sur le modèle physique de la même surface que sous les boxes existants sur toute l'empreinte (±3 m en long, ±2 m en large) ; aucun triangle de mur physique (`<chiffres>WALL`) dans le volume ±3 m en long, ±2,5 m sur le côté, de 0,1 à 3 m au-dessus du sol (test du triangle entier : les murs n'ont de sommets qu'au pied et au sommet). Contre-épreuve : le même contrôle accepte les boxes existants. Jamais de resserrement du pas.
- Écriture : nouveau fichier `<modèle>_whkpits.kn5` = le `.kn5` des boxes octet pour octet, nombre d'enfants de la racine augmenté et nœuds `AC_PIT_n` ajoutés à la fin (orientation du dernier box, hauteur = sol + hauteur médiane des boxes existants), relu et vérifié ; `models_<tracé>.ini` de la copie pointé dessus ; `pitboxes` de `ui_track.json` de la copie = nombre réel de boxes.
- Refus sans rien écrire : boxes répartis dans plusieurs modèles, modèle des boxes absent de `models_*.ini`, arbre `.kn5` non lisible jusqu'au bout.
- Donington GP : 19 boxes, 30 places, **2 emplacements sûrs → 21 boxes** (l'estimation de 24 donnée à l'utilisateur reposait sur un test des murs par points, qui manquait les murs de 20 m ; corrigé avant tout essai). **À vérifier en jeu (V-xx)** : la copie prend bien les nouveaux boxes (course à 24 voitures).

---

## 15. Interface

### 15.1 Fenêtre redimensionnable
- Taille logique de référence : **1440 × 900**. Échelle `k = clamp(min(W/1440, H/900), 0,70, 1,60)`, ratio conservé.
- Poignée en bas à droite de **chaque fenêtre et de chaque overlay en piste** ; double-clic = 100 %.
- **DOIT** : chaque dimension (marges, tailles de police, épaisseurs) est multipliée par `k` puis arrondie au pixel ; les textes sont **rendus à leur taille réelle** (jamais une texture étirée), épaisseurs ≥ 1 px.
- Taille mémorisée par fenêtre (`ac.storage` ou équivalent, **V-01**).
- En dessous de 0,85 : les libellés secondaires passent en infobulle, jamais de texte tronqué au milieu d'un mot.

### 15.2 Jetons de design
| Jeton | Valeur | Usage |
|---|---|---|
| `bg.window` | #0B0E11 | fond fenêtre |
| `bg.panel` | #0D1114 | rails, inspecteur |
| `bg.field` | #0A0D10 | champs |
| `bg.button` | #151C21 | boutons secondaires |
| `line` | #1A2227 / #1E262C | séparateurs, contours |
| `text` | #E8EEF0 | valeurs |
| `text.2` | #AEBBC2 / #8FA0A8 | libellés |
| `text.3` | #7F8E96 | petits libellés (contraste ≥ 4,5:1 sur bg.window) |
| `accent` | dégradé #FFE38A → #F5C518 → #D9A400, texte #1A1300 | action principale, sélection |
| `accent.text` | #FFD84D | accents texte |
| `pit` | #B98CFF | voie des stands |
| `brake`/`error` | #FF5A65 | freinage, erreurs |
| `warn` | #FFB020 | à revoir, limiteur |
| `ok` | #5BE38D (bouton : #74D99E → #3FAE6B → #2E8A52) | valider, gain |
| `fast` | #5AA9FF | haute vitesse |
| `drs` | #2DD4BF | zones DRS |
| Échelle vitesse | #FF5A65 → #FFB020 → #5BE38D → #5AA9FF | 60 → 300 km/h |

Typographies : titres/libellés **Barlow Condensed** (italique pour titres et chiffres), texte **Barlow**, fichiers/touches **JetBrains Mono** (polices TTF embarquées dans `assets/fonts/`, licences OFL, comme SuperHUD).
Composants : boutons en parallélogramme (coupe 9 px), plaques numérotées, hachures jaunes sous les zones de réglage, interrupteurs 34×18, overlays en piste en verre sombre arrondi (18 px) avec liseré jaune.
Couleurs des boutons : vert = valider/enregistrer, ambre = réinitialiser/revenir, rouge = annuler/abandonner.

### 15.3 Écrans (référence maquette)
Parcours : `Accueil` (01 Importer) · `Diagnostic` (02) · `Main` (03 Éditer) · `Stands` (03, onglet Stands) · `Verifier` (04 Tester, valider, enregistrer) · `EnPiste` (en piste).
Réglages (onglets) : `Reglages` (Général et affichage) · `Langues` · `Versions` (versions et restauration) · `APropos` (WHK Racing, à propos, mises à jour).
Transverses : `Outils` (panneau d'options de chaque outil + éditeur des zones `ai_hints.ini`) · `Dialogues` (confirmations et états) · `Styleguide`.
Logo : `assets/whk-ai-linestudio-logo.png` (complet) et `assets/whk-ai-linestudio-casque.png` (casque seul, en-têtes et petites tailles), fond transparent.

### 15.3b Options des outils
Chaque outil a un panneau d'options sous l'astuce (écran `Outils`) : Sélectionner (rayon d'influence, atténuation, aimant au bord), Redessiner (lissage du tracé, longueur de raccord, rester sur la piste), Lisser (taille, force, garder la corde), Freinage (pas, consigne liée, catégorie de référence), Vitesse cible (valeur, longueur minimale, transition), Marges (gauche, droite, garde au bord). Valeurs mémorisées.
Éditeur des consignes : liste des zones (début, fin, virage, %), frise sur le tour, ajout/suppression, refus des chevauchements.

### 15.4 Réglages
Onglets : Général et affichage · Langues · Versions et restauration · WHK Racing. Le sélecteur de langue ne propose **que les packs installés** ; l'écran Langues installe, met à jour, désinstalle et choisit la langue par défaut (anglais intégré, non désinstallable). L'écran Versions liste par tracé et par fichier (course, stands, consignes) la version en jeu, les versions archivées et les origines verrouillées : comparer, restaurer (avec archivage préalable), renommer, supprimer (jamais une origine), rétention.
Langue (EN par défaut, FR, IT, ES, DE ; packs téléchargés depuis le dépôt GitHub WHK Racing, seuls les packs installés sont proposés), unités (km/h·m / mph·pieds), niveau d'aide (Guidé / Expert), sauvegardes (affichées « Toujours », non désactivables), versions gardées, taille de fenêtre, affichage en piste (couleur de ligne, largeur, opacité, distance, repères B, fantôme), édition (pas entre points, lissage par défaut, distance au bord), raccourcis.

### 15.5 Accessibilité et saisie
Navigation clavier complète (Tab, Entrée, Échap), zones cliquables ≥ 28 px logiques, couleurs jamais seules porteuses d'information (icône ou texte associé).

### 15.6 Raccourcis (vérifiés le 17/12/2026 sur l'installation de référence)
Sources contrôlées : `Documents/Assetto Corsa/cfg/controls.ini` (touches Assetto Corsa, Content Manager `__CM_*`, CSP `__EXT_*`), `extension/config/*.ini` de CSP, code des apps WHK Racing installées (SuperHUD / WHK Ultime MFD, SpotterEngineer, AdvancedIA, SetupLab) et maquette WHK Ultime MFD.

| Action | Raccourci par défaut | Portée |
|---|---|---|
| Ouvrir / fermer l'app | `Ctrl+Alt+W` | global |
| Afficher / masquer la ligne en piste | `Ctrl+Alt+Z` | global |
| Démarrer / arrêter l'enregistrement | `Ctrl+Alt+F6` | global |
| Garder le tour | `Ctrl+Alt+F7` | global |
| Jeter le tour | `Ctrl+Alt+F9` | global |
| Annuler / rétablir | `Ctrl+Z` / `Ctrl+Maj+Z` | fenêtre active |
| Virage précédent / suivant | `Ctrl+←` / `Ctrl+→` | fenêtre active |
| Ajuster la vue | `Ctrl+0` | fenêtre active |
| Enregistrer (étape 04) | `Ctrl+Entrée` | fenêtre active |
| Outils V D S B T M | lettre seule | **uniquement fenêtre de l'éditeur active, clavier capturé** (V-15) |

Touches **interdites** (prises) et pourquoi :
- `Ctrl+Y` : CSP « TC2 + » (`__EXT_TC2_UP`) → rétablir passe à `Ctrl+Maj+Z`.
- `Ctrl+S`, `Ctrl+T`, `Ctrl+A`, `Ctrl+I`, `Ctrl+L`, `Ctrl+H`, `Ctrl+M`, `Ctrl+C`, `Ctrl+G`, `Ctrl+J`, `Ctrl+Q`, `Ctrl+N`, `Ctrl+P`, `Ctrl+R`, `Ctrl+D`, `Ctrl+F` : Assetto Corsa ; `Ctrl+E` : CSP (cartographie moteur).
- `Ctrl+Alt+H`, `Ctrl+Alt+G` : SuperHUD / WHK Ultime MFD (masquer, verrou) ; `Ctrl+Alt+M V D B E C R 1–0 F1–F5` : WHK Ultime MFD (maquette).
- `Ctrl+Alt+J`, `Ctrl+Alt+K`, `Ctrl+Alt+M` : SpotterEngineer (overlays, édition, radio).
- `Ctrl+Alt+Maj+H`, `Ctrl+Alt+Maj+1–5`, `Alt+Maj+1–5`, `Ctrl+Alt+Pavé 7/8`, `Alt+F8`, `Alt+H`, `Alt+L`, `Alt+R`, `Alt+flèches`, `Alt+Entrée`, `F11` : CSP.
- `Tab` : navigation clavier de l'interface (ne sert à rien d'autre).

**DOIT** : au lancement, relire `controls.ini` et les raccourcis déclarés des autres apps Lua installées ; tout raccourci de l'app déjà pris est signalé dans Réglages › Raccourcis et non activé tant qu'il n'est pas changé. Les lettres choisies pour les raccourcis globaux (W, Z) ne sont utilisées avec `Ctrl` seul ni par Assetto Corsa ni par CSP, ce qui évite tout déclenchement double si le jeu ignore `Alt` (V-16).

### 15.7 Section WHK Racing (écran `APropos`)
- Logo officiel WHK Racing, phrase « l'app est gratuite », paliers Patreon : Soutien 1 €/mois, Race Engineer 3 €/mois (accès à WHK Ultime MFD).
- Bouton « Soutenir sur Patreon » : ouvre `https://www.patreon.com/c/WHKRacing` dans le navigateur ; bouton « Copier le lien ». **DOIT** : URL codée en dur, jamais lue d'un fichier ; aucune donnée envoyée depuis le jeu.
- Apps gratuites WHK Racing : SetupLab, AdvancedIA, SpotterEngineer (logo, description, « Installée » si le dossier existe dans `apps/lua`, lien vers leur page).
- Lien d'accès depuis l'écran Importer (« Soutenir WHK Racing · nos autres apps gratuites »).

### 15.8 Mise à jour et journal
- Mise à jour de l'app sur le modèle des autres apps WHK Racing (dossier `cfg/extension/state/<app>-update/` avec sauvegarde de la version précédente) : vérification manuelle depuis `APropos`, téléchargement HTTPS depuis le dépôt officiel, empreinte vérifiée, retour arrière possible (**V-17** : reprendre le mécanisme existant d'AdvancedIA/SpotterEngineer).
- Journal de diagnostic local (rotation 1 Mo × 3), sans chemin personnel ni identifiant, joignable à un signalement de problème.

---

## 16. Persistance
- Réglages : `Documents/Assetto Corsa/cfg/apps/whk_ailinestudio/settings.ini` (ou stockage CSP, **V-01**).
- Session de travail (document en cours + pile d'annulation) : sauvegarde automatique toutes les 30 s et à la fermeture, par tracé.

## 17. Erreurs et cas limites (tous DOIVENT être gérés)
Dialogues obligatoires (écran `Dialogues`) : import d'un autre dossier, enregistrer malgré des problèmes, restaurer une version, nouvelle origine (mod mis à jour), sauvegarde de l'origine impossible (édition bloquée), session en ligne (lecture seule).
Fichier absent / corrompu / en lecture seule · circuit sans tracé ou tracé inversé partageant des fichiers · ligne > 20 km · ligne avec point de départ décalé · `ai_hints.ini` absent (créé à la première consigne) · disque plein pendant l'écriture · jeu fermé pendant l'écriture · session en ligne (lecture seule) · mod mis à jour pendant l'édition (R4) · deux instances de l'app · chemin avec accents/espaces · dossier « Autre dossier… » hors `content/tracks` (refusé si ce n'est pas un circuit valide).

## 18. Sécurité
- **DOIT** : toutes les écritures passent par `paths.assertInside(trackLayoutDir)` ; refus des chemins contenant `..`, liens symboliques ou lecteurs différents. (v1.2) Exceptions : « Nouveau tracé » (§14.1), qui écrit sous `<circuit>/<nouveau>/`, `<circuit>/models_<nouveau>.ini` et `<circuit>/ui/<nouveau>/`, en création seulement ; « Nouveau circuit » (§14.2), qui écrit sous `<tracks>/<circuit>_whk_<nom>/` seulement.
- **DOIT** : aucune exécution de code issu de fichiers lus (INI parsés en données, jamais `load`).
- **DOIT** : packs de langue = tables de chaînes validées (clés connues, valeurs texte, taille max), jamais exécutés comme du Lua arbitraire ; téléchargement HTTPS depuis le dépôt officiel uniquement, empreinte SHA-256 vérifiée.
- **DOIT** : bornes sur toutes les entrées numériques (UI et fichiers).

## 19. Qualité
- Lint : `luacheck` (zéro avertissement) ; format : `stylua`.
- Tests hors jeu (LuaJIT) : `binio`, `spline_io` (aller-retour octet pour octet sur toutes les fixtures), `ini_io`, `hints_io`, `backup` (R1–R8 simulés, y compris disque plein), `atomic`, `geometry`, chaque diagnostic (cas positif + cas négatif), chaque correction (bornée à sa fenêtre, idempotence, annulation exacte).
- Fixtures : au moins 5 circuits Kunos + 3 mods (fichiers IA copiés, jamais modifiés), dont un sans ligne, un multi-tracés, un très long.
- Relecture adversariale à chaque jalon : chercher les pertes de données, les écritures hors dossier, les régressions de format.
- Pentest : chemins malveillants, INI malformés, binaires tronqués/géants, packs de langue piégés.

## 20. Jalons et critères d'acceptation
| Jalon | Contenu | Accepté quand |
|---|---|---|
| J0 | Vérifications V-01…V-17 | rapport `docs/verifications.md` avec preuves (dumps hexadécimaux, captures) |
| J1 | `binio`, `spline_io`, `ini_io`, `hints_io`, `paths` | aller-retour identique sur toutes les fixtures, tests verts |
| J2 | `backup`, `versions`, `atomic` | R1–R8 couverts par tests, y compris pannes simulées |
| J3 | `track_scan` + écran Importer | détection correcte sur les 8 fixtures |
| J4 | Diagnostics D01–D14 + écran Diagnostic | chaque contrôle vrai positif/faux négatif testé |
| J5 | Corrections F01–F13 | bornées, annulables, testées |
| J6 | Éditeur + stands + profil | parcours complet sans écriture disque |
| J7 | En piste + test + enregistrement | ligne créée, testée et enregistrée sur 3 circuits |
| J8 | Échelle, i18n, réglages, raccourcis, performances | budgets §3 tenus, 0,70–1,60 sans texte coupé |
| J9 | Relecture adversariale finale + pentest | aucun défaut bloquant ouvert |

## 21. Vérifications techniques préalables (J0)
| ID | À vérifier |
|---|---|
| V-01 | Version CSP minimale ; API fenêtres redimensionnables, taille de fenêtre, stockage persistant, `io` (lecture/écriture/copie/renommage), `ffi` |
| V-02 | Structure exacte des `.ai` (version, en-tête, blocs de fin) sur 8 circuits |
| V-03 | Rôle et unités des champs supplémentaires (speed, gas, brake, radius, sides, tag, grade) et lesquels le jeu recalcule |
| V-04 | Format et effet réel de `ai_hints.ini` (portée de `VALUE`) |
| V-05 | Accès aux nœuds du modèle (`AC_PIT_n`, `AC_START_n`, `AC_TIME_*`) depuis une app Lua |
| V-06 | Sondage de la surface physique (bords de piste, vibreurs) depuis Lua |
| V-07 | Détection des lignes blanches d'entrée/sortie des stands (marquage ou géométrie) |
| V-08 | Source de la limite de vitesse des stands |
| V-09 | Heuristique des panneaux lumineux (noms de nœuds) sur 8 circuits ; sinon fonction retirée |
| V-10 | Rechargement de la ligne IA sans quitter le jeu |
| V-11 | Relance de session depuis une app Lua |
| V-12 | ~~Choix des IA du test~~ **décidé** : grille de la session en cours, en lecture seule |
| V-13 | Fichiers de cache de ligne IA générés par AC/CSP et méthode de purge |
| V-14 | ~~Polices personnalisées~~ **confirmé** : SuperHUD embarque Barlow, Barlow Condensed et JetBrains Mono en TTF (`assets/fonts/`, licences OFL) ; reprendre la même méthode |
| V-15 | Capture du clavier par la fenêtre active (les lettres d'outil ne doivent pas atteindre le jeu) ; sinon passer les outils en `Ctrl+Maj+lettre` |
| V-17 | Mécanisme de mise à jour des apps WHK existantes (AdvancedIA, SpotterEngineer) à réutiliser |
| V-16 | Test en jeu : `Ctrl+Alt+lettre` ne déclenche pas l'action Assetto Corsa `Ctrl+lettre` |

Toute vérification négative DOIT être remontée avec une alternative avant de coder la fonction concernée.

## 22. Décisions J0 (v1.1, 17/12/2026)

Prises avec carte blanche de l'utilisateur, en retenant à chaque fois l'option la plus sûre pour ses fichiers. Preuves dans `docs/verifications.md`.

| # | Sujet | Décision |
|---|---|---|
| 1 | Emplacement de `ideal_line.ai` | `data/ideal_line.ai` (§5.1, R1, §7, §14). |
| 2 | Cache de ligne IA | Aucune écriture dans `assettocorsa/cache/` ; §14 étape 4 remplacée (pas de purge). |
| 3 | Sections de `ai_hints.ini` | Tout est préservé ; seules les `HINT_n` sont jugées et modifiées. |
| 4 | Grands circuits | Stockage `ffi`, grille en octets bruts, budget mesuré à J8, refus au-delà de 200 000 points. |
| 5 | Origines déjà modifiées | Origine = état au premier import, signalé à l'utilisateur ; fichiers tiers jamais touchés. |
| 6 | Grille de fin | Deux variantes reconnues ; conservée telle quelle si la géométrie ne change pas, recalculée (variante imbriquée) sinon. |
| 7 | Test en piste (§13) | Par `physics.setAISpline` (V-10) avec une copie écrite dans `<tracé>/ai/WHK_AILineStudio/test/` : les fichiers en jeu ne changent pas avant l'enregistrement. Repli si T-10 échoue : enregistrement puis relance de session (V-11). |
| 8 | Vérifications en jeu | Une fenêtre « Auto-test » de l'app exécute T-01…T-16 dans `<tracé>/ai/WHK_AILineStudio/selftest/` et journalise les résultats ; chaque fonction qui dépend d'un T-xx non validé est désactivée avec un message clair au lieu d'agir à l'aveugle. |
| 9 | Fenêtres | Fenêtres CSP redimensionnables (`manifest.ini` : `SIZE`, `MIN_SIZE`) ; l'échelle `k` du §15.1 est calculée depuis `ui.windowSize()`. |

## 23. Décisions des essais en jeu (v1.2, 17/12/2026)

Prises avec l'utilisateur après l'enquête sur Donington GP (`docs/revues/J9.md`).

| # | Sujet | Décision |
|---|---|---|
| 1 | Bords aberrants | D15 + F15 (§8, §9) ; seuils calibrés sur les 191 `fast_lane.ai` installés : seul Donington GP dépasse 80 m de largeur sur plus de 35 m (843 m). |
| 2 | Bords réels | Lecture seule des maillages physiques `.kn5` (§7.1). |
| 3 | Données de pilotage non calculées | D16, Conseil, sans correction. Calibrage : seules les 4 lignes de Donington (sur 191) ont vitesse, gaz, frein et rayon tous constants. Le cache de CSP garde la vitesse du fichier telle quelle (28 m/s). |
| 4 | Copie visible dans Content Manager | Mode « Nouveau tracé » (§14.1) ; la règle « aucune écriture hors du tracé » est levée pour ce seul mode, à la demande de l'utilisateur. |
| 6 | Enregistrer un circuit corrigé à part, l'origine restant l'origine (18/12/2026) | « Nouveau tracé » sans modification en cours, remise à l'origine du tracé source, état en jeu affiché (§14.1). Libellé « Nouvelle version » → « Version dans ce tracé » (pris pour une copie). |
| 7 | Circuit corrigé à part, avec plusieurs tracés (18/12/2026) | Mode « Nouveau circuit » (§14.2), copie complète (l'utilisateur accepte le volume). |
| 11 | Carte 2D de l'éditeur « au pixel près » : route, vibreurs, herbe, dégagements (18/12/2026) | Fond de carte tiré des triangles du modèle physique, classés par surface (§10.2b). Barrières et autres décors non dessinés (choix de l'utilisateur). |
| 10 | Bords corrigés par F15 défaits par F03 appliqué ensuite (Donington GP, nouveau tracé enregistré avec des bords de 393 m) | Les distances aux bords recalculées après un déplacement de points suivent les bords du document courant là où ils diffèrent de l'origine de plus de 0,5 m (gauche ou droite), sinon ceux de l'origine ; les contrôles (D05, F05, F10) gardent l'origine. |
| 9 | Boxes manquants (Donington GP : 19 pour 30 places) | Ajoutés dans une copie « Nouveau circuit » seulement (§14.3), emplacements sûrs uniquement (choix de l'utilisateur) : 21 boxes après le contrôle des murs par triangle. |
| 8 | Bords faux sur tout le tour (18/12/2026, cas Overtake relayé par la session AdvancedIA) | D17 + F17 (§8, §9) ; vrais bords en base « piste » indépendante du fichier (§7.1). |
| 5 | Vitesse sur une bosse en virage (Craner Curves) | Proposé, non réalisé : consigne `ai_hints.ini` et contrôle « bosse dans un virage rapide », après vérification en jeu de l'effet de `VALUE` (V-04). |

