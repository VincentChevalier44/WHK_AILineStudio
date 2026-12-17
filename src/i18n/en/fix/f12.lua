-- F12 Réparer les consignes : textes anglais (référence).
return {
  ['fix.F12.desc'] = 'Repairs the speed hints (HINT sections of ai_hints.ini): a zone that crosses the start line is split in two, positions are kept within the lap, a value outside the file limits is brought back to the nearest limit, an unreadable or empty zone is removed, and overlapping zones are merged (same value) or trimmed (the lower value wins). Other sections are kept unchanged.',
  ['fix.F12.notFound'] = 'This hint has changed since the check: run the check again.',
  ['fix.F12.nothing'] = 'Nothing to change in the hints.',
}
