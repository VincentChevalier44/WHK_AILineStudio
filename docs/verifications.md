# J0 — Vérifications techniques (PDR §21)

Installation de référence : `D:\SteamLibrary\steamapps\common\assettocorsa`, CSP **0.3.2-preview2** (`extension/config/data_manifest.ini`), 64 circuits installés, 586 fichiers `.ai`.
Date : 17/12/2026. Toutes les vérifications ci-dessous ont été faites **en lecture seule** sur l'installation.

Statuts :
- **Confirmé** : preuve jointe.
- **Confirmé (SDK)** : l'API existe dans `extension/internal/lua-sdk/ac_apps/lib.lua` de la version installée. Son comportement reste à voir en jeu.
- **En attente de test en jeu** : rien ne peut être conclu hors du jeu. Une procédure est donnée.
- **Décidé** : tranché par le PDR.

Aucune vérification marquée « en attente » ne doit être considérée comme acquise.

Preuves et outils :
- `docs/j0/ai_inventaire.csv` : parcours de tous les `.ai`, un fichier par ligne.
- `docs/j0/hexdumps_v02.txt` : dumps hexadécimaux.
- `tools/j0/ai_walk.py` (parcours exact), `tools/j0/fields.py` (statistiques des champs), `tools/j0/hexdump_ai.py` et `tools/j0/copy_fixtures.py`.
- `tests/fixtures/PROVENANCE.md` : fixtures et SHA-256.

## Synthèse

| ID | Statut | Conclusion courte |
|---|---|---|
| V-01 | Confirmé (SDK), en attente en jeu | `io.copyFile`, `io.replaceFile`, `io.move`, `io.createDir`, `io.scanDir`, `io.save(…, ensure)`, `ac.storage`, `ui.windowSize`, `ui.windowResizing`, `ac.setWindowSizeConstraints` et `ffi` sont présents. Version minimale **provisoire : 0.3.0**. Droits d'écriture des apps dans `content/tracks` à vérifier. |
| V-02 | **Confirmé** | Structure v7 relue **exactement jusqu'au dernier octet** sur 573 fichiers sur 586. Le bloc de fin est une **grille spatiale** en **deux variantes** (imbriquée, plate), décrite plus bas. 13 fichiers sont anormaux et catalogués. |
| V-03 | Partiel | `point.length` = abscisse 3D cumulée (m). `speed` en m/s. `radius` = rayon de courbure (m). `forward` = tangente unitaire. `direction` vaut ±1, rôle non confirmé. `tag` vaut toujours 0. Le champ `length` du bloc extra **n'est pas** l'abscisse cumulée. Ce que le jeu recalcule doit être vu en jeu. |
| V-04 | Partiel | 104 fichiers. Sections observées : `HINT_n` (332), `BRAKEHINT_n` (87), `DANGER_n` (128, clés `LEFT`/`RIGHT`), `MAXSPEED_n` (25). L'effet réel de `VALUE` doit être testé en jeu. |
| V-05 | Confirmé (SDK), en attente en jeu | `ac.findNodes(filtre)` existe. L'accès aux nœuds vides `AC_PIT_n`, `AC_START_n` et `AC_TIME_*` reste à tester. |
| V-06 | Partiel | `ac.getTrackAISplineSides(p)` (bords, m) est déjà vérifié en jeu par AdvancedIA. `physics.raycastTrack` ne renvoie **pas** de type de surface. Par roue, le SDK donne `surfaceType`, `surfaceGrip` et `surfaceSectorID`, et par voiture `wheelsOutside`, `lapCutsCount` et `isLapValid`. Aucun sondage direct « vibreur » n'existe hors du roulage. |
| V-07 | En attente de test en jeu | Aucune donnée de fichier ne décrit les lignes blanches. Le repli prévu par le PDR (zone de raccord calculée et éditable) reste le cas nominal. |
| V-08 | **Confirmé (SDK)** | `ac.getSim().pitsSpeedLimit` (km/h, 80 par défaut, modifiable par le serveur). Aucune clé de limite dans les fichiers des circuits. |
| V-09 | En attente de test en jeu | — |
| V-10 | Confirmé (SDK), en attente en jeu | `physics.setAISpline(carIndex, fichier, ai_hints)` charge une autre ligne et ses consignes **par voiture**, sans quitter le jeu (paramètre `ai_hints` depuis 0.3.0). |
| V-11 | Confirmé (SDK), en attente en jeu | `ac.tryToRestartSession()` (hors ligne uniquement). |
| V-12 | Décidé | Grille de la session, en lecture seule. |
| V-13 | Partiel, **conflit avec le PDR** | Caches CSP trouvés : `assettocorsa/cache/ai_grids`, `ai_payloads` et `ai_alt_lanes`. Leur purge serait une écriture **hors** des deux zones autorisées par §3/§18. |
| V-14 | **Confirmé** | Polices TTF et licences OFL présentes dans `apps/lua/SuperHUD/assets/fonts/` (liste plus bas). |
| V-15 | Confirmé (SDK), en attente en jeu | `ui.captureKeyboard(wantCaptureKeyboard, wantCaptureText, globalInput)` « empêche le reste d'AC de répondre au clavier ». |
| V-16 | En attente de test en jeu | — |
| V-17 | **Confirmé** | Mécanisme de SpotterEngineer (`src/remote.lua`, `src/packport.lua`), détaillé plus bas. |

Outils manquants sur ce poste : `luajit`, `luacheck` et `stylua` ne sont pas dans le PATH. Python 3.14 et Node sont présents. Sans ces outils, la « définition de terminé » de `CLAUDE.md` ne peut pas être remplie à partir de J1.

---

## V-01 — Plateforme

APIs relevées dans le SDK de 0.3.2-preview2, par ligne de `ac_apps/lib.lua` :
- **Fichiers** : `io.copyFile(src, dst, failIfExists, attemptHardlink)` (4389) ; `io.replaceFile(destination, source)` (4399) ; `io.move` (4375) ; `io.deleteFile` (4406) ; `io.createDir` (4333) ; `io.exists`, `io.dirExists`, `io.fileSize`, `io.getAttributes`, `io.scanDir` ; `io.save(filename, data, ensure)` (4270).
  - `io.replaceFile` est la primitive de remplacement sûr.
  - `io.save(…, ensure)` passe par ce même mécanisme. Selon `SpotterEngineer/src/remote.lua`, il laisse alors un `<fichier>.bak`. **À éviter dans le dossier du tracé**, où il laisserait des fichiers parasites : préférer `*.tmp` suivi de `io.replaceFile`, en vérifiant qu'aucun `.bak` n'apparaît.
  - Chaque fonction d'écriture porte la mention « Not available to scripts without I/O access ».
- **Empreinte** : `ac.checksumSHA256` (utilisée par SpotterEngineer).
- **Stockage** : `ac.storage` (7810) écrit dans `Documents/Assetto Corsa/cfg/extension/state/lua`.
- **Fenêtre** : `ui.windowSize()`, `ui.windowResizing()` et `ac.setWindowSizeConstraints(windowID, min, max)`. Les apps WHK déclarent `SIZE` et `MIN_SIZE` dans `manifest.ini` (SuperHUD 870×729 et 480×390, AdvancedIA 765×595 et 480×390).
- **Divers** : `os.openURL(url)` et `ui.setClipboardText` (§15.7), `ui.pushDWriteFont` (polices), `ffi`.

**À tester en jeu (procédure T-01)**, mise à jour à J2. L'app n'utilise plus `io.replaceFile` (qui laisse un `.bak` pouvant appartenir à un autre outil), mais les primitives de `src/core/atomic.lua`. Dans `<tracé>/ai/WHK_AILineStudio/selftest/`, la fenêtre Auto-test :
1. écrit `a.bin` par `io.save` (sans `ensure`) et le relit à l'identique ;
2. renomme `a.bin` en `b.bin` par `io.move(…, false)`, et vérifie que le renommage échoue si `b.bin` existe déjà ;
3. supprime `b.bin` par `io.deleteFile`, crée et retire un dossier vide (`io.createDir`, `io.deleteDir`) ;
4. lit `io.getAttributes` : `fileSize` exact, `lastWriteTime` non nul et modifié par une écriture, `isReparsePoint` faux ;
5. vérifie qu'aucun fichier n'est apparu hors de `selftest/`.

C'est la condition de J2 : si CSP refuse les écritures sous `content/tracks`, l'architecture §6 change.

Version minimale **provisoire 0.3.0**, à cause du paramètre `ai_hints` de `physics.setAISpline`. AdvancedIA a été validé sur 0.3.0-preview675 (`AdvancedIA/docs/API_NOTES.md`). La version sera fixée après T-01.

## V-02 — Structure des `.ai` (confirmé)

Parcours exact (`tools/j0/ai_walk.py`, résultat dans `docs/j0/ai_inventaire.csv`) : **573 fichiers sur 586** se lisent jusqu'au **dernier octet** avec la structure suivante.

```
int32   version            = 7 (573/573)
int32   N                  -- nombre de points (observé 109 … 38 449)
int32   lapTime            = 0 dans 573/573 fichiers
int32   sampleCount        = 0 dans 573/573 fichiers
N × { float32 x, y, z ; float32 length ; int32 id }    -- 20 o ; id = 0…N-1 séquentiel (573/573)
int32   extraCount         = N (573/573)
N × 18 float32                                          -- 72 o (ordre du PDR §5.1)
int32   hasGrid            -- 0 (176 fichiers) ou 1 (397 fichiers) ; si 0 : fin du fichier
si hasGrid = 1 :
  float32 maxX, maxY, maxZ, minX, minY, minZ            -- Y = 0 observé
  int32   k                = 10 (397/397)
  float32 pas              = 10.0 m (397/397)
  int32   nx
  variante imbriquée (393 fichiers) : nx × { int32 nz ; nz × cellule }   -- nz constant dans les 393
  variante plate     (4 fichiers)   : int32 nz ; nx·nz × cellule        -- fn_donington (4 tracés)
  cellule = int32 count ; count × int32 indexPoint
```

L'en-tête ne permet pas de distinguer les deux variantes. Seul le parcours complet tranche : la variante retenue est celle qui tombe pile sur la fin du fichier. Aucun fichier ne se lit avec les deux variantes à la fois, et la variante imbriquée est essayée en premier.

Contrôles faits sur les 573 fichiers lisibles :
- aucune valeur NaN ou Inf ;
- `length` croissante ;
- `id` séquentiels ;
- tous les index de grille dans `[0, N)`.

Preuves hexadécimales (`docs/j0/hexdumps_v02.txt`) : Laguna Seca (`fast_lane.ai`, grille imbriquée), Brands Hatch Indy (`pit_lane.ai`, sans grille), Donington National (grille plate) et `drift` (12 octets).

**Fichiers anormaux** (13), à prendre comme cas de pentest et de D14 :

| Cas | Fichiers | Constat |
|---|---|---|
| Fichier quasi vide | `drift/ai/fast_lane.ai`, `drift/ai/pit_lane.ai` (Kunos) | 12 o : version 3, N = 0 |
| Tronqué | `fn_nurburgring/nordschleife_gp_arena/ai/fast_lane.ai` (1 507 328 o = 0x170000), `singapore_2020/layout_f1_2026/ai/v3.0/fast_lane.ai`, `fn_nurburgring/gp_chicane/ai/pit_lane.ai`, `fn_nurburgring/gp/data/side_r.ai` | le bloc extra dépasse la fin du fichier |
| Autre format | `data/ideal_line.ai` en version 2 (imola, magione, ks_silverstone ×3), version 3 (mugello), version 6 (ks_vallelunga extended) | ancien format, non décrit |

Conséquences pour J1 :
- Le reader doit reconnaître les deux variantes de grille. Si aucune ne tombe pile sur la fin, il garde le bloc de fin **en octets bruts**. Dans tous les cas, la relecture-réécriture reste identique octet pour octet. D14 ne doit pas déclarer « illisible » un fichier dont la grille est plate.
- Les index de grille désignent des **numéros de point**. Toute modification géométrique (J5) rend donc la grille fausse. 22 `fast_lane.ai` livrés sans grille (`hasGrid = 0`) et le cache CSP `cache/ai_grids` laissent penser que le jeu sait s'en passer ou la reconstruire. **À confirmer en jeu avant J5** (T-02).

## V-03 — Rôle des champs (partiel)

Mesuré sur Brands Hatch Indy (`fast_lane`, `pit_lane`) et Laguna Seca (`data/ideal_line`), avec `tools/j0/fields.py`.

| Champ | Constat | Statut |
|---|---|---|
| `point.length` | abscisse **3D cumulée** en m (écart max à la somme des segments : 0,26 m sur `fast_lane`, 0,0006 m sur `pit_lane`) | confirmé |
| `speed` | m/s (max 66,06 soit 237,8 km/h à Brands Indy ; 23,5 soit 84,8 km/h dans la voie des stands) | confirmé |
| `gas`, `brake` | 0…1 | confirmé |
| `obsoleteLatG` | −1,9…1,6 dans `fast_lane` ; 0 dans `ideal_line` | rôle non confirmé |
| `radius` | proche du rayon du cercle circonscrit en XZ (794/797, 37,4/37,3 m) | confirmé sur `fast_lane` |
| `sideLeft`, `sideRight` | distance aux bords en m (0,86…12,1 m) | confirmé ; cohérent avec `ac.getTrackAISplineSides` |
| `camber`, `grade` | petites valeurs (rad ?) | unité non confirmée |
| `direction` | **±1**, pas un cap ; vaut 1 partout dans `pit_lane` | rôle non confirmé (sens du virage ?) |
| `normal` | vecteur unitaire, `y` ≈ 1 | confirmé |
| `length` (extra) | **pas** l'abscisse cumulée : ≈ pas (1,56 m) dans `fast_lane`, ≈ 7,8 m dans `ideal_line` | rôle inconnu : à **recopier**, jamais recalculer |
| `forward` | tangente unitaire (produit scalaire avec le segment suivant ≥ 0,998) dans `fast_lane` ; **0** dans `ideal_line` et `pit_lane` | confirmé |
| `tag` | toujours 0 (573/573) | rôle inconnu |
| `pit_lane` | seuls `speed`, `gas`, `brake`, `obsoleteLatG` et `direction` sont remplis ; le reste vaut 0 | constat |

Écart avec le PDR §5.1 : la règle « recalcul cohérent de `length` (cumulée) » s'applique à `point.length`. Le champ `length` du bloc extra doit être recopié, jamais recalculé.

Quels champs le jeu recalcule au chargement : **en attente de test en jeu** (T-03). Procédure : charger une copie dont `radius` et `sides` sont mis à zéro par `physics.setAISpline`, puis comparer `ac.getTrackAISplineSides` et le comportement des IA.

## V-04 — `ai_hints.ini` (partiel)

Inventaire de 104 fichiers :

| Section | Nb | Clés |
|---|---|---|
| `HINT_n` | 332 | `START`, `END`, `VALUE` |
| `BRAKEHINT_n` | 87 | `START`, `END`, `VALUE` |
| `DANGER_n` | 128 | `START`, `END`, `LEFT`, `RIGHT` |
| `MAXSPEED_n` | 25 | `START`, `END`, `VALUE` (probable) |

Cas rares : les clés `FROM` et `TO` apparaissent une fois chacune. On trouve aussi des sections neutralisées (`START=0.0`, `END=0.0`, par exemple dans `acu_cota_2021`).

Écart avec le PDR §5.2 : le PDR ne décrit que `HINT_n`. `ini_io` préserve tout de toute façon, mais D12 et F12 doivent savoir quelles sections ils jugent et modifient. Décision demandée.

L'effet réel de `VALUE` est **en attente de test en jeu** (T-04) : comparer la vitesse de passage d'une IA avec `HINT` à 0,90 puis 1,00 sur une zone, chargée par `physics.setAISpline(i, fast_lane, ai_hints)`.

## V-05 — Nœuds du modèle

`ac.findNodes(s)` (10778) accepte les filtres habituels de CSP.

**T-05** : depuis l'app de test, `ac.findNodes('AC_PIT_?')`, `'AC_START_?'` et `'AC_TIME_0_L'`, puis lire la position de chaque nœud. Les deux issues sont possibles : les nœuds vides sont parfois supprimés à l'optimisation.

Repli si l'accès échoue :
- le nombre de boxes est donné par `ac.getSim()` ou par les infos de session (`pitboxes` dans `ui_track.json`) ;
- l'origine de l'abscisse est le point 0 de `fast_lane`.

## V-06 — Bords et vibreurs

- `ac.getTrackAISplineSides(progress)` renvoie un `vec2` en m (x = gauche, y = droite). AdvancedIA l'utilise déjà en jeu (`AdvancedIA/docs/API_NOTES.md`, l. 103).
- `physics.raycastTrack(pos, dir, len, point, normal)` renvoie la distance, le point et la normale, **sans le matériau**.
- Données par roue (`surfaceType`, `surfaceGrip`, `surfaceSectorID`) et par voiture (`wheelsOutside`, `lapCutsCount`, `isLapValid`) : utiles pour §12, la validité du tour.

Proposition de repli, à valider en jeu (T-06) :
- les limites viennent de `sideLeft`/`sideRight`, recoupés par `raycastTrack` le long des normales (détection de la rupture de hauteur) ;
- les vibreurs ne sont détectés qu'**en roulant** (surface sous la roue).

## V-07, V-09, V-16 — En attente de test en jeu

- **T-07** : sur 3 circuits, superposer `pit_lane` et `fast_lane`, puis repérer visuellement la fin des lignes blanches. Conclure si une heuristique géométrique est possible. Le repli §7 (zone éditable) reste le cas nominal.
- **T-09** : lister les noms de nœuds contenant `light`, `board` ou `sign` sur 8 circuits. Sans motif commun, la fonction est retirée (§21).
- **T-16** : avec l'app chargée, appuyer sur `Ctrl+Alt+W` et `Ctrl+Alt+Z` et vérifier qu'aucune action `Ctrl+W` ou `Ctrl+Z` d'AC ne se déclenche. Sur l'installation de référence, `[GEARDN]` est lié à Ctrl gauche : vérifier aussi, en roulant, qu'un raccourci Ctrl+Alt ne fait pas rétrograder. Sur un clavier AZERTY, AltGr arrive comme Ctrl+Alt.

## V-08 — Limite de vitesse des stands (confirmé SDK)

`ac.StateSim.pitsSpeedLimit` : « Maximum speed allowed in pits in km/h. Regular value is 80, but servers might change it » (l. 5431). AdvancedIA l'utilise en ignorant les valeurs inférieures à 40 km/h. Aucune clé de limite n'existe dans les `data/*.ini` des circuits.

## V-10, V-11 — Rechargement et relance

- `physics.setAISpline(carIndex, filename, aiHintsFilename)` (15239) : « loads new AI spline in background and uses it instead of main API spline ». Cette fonction permet le test §13 **sans réécrire les fichiers du circuit** : la ligne en mémoire est écrite dans le dossier de travail de l'app, puis chargée voiture par voiture. Si le test en jeu le confirme, la question V-13 devient moins critique pour le test, mais reste posée pour l'enregistrement.
- `ac.tryToRestartSession()` (15518) : « for offline racing only ».
- Pour §12, le SDK contient aussi l'**enregistreur natif de CSP** : `ac.isAISplineRecorderPresent`, `ac.startAISplineRecorder(recordPitLane)`, `ac.stopAISplineRecorder(saveResult, cb)` et `ac.getAISplineRecordedFrames`. Où il écrit reste à voir en jeu (T-10b).
- **T-10** : copie d'une ligne décalée de 2 m, `physics.setAISpline(1, copie, hints)`, puis observer l'IA n° 1. Ensuite `setAISpline(1, nil)` pour revenir.

## V-13 — Caches de ligne IA

Dans `assettocorsa/cache/` :

| Dossier | Fichiers | Taille | Nommage |
|---|---|---|---|
| `ai_grids/` | 131 | 4,3 Mo | `<circuit>_<tracé>_<hash>.bin` |
| `ai_payloads/` | 150 | 36,2 Mo | `<circuit>_<tracé>_<hash>.bin` |
| `ai_alt_lanes/` | 53 | 219 Mo | `<circuit>_<tracé>.bin` |

Dans les dossiers `ai/` des circuits : 106 fichiers `*_payloads.bin` livrés par les auteurs de mods (datés de 2020 à 2022).

Hypothèse : le `hash` des noms dépend du contenu de la ligne, et CSP régénère seul quand le fichier change. `ai_alt_lanes` n'a pas de hash.

**Conflit** :
- §14.4 demande de « toujours » vider le cache ;
- §3 et §18 interdisent toute écriture hors du dossier du tracé et du dossier de réglages ;
- `cache/` n'est dans aucune de ces deux zones.

**T-13** : modifier une copie de test, la charger, puis vérifier si un nouveau fichier haché apparaît dans `ai_grids`/`ai_payloads`, et si `ai_alt_lanes/<tracé>.bin` est réécrit. Si la régénération est automatique, l'étape 4 du §14 se réduit à une vérification.

## V-14 — Polices (confirmé)

`apps/lua/SuperHUD/assets/fonts/` :
- `barlow/` : Regular, SemiBold, Bold et OFL.txt ;
- `barlow-condensed/` : SemiBold, Bold, ExtraBold, ExtraBoldItalic, BlackItalic et OFL.txt ;
- `jetbrains-mono/` : Regular, SemiBold et OFL.txt.

SpotterEngineer et AdvancedIA embarquent les mêmes familles (`fonts/`, `fonts2/`). Chargement par `ui.pushDWriteFont`.

## V-15 — Capture du clavier

`ui.captureKeyboard(true)` « Stops rest of Assetto Corsa from responding to keyboard events (key bindings, etc.) » (17648).

**T-15** : fenêtre de l'éditeur active, appuyer sur `V`, `D`, `S`, `B`, `T` et `M` (mode course) puis `V`, `E`, `L` et `X` (mode stands), et vérifier qu'aucune commande AC ne part (`S`/`B` peuvent être liées dans `controls.ini` ; sur l'installation de référence, `E` et `L` sont liées en touche seule : regard à droite, phares).

## V-17 — Mise à jour (confirmé)

Mécanisme de SpotterEngineer (`src/remote.lua`, `README.md` § mise à jour, `CHANGELOG.md` l. 573-575) :
1. Le dossier de travail est `cfg/extension/state/<App>-update`.
2. L'app lit la dernière release via `api.github.com`, puis télécharge `<App>-x.y.z.sha256` et `<App>-x.y.z.zip` depuis les seules adresses de release du dépôt.
3. Elle vérifie la taille, le SHA-256 (`ac.checksumSHA256`), le contenu et la version du manifeste.
4. Elle sauvegarde la version courante, puis copie les fichiers un par un, manifeste en dernier.
5. Elle redémarre (`ac.restartApp`).
6. Les packs de langue suivent le même chemin (`src/packport.lua`, `io.extractFromZipAsync`).

Différence avec le PDR §15.8 : SpotterEngineer vérifie automatiquement au lancement (option désactivable), alors que le PDR demande une vérification **manuelle**. On garde le manuel.

---

## Constats hors V-xx, à arbitrer avant J1–J2

1. **`ideal_line.ai` est dans `data/`, pas dans `ai/`.** On en compte 140 dans `data/` et aucun dans `ai/`. Le PDR §5.1, §6 R1 et §7 disent `ai/ideal_line.ai`. Il faut corriger la cible de R1 et de §14.3.
2. **Fichiers déjà modifiés avant la première ouverture.**
   - On trouve dans les dossiers `ai/` des `fast_lane.ai_editor.bak` / `_tmp.bak` (2024–2026), des `.candidate` (monaco_2020, shanghai_v2_25) et des dossiers de versions tiers (`singapore_2020/layout_f1_2026/ai/v2.0`, `v3.0`…).
   - `Documents/Assetto Corsa/AILineStudio/` contient les données de l'ancienne bêta (`export/`, `lines/`, `markers/`) pour une quarantaine de tracés.
   - Conséquence : l'« origine » que R1 capturera à la première ouverture peut déjà être une ligne modifiée. R1 n'y peut rien. Il faut seulement le dire à l'utilisateur (« origine = état au premier import »).
3. **Taille.** `isle_of_man_circuit` compte 38 449 points et pèse 150,9 Mo, grille comprise. `la_canyons` compte 26 443 à 26 605 points pour 58 Mo. Le budget §3 (« 20 000 points max, < 15 Mo ») est dépassé par des circuits installés. Il faut choisir : soit refuser au-delà d'une limite, soit charger la grille à la demande, sans la garder en mémoire, et réviser le budget. La limite de refus du §5.1 (> 200 000 points) n'est pas en cause.
4. **`lapTime` et `sampleCount` valent 0 partout.** Leur rôle reste non confirmé : ils sont recopiés tels quels.
5. **Les sections `BRAKEHINT`, `DANGER` et `MAXSPEED`** ne sont pas couvertes par le PDR (voir V-04).
6. **Purge du cache hors des zones d'écriture autorisées** (voir V-13).
7. **Contradiction de cadrage.** `CLAUDE.md` interdit « la publicité (PDR §1.3) », mais le PDR v1.0 a retiré cette ligne et ajoute la section Patreon (§15.7). Le PDR fait foi. `CLAUDE.md` est à mettre à jour.
8. **Outils de qualité absents** : `luajit`, `luacheck` et `stylua` (voir la synthèse).

## Fixtures retenues

Le détail et les SHA-256 sont dans `tests/fixtures/PROVENANCE.md`. Seuls les fichiers `*.ai`, `ai_hints.ini` et `drs_zones.ini` ont été copiés, depuis `ai/` et `data/`.

- **Kunos (5 circuits)** :
  - `ks_laguna_seca` : tracé unique ;
  - `ks_brands_hatch/gp` et `indy` : multi-tracés ;
  - `ks_nordschleife/nordschleife` : très long ;
  - `ks_vallelunga/club_circuit` et `extended_circuit` : `ideal_line` v6 ;
  - `ks_silverstone/gp` : `ideal_line` v2.
  - En plus, `drift` (fichiers de 12 o).
- **Mods (3 et plus)** :
  - `monaco_2020` ;
  - `fn_donington/layout_national` : variante de grille plate ;
  - `fn_nurburgring/nordschleife_gp_arena` : fichier tronqué ;
  - `pays-de-retz-2026` : sans ligne IA.

## Tests en jeu à mener (à faire par l'utilisateur ou avec lui, sur **copies** de circuits)

T-01 écritures, renommage et attributs sous `content/tracks` (primitives d'`atomic`) · T-02 ligne sans grille (`hasGrid = 0`) acceptée · T-03 champs recalculés · T-04 effet de `HINT VALUE` · T-05 nœuds `AC_*` · T-06 bords et vibreurs · T-07 lignes blanches · T-09 panneaux · T-10/T-10b `setAISpline` et enregistreur natif · T-11 relance de session · T-13 caches · T-15 capture du clavier · T-16 `Ctrl+Alt+lettre`. · T-17 écran Importer (rendu, clics, inventaire, « Vérifier l'écriture puis importer » ; voir `docs/revues/J3.md`) · T-18 écran Diagnostic (rendu, carte, repères, filtres, voitures de référence, Ignorer, contrôles non évalués, barre du document ; voir `docs/revues/J4.md`). · T-19 éditeur et stands (voir `docs/revues/J6.md`) · T-20 écran Enregistrer (voir `docs/revues/J7.md`) · T-21 écran En piste et test en piste (voir `docs/revues/J7.md`) · T-22 Réglages (onglets, raccourcis, langues, mise à jour, auto-test ; voir `docs/revues/J8.md`).

**T-01 est exécuté par l'app** (« Vérifier l'écriture puis importer », `src/core/selftest.lua`) ; son résultat est gardé dans `cfg/apps/whk_ailinestudio/selftest.json`, lié à la version de CSP.

**État de J0 : non accepté.** Les preuves hors jeu sont réunies. Les points marqués « en attente » demandent une session de jeu. **J1** (lecture et écriture octet pour octet) repose sur V-02, qui est confirmé, et sur le format de V-04. Pour V-04, l'inventaire des sections et des clés suffit à lire et écrire `ai_hints.ini` en préservant tout. L'effet en jeu n'est pas nécessaire à J1. Il peut démarrer dès que les outils de qualité sont disponibles, si l'utilisateur l'accepte.
