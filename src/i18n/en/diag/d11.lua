-- D11 Boxes < places de grille (anglais, référence).
return {
  ['diag.D11.title'] = 'Fewer pit boxes than grid slots',
  ['diag.D11.detail'] = 'The track model has {boxes:int} pit boxes for {starts:int} grid slots.',
  ['diag.D11.detail.declared'] = 'ui_track.json declares {boxes:int} pit boxes for {starts:int} grid slots in the track model.',
  ['diag.D11.noFix'] = 'The app cannot add pit boxes: they are objects of the track’s 3D model (AC_PIT_0, AC_PIT_1…), not AI line data, and the app never writes to the model. The game places no more cars than there are pit boxes: for a bigger grid, the track must be changed in a track editor.',
  ['diag.D11.skip.unknown'] = 'Number of grid slots unknown (read in game from the track model).',
  ['diag.D11.skip.noBoxes'] = 'Number of pit boxes unknown (neither the track model nor ui_track.json gives it).',
}
