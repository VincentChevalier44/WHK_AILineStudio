-- D12 Consignes incohérentes (anglais, référence).
return {
  ['diag.D12.title'] = 'Inconsistent AI hint ({section})',
  ['diag.D12.detail.missing'] = '{section}: START, END or VALUE is missing or unreadable.',
  ['diag.D12.detail.range'] = '{section}: START {start} or END {finish} is outside 0–1.',
  ['diag.D12.detail.crossesStart'] = '{section}: START {start} is after END {finish}. A zone that crosses the start line must be split in two.',
  ['diag.D12.detail.empty'] = '{section}: START and END are equal ({start}); the zone is empty.',
  ['diag.D12.detail.value'] = '{section}: VALUE {value:pct} is outside {min:pct}–{max:pct}.',
  ['diag.D12.detail.overlap'] = '{section} ({start}–{finish}) and {other} ({otherStart}–{otherFinish}) overlap.',
}
