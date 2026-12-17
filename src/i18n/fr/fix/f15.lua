-- F15 Recalculer les bords : textes français.
return {
  ['fix.F15.desc'] = 'Remplace les bords de ce passage par les vrais bords de la piste, mesurés sur le modèle physique du circuit (lecture seule). Seules les distances aux bords gauche et droit du passage changent ; tous les autres points du fichier restent identiques. Les IA voient ensuite la vraie largeur de piste : à vérifier par le test en piste.',
  ['fix.F15.loading'] = 'Les vrais bords de la piste sont en cours de mesure sur le modèle physique : réessayez dans un instant.',
  ['fix.F15.unavailable'] = 'Les vrais bords de la piste ne sont pas disponibles pour ce tracé.',
  ['fix.F15.poorMatch'] = 'Les bords mesurés sur le modèle physique s’écartent de {median:m} de ceux du fichier sur la partie saine du tour : pas assez fiables pour remplacer quoi que ce soit.',
  ['fix.F15.noFast'] = 'La ligne de course est absente.',
  ['fix.F15.endsDisagree'] = 'Aux extrémités du passage, les bords mesurés s’écartent de ceux du fichier de {before:m} avant et {after:m} après (limite {max:m}) : la correction ne se raccorderait pas au reste de la ligne.',
  ['fix.F15.unmeasured'] = '{n:int} point(s) du passage n’ont pas pu être mesurés sur le modèle physique : rien n’est modifié.',
  ['fix.F15.nothing'] = 'Rien à modifier : les bords correspondent déjà à la vraie piste.',
}
