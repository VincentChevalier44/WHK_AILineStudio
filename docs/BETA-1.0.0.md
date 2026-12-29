# WHK AI LineStudio · Bêta 1.0.0

**Guide local de préparation de la première bêta** · 29 décembre 2026

Le nom technique reste `WHK_AILineStudio`. Le jeu et les autres applications conservent leurs repères. Le manifeste indique `Beta 1.0.0`, la traduction française affiche **Bêta 1.0.0** et le tag GitHub prévu est `v1.0.0-beta`. Les éditions internes 2.0.x sont antérieures à cette première bêta publique.

## Contrôle visuel dans le jeu

La version de travail se trouve dans le dossier du jeu. **Aucune extraction n’est nécessaire sur ce poste.**

| Étape | Action et résultat attendu |
|---|---|
| 1 · Ouvrir | Lancer une nouvelle session solo. Dans **Réglages → Guide et assistance**, vérifier le numéro et l’affichage du français. En anglais, le même onglet se nomme **Settings → Guide and support**. |
| 2 · Regarder la carte | Sur le tracé actif, activer **Route et vibreurs** et **Vue réelle**. Attendre la fin du compteur, zoomer sur les stands et revenir à la vue d’ensemble. Examiner le centre et les quatre bords. Si une zone manque, utiliser **Relancer**. |
| 3 · Éditer | Dans **Éditer → Course**, choisir le dessin point par point. Cliquer sur la ligne au début de la section, placer les points puis rejoindre la ligne. Déplacer un point et annuler. Passer au relief, tourner au bouton du milieu puis revenir en 2D. |
| 4 · Vérifier les stands | Dans **Éditer → Stands**, placer le début et la fin du limiteur puis déplacer une borne. Annuler la modification. |
| 5 · Garder une copie | Pour un essai d’export, choisir **Nouveau tracé** ou **Nouveau circuit** avec un nom inédit. Vérifier la destination et l’espace disponible. Ne sélectionner aucune option de remplacement du tracé actif pour ce premier essai. |
| 6 · Relever les performances | Sur Donington GP si disponible, garder le même plateau, les réglages et la caméra. Comparer les FPS avec la fenêtre fermée, pendant la préparation de la carte, au repos puis en déplacement. Revenir dans **Guide et assistance → Copier le bilan de performance** après chaque situation à consigner. |

Le dernier relevé de l’éditeur est pris au plus deux fois par seconde pendant l’affichage. Les trois temps de calcul représentent les durées lissées des fonctions Lua de mise à jour, d’interface et de rendu en piste. Le pic de préparation indique la tranche de calcul la plus longue. Les temps d’attente entre deux images et le coût complet du GPU n’entrent pas dans ce pic. Le FPS de référence, fenêtre fermée, se relève avec le compteur du jeu. Le rapport reste dans le presse-papiers tant que le pilote ne le partage pas.

### Safety Car et AdvancedIA

1. Dans Content Manager, préparer une course solo avec une IA dédiée. Pour le premier contrôle, choisir un modèle distinct. Dans AdvancedIA, identifier ce modèle comme Safety Car et sélectionner la neutralisation par voiture de sécurité.
2. Démarrer la course sans pause. Ouvrir le même tracé dans LineStudio puis **Éditer → Grille → Capacité des stands → Safety Car**.
3. Vérifier le numéro de voiture, le modèle et la phase. Une proposition automatique exige une seule position de box à **1,5 m** au maximum dans le plan horizontal et **1 m** en hauteur. Confirmer cette position ou choisir manuellement un autre box.
4. Le repère de box appartient au projet et à sa copie. AdvancedIA gère la voiture et son déploiement. L’indice de voiture et le numéro de box peuvent être différents. En l’absence d’identification, utiliser un plateau sans Safety Car pour les essais de trajectoire.

Le dossier actuel est déjà reconnu par l’AdvancedIA présent sur le poste. Les structures `ACAdvancedIA.Bridge.Hello` et `ACAdvancedIA.Bridge.Data.v2` sont lues sans écriture. La présence sur `VC_SUITE_SYNC_V1` indique que l’application a répondu. L’état de la Safety Car demande un signal de course vivant et cohérent. Un signal perdu après détection bloque l’affectation des lignes aux IA. Les vérifications portent notamment sur la session, les compteurs, le joueur, le plateau, le créneau de la Safety Car et la limite de 61 voitures du pont. La réservation temporaire des trajectoires utilise le mécanisme de coordination déjà en place.

## Fichiers à publier

| Usage | Fichiers locaux |
|---|---|
| Application anglaise | [ZIP](../dist/WHK_AILineStudio-1.0.0-beta.zip) · [SHA-256](../dist/WHK_AILineStudio-1.0.0-beta.zip.sha256) |
| Français indépendant | [Pack JSON](../languages/WHK_AILineStudio-fr-1.0.0.json) · [SHA-256](../languages/WHK_AILineStudio-fr-1.0.0.json.sha256) |
| GitHub | [Accueil en anglais](../README.md) · [Notes de version](../publication/github-release.md) · [Modèle de signalement](../.github/ISSUE_TEMPLATE/bug_report.md) · [Icône](../icon.png) |
| Dépôt de traductions | [Texte de publication bilingue](../publication/github-languages.md) |
| OverTake | [Description en anglais](../publication/overtake.txt) · [Icône existante](../icon.png) |

Le ZIP anglais de **938 504 octets** contient 209 entrées dont 199 fichiers Lua. Le français de **109 172 octets** contient 1 505 textes. Le ZIP contient les polices et leurs licences. Il exclut les données des circuits et du jeu, AdvancedIA, les journaux, les tests, les sauvegardes, les dossiers de développement et les traductions optionnelles.

### GitHub

Préparer un brouillon intitulé **WHK AI LineStudio · Beta 1.0.0**, tag `v1.0.0-beta`. Cocher **This is a pre-release**. Joindre le ZIP et son empreinte. Les archives de sources produites automatiquement par GitHub ne sont pas le paquet d’installation. [Gestion des publications GitHub](https://docs.github.com/en/repositories/releasing-projects-on-github/managing-releases-in-a-repository).

Pour séparer développement et diffusion, conserver le dossier de travail et les historiques en privé. Un dépôt de diffusion peut se limiter au fichier README, à l’icône et au modèle de signalement. Le ZIP Lua contient du code lisible. La confidentialité du dépôt de développement ne rendra pas privé un ZIP distribué publiquement.

### Français

Le dépôt de langues est indépendant. Pour le futur catalogue intégré, publier une release standard avec le tag `fr-1.0.0` et les deux fichiers français. Le lecteur de langues ignore les brouillons et les préversions. Le ZIP actuel utilise la liste locale. Dans **Réglages → Langues**, **Actualiser la liste** relit le dossier `languages` en cours de session.

Le pack officiel 2.0.x peut être complété en mémoire. Un fichier personnalisé conserve ses textes tant qu’aucune mise à jour manuelle n’est lancée. Le numéro affiché sous la langue installée reflète le fichier du profil. La mise à jour en 1.0.0 est volontaire.

Si un dépôt de langues public est créé ultérieurement, reconstruire avec `python -B tools/package.py --languages-repo PROPRIETAIRE/DEPOT` puis vérifier ce nouveau paquet. Chaque changement de contenu exige des empreintes à jour et un nouveau contrôle en jeu. Le catalogue lit les cent dernières publications sur demande. Aucun jeton privé ou accès Patreon ne figure dans cette bêta.

### OverTake

Choisir la [catégorie AC Apps](https://www.overtake.gg/downloads/categories/ac-apps.4/). Titre proposé **WHK AI LineStudio**. Version **Beta 1.0.0**. Résumé en anglais *Edit racing lines and pit lanes in Assetto Corsa with guided checks, a tiled map and 3D elevation.* Joindre directement le même ZIP anglais et coller la fiche préparée. Pour illustrer la ressource, privilégier les captures personnelles du circuit et de l’éditeur après validation visuelle, avec les autorisations nécessaires.

OverTake prévoit une licence non exclusive, mondiale, irrévocable et perpétuelle pour l’utilisation et la diffusion des contenus au sein de son service. Les liens de téléchargement externes nécessitent un accord. Le règlement encadre aussi la publicité, les droits de tiers et les fichiers du jeu. Une bêta publiée sur cette plateforme ne peut pas rester réservée aux abonnés Patreon. [Conditions d’OverTake, sections 2 à 5](https://www.overtake.gg/help/terms/).

Avant toute diffusion, confirmer les droits sur les éléments partagés et le choix d’une bêta accessible sur OverTake. Pour une offre payante, vérifier séparément les droits commerciaux applicables au jeu et aux contenus concernés. [Contrat utilisateur d’Assetto Corsa](https://store.steampowered.com/eula/244210_eula_0?eulaLang=english).

## État de validation

La construction compile les sources de l’application et leurs versions allégées à l’aide de LuaJIT. Elle compare les deux représentations compilées, contrôle les noms, les doublons Lua et l’intégrité du ZIP. L’export français vérifie les clés et les paramètres face à la référence anglaise. Les fichiers SHA-256 accompagnent les deux livrables.

La dernière version observée dans les journaux avant cette livraison était **2.0.3** sous CSP **0.3.2-preview81**, build **4387**. Les essais de la [version interne précédente](REVUE-2.0.3.md) lui sont propres. La première validation de cette bêta revient au pilote. La relecture adversariale, les tests de régression et les mesures chronométrées de cette bêta attendent son retour.

La [page officielle de CSP](https://acstuff.club/patch/) indique 0.2.11 comme recommandée et classe 0.3.1 comme non testée. Les SDK consultés localement couvrent la 0.2.11 et des préversions 0.3.0 et 0.3.2. Sur 0.2.11, le rétablissement de la ligne exige le fichier d’origine. Les consignes en piste utilisent le troisième paramètre de `physics.setAISpline` introduit en 0.3.0. [SDK Lua CSP](https://github.com/ac-custom-shaders-patch/acc-lua-sdk). [Content Manager](https://acstuff.club/app/) est distinct de CSP. L’installation manuelle évite de dépendre de l’identification du ZIP par l’installateur. Les essais en jeu selon la version CSP et l’édition Lite ou Full de Content Manager restent à documenter.

## Reproduction locale

- Construction hors ligne avec `python -B tools/package.py` depuis le dossier de l’application. LuaJIT doit être accessible dans le chemin de recherche.
- Après accord consécutif au contrôle visuel, lancer les suites de développement avec `luajit tests/run.lua` et le contrôle de l’installation extraite avec `python -B tools/verify_package.py`. Conserver notamment le seuil de 5 s du scénario Donington GP, mesurer aussi les passages sans compilation à la volée et séparer ces durées des FPS en jeu.
- Les fichiers remplacés lors de cette livraison sont conservés dans [la sauvegarde locale](../.local-backups/beta-100/previous/). Aucun envoi vers une plateforme n’est réalisé par la construction.
