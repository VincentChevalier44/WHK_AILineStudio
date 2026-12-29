# Audit de WHK AI LineStudio 2.0.0

20 décembre 2026 · Installation locale · Version de prévisualisation

## Résultats

La dernière exécution de LuaJIT a lancé 50 suites et réussi 390 tests. Luacheck a terminé sans avertissement ni erreur avec les règles du projet. Une seconde exécution de 107 de ces tests avec le JIT désactivé a également réussi. Ces contrôles s’effectuent hors jeu.

| Passe complète | Réussis | Échecs | Périmètre |
| --- | ---: | ---: | --- |
| Référence | 330 | 33 | Premier inventaire après correction du lanceur qui s’arrêtait au chargement d’une suite |
| 2 | 373 | 0 | Sauvegarde, copies, reprise de mise à jour et adaptation à la v2 |
| 3 | 382 | 0 | Pont simulé, projection 3D, packs et JSON |
| 4 | 389 | 0 | Écritures concurrentes, grille, couverture des tuiles et poignées |
| 5 | 390 | 0 | Changement d’affectation de la Safety Car et nouvelle passe générale |

Les 33 échecs initiaux incluaient des attentes de la version précédente. Les essais ont été actualisés pour le français externe, les diagnostics partiels, la marge de vitesse, les nouveaux contrôles d’interface et le rendu sur plusieurs images. Les tests de l’ancien téléchargeur de logiciel ont été remplacés par des cas de récupération d’une installation interrompue. Le lanceur signale les erreurs de chargement et refuse les filtres vides de résultats. Le nombre de tests ne mesure donc pas le nombre de défauts corrigés.

## Défaillances reproduites et corrections

| Situation | Comportement contrôlé |
| --- | --- |
| Écran Enregistrer pendant un recalcul | Le plan et son état sont cohérents. Une révision dépassée ne peut pas valider une écriture. |
| Changement de destination ou confirmation différée | La nouvelle tentative conserve l’état attendu de la cible. La révision, le mode et le nom restent contrôlés. |
| Exception de validation au deuxième fichier ou changement de session | Le premier fichier est remis dans son état archivé si son contenu appartient toujours à l’opération. |
| Modification par un autre outil | Vérification du contenu avant remplacement. Si un autre outil a modifié un fichier pendant le retour arrière, son contenu est conservé et la restauration incomplète est signalée. Ces contrôles ne verrouillent pas le disque contre les écritures concurrentes. |
| Copie interrompue et erreur de lecture KN5 | Nettoyage des fichiers créés lorsque leur suppression est sûre. Les fichiers tiers modifiés sont conservés. |
| Mise à jour ancienne interrompue | Contrôle du manifeste, des chemins en double, de la version et des données archivées avant restauration. |
| Pont AdvancedIA | Lecture du modèle et du rôle dans la session correspondante. Attente en cas de publication figée ou de double attribution. Un seul box géométriquement compatible peut être proposé. L’auto-test retire sa copie si la voiture devient Safety Car. |
| Données de langue | Refus des clés JSON en double, des nombres incomplets, des paires Unicode invalides, des packs sans traduction exploitable et des empreintes ambiguës. |
| Code inutilisé | Suppression de la lecture ZIP de l’ancien téléchargeur et de fonctions dupliquées. Déplacement des appels au simulateur hors de la génération pure de trajectoire. |

## Rendu, édition et performances

- Couverture vérifiée sur une surface de 237 × 131 pixels avec cinq tailles de tuile, dont les bords non divisibles et les zones intermédiaires. Trois échecs de capture simulés laissent une seule tuile en attente. La reprise capture uniquement cette tuile.
- Avec une durée d’image simulée de 30 ms, le scénario testé produit au plus une prise photographique par image. Cette mesure compte les prises. Elle ne mesure pas les FPS du jeu.
- Projection et retour aux coordonnées de piste pour 200 points avec altitude, rotation et zoom. Le retour en 2D libère les données de relief. Les essais d’interface incluent le déplacement de poignées et le changement de mode.
- Les essais de lecture, modification, réouverture et restauration sur disque utilisent une copie de Laguna Seca dans tests/tmp. Les autres pannes d’écriture sont injectées sur un système de fichiers simulé.

## Circuits du poste en lecture seule

Sur 733 fichiers AI lus, 715 ont été décodés et sérialisés en mémoire à l’octet près. Les 259 fichiers INI testés sont identiques après sérialisation. Les 18 entrées ci-dessous comprennent des copies et des sauvegardes. Deux fichiers sont trop courts, neuf utilisent une version non prise en charge et sept ont un bloc de données plus court que celui annoncé. Aucun original n’a été modifié. Avant de remplacer un fichier, vérifier la version du circuit et la provenance de l’archive.

```text
drift\ai\fast_lane.ai : E_TOO_SHORT
drift\ai\pit_lane.ai : E_TOO_SHORT
fn_nurburgring\gp\data\side_r.ai : E_TRUNCATED
fn_nurburgring\gp_chicane\ai\pit_lane.ai : E_TRUNCATED
fn_nurburgring\nordschleife_gp_arena\ai\fast_lane.ai : E_TRUNCATED
fn_nurburgring\nordschleife_gp_arena\ai\WHK_AILineStudio\fast_lane.original.ai : E_TRUNCATED
fn_nurburgring\tourist\ai\fast_lane.ai : E_TRUNCATED
fn_nurburgring\tourist\ai\WHK_AILineStudio\fast_lane.original.ai : E_TRUNCATED
imola\ai\WHK_AILineStudio\ideal_line.original.ai : E_VERSION
imola\data\ideal_line.ai : E_VERSION
ks_silverstone\gp\ai\WHK_AILineStudio\ideal_line.original.ai : E_VERSION
ks_silverstone\gp\data\ideal_line.ai : E_VERSION
ks_silverstone\international\data\_ideal_line.ai : E_VERSION
ks_silverstone\silverstone_f1_2026\data\ideal_line.ai : E_VERSION
ks_vallelunga\extended_circuit\data\ideal_line.ai : E_VERSION
magione\data\ideal_line.ai : E_VERSION
mugello\data\ideal_line.ai : E_VERSION
singapore_2020\layout_f1_2026\ai\v3.0\fast_lane.ai : E_TRUNCATED
```

## Distribution et pont

- Le ZIP anglais contient 197 entrées et pèse 1 017 426 octets. L’extraction isolée vérifie les noms, l’unicité, le contenu par rapport à l’installation, la compilation, les empreintes et le démarrage de l’entrée de l’application avec CSP simulé.
- Le français externe contient 1 450 clés pour 103 002 octets. Les six onglets de réglages ont été ouverts dans les deux langues. Deux constructions identiques produisent les mêmes octets. Une construction alternative avec un dépôt fictif a été testée dans un dossier temporaire. Aucune publication ou requête GitHub réelle.
- Les deux structures du pont ont été comparées avec le fichier bridge_layout.lua de l’installation AdvancedIA. Les 4 champs de présence, 137 champs généraux et 35 champs de chacun des 61 emplacements correspondent en ordre, type et longueur. Les tests du consommateur utilisent un émetteur simulé. AdvancedIA est resté inchangé.
- Pour que le pont fonctionne chez un client qui ne possède que ces deux applications, AdvancedIA doit aussi ouvrir le pont lorsqu’il détecte LineStudio. Voir le [guide de distribution](V2-DISTRIBUTION.md).

## Reproduire hors jeu

Depuis le dossier de l’application sous Windows, avec LuaJIT, Luacheck et Python disponibles, effectuer les deux dernières commandes sur une version locale à empaqueter. La construction remplace les artefacts de même version.

```powershell
luajit tests/run.lua
luacheck src WHK_AILineStudio.lua tests --no-color --no-cache --formatter plain
luajit tests/install_readonly.lua (Resolve-Path '..\..\..\content\tracks').Path
python -B tools/package.py
python -B tools/verify_package.py
```

## À vérifier dans Assetto Corsa avant diffusion

1. Sur une session solo, ouvrir un circuit avec du relief. Attendre la couverture 2D, zoomer et revenir à la vue d’ensemble. Vérifier la lisibilité et la fluidité sur le matériel cible.
2. En 3D, déplacer les poignées, contrôler la bonne chaussée aux croisements et revenir en 2D. Enregistrer sur une copie puis la rouvrir.
3. Vérifier la réservation Safety Car en course avec AdvancedIA, puis l’exclusion de cette voiture des tests de trajectoire. En l’absence du pont, utiliser un plateau sans Safety Car pour ces essais.
4. Mesurer les temps CPU et GPU, vérifier les journaux CSP, les versions publiques et les préversions prises en charge. La validation visuelle dans le jeu, les performances GPU et le téléchargement réel depuis GitHub restent à faire.
