-- F09 Raccorder les stands (anglais, référence).
return {
  ['fix.F09.desc'] = 'Brings the end of the pit lane onto the racing line and spreads the shift smoothly over the metres of pit lane nearest that end, without a kink. The racing line, the rest of the pit lane, the number of points and the speeds stay as they are.',
  ['fix.F09.noPit'] = 'No pit lane line to fix.',
  ['fix.F09.noFast'] = 'No racing line to join the pit lane to.',
  ['fix.F09.badProblem'] = 'This problem does not say which end of the pit lane to join: run the diagnosis again.',
  ['fix.F09.tooShort'] = 'The pit lane is too short ({len:m}, at least {min:m} needed) to join one end without moving the other.',
  ['fix.F09.kink'] = 'The end of the pit lane is {gap:m} from the racing line: too far to join it smoothly over {len:m}. Redraw the end of the lane in the pit editor.',
}
