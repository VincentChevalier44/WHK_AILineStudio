-- D13 Vitesse stands > limite : textes anglais (référence).
return {
  ['diag.D13.title'] = 'Pit lane speed above the limit ({v:kmh})',
  ['diag.D13.detail'] = 'In the speed-limited zone of the pit lane, the AI speed reaches {v:kmh}, more than the limit of {limit:kmh} minus a margin of {margin:kmh}.',
  ['diag.D13.detailSurface'] = 'AI speed reaches {v:kmh}. The limit is {limit:kmh} with a {margin:kmh} margin. Check the pit surface boundaries with the Limiter tool.',
  ['diag.D13.detailSurfaceLimit'] = 'AI speed reaches {v:kmh}. The limit is {limit:kmh} with a {margin:kmh} margin. Check the pit surface boundaries with the Limiter tool. The default limit is used because the session supplied no value.',
  ['diag.D13.detailZone'] = 'In the speed-limited zone of the pit lane, the AI speed reaches {v:kmh}, more than the limit of {limit:kmh} minus a margin of {margin:kmh}. Estimated zone (where the pit lane is away from the track), adjustable in the pit lane editor.',
  ['diag.D13.detailLimit'] = 'In the speed-limited zone of the pit lane, the AI speed reaches {v:kmh}, more than the limit of {limit:kmh} minus a margin of {margin:kmh}. Limit not read from the session: default value, a server may set another one.',
  ['diag.D13.detailZoneLimit'] = 'In the speed-limited zone of the pit lane, the AI speed reaches {v:kmh}, more than the limit of {limit:kmh} minus a margin of {margin:kmh}. Estimated zone (where the pit lane is away from the track), adjustable in the pit lane editor. Limit not read from the session: default value, a server may set another one.',
  ['diag.D13.noZone'] = 'Speed-limited zone unknown (the pit lane never moves far enough from the track to estimate it): set it in the pit lane editor.',
  ['diag.D13.noSpeed'] = 'The pit lane line has no recorded speed.',
}
