-- D01 Ligne bouclée (anglais, référence).
return {
  ['diag.D01.title'] = 'Line not closed: {gap:m} gap at the finish',
  ['diag.D01.detail'] = 'The last point is {gap:m} away from the first one. At the end of the lap the AI cars jump across this gap: they can lose the line or brake for no reason. The fix joins the end of the line back to its start over the last metres, without touching the rest.',
}
