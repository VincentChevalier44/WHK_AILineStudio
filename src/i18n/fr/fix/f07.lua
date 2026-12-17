-- F07 Avancer le freinage : textes français.
return {
  ['fix.F07.desc'] = 'Avance le point de freinage : la vitesse enregistrée de la ligne de course est abaissée avant le virage, le long de la courbe de freinage que tient la voiture de référence, jusqu’à rejoindre la vitesse d’origine. Le début d’origine de l’accélérateur et du frein est avancé avec elle. Si le point de freinage ne peut pas être avancé assez près du passage, une consigne de vitesse (ai_hints.ini) est ajoutée à la place et la ligne n’est pas modifiée. Estimation : le test en piste fait foi.',
  ['fix.F07.noFast'] = 'La ligne de course est absente.',
  ['fix.F07.noSpeed'] = 'La ligne de course n’a pas de vitesse enregistrée.',
  ['fix.F07.hintsInvalid'] = 'Une consigne de vitesse est nécessaire ici, mais les consignes existantes sont incohérentes : réparez-les d’abord (contrôle des consignes), puis appliquez cette correction.',
  ['fix.F07.nothing'] = 'Rien à modifier : le freinage reste ici dans la limite estimée.',
  ['fix.F07.covered'] = 'Une consigne de vitesse est nécessaire ici, mais une consigne existante de valeur plus basse couvre déjà ce passage.',
}
