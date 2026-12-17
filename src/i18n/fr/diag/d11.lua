-- D11 Boxes < places de grille (français).
return {
  ['diag.D11.title'] = 'Moins de boxes que de places de grille',
  ['diag.D11.detail'] = 'Le modèle du circuit compte {boxes:int} boxes pour {starts:int} places de grille.',
  ['diag.D11.detail.declared'] = 'ui_track.json déclare {boxes:int} boxes pour {starts:int} places de grille dans le modèle du circuit.',
  ['diag.D11.noFix'] = 'L’app ne peut pas ajouter de boxes : ce sont des objets du modèle 3D du circuit (AC_PIT_0, AC_PIT_1…), pas des données de la ligne IA, et l’app n’écrit jamais dans le modèle. Le jeu ne place pas plus de voitures qu’il n’y a de boxes : pour une grille plus grande, le circuit doit être modifié dans un éditeur de circuit.',
  ['diag.D11.skip.unknown'] = 'Nombre de places de grille inconnu (lu en jeu dans le modèle du circuit).',
  ['diag.D11.skip.noBoxes'] = 'Nombre de boxes inconnu (ni le modèle du circuit ni ui_track.json ne le donnent).',
}
