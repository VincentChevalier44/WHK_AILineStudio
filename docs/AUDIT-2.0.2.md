# LineStudio 2.0.2 · Bilan technique du 28 décembre 2026

**Archive de la version 2.0.2.** [Voir le bilan de la 2.0.3](REVUE-2.0.3.md). L’application se trouve directement dans `apps/lua/WHK_AILineStudio`. La compilation des fichiers fournis et la préparation de la livraison ont abouti. Le journal du jeu confirme deux démarrages de la 2.0.2 sur Monza WEC 2026 avec 214 variantes détectées. Vincent garde la main sur le contrôle visuel. Les résultats des 20 et 21 décembre décrivent les fichiers examinés à ces dates. Les changements effectués du 21 au 23, puis la livraison du 28, demandent une nouvelle passe après l’essai.

[Guide et connexion AdvancedIA](V2-DISTRIBUTION.md) · [Inventaire des réglages](REGLAGES-AC-CSP-2.0.2.md) · [Grilles et fichiers à examiner](GRILLES-2.0.2.md)

## Essai à faire en premier

1. Dans Content Manager, lancer une session solo sur **Spa / layout_f1_2026** ou **ks_nordschleife / ae nordtouristbtgb** si cette variante est installée. Ouvrir LineStudio, vérifier la version **2.0.2** et charger le même tracé.
2. En **Vue réelle**, laisser apparaître les tuiles centrales, zoomer et revenir à la vue d’ensemble. Vérifier les raccords sur la piste et les stands. Si une capture échoue, contrôler que la reprise cible les trous. Passer au relief 3D et tourner la vue au bouton du milieu. Le relief représente la géométrie des lignes et des largeurs disponibles.
3. Tracer un segment par clics, déplacer un point et annuler. Dans les stands, vérifier les intervalles ambre du limiteur et poser deux limites manuelles. Aucun enregistrement sur le tracé d’origine n’est nécessaire.
4. Pour la Safety Car, choisir une course solo avec une IA réservée, de préférence de modèle distinct. Le plateau est passé de 1 à 20 voitures entre les relevés du matin. Le nombre de participants ne suffit pas à identifier la voiture de sécurité. Vérifier la phase et le numéro dans **Éditeur → Grille → Capacité des stands → Safety Car**. L’affectation du box reste à confirmer dans le projet.
5. Pour apprécier le coût réel, conserver le même circuit, la même grille et la même caméra. Comparer les temps d’image fenêtre fermée, carte en cours de chargement, carte stabilisée puis relief 3D. Sur ce poste, une image à 60 Hz correspond à **16,67 ms**. Le temps de calcul d’une préparation asynchrone n’est pas un temps d’image.

## État des vérifications

| Date et périmètre | Résultat et portée |
| --- | --- |
| 20 au 21 décembre, passes hors jeu | Plusieurs passes de correction. La passe LuaJIT complète précédant la dernière optimisation de projection a terminé avec 447 réussites. |
| 21 décembre, projection des surfaces | Après la modification, les 7 tests de fond de carte, 8 tests d’indexation et 11 tests de géométrie sont passés. La série inclut le cas de Donington. |
| 21 décembre, copie de travail figée | **448 tests réussis, 0 échec**, processus principal LuaJIT en mode interprété. Le contrôle consacré à la compilation à la volée utilise son propre processus. Durée totale de la passe 787,83 s. |
| 21 au 23 décembre, modifications préservées à la reprise | Nouvel emblème, calcul de ligne idéale, diagnostic D21 et correction F21 des largeurs excessives, identification des lignes, communication de présence entre applications et marqueurs de vigilance. |
| 27 décembre, journal du jeu | Démarrage en 2.0.1 à Spa, CSP 4305, réponses d’AdvancedIA Beta 2.2.0, SuperHUD, SpotterEngineer et SetupLab. L’accusé de présence ne confirme ni la lecture d’une phase de neutralisation ni le déploiement d’une voiture. |
| 28 décembre, 2.0.2 | Inventaire local rafraîchi, sources publiques consultées, 1 494 clés anglaises et 1 494 françaises, paquet généré, empreintes relues. La passe adversariale de cette livraison attend le retour visuel. |
| 28 décembre, journal du jeu à 09 h 12 et 09 h 18, heure de Paris | La 2.0.2 a démarré sur `monza/monza_wec_2026` avec CSP 4305. Dans les deux sessions, AdvancedIA Beta 2.2.0, SuperHUD, SpotterEngineer et SetupLab ont répondu, puis LineStudio a recensé 214 variantes. |

Lors de la première tentative en mode interprété, des modules modifiés pendant le chargement ont produit douze échecs transitoires. Un treizième a révélé une durée excessive à Donington. La correction conserve le seuil de 5 s du test. La copie figée évite de mélanger plusieurs révisions au cours d’une même passe.

## Assetto Corsa et Content Manager

La version locale d’Assetto Corsa est **1.16.4 x64**. La [présentation officielle de Kunos](https://assettocorsa.gg/assetto-corsa/) décrit la prise en charge des contenus créés par la communauté. La [FAQ du forum officiel](https://www.assettocorsa.net/forum/index.php?faq/general.1/category) réserve la section PC aux titulaires d’une licence associée à Steam. Les extraits accessibles du [fil sur L.A. Canyons](https://www.assettocorsa.net/forum/index.php?threads/l-a-canyons.44159/page-3) illustrent l’importance du couple circuit et variante pour `fast_lane.ai`. Les retours de joueurs sont utilisés comme cas à étudier. Aucune lecture exhaustive des espaces privés ou des commentaires n’est revendiquée.

La dernière version locale de Content Manager vue dans les journaux est **0.8.2895.40668**. La [page de l’éditeur](https://acstuff.club/app/) présente les fonctions de base gratuites dans Lite, dont les réglages AC et la gestion du patch. Une clé obtenue après contribution déverrouille les fonctions en développement et l’accès anticipé. La gestion avancée des circuits et la génération de cartes y figurent parmi les fonctions supplémentaires. LineStudio s’installe par extraction à la racine du jeu et n’appelle pas le générateur de cartes de Content Manager. Cette architecture ne constitue pas un essai sur les deux éditions.

La publication [0.8.2913.40776](https://github.com/gro-ove/actools/releases/tag/v0.8.2913.40776) porte le statut de préversion. Ses notes signalent notamment un correctif concernant l’effacement occasionnel de configurations CSP. Aucune mise à jour du lanceur n’a été effectuée. Le [journal détaillé de CM](https://acstuff.club/f/d/10-content-manager-detailed-changelog/126) et le [code de génération du plateau](https://github.com/gro-ove/actools/blob/master/AcTools/Processes/Game.Properties.cs) permettent de distinguer niveau et agressivité des IA.

### Relevé du 28 décembre à 09 h 07, heure de Paris

Le [détail par fichier](REGLAGES-AC-CSP-2.0.2.md) porte sur les cinq dossiers principaux de configuration. Le relevé compte les clés des fichiers INI, y compris les sections répétées de voitures. Il exclut les catalogues de données, les archives propriétaires, les configurations spécifiques de chaque voiture ou circuit et les réglages privés internes de CM. Le décompte des entrées mesure l’étendue de l’inventaire. La validation des valeurs porte sur les règles identifiables ci-dessous.

| Domaine | Relevé | Conséquence pour LineStudio |
| --- | --- | --- |
| Réglages d’origine | 46 fichiers système, 18 de valeurs livrées, 23 de profil. 13, 48 et 51 règles de plage, type ou énumération contrôlées respectivement. | Le fichier livré `gameplay.ini` contient `OVERLAY_LEADERBOARD.ACTIVE=3`. [CM lit cette clé comme un booléen](https://github.com/gro-ove/actools/blob/master/AcManager.Tools/Helpers/AcSettings/GameplaySettings.cs). Ce décalage n’entraîne aucune réécriture. |
| Session enregistrée | CARS 1, AI_LEVEL 100, pénalités actives, RACE_LAPS 7. À 09 h 23, le fichier régénéré contient 20 voitures et 8 tours. Le 21 décembre, il comprenait 32 adversaires. | Les paramètres conservés peuvent provenir de sessions différentes. L’application interroge la session en direct pour compter les IA utilisables. |
| Sorties de piste | `ALLOWED_TYRES_OUT=-1` apparaît aussi dans le [code de génération de course de CM](https://github.com/gro-ove/actools/blob/master/AcTools/Processes/Game.cs). | Le bilan d’un tour s’appuie sur les indicateurs du tour terminé et les coupures remontées par CSP. |
| Aides | ABS et contrôle de traction à 1, ligne idéale désactivée, freinage et boîte automatiques désactivés. Dégâts 100, carburant et pneus à 1. | La valeur 1 représente le [comportement usine pour les aides à trois états](https://github.com/gro-ove/actools/blob/master/AcTools/Processes/AssistState.cs). Les réglages de la voiture restent déterminants. |
| Affichage | Triple écran, 7 680 × 1 440 à 60 Hz, synchronisation verticale désactivée, `FPS_CAP_MS=0`. | [CM écrit une période de 1 000/FPS en ms ou 0 si le plafond est désactivé](https://github.com/gro-ove/actools/blob/master/AcManager.Tools/Helpers/AcSettings/VideoSettings.cs). Un limiteur externe reste possible. |
| Piste dynamique | Adhérence initiale 95, aléa 2, LAP_GAIN 132, transfert 0. Vent de 7 km/h dans le fichier de session. | Conserver les conditions pour comparer deux trajectoires. Les valeurs d’un fichier enregistré ne garantissent pas la météo effectivement simulée. |

Le comptage des clés répétées repère cinq répétitions dans `telemetry_presets.ini`, section `PRESET_7`, et une dans `vr_tweaks.ini`, section `SINGLE_PASS_STEREO`. Le logiciel laisse les fichiers fournis et personnels en place.

## CSP public et préversions

L’[inventaire officiel des builds](https://docs.acstuff.club/general/csp-builds/) distingue identifiant numérique, version et niveau de recommandation. Les préversions intermédiaires ne figurent pas dans la liste publique. L’[offre de l’auteur](https://www.patreon.com/join/x4fab) prévoit un accès anticipé pour les soutiens. Le [journal des ajouts](https://docs.acstuff.club/new/) permet de consulter les évolutions techniques sans télécharger de fichier réservé aux abonnés.

| Version | Constat pertinent pour LineStudio |
| --- | --- |
| [0.2.11, build 3465](https://acstuff.club/patch/) | Version publique recommandée. Comparaison avec le SDK de l’archive locale. Le dessin coloré dispose d’un repli quand `ui.pathSetColor` manque. L’accès à `isAltOnlineRace` est facultatif. En essai sans consignes, restauration par le chemin du fichier d’origine. |
| [0.3.0, build 4293](https://docs.acstuff.club/general/csp-builds/) | Signalée avec des défauts connus par l’éditeur. Le SDK documente à partir de cette version l’argument de consignes de `physics.setAISpline` et la restauration par valeur nulle. L’autorisation effective de la session reste indispensable. |
| [0.3.1, build 4302](https://acstuff.club/patch/) | Dernière version publique de la liste consultée, marquée non testée par l’éditeur. Aucun démarrage local sur cette version pendant cette mission. |
| 0.3.2-preview2, build 4305 | Version du dernier démarrage local. Les fichiers de référence du SDK sont ceux du poste. Ce constat est indépendant des notes ultérieures publiées en décembre. |
| [0.3.2, préversion 67](https://docs.acstuff.club/changelogs/csp/0-3-2-67/) | Nouveau système de replays, changements de Custom AI v2, de rendu et d’API Lua. LineStudio lit les indicateurs de session fournis par CSP et interdit les essais physiques en replay. Il n’analyse pas directement le fichier de replay. |
| [0.3.2, préversion 76](https://docs.acstuff.club/changelogs/csp/0-3-2-76/) | Correctifs LuaJIT et replays, amélioration du post-traitement en triple écran et ajout de `GeometryShot:setAutoExposure()`. La capture actuelle doit rester utilisable sur un SDK antérieur où cette méthode est absente. |
| [0.3.2, préversion 81](https://docs.acstuff.club/changelogs/csp/0-3-2-81/) | La note couvrant le 24 au 27 décembre mentionne le ralentissement des IA pour les stands avec chargement multithread, la reprise après une pause, des correctifs Lua et le retour du type `function` pour les API. Les contrôles de disponibilité et les captures méritent donc un essai séparé sur cette branche. |

La préversion 81 est la plus récente **documentée dans les notes consultées**. La disponibilité exacte d’un téléchargement privé et les éventuelles préversions ultérieures restent inconnues. L’application n’a pas été lancée sur les préversions 67, 76 ou 81. Si une IA freine mal à l’entrée des stands, distinguer la zone du modèle, la vitesse prescrite dans la ligne et le comportement de la version de CSP.

### API et réglages du poste

La référence de travail est `extension/internal/lua-sdk/ac_apps/lib.lua`. Le [dépôt du SDK](https://github.com/ac-custom-shaders-patch/acc-lua-sdk) complète les fichiers installés. L’inventaire du 28 retrouve les 96 symboles directs recherchés et les groupes contrôlés de 24 membres, 26 méthodes et 38 champs typés dans le SDK local. Le fichier de référence de l’archive 0.3.0-preview728 est identique à celui du poste. La comparaison avec 0.2.11 met aussi en évidence les signatures de `render.quad` et `physics.setAISpline`. La présence d’un symbole ne démontre ni les autorisations de l’utilisateur, ni son comportement en piste.

Le manifeste conserve `LAZY = NONE` pour le suivi des raccourcis et les échanges entre applications, y compris fenêtre fermée. Le [guide officiel des applications Lua](https://docs.acstuff.club/lua/lua-apps/) décrit le cycle de vie des fenêtres et du script. `REQUIRED_VERSION = 0` n’impose aucun minimum numérique. Aucun niveau de compatibilité sur une version ancienne ne découle de ce choix. Le [LuaJIT de CSP](https://docs.acstuff.club/lua/luajit-changes/) a ses propres particularités. Les essais sur l’interpréteur du poste couvrent les calculs et les chemins logiciels effectivement exercés.

Le poste a 45 modules de configuration livrés et 37 fichiers de préférences CSP. Le contrôle automatique sait interpréter 733 booléens et 336 plages littérales dans les commentaires des fichiers livrés. Parmi les 190 préférences reconnues, 46 entrent dans ces règles. Deux valeurs d’origine appellent une lecture contextuelle.

- `extra_fx.ini`, SSGI, INTENSITY vaut 100 pour une plage brute indiquée de 0 à 2. Le [code d’affichage de Content Manager](https://github.com/gro-ove/actools/blob/master/AcManager.Tools/Objects/PythonAppConfigValue.cs) applique un facteur 100 aux réglages en pourcentage. Il faut distinguer unité affichée et valeur enregistrée.
- `neck.ini`, PAN, TOP_SPEED vaut 20 pour une plage commentée de 100 à 800 degrés par seconde. La configuration livrée est préservée. La documentation ne suffit pas à en déduire une panne.

Après déduplication par section et clé, l’archive publique 0.2.11 contient 1 623 clés dans 43 modules. Le poste en contient 1 892 dans 45 modules. La comparaison fait apparaître 413 ajouts, 144 retraits et 57 changements de valeur brute. Les deux modules supplémentaires sont `module_lw.ini` et `rain_fx.ini`. L’écart entre deux générations n’isole pas l’effet de l’abonnement. Par rapport à 0.3.0-preview728, les mêmes fichiers présentent 50 clés ajoutées.

Les [réglages de comportement IA de CSP](https://github.com/ac-custom-shaders-patch/acc-extension-config/blob/master/config/new_behaviour.ini) et les valeurs locales du 28 montrent le calcul alternatif de grille, la gestion des tracés inversés et le cache des données auxiliaires activés. AI Flood est maintenant désactivé sur le poste. AI2, Custom AI et le rattrapage artificiel sont également désactivés. Le tour de retour et le retour en piste sont activés. Le [module Custom AI](https://cup.acstuff.club/docs/csp/other-things/custom-ai) est distinct du pont Safety Car d’AdvancedIA.

Le [journal de CM consacré à l’installation](https://acstuff.club/f/d/10-content-manager-detailed-changelog/287) signale l’importance des dates de modification pour le recalcul des lignes. Des créateurs rapportent aussi des difficultés liées au cache dans le [guide communautaire de création de trajectoires](https://www.overtake.gg/downloads/ac-fast-ai-line-guide.59546/). Pour les **nouvelles copies**, LineStudio écarte les caches auxiliaires et les candidats des lignes de course et de stands. Les originaux et les options globales de CSP restent intacts.

## Calculs et fichiers de circuit

Le relevé du **28 décembre** compte 214 variantes déclarées avec un dossier correspondant, 191 lignes de course, 190 voies des stands, 156 lignes idéales, 114 fichiers de consignes, 136 fichiers de zones DRS et 214 fichiers de surfaces. Les 633 entrées de début de zone se répartissent entre 344 HINT, 101 BRAKEHINT, 128 DANGER et 60 MAXSPEED. Les dossiers contiennent aussi 50 caches de course, 49 de stands et trois candidats. Le 27, le journal de 21 h indiquait 213 variantes. La fiche de `fay_de_bretagne` est apparue à 22 h 39. Les deux inventaires en jeu de la 2.0.2 du lendemain donnent bien 214 variantes, comme le relevé sur disque.

Les séries chiffrées ci-dessous utilisent la bibliothèque du **21 décembre**. Elle contenait 219 variantes. Le contrôle des diagnostics D01 à D20 n’a produit aucune interruption. Les diagnostics qui nécessitent un modèle ou un tracé manuel ont eu des essais complémentaires hors jeu. D21 a été ajouté après cette campagne.

| Série du 21 décembre | Résultat |
| --- | --- |
| Lecture de fichiers, sauvegardes comprises | 733 fichiers `.ai`, dont 715 relus et réécrits à l’identique en mémoire, 9 anciennes lignes idéales récupérables comme brouillons et 9 refus documentés. Les 259 INI de consignes et de zones DRS sont ressortis sans différence. |
| Géométrie | 384 trajectoires, dont 192 lignes de course et 192 lignes de stands. Sur 1 493 290 segments, l’erreur maximale au milieu d’un segment est de 3,638 × 10⁻¹² m. Les 4 608 projections, avec et sans altitude, concordent avec la recherche indépendante à moins de 10⁻¹² m sur les cas mesurés. |
| Vitesse, accélération et temps | 4 479 870 comparaisons d’accélération, 6 912 contrôles de vitesse et de plafond en virage. Écart maximal du plafond de 2,066 × 10⁻¹⁰ m/s. Le cumul de 1 152 profils de temps ne montre aucun écart. |
| Temps partiel | 1 471 481 contrôles de distance intermédiaire sous accélération, erreur maximale de 1,287 × 10⁻⁸ m. Les 21 809 cas au plancher de vitesse donnent un écart de temps inférieur à 10⁻¹² s. |
| Comparaison de virages | 4 990 comparaisons d’un virage avec lui-même, gain affiché nul dans chaque cas. |
| Grilles spatiales | 31 fichiers à examiner, correspondant à 10 grilles distinctes. Les reconstructions ont été exercées en mémoire. [Détail des circuits et précautions](GRILLES-2.0.2.md). |

Les nombres ci-dessus mesurent la cohérence entre méthodes de calcul. Ils ne mesurent ni le niveau d’adhérence d’un véhicule, ni le temps gagné au volant. Les longueurs affichées utilisent les segments 3D de la ligne. Le [calcul de statistiques de Content Manager](https://github.com/gro-ove/actools/blob/master/AcTools/AiFile/AiSpline.Stats.cs) interpole la trajectoire et traite à part certaines grandes discontinuités. La [longueur déclarée dans la fiche du circuit](https://github.com/gro-ove/actools/blob/master/AcManager.Tools/Objects/TrackObjectBase.cs) peut encore différer. Le [lecteur de spline de CM](https://github.com/gro-ove/actools/blob/master/AcTools/AiFile/AiSpline.cs) sert de référence complémentaire pour la structure du format.

### Corrections apportées aux calculs

- La courbure absolue est intégrée sur une fenêtre de distance de part et d’autre du point. La propagation des limites de vitesse tient compte des longueurs de segments. Le temps partiel tient compte de l’accélération sur le segment, y compris au dernier intervalle avant la ligne de départ.
- La projection exploite l’altitude lorsqu’elle est disponible pour départager les routes superposées. Le signe et la distance latérale sont mesurés dans le plan horizontal.
- Dix parcours point à point du corpus restent ouverts. Le retour fictif supprimé à Trento représentait environ 5 363 m. Les sélections, le freinage, les extrémités, le lissage et les zones DRS respectent le sens du parcours.
- La télémétrie écarte les sauts de temps, les téléportations et les tours invalides. La voiture du joueur et la Safety Car identifiée sont exclues des essais IA. Les places gagnées au classement restent distinctes des dépassements réellement observés.
- D13 utilise la limite en km/h fournie par la session. Si elle est inconnue, la valeur de secours de 80 km/h est signalée. La marge de 1 km/h est une précaution choisie par LineStudio. Une zone manuelle est prioritaire. À défaut, le logiciel examine les surfaces `IS_PITLANE` du modèle complet, puis utilise une estimation géométrique si nécessaire. Plusieurs zones physiques restent distinctes. Une ambiguïté empêche l’application automatique d’un intervalle unique.

| Voie des stands étudiée | Distance le long de la voie calculée sur la surface physique |
| --- | --- |
| Laguna Seca | 417,79 à 777,21 m |
| Brands Hatch GP | 380,15 à 712,14 m |
| Silverstone GP | 242,84 à 964,56 m |
| Nordschleife / AE NordTouristBTGB | 8 intervalles distincts, dont plusieurs très courts. Contrôle visuel recommandé. |

Les valeurs décrivent les modèles locaux du 21 décembre. Le déclenchement exact du limiteur dépend du moteur et de la session.

## Carte 2D et coût d’affichage

Les journaux de la version 2.0.0 faisaient apparaître des échecs de lecture des bords et des coordonnées de capture rejetées sur AE NordTouristBTGB. Le premier problème a été reproduit en lecture seule. La transformation des directions de la caméra a été corrigée sur des matrices de contrôle. La photographie finale sous CSP devra être confirmée à l’écran.

- Sur ce tracé, un triangle très étiré provoquait une forte surévaluation du nombre de cases occupées. L’index utilise les bandes traversées et plusieurs tailles de cellules. L’ensemble passe de **34 917 142 à 1 989 921 références** pour **1 092 009 triangles**. Les 43 434 mesures de bords gauche et droit comparées à la méthode ponctuelle concordent.
- La comparaison sur **1 222 245 triangles dessinés** ne montre aucune différence sur les coordonnées, les couleurs ni le halo du fond. La dernière construction mesurée sur ce cas a pris environ 0,99 s contre 2,31 s dans la même exécution pour l’étape précédente. Ce temps exclut la lecture des modèles et le rendu GPU.
- Les sept cadrages du banc de mesure retrouvent les triangles attendus dans l’ordre de dessin. Au plus large, la sélection de 1 200 463 triangles a demandé 87 ms cumulées et 55 reprises du calcul. Les reprises permettent de répartir la charge.
- À Donington, l’étape de préparation du fond mesurée en mode interprété est passée de 8,91 à 1,52 s sur deux mesures isolées. Les 137 700 triangles dessinés sont conservés. Une table bornée réutilise les sommets partagés des vibreurs et le calcul des projections évite de relire les mêmes coordonnées.
- La vue photographique commence par les tuiles visibles, puis poursuit les autres captures. Une suite de tuiles manquantes ne coupe plus la première exploration. Une reprise vise les captures absentes. Une photo réellement indisponible peut donc encore laisser un trou.
- Sur 219 variantes, 212 index de surfaces ont pu être préparés, dont 42 partiels. Sept variantes ont atteint le garde-fou contre les superpositions démesurées. Seules 158 variantes disposaient de mesures assez fiables pour proposer les corrections automatiques de bords. Sur AE NordTouristBTGB, l’écart médian observé de 4,6 m appelle une vérification manuelle malgré l’index disponible.

## Ce que les retours de terrain permettent de conclure

Les [annonces de Kunos pour Assetto Corsa sur Steam](https://store.steampowered.com/oldnews/?appgroupname=Assetto+Corsa&appids=244210&enddate=1514793600&feed=steam_community_announcements&headlines=0) documentent notamment l’ajout de l’agressivité et des changements de comportement de l’IA en virage. Un même fichier de trajectoire peut produire des résultats différents selon la voiture et les paramètres. Voici comment interpréter quatre retours publics pertinents.

| Sujet | Observation publiée | Décision pratique |
| --- | --- | --- |
| Ligne candidate absente | Des utilisateurs du [forum AI Line Helper](https://www.overtake.gg/threads/ai-line-helper.137572/page-19) et de la [discussion sur les fichiers candidats](https://www.overtake.gg/threads/ac-not-generating-fastlane-candidate-file.269095/) signalent des enregistrements incomplets ou absents selon le contexte. | Conserver la ligne existante. Vérifier la variante, la présence du nouveau fichier et sa lisibilité avant de l’utiliser. Aucune obligation universelle de faire dix tours n’a été établie. |
| Cache et comportement IA | Le [guide de création de trajectoires](https://www.overtake.gg/downloads/ac-fast-ai-line-guide.59546/) rapporte des difficultés d’enregistrement. L’auteur des [lignes du Norisring](https://www.overtake.gg/downloads/norisring-ai-sidelines-ai-hints.69276/) publie au contraire des conditions d’utilisation avec le module de comportement actif. | Distinguer enregistrement et utilisation. Éviter les changements globaux de CSP pour un seul circuit. Garder les mêmes réglages et la même catégorie de voitures lors d’une comparaison. |
| Consignes de freinage et de dépassement | Un [éditeur communautaire de consignes](https://www.overtake.gg/downloads/assetto-ai-hints-ingame-editor.80290/) relève les problèmes de superposition, de séquence et d’extrémités de zones. | Examiner les intervalles par type et leur ordre, notamment au franchissement de la ligne. Distinguer un tracé ouvert d’une boucle. Conserver les commentaires utiles lors d’une retouche. |
| Lecture des replays | Le projet [Virtual Steward](https://www.patreon.com/VirtualSteward/posts/new-csp-replay-179133415) décrit des incompatibilités liées au nouveau format. CSP en publie la [description officielle](https://docs.acstuff.club/general/replays/). | Confirmer l’indicateur de replay sur la version réellement utilisée. Les commandes de remplacement de trajectoire et d’enregistrement de tour doivent rester indisponibles en replay. |

Le [forum de création de circuits de Kunos](https://www.assettocorsa.net/forum/index.php?forums/tracks-modding.23/) reste une source de cas pratiques. Les témoignages disponibles ne constituent pas une spécification complète du moteur. Seules les configurations effectivement documentées ou relevées ont servi aux constats ci-dessus.

## Livraison locale

| Élément | Contenu |
| --- | --- |
| [Application anglaise 2.0.2](../.local-backups/review-203/previous/dist/WHK_AILineStudio-2.0.2.zip) | 933 907 octets, 199 fichiers Lua, 5 polices, 3 licences, une icône et le manifeste. [Empreinte SHA-256](../.local-backups/review-203/previous/dist/WHK_AILineStudio-2.0.2.zip.sha256). |
| [Pack français 2.0.2](../.local-backups/review-203/previous/languages/WHK_AILineStudio-fr-2.0.2.json) | 108 206 octets, 1 494 textes. [Empreinte SHA-256](../.local-backups/review-203/previous/languages/WHK_AILineStudio-fr-2.0.2.json.sha256). |

La construction compare chaque fichier Lua livré avec sa source après compilation, données de lignes incluses. Les commentaires de développement supprimés ne décalent pas les diagnostics. Le profil de Vincent est resté en français. Ses 1 494 traductions correspondent déjà à la livraison, malgré l’ancien numéro indiqué par le fichier local. Les traces de développement, sauvegardes, fichiers de test et contenus des circuits restent hors du ZIP.

Aucun dépôt distant ni abonnement n’a été créé. La distribution privée, la publication des packs de langue et la revue des droits avant commercialisation sont détaillées dans le [guide de distribution](V2-DISTRIBUTION.md).
