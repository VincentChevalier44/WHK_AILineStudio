-- D17 Wrong edges over the whole lap: English texts (reference).
return {
  ['diag.D17.title'] = 'Wrong track edges over the whole lap',
  ['diag.D17.detail'] = 'The file tells the AI the track is {fileWidth:m} wide (median), while the real track, measured on the circuit’s physics model, is {realWidth:m}; median gap to the real edges: {gap:m}. With edges that are too narrow, the AI barely moves off its line and does not let others pass.',
  ['diag.D17.skip.loading'] = 'Real track edges are being measured.',
  ['diag.D17.skip.unavailable'] = 'Real track edges are not available for this layout.',
}
