# Trajectoires à examiner sur une copie

Ce relevé est issu de la lecture du 21 décembre 2026. Il inclut les variantes, les sauvegardes et les archives alors présentes sur le poste. La bibliothèque a changé depuis. Les résultats servent à reconnaître une alerte si un de ces circuits est toujours installé. [Retour au bilan technique](AUDIT-2.0.2.md).

## Grilles de voisinage

Les fichiers `.ai` peuvent stocker une grille qui aide à trouver les points voisins. Le contrôle indépendant a parcouru 80 111 582 cellules dans 499 fichiers à grille imbriquée. Il a signalé 31 fichiers, dont 23 avec des bornes différentes et 8 avec une anomalie de voisinage ou de classement. Après déduplication, les 214 grilles distinctes représentent 23 285 619 cellules et 10 cas à examiner. Les sept fichiers à grille plate ont reçu un contrôle de structure séparé.

| Dossier de circuit | Fichiers signalés | Variantes et éléments concernés |
| --- | ---: | --- |
| `fn_losail` | 3 | Voie des stands à la racine et en F1 2026, ainsi qu’une sauvegarde |
| `fn_redbullring` | 1 | Ligne de course de `layout_national` |
| `knr_silverstone_2005` | 2 | Ligne idéale de `gp` et sauvegarde |
| `la_canyons` | 4 | Lignes de course et idéales de `normal` et `reverse` |
| `sx_lemans` | 19 | Versions 24h de 2022 à 2026, `chicane`, `chicaneperf`, `chicane_24h_race`, `nochicaneperf` et deux fichiers alternatifs |
| `vhe_hockenheim` | 2 | Ligne idéale de `gp` et sauvegarde |

La sélection rapide D14 du 21 décembre a retrouvé les 31 cas sur ce corpus. En jeu, elle contrôle les bornes et les cellules proches des points de la trajectoire, ce qui limite le coût du diagnostic. Elle ne garantit pas de retrouver une anomalie éloignée de toute trajectoire. Les 10 reconstructions distinctes ont été exercées en mémoire. Les blocs de points et de données complémentaires ont été préservés pendant cette opération. Certaines grilles de L.A. Canyons ont demandé environ 21 secondes hors jeu.

### Si D14 s’affiche

1. Vérifiez le nom du fichier, la variante et l’état de la ligne importée. Conservez l’original.
2. Pour la ligne de course ou la voie des stands, utilisez F14 et choisissez une **nouvelle copie** dans l’écran d’enregistrement. La reconstruction est différée. Vous pouvez annuler la commande avant d’enregistrer.
3. Pour `data/ideal_line.ai`, l’option avancée de remplacement par la ligne de course change aussi la trajectoire indicative. Laissez cette option décochée si vous souhaitez conserver une ligne idéale distincte.
4. Redémarrez sur la copie pour contrôler le comportement. Les fichiers `.original.ai` et les variantes d’archive du tableau n’ont pas à être corrigés en série.

## Neuf fichiers refusés au chargement comme lignes exploitables

| Ensemble | Nombre | Motif relevé |
| --- | ---: | --- |
| `drift` | 2 | `fast_lane.ai` et `pit_lane.ai` de 12 octets, trop courts pour une trajectoire |
| `fn_nurburgring` | 6 | `gp/data/side_r.ai`, stands `gp_chicane`, lignes de course `nordschleife_gp_arena` et `tourist` et leurs deux sauvegardes, tous incomplets pour le format attendu |
| `singapore_2020` | 1 | Ancienne variante `layout_f1_2026/ai/v3.0/fast_lane.ai` incomplète pour le format attendu |

Une absence de ligne peut être volontaire sur un circuit de drift. Un fichier latéral ou une archive peut utiliser une autre convention. Ces refus protègent l’import. Ils ne suffisent pas à déclarer le circuit inutilisable. Pour les fichiers réellement nécessaires, privilégiez l’original fourni par l’auteur du circuit ou une sauvegarde saine.

Les neuf anciennes lignes idéales des versions 2, 3 et 6 forment encore un autre groupe. Leur géométrie a permis de préparer des brouillons en mémoire. Aucune conversion automatique n’a été appliquée aux circuits installés.
