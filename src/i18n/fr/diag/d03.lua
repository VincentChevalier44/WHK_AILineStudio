-- D03 Espacement (français).
return {
  ['diag.D03.title'] = 'Espacement des points hors bornes ({n:int} écarts)',
  ['diag.D03.detail'] = 'Ici, {n:int} écarts entre points sortent de {lo:m}–{hi:m} (de {min:m} à {max:m}, sur {len:m}). Des points trop espacés perdent la forme du virage ; trop serrés, ils rendent la direction des IA saccadée. Le rééchantillonnage répartit les points régulièrement dans ce passage.',
  ['diag.D03.global.detail'] = 'L’espacement des points sort de {lo:m}–{hi:m} sur l’essentiel du tour ({n:int} écarts, de {min:m} à {max:m}, sur {len:m}). Le rééchantillonnage donne à toute la ligne un espacement régulier ; comme il modifie tout le tour, vérifiez le résultat en piste.',
}
