-- D07 Freinage trop tardif : textes français.
return {
  ['diag.D07.title'] = 'Freinage trop tardif ({decel:mps2})',
  ['diag.D07.detail'] = 'La vitesse enregistrée de la ligne passe de {vFrom:kmh} à {vTo:kmh} en {distance:m} : elle demande aux IA une décélération de {decel:mps2}, au-delà de la limite estimée de {limit:mps2} pour la voiture de référence la plus concernée. Estimation : le test en piste fait foi.',
  ['diag.D07.detailDrs'] = 'Avec le DRS ouvert avant ce freinage, les IA arrivent {bonus:kmh} plus vite : de {vFrom:kmh} à {vTo:kmh} en {distance:m}, la ligne leur demande une décélération de {decel:mps2}, au-delà de la limite estimée de {limit:mps2} pour la voiture de référence la plus concernée. Estimation : le test en piste fait foi.',
  ['diag.D07.noSpeed'] = 'La ligne de course n’a pas de vitesse enregistrée.',
}
