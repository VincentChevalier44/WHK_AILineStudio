-- F17 Recompute edges over the whole lap: English texts (reference).
return {
  ['fix.F17.desc'] = 'Replaces the edges of every point with the real track edges, measured on the circuit’s physics model (read only). Only the distances to the left and right edges change; a side without a reliable measurement (open area, road continuing beyond 20 m) keeps its edge. The AI then sees the real track width: check it with the on-track test.',
  ['fix.F17.unmeasured'] = '{n:int} point(s) out of {total:int} could not be measured on the physics model (more than half the lap): nothing is changed.',
}
