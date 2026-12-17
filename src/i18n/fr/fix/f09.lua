-- F09 Raccorder les stands (français).
return {
  ['fix.F09.desc'] = 'Amène l’extrémité de la voie des stands sur la ligne de course et répartit le décalage en douceur sur les mètres de voie les plus proches de cette extrémité, sans cassure. La ligne de course, le reste de la voie des stands, le nombre de points et les vitesses restent inchangés.',
  ['fix.F09.noPit'] = 'Aucune ligne des stands à corriger.',
  ['fix.F09.noFast'] = 'Aucune ligne de course à laquelle raccorder la voie des stands.',
  ['fix.F09.badProblem'] = 'Ce problème ne précise pas quelle extrémité de la voie des stands raccorder : relancez le diagnostic.',
  ['fix.F09.tooShort'] = 'La voie des stands est trop courte ({len:m}, il faut au moins {min:m}) pour raccorder une extrémité sans déplacer l’autre.',
  ['fix.F09.kink'] = 'L’extrémité de la voie des stands est à {gap:m} de la ligne de course : trop loin pour la raccorder en douceur sur {len:m}. Retracez la fin de la voie dans l’éditeur des stands.',
}
