-- F15 Recompute the edges: English texts (reference).
return {
  ['fix.F15.desc'] = 'Replaces the edges of this stretch with the real track edges, measured on the track’s physics model (read-only). Only the left and right edge distances of the stretch change; every other point of the file stays identical. The AI then sees the real width of the track: check it with the track test.',
  ['fix.F15.loading'] = 'The real track edges are still being measured on the physics model: try again in a moment.',
  ['fix.F15.unavailable'] = 'The real track edges are not available for this track.',
  ['fix.F15.poorMatch'] = 'The edges measured on the physics model differ from the file’s edges by {median:m} on the healthy part of the lap: they are not reliable enough to replace anything.',
  ['fix.F15.noFast'] = 'The racing line is missing.',
  ['fix.F15.endsDisagree'] = 'At the ends of the stretch, the measured edges differ from the file’s edges by {before:m} before and {after:m} after (limit {max:m}): the correction would not join up with the rest of the line.',
  ['fix.F15.unmeasured'] = '{n:int} point(s) of the stretch could not be measured on the physics model: nothing is changed.',
  ['fix.F15.nothing'] = 'Nothing to change: the edges already match the real track.',
}
