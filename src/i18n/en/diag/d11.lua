-- D11 Boxes < places de grille (anglais, référence).
return {
  ['diag.D11.autoFix'] = 'Prepare pit boxes on a copy',
  ['diag.D11.title'] = 'Fewer pit boxes than grid slots',
  ['diag.D11.detail'] = 'The track model has {boxes:int} pit boxes for {starts:int} grid slots.',
  ['diag.D11.detail.declared'] = 'ui_track.json declares {boxes:int} pit boxes for {starts:int} grid slots in the track model.',
  ['diag.D11.noFix'] = 'Pit boxes are objects of the circuit’s 3D model (AC_PIT_0, AC_PIT_1…): the app never changes the original model. In step 04, the “New circuit” mode can add the missing pit boxes in the copy, continuing the row, only where room is measured on the physics model (pit floor, no wall within 2.5 m). The game never places more cars than there are pit boxes.',
  ['diag.D11.skip.unknown'] = 'Number of grid slots unknown (read in game from the track model).',
  ['diag.D11.skip.noBoxes'] = 'Number of pit boxes unknown (neither the track model nor ui_track.json gives it).',
}
