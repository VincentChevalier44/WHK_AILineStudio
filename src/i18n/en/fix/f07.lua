-- F07 Avancer le freinage : textes anglais (référence).
return {
  ['fix.F07.desc'] = 'Moves the braking point earlier: the recorded speed of the racing line is lowered before the corner along the braking curve the reference car can hold, until it meets the original speed again. The original throttle and brake onset is moved with it. If the braking point cannot be moved far enough nearby, a speed hint (ai_hints.ini) is added instead and the line is not changed. Estimate: the track test is the reference.',
  ['fix.F07.noFast'] = 'The racing line is missing.',
  ['fix.F07.noSpeed'] = 'The racing line has no recorded speed.',
  ['fix.F07.hintsInvalid'] = 'A speed hint is needed here, but the existing hints are inconsistent: repair them first (hint check), then apply this fix.',
  ['fix.F07.nothing'] = 'Nothing to change: the braking here is already within the estimated limit.',
  ['fix.F07.covered'] = 'A speed hint is needed here, but an existing hint with a lower value already covers this passage.',
}
