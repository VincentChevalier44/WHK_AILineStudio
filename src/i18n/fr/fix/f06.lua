-- F06 Vitesses réalistes : textes français.
return {
  ['fix.F06.desc'] = 'Ajoute une consigne de vitesse (ai_hints.ini) sur le passage où la vitesse enregistrée accélère plus vite que la voiture de référence ne le peut, pour que la vitesse des IA suive le profil estimé. La valeur est le plus petit rapport entre la vitesse estimée et la vitesse enregistrée sur la zone, dans les bornes de l’éditeur ; la consigne ne chevauche jamais une autre consigne. Estimation : le test en piste fait foi.',
  ['fix.F06.noFast'] = 'La ligne de course est absente : la position de la consigne ne peut pas être calculée.',
  ['fix.F06.noSpeed'] = 'La ligne de course n’a pas de vitesse enregistrée.',
  ['fix.F06.hintsInvalid'] = 'Les consignes existantes sont incohérentes : réparez-les d’abord (contrôle des consignes), puis appliquez cette correction.',
  ['fix.F06.nothing'] = 'Rien à modifier : la vitesse enregistrée suit déjà le profil estimé ici.',
  ['fix.F06.covered'] = 'Une consigne existante de valeur plus basse couvre déjà ce passage.',
}
