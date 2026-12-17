-- F06 Vitesses réalistes : textes anglais (référence).
return {
  ['fix.F06.desc'] = 'Adds a speed hint (ai_hints.ini) over the passage where the recorded speed accelerates faster than the reference car can, so that the AI speed follows the estimated profile. The value is the lowest ratio between the estimated and the recorded speed in the zone, kept within the editor limits; it never overlaps another hint. Estimate: the track test is the reference.',
  ['fix.F06.noFast'] = 'The racing line is missing: the hint position cannot be computed.',
  ['fix.F06.noSpeed'] = 'The racing line has no recorded speed.',
  ['fix.F06.hintsInvalid'] = 'The existing hints are inconsistent: repair them first (hint check), then apply this fix.',
  ['fix.F06.nothing'] = 'Nothing to change: the recorded speed already follows the estimated profile here.',
  ['fix.F06.covered'] = 'An existing hint with a lower value already covers this passage.',
}
