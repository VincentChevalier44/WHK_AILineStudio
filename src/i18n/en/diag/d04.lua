-- D04 Cassure (anglais, référence).
return {
  ['diag.D04.title'] = 'Kink in the line ({angle:deg} at one point)',
  ['diag.D04.detail'] = 'The heading turns by {angle:deg} at a single point, {dev:deg} more than the curve around it ({n:int} points affected). The AI cars jerk the steering wheel there, which can unsettle the car. Smoothing evens out the line around the kink without moving the rest of the lap.',
  ['diag.D04.global.detail'] = 'The line has kinks all around the lap ({n:int} points, up to {angle:deg} at one point, {dev:deg} more than the curve around it). It is probably noisy or badly recorded: the AI cars keep correcting their steering. Smoothing the whole lap changes the whole line, so check the result on track; recording a new lap may be better.',
}
