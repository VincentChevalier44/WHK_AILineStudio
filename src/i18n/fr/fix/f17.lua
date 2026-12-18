-- F17 Recalculer les bords sur tout le tour : textes français.
return {
  ['fix.F17.desc'] = 'Remplace les bords de chaque point par les vrais bords de la piste, mesurés sur le modèle physique du circuit (lecture seule). Seules les distances aux bords gauche et droit changent ; un côté sans mesure fiable (zone ouverte, route qui continue au-delà de 20 m) garde son bord. Les IA voient ensuite la vraie largeur de piste : à vérifier par le test en piste.',
  ['fix.F17.unmeasured'] = '{n:int} point(s) sur {total:int} n’ont pas pu être mesurés sur le modèle physique (plus de la moitié du tour) : rien n’est modifié.',
}
