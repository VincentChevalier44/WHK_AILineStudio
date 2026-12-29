# LineStudio 2.0.3 · Installation et premier essai

> Archive de la version interne 2.0.3. Consulter le [guide de la Bêta 1.0.0](BETA-1.0.0.md) pour les fichiers et les instructions de diffusion en cours.

La version de développement est déjà dans `apps/lua/WHK_AILineStudio`. La fenêtre **À propos** doit indiquer **2.0.3** après le lancement d’une nouvelle session. [Consulter le bilan technique et les limites de validation](REVUE-2.0.3.md).

## Démarrage

Dans Content Manager, lancez une session solo sur le tracé voulu. Ouvrez WHK AI LineStudio depuis la barre d’applications. Chargez le tracé actif et laissez le diagnostic se terminer.

Les corrections automatiques modifient le projet en mémoire. Annuler restaure le lot. Pour garder les fichiers d’origine, choisissez un nom de copie inédit. Le mode guidé propose un nouveau tracé quand le circuit possède des variantes. Sinon, il propose de copier le circuit entier. Vérifiez la destination et la place disponible avant d’enregistrer. Les options avancées donnent aussi accès aux écritures sur le tracé actuel.

Dans l’éditeur, choisissez le dessin par points. Cliquez sur la ligne de départ du segment, placez les points intermédiaires, puis terminez sur la ligne existante. Glissez une poignée pour l’ajuster. La molette zoome, Maj et la molette font tourner la vue. La 3D représente les hauteurs de la trajectoire et les largeurs de piste disponibles. En cas de superposition de deux routes, vérifiez l’altitude depuis un autre angle. La photographie et les surfaces physiques sont présentées en 2D.

Les tuiles proches du centre visible sont prioritaires. Le chargement continue hors du champ visible dans les limites du fond de carte. Un échec de capture peut laisser une tuile absente. La commande de reprise relance les tuiles manquantes de la vue générale et du détail, en conservant les zones déjà dessinées. La durée dépend du circuit, de CSP et du matériel.

### Trois repères dans l’éditeur

- **Vue réelle** utilise les tuiles photographiques du circuit actif. Pour tourner le relief 3D, maintenez le bouton du milieu et déplacez la souris. Revenez en 2D pour contrôler les marquages sur la photographie.
- **Stands → Limiteur** affiche les tronçons détectés sur le modèle. Plusieurs tronçons peuvent correspondre à des intersections, à des stands éloignés ou à des discontinuités de surface. Pour définir la zone manuellement, cliquez sur le début, puis sur la fin. Faites glisser les points ambre pour affiner. Échap annule le geste. Le réglage automatique reste disponible.
- **Diagnostic** signale en D14 certaines grilles de voisinage qui ne correspondent plus à la trajectoire. F14 prépare la reconstruction de la grille de la ligne concernée. La trajectoire elle-même reste en place. Pour la ligne idéale, le remplacement par la ligne de course demande de cocher explicitement `ideal_line.ai` dans les options avancées d’une copie. D21 concerne les bords élargis au-delà de l’origine et de la chaussée mesurée. F21 réduit les excès confirmés. En cas de modèle incomplet ou ambigu, examinez les bords manuellement.

Les parcours ouverts restent éditables du départ à l’arrivée. L’enregistrement d’un tour et l’essai sur trois tours demandent une boucle, des IA éligibles et les autorisations de la session.

## Safety Car et AdvancedIA

1. Dans Content Manager, ajoutez au plateau de course solo une IA réservée à la Safety Car. Pour le premier essai, choisissez un modèle distinct de celui des concurrents. Si le modèle est partagé, utilisez une livrée de Safety Car reconnue par AdvancedIA.
2. Dans AdvancedIA, sélectionnez ce même modèle comme voiture de sécurité. Dans Règles de course actives, choisissez la neutralisation par voiture de sécurité pour un déploiement direct en cas d’incident majeur.
3. Démarrez la course sans pause. Dans LineStudio, ouvrez exactement la même variante du circuit, puis Éditeur → Grille → Capacité des stands → Safety Car.
4. Contrôlez le modèle, le numéro de voiture et la phase. Une proposition de réservation nécessite une seule position de box à 1,5 m ou moins dans le plan horizontal et à 1 m ou moins en hauteur du stand donné par CSP. Confirmez le box proposé ou cliquez sur un autre box et réservez-le. Vous pouvez aussi ajouter, déplacer et orienter un emplacement.
5. Pour conserver ce changement, enregistrez une nouvelle copie. La réservation est une indication dans le projet et la copie. Le choix de la voiture et son déploiement restent gérés par AdvancedIA. Une nouvelle grille peut changer son affectation effective.

Le consommateur utilise ACAdvancedIA.Bridge.Hello et ACAdvancedIA.Bridge.Data.v2. Il ne donne aucun ordre à AdvancedIA. Le numéro de voiture en session ne sert jamais de numéro AC_PIT. Les essais de trajectoire excluent la Safety Car identifiée par le pont. En l’absence du pont, utilisez un plateau sans Safety Car pour les essais de trajectoire.

Lors d’un essai de trajectoire, Studio annonce la réservation des lignes puis attend deux secondes hors pause. Une nouvelle lecture du pont vérifie le numéro de la Safety Car juste avant le chargement. Si le plateau ou la réservation a changé, attendez que la session se stabilise et relancez l’essai. Un refus de réservation ou une erreur de chargement est signalé dans l’application.

### Connexion de la suite

La copie locale d’AdvancedIA reconnaît directement le dossier `WHK_AILineStudio` dans la liste des lecteurs du pont. Aucune modification du code d’AdvancedIA n’est nécessaire sur ce poste. Gardez le nom du dossier intact.

La présence d’AdvancedIA sur le canal `VC_SUITE_SYNC_V1` confirme que l’application a répondu. Pour vérifier le pont Safety Car, contrôlez également le modèle, le numéro et la phase affichés pour le tracé en cours. Les informations de présence et les informations de course suivent deux circuits distincts. La communication destinée aux autres applications de la suite et les marqueurs SpotterEngineer peuvent rester disponibles indépendamment de la voiture de sécurité.

### Repères

Un fichier de repères illisible bloque les modifications. Après avoir corrigé le fichier, cliquez sur **Réessayer**. Si un autre programme a changé la liste pendant l’édition, vérifiez la liste actualisée avant de recommencer. Un message distingue un échec d’enregistrement d’un enregistrement réussi avec échec de transmission.

## Publication séparée

La commande python tools/package.py utilise Python et LuaJIT sur le poste de développement. Elle ne contacte aucun service et ne publie rien.

- Le [ZIP anglais](../.local-backups/beta-100/previous/dist/WHK_AILineStudio-2.0.3.zip) de 935 874 octets contient le logiciel, le manifeste, son icône, cinq fichiers de police et leurs licences. Extrayez-le à la racine d’Assetto Corsa, jeu fermé. L’empreinte accompagne le ZIP.
- Le dossier languages contient le [pack français](../.local-backups/beta-100/previous/languages/WHK_AILineStudio-fr-2.0.3.json) de 1 498 textes et [son empreinte](../.local-backups/beta-100/previous/languages/WHK_AILineStudio-fr-2.0.3.json.sha256). Le pack se publie indépendamment du ZIP. En local, placez ces deux fichiers dans apps/lua/WHK_AILineStudio/languages et relancez le jeu. Choisissez Settings → Languages → Français → Install → Set as default. Pour actualiser une installation existante, ouvrez Réglages → Langues → Français → Mettre à jour. Conservez une copie des textes personnalisés avant de remplacer le pack. Au démarrage, les clés manquantes d’un pack personnalisé peuvent être complétées en mémoire. Les textes existants restent intacts sur le disque. La préférence française de la version 1.x déclenche l’import local si le pack est présent.
- Réservez l’accès à l’application aux abonnés via le canal choisi. Ne placez aucun jeton GitHub privé dans le paquet. Les sources, le catalogue et les livrables peuvent être hébergés séparément. La version actuelle ne gère ni connexion Patreon ni contrôle d’abonnement.
- Pour ouvrir les téléchargements de langues, créez un dépôt de traductions lisible sans authentification. Créez une publication GitHub stable avec le tag fr-2.0.3 et joignez WHK_AILineStudio-fr-2.0.3.json et WHK_AILineStudio-fr-2.0.3.json.sha256. Construisez le ZIP avec python tools/package.py --languages-repo PROPRIETAIRE/DEPOT. Les installations de cette version pourront chercher les packs sur demande. Le catalogue prend en compte les 100 publications les plus récentes. Le paquet local actuel utilise uniquement les fichiers déposés dans languages pour les traductions. Une empreinte publiée avec un fichier permet de vérifier son intégrité. La protection du compte de publication reste indispensable.
- Pour publier uniquement une correction de traduction, utilisez --fr-version 2.0.4, puis publiez seulement les deux fichiers de langue avec le tag correspondant. Les clés et paramètres doivent correspondre à la version anglaise prise comme référence. Une clé manquante retombe sur l’anglais.

## Compatibilité à confirmer avant commercialisation

La machine de développement indique Assetto Corsa 1.16.4 x64 et CSP 0.3.2-preview2, build 4305. La [liste publique CSP](https://acstuff.club/patch/) distingue 0.2.11 recommandée et 0.3.1 indiquée comme non testée. Les API disponibles et les autorisations de la session conditionnent les fonctions en piste. Le SDK local indique que le fichier de consignes passé à physics.setAISpline nécessite CSP 0.3.0 ou ultérieur. Référence complémentaire disponible dans le [SDK Lua CSP](https://github.com/ac-custom-shaders-patch/acc-lua-sdk).

[Content Manager](https://acstuff.club/app/) distingue Lite et Full. L’extraction du ZIP à la racine ne dépend pas de son installateur. Le fonctionnement dans le jeu exige CSP. Les versions publiques et les préversions payantes nécessitent des essais séparés avant toute promesse de compatibilité. Les retours publics sur [AI Line Helper](https://www.overtake.gg/threads/ai-line-helper.137572/page-19) et [l’édition des consignes IA](https://www.overtake.gg/threads/assetto-ai-hints-ingame-editor.290330/) apportent des cas d’usage, sans constituer un inventaire exhaustif.

Le [contrat utilisateur d’Assetto Corsa](https://store.steampowered.com/eula/244210_eula_0?eulaLang=english) encadre l’usage commercial du jeu. Avant la vente, clarifiez avec les titulaires de droits les usages envisagés, notamment toute reprise d’éléments du jeu, de circuits tiers, de marques ou d’illustrations. Les circuits et leurs copies restent sur le poste de l’utilisateur. Cette prévisualisation ne vaut pas autorisation de commercialisation.
