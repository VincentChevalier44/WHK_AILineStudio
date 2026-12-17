-- D04 Cassure (français).
return {
  ['diag.D04.title'] = 'Cassure dans la ligne ({angle:deg} en un point)',
  ['diag.D04.detail'] = 'Le cap tourne de {angle:deg} en un seul point, {dev:deg} de plus que la courbe autour ({n:int} points concernés). Les IA y donnent un coup de volant qui peut déstabiliser la voiture. Le lissage régularise la ligne autour de la cassure sans déplacer le reste du tour.',
  ['diag.D04.global.detail'] = 'La ligne présente des cassures tout au long du tour ({n:int} points, jusqu’à {angle:deg} en un point, {dev:deg} de plus que la courbe autour). Elle est sans doute bruitée ou mal enregistrée : les IA corrigent sans cesse leur direction. Lisser tout le tour modifie toute la ligne, vérifiez donc le résultat en piste ; enregistrer un nouveau tour peut être préférable.',
}
