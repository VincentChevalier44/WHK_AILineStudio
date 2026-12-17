-- D16 Driving data never computed: English texts (reference).
return {
  ['diag.D16.title'] = 'Driving data never computed',
  ['diag.D16.detail'] = 'Speed, throttle, brake and corner radius are the same over the whole lap (speed {speed:kmh} everywhere): the line was saved without the data the game computes when a line is recorded by driving it. The game uses these values as they are. The speed and acceleration checks cannot say anything about them.',
  ['diag.D16.noFix'] = 'The app does not make up driving data: to get them, the line must be recorded by driving it with the game’s AI line recording tool.',
}
