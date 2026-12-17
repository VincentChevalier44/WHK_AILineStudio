-- F01 Fermer la ligne (anglais, référence).
return {
  ['fix.F01.desc'] = 'Replaces the last metres of the line with a smooth curve that joins the first point, with points spaced like the rest of the line. The start of the line and everything before the join stay unchanged.',
  ['fix.F01.notOpen'] = 'The line is already closed: nothing to join.',
  ['fix.F01.tooFar'] = 'The gap at the finish ({gap:m}) is too large to join safely (limit {max:m}): record the line again in game.',
}
