# CLAUDE.md — WHK AI LineStudio

App Lua (Custom Shaders Patch) pour Assetto Corsa : éditeur de la ligne IA (fast_lane.ai, pit_lane.ai, ai_hints.ini). Publiée par WHK Racing.

## Avant toute chose
1. Lire `docs/WHK_AILineStudio_PDR_v1.0.md` en entier. C'est la seule source de vérité. Une fonction absente du PDR n'existe pas.
2. Travailler **jalon par jalon** (PDR §20), dans l'ordre. Ne jamais commencer un jalon dont les vérifications V-xx associées ne sont pas faites (PDR §21).
3. La maquette visuelle (canevas Claude Design « WHK AI LineStudio — maquette In-Game Studio ») définit l'apparence ; le PDR §15 en donne les jetons.

## Règles non négociables
- **Ne jamais perdre une ligne IA d'origine.** PDR §6 (R1–R8) passe avant toute autre exigence. Aucun writer n'est livré sans test aller-retour octet pour octet.
- **Aucune écriture hors du dossier du tracé courant** et du dossier de réglages de l'app. Toujours via `paths.assertInside`. Exceptions, décidées par l'utilisateur (PDR §14.1 et §14.2, v1.2) : l'enregistrement « Nouveau tracé », qui crée un tracé frère dans le même circuit, et l'enregistrement « Nouveau circuit », qui crée une copie complète du circuit dans un nouveau dossier de `content/tracks` ; ni l'un ni l'autre n'écrase un fichier qu'il n'a pas créé.
- **Jamais d'écriture dans une vraie installation d'Assetto Corsa pendant le développement** : tests sur des copies dans `tests/fixtures/`.
- Pas de code à trous, pas de `TODO` livré, pas de valeur inventée : si une donnée de format n'est pas confirmée (V-xx), le dire et s'arrêter sur ce point.
- Pas de gadget : pas d'aide au pilotage, pas de stratégie de course, pas de publicité tierce (PDR §1.3) ; la section WHK Racing (PDR §15.7) est autorisée.
- Le PDR est en v1.2 (décisions J0 §22, essais en jeu §23) : le nom du fichier reste `WHK_AILineStudio_PDR_v1.0.md`.
- Le noyau (`src/core/`) est pur et testable hors jeu ; les appels CSP passent par `src/core/platform.lua`.

## Style de code
- Lua compatible LuaJIT, modules `local M = {} … return M`, pas de globales.
- Annotations de type LuaLS (`---@param`, `---@return`, `---@class`) sur toute fonction publique.
- Commentaires en français, concis, sur la logique non évidente (formats binaires, algorithmes de correction, règles de sauvegarde).
- Constantes de seuils regroupées en tête de chaque module de diagnostic, nommées, avec l'unité.
- Toutes les dimensions UI passent par `scale.px(v)` ; aucune taille en dur dans les écrans.
- Toutes les chaînes UI passent par `i18n.t(key)` ; aucun texte en dur.

## Définition de « terminé » (chaque jalon)
- [ ] `luacheck .` : zéro avertissement
- [ ] `stylua --check .` : propre
- [ ] tests hors jeu verts (`luajit tests/run.lua`)
- [ ] relecture adversariale écrite dans `docs/revues/J<n>.md` : pertes de données possibles, écritures hors dossier, entrées malformées, performances
- [ ] pentest du jalon (chemins, fichiers malformés, tailles extrêmes) et correctifs appliqués
- [ ] budgets de performance du PDR §3 mesurés et notés

## Arborescence
Voir PDR §4. Documents dans `docs/` : PDR, `verifications.md` (J0), `revues/`.

## En cas de doute
Préférer la solution la plus sûre pour les fichiers de l'utilisateur, la documenter, et le signaler dans le compte rendu du jalon.
