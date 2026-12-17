-- F08 Respecter la ligne blanche (français).
return {
  ['fix.F08.desc'] = 'Ramène la ligne des stands du côté des stands de la ligne blanche, à distance sûre, jusqu’à la fin de la ligne blanche, puis la raccorde à la ligne d’origine par une longue transition douce. Seuls les points autour de la ligne blanche bougent ; les extrémités de la voie des stands, les vitesses et toutes les autres données restent inchangées.',
  ['fix.F08.noPit'] = 'Aucune ligne des stands à corriger.',
  ['fix.F08.noWhiteLines'] = 'Lignes blanches inconnues : placez-les dans l’éditeur des stands.',
  ['fix.F08.badProblem'] = 'Ce problème ne précise pas quelle ligne blanche est franchie : relancez le diagnostic.',
  ['fix.F08.notCrossed'] = 'La ligne des stands ne franchit plus cette ligne blanche : rien à corriger.',
  ['fix.F08.across'] = 'La ligne blanche coupe la voie des stands à {angle:deg} (plus de {max:deg}) : elle ne longe pas la voie. Vérifiez son tracé.',
  ['fix.F08.noRoom'] = 'Pas assez de voie des stands au-delà de la ligne blanche pour une transition douce : il faut {need:m}, il reste {have:m}.',
  ['fix.F08.wouldMoveEnd'] = 'La correction déplacerait une extrémité de la ligne des stands : déplacez la ligne blanche ou retracez la voie dans l’éditeur des stands.',
  ['fix.F08.tooFar'] = 'La correction déplacerait la ligne de {d:m} (plus de {max:m}) : la ligne blanche est sans doute mal placée.',
  ['fix.F08.unresolved'] = 'La correction n’a pas pu tenir la ligne à l’écart des lignes blanches : rien n’a été modifié. Retracez la voie dans l’éditeur des stands.',
}
