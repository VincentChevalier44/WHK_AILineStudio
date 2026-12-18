-- D17 Bords faux sur tout le tour : textes français.
return {
  ['diag.D17.title'] = 'Bords de piste faux sur tout le tour',
  ['diag.D17.detail'] = 'Le fichier donne aux IA une piste large de {fileWidth:m} (médiane), alors que la piste réelle, mesurée sur le modèle physique du circuit, fait {realWidth:m} ; écart médian aux vrais bords : {gap:m}. Avec des bords trop étroits, les IA ne s’écartent presque pas de leur ligne et ne cèdent pas le passage.',
  ['diag.D17.skip.loading'] = 'Vrais bords de la piste en cours de mesure.',
  ['diag.D17.skip.unavailable'] = 'Vrais bords de la piste indisponibles pour ce tracé.',
}
