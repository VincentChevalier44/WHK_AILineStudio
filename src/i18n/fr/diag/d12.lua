-- D12 Consignes incohérentes (français).
return {
  ['diag.D12.title'] = 'Consigne IA incohérente ({section})',
  ['diag.D12.detail.missing'] = '{section} : START, END ou VALUE est absent ou illisible.',
  ['diag.D12.detail.range'] = '{section} : START {start} ou END {finish} est hors de 0–1.',
  ['diag.D12.detail.crossesStart'] = '{section} : START {start} est après END {finish}. Une zone qui traverse la ligne de départ doit être découpée en deux.',
  ['diag.D12.detail.empty'] = '{section} : START et END sont égaux ({start}) ; la zone est vide.',
  ['diag.D12.detail.value'] = '{section} : VALUE {value:pct} est hors de {min:pct}–{max:pct}.',
  ['diag.D12.detail.overlap'] = '{section} ({start}–{finish}) et {other} ({otherStart}–{otherFinish}) se chevauchent.',
}
