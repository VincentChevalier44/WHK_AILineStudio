-- F08 Respecter la ligne blanche (anglais, référence).
return {
  ['fix.F08.desc'] = 'Moves the pit lane line back to the pit side of the white line, at a safe distance from it, until the end of the white line, then rejoins the original line over a long, smooth transition. Only the points around the white line move; the ends of the pit lane, the speeds and all other data stay as they are.',
  ['fix.F08.noPit'] = 'No pit lane line to fix.',
  ['fix.F08.noWhiteLines'] = 'White lines unknown: place them in the pit editor.',
  ['fix.F08.badProblem'] = 'This problem does not say which white line is crossed: run the diagnosis again.',
  ['fix.F08.notCrossed'] = 'The pit lane line no longer crosses this white line: nothing to fix.',
  ['fix.F08.across'] = 'The white line meets the pit lane at {angle:deg} (more than {max:deg}): it does not run along the lane. Check where it is placed.',
  ['fix.F08.noRoom'] = 'Not enough pit lane beyond the white line for a smooth transition: {need:m} needed, {have:m} available.',
  ['fix.F08.wouldMoveEnd'] = 'The fix would move an end of the pit lane line: move the white line or redraw the lane in the pit editor.',
  ['fix.F08.tooFar'] = 'The fix would move the line by {d:m} (more than {max:m}): the white line is probably misplaced.',
  ['fix.F08.unresolved'] = 'The fix could not keep the line clear of the white lines: nothing was changed. Redraw the lane in the pit editor.',
}
