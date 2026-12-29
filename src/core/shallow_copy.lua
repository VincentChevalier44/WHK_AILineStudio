-- Copie de premier niveau des options et des objets modifiés par les éditeurs.
return function(source)
  local result = {}
  for key, value in pairs(source or {}) do result[key] = value end
  return result
end
