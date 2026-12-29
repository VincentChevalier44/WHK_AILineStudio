-- D11 Boxes < places de grille (français).
return {
  ['diag.D11.autoFix'] = 'Préparer les boxes sur une copie',
  ['diag.D11.title'] = 'Moins de boxes que de places de grille',
  ['diag.D11.detail'] = 'Le modèle du circuit compte {boxes:int} boxes pour {starts:int} places de grille.',
  ['diag.D11.detail.declared'] = 'ui_track.json déclare {boxes:int} boxes pour {starts:int} places de grille dans le modèle du circuit.',
  ['diag.D11.noFix'] = 'Les boxes sont des objets du modèle 3D du circuit (AC_PIT_0, AC_PIT_1…) : l’app ne modifie jamais le modèle d’origine. À l’étape 04, le mode « Nouveau circuit » peut ajouter les boxes qui manquent dans la copie, dans le prolongement de la rangée, seulement là où la place est mesurée sur le modèle physique (sol des stands, aucun mur à moins de 2,5 m). Le jeu ne place pas plus de voitures qu’il n’y a de boxes.',
  ['diag.D11.skip.unknown'] = 'Nombre de places de grille inconnu (lu en jeu dans le modèle du circuit).',
  ['diag.D11.skip.noBoxes'] = 'Nombre de boxes inconnu (ni le modèle du circuit ni ui_track.json ne le donnent).',
}
