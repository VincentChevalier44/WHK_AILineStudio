-- D07 Freinage trop tardif : textes anglais (référence).
return {
  ['diag.D07.title'] = 'Braking too late ({decel:mps2})',
  ['diag.D07.detail'] = 'The recorded speed of the line drops from {vFrom:kmh} to {vTo:kmh} in {distance:m}: the AI is asked to brake at {decel:mps2}, above the estimated limit of {limit:mps2} for the most affected reference car. Estimate: the track test is the reference.',
  ['diag.D07.detailDrs'] = 'With DRS open before this braking zone, the AI arrives {bonus:kmh} faster: from {vFrom:kmh} to {vTo:kmh} in {distance:m}, it is asked to brake at {decel:mps2}, above the estimated limit of {limit:mps2} for the most affected reference car. Estimate: the track test is the reference.',
  ['diag.D07.noSpeed'] = 'The racing line has no recorded speed.',
}
