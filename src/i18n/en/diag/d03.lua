-- D03 Espacement (anglais, référence).
return {
  ['diag.D03.title'] = 'Point spacing out of range ({n:int} gaps)',
  ['diag.D03.detail'] = 'Here {n:int} gaps between points are outside {lo:m}–{hi:m} (from {min:m} to {max:m}, over {len:m}). Points too far apart lose the shape of the corner; points too close make the AI steering jerky. Resampling spreads the points evenly in this passage.',
  ['diag.D03.global.detail'] = 'The spacing between points is outside {lo:m}–{hi:m} over most of the lap ({n:int} gaps, from {min:m} to {max:m}, over {len:m}). Resampling gives the whole line an even spacing; as it changes the whole lap, check the result on track.',
}
