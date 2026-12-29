# WHK AI LineStudio 2.0.3 · Relecture du 28 décembre 2026

> Archive de la version interne 2.0.3. Consulter le [guide de la Bêta 1.0.0](BETA-1.0.0.md) pour les fichiers et les instructions de diffusion en cours.

**Version destinée à la vérification en jeu.** L’application est installée dans `apps/lua/WHK_AILineStudio`. Un essai visuel et des mesures en session restent nécessaires avant la vente.

[Guide et connexion à AdvancedIA](V2-DISTRIBUTION.md) · [Bilan précédent](AUDIT-2.0.2.md) · [Réglages AC et CSP](REGLAGES-AC-CSP-2.0.2.md)

## Essai à faire en premier

1. Dans Content Manager, ouvrir en solo un tracé familier. La page **À propos** doit indiquer **2.0.3**. Vérifier la langue dans **Réglages → Langues**.
2. En 2D, afficher les surfaces et la vue réelle. Regarder les bords de la carte, le centre et la voie des stands. Zoomer puis déplacer légèrement la carte. Si une zone manque, utiliser la reprise. Passer en relief et revenir en 2D.
3. Sur une copie, déplacer un point, relancer le diagnostic puis annuler. Contrôler particulièrement la jonction du dernier point avec le premier. Sur un tracé ouvert, vérifier séparément le départ et l’arrivée.
4. Si AdvancedIA réserve une Safety Car, confirmer d’abord son modèle et son numéro dans **Éditeur → Grille → Capacité des stands → Safety Car**. L’essai des trajectoires ne doit cibler que les concurrents. Sans identification fiable de la Safety Car, utiliser un plateau sans cette voiture pour cet essai.
5. Pour comparer le coût d’affichage, garder la même session, la même caméra et les mêmes réglages. Relever les FPS et le temps par image avec la fenêtre fermée, pendant le chargement, carte immobile puis en déplacement.

## Anomalies reproduites et contrôles de régression

| Cas provoqué | Résultat et correction |
|---|---|
| CSP rend le canevas sans exécuter la fonction de dessin | La carte pouvait être déclarée prête après 117 triangles sur 201. Le scénario corrigé en dessine 201. Une prise photo sans dessin reste à reprendre. Trois refus consécutifs du fond physique déclenchent un repli. |
| Fond déjà prêt et images simulées à 30 ms | Le fond bloquait une image sur deux. Après stabilisation, les 20 images successives de chaque vue laissent la place à la photo, avec un plafond d’une capture par image lente. Un autre test reprend deux tuiles sur deux niveaux de zoom en deux dessins, puis contrôle 36 vues successives. Ces tests ne mesurent pas les FPS du jeu. |
| Élargissement continu sur une boucle | Le diagnostic D21 pouvait oublier les deux côtés ou reparcourir le même secteur. Les tests couvrent le tour entier, un seuil franchi de part et d’autre du raccord et une unique mesure sous le seuil fort. F21 garde les zones sans mesure fiable. |
| Mesures réutilisées après un déplacement | Le cache suit le recalcul des distances et le sens des normales. Sur la boucle d’essai, une seconde lecture identique n’effectue aucune mesure supplémentaire. Une géométrie modifiée ou un passage en tracé ouvert renouvelle les 400 mesures. |
| Sauvegarde de référence remplacée par un fichier valide de même longueur | La taille et l’empreinte SHA-256 sont contrôlées avant d’utiliser cette référence dans D21. Le diagnostic respecte le caractère ouvert ou fermé du tracé. |
| Trajectoire proposée plus lente dans le modèle | L’original admissible fait partie des choix. Sur 84 parcours synthétiques, 9 propositions dégradaient l’estimation avant correction et aucune après. Les marges contrôlées et les extrémités ouvertes sont préservées. Les catégories testées sont GT3, tourisme et F1. |
| Points très éloignés | La quantité de travail du solveur est bornée par les échantillons disponibles. Le test comporte 64 points et des points espacés de 1 500 m sur l’axe horizontal. |
| Safety Car désignée ou concurrent remplacé pendant l’attente | Une nouvelle lecture du pont et le contrôle de tout le plateau ont lieu avant la première affectation. Dans les scénarios modifiés, aucune voiture ne reçoit la copie. |
| Réservation refusée ou remplacée par un autre essai | Le chargement est interrompu. Studio préserve l’annonce plus récente et réessaie une libération refusée. Les numéros de publication restent dans le format décimal admis. |
| Fichier de repères incomplet, changé ailleurs ou écriture interrompue | Le fichier existant est protégé. La dernière version validée peut être relue après une coupure entre deux renommages. Une action permet de réessayer la lecture. La position d’arrivée d’un parcours ouvert reste du côté de l’arrivée. |

## Validation hors jeu

- Deux exécutions complètes de 54 suites ont chacune donné **491 réussites et aucun échec**, avec les réglages LuaJIT usuels puis avec des limites de compilation élargies. Luacheck ne signale aucun avertissement.
- Avec la compilation à la volée désactivée, 139 tests ciblés ont réussi dans 10 suites. Ils couvrent notamment les deux fonds de carte, le pont, les simulations de plateau, les sauvegardes, les repères, le calculateur et les bords de piste.
- Le test de compatibilité lit le schéma du pont v2 de l’AdvancedIA installé et compare les champs, les types, les tailles des textes et les 61 emplacements. Les scénarios de conduite utilisent des doubles de test. La réception des messages de présence ne suffit pas pour conclure à une identification réelle de la Safety Car.
- Le vérificateur de distribution contrôle le contenu des archives, les empreintes, la correspondance des modules Lua, la reproductibilité, l’installation hors ligne et une configuration avec catalogue simulé. Les 199 fichiers Lua ont des contenus distincts. La licence commune des deux familles Barlow est conservée à côté de chacune. Le ZIP local est livré en anglais. Le français reste séparé.
- Le nouvel inventaire local compte 215 variantes déclarées, 192 lignes de course et 191 voies des stands. Les 169 fichiers INI recensés dans les cinq dossiers principaux totalisent 5 355 entrées. Les trois différences de valeurs livrées déjà étudiées concernent le classement, l’intensité SSGI et la rotation de tête. Elles sont documentées dans le [bilan précédent](AUDIT-2.0.2.md).
- La comparaison avec le SDK de CSP 0.2.11 en cache relève toujours deux symboles absents et deux signatures différentes. Les voies de repli ont été exercées hors jeu. Le catalogue des versions et les documents de référence figurent dans le [guide](V2-DISTRIBUTION.md).

Les sources des tests restent hors du ZIP. Les résultats des deux passages et le protocole des 84 comparaisons sont conservés dans le [dossier local de vérification](../.local-backups/review-203/checks/). Les fichiers remplacés et les livrables précédents sont dans [la sauvegarde locale](../.local-backups/review-203/previous/).

### Durée variable à Donington GP

Les deux passages complets de la version livrée ont préparé la carte en 1,91 s et 0,38 s avec LuaJIT actif. Lors d’un essai supplémentaire en mode interprété sur la copie intermédiaire, 486 tests ont réussi et celui de Donington a dépassé le délai de 5 s avec 10,72 s. Sur les fichiers livrés en mode interprété, un premier essai isolé a pris 35,78 s. Le dernier a pris 3,80 s, dont 2,13 s de processeur, et les sept tests de surfaces sont passés.

Les 126 741 triangles physiques donnent à chaque fois les 137 700 triangles de dessin attendus. Le seuil est resté fixé à 5 s. Ces durées mesurent la préparation du fond hors jeu. La durée sous charge reste à surveiller. Le coût par image doit être mesuré dans Assetto Corsa.

## Livrables locaux

| Fichier | Taille | Contrôle |
|---|---:|---|
| [Application anglaise](../.local-backups/beta-100/previous/dist/WHK_AILineStudio-2.0.3.zip) | 935 874 octets, 209 entrées | [SHA-256](../.local-backups/beta-100/previous/dist/WHK_AILineStudio-2.0.3.zip.sha256) |
| [Français](../.local-backups/beta-100/previous/languages/WHK_AILineStudio-fr-2.0.3.json) | 108 609 octets, 1 498 textes | [SHA-256](../.local-backups/beta-100/previous/languages/WHK_AILineStudio-fr-2.0.3.json.sha256) |

Le ZIP a augmenté de 1 967 octets par rapport à la 2.0.2. Aucun réglage global du jeu, fichier de circuit, profil utilisateur ou code d’une autre application n’a été modifié. Aucune publication GitHub ou Patreon n’a été effectuée. La mesure des performances sur le matériel du pilote, la vérification visuelle et les essais sur d’autres versions de CSP et de Content Manager restent à faire.
