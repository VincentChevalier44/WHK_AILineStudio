-- F12 Réparer les consignes : textes français.
return {
  ['fix.F12.desc'] = 'Répare les consignes de vitesse (sections HINT de ai_hints.ini) : une zone qui traverse la ligne de départ est découpée en deux, les positions sont ramenées dans le tour, une valeur hors des bornes du fichier est ramenée à la borne la plus proche, une zone illisible ou vide est supprimée, et des zones qui se chevauchent sont fusionnées (même valeur) ou raccourcies (la valeur la plus basse l’emporte). Les autres sections restent inchangées.',
  ['fix.F12.notFound'] = 'Cette consigne a changé depuis le contrôle : relancez le contrôle.',
  ['fix.F12.nothing'] = 'Rien à modifier dans les consignes.',
}
