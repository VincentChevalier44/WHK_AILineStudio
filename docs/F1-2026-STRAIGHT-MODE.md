# F1 2026 : Straight Mode et Overtake, zones par circuit

Relevé du 21/12/2026, base du futur bouton « DRS automatique, règles 2026 ». Sources : documents publics de la FIA.

- Règlement sportif 2026, section B, version 09 du 01/10/2026 : articles B7.1 (aileron mobile) et B7.2 (Overtake).
- Règlement technique 2026, section C, version 21 du 19/10/2026 : articles C3.10.10 et C3.11.6 (positions Corner Mode
  et Straight Mode).
- Pour chaque Grand Prix, la carte « Competition Notes - Circuit Map… » (page 2, tableau OVERTAKE / STRAIGHT MODE).

## Règles

### Straight Mode (aileron avant et arrière à plat)

- Aucune condition d'écart, aucune détection : tout pilote peut l'activer dans une zone d'activation dès que la FIA
  l'autorise (B7.1.2 a).
- Adhérence normale : activation complète (ailerons avant et arrière) dans les zones « Normal Grip ».
- Adhérence faible déclarée par le directeur de course : activation partielle (aileron avant seul) dans les zones
  « Low Grip », parfois plus courtes ou absentes (B7.1.2 b).
- Les ailerons ne peuvent être ouverts qu'entièrement à l'intérieur d'une zone (C3.10.10 w). La fin du déploiement est
  commandée par l'électronique de la FIA ; les cartes ne donnent que le point d'activation, pas la fin de zone.
- Zones communiquées aux équipes au moins 4 semaines avant la course ; début de zone signalé par un panneau (B7.1.1).

### Overtake (remplace la détection du DRS)

- Supplément d'énergie électrique, pas d'aileron.
- En course : actif à la ligne d'activation pour le pilote qui était à moins du « Detection Gap » de la voiture qui le
  précède à la ligne de détection (B7.2.4 c). La valeur du Detection Gap est transmise aux équipes ; elle ne figure
  pas dans les documents lus.
- Désactivé sous Safety Car, réactivé un tour après son retour (B7.2.3 c) ; désactivé par adhérence faible (B7.2.3 d).
- Une seule paire détection / activation par circuit.

### Correspondance avec Assetto Corsa

`drs_zones.ini` ne connaît que DETECTION / START / END avec une condition d'écart. Le plus proche :

- Straight Mode : une zone par zone d'activation, détection placée au début de la zone (aucune condition d'écart), fin
  à choisir (par exemple à l'approche du freinage suivant).
- Overtake : aucun équivalent dans le fichier (énergie, pas aileron).

## Zones par circuit

Distances telles qu'écrites sur les cartes (« 70 m après V16 » = 70 m après le virage 16). « — » : pas de zone par
adhérence faible. Colonnes reconstituées à partir du texte des PDF, sans vérification visuelle de l'image.

| Grand Prix (longueur) | Zone | Adhérence normale | Adhérence faible | Overtake : détection / activation |
|---|---|---|---|---|
| Miami (5,412 km) | A1 | sortie V19 | 70 m après V19 | 20 m après V17 / 10 m après V18 |
| | A2 | 165 m après V8 | — | |
| | A3 | 90 m après V16 | 150 m après V16 | |
| Monaco (3,337 km) | — | aucune zone | aucune zone | 80 m après V16 / 40 m après V18 |
| Autriche (4,326 km) | A1 | 110 m après V10 | 160 m après V10 | 50 m avant V10 / 110 m après V10 |
| | A2 | 110 m après V1 | 170 m après V1 | |
| | A3 | 90 m après V3 | 160 m après V3 | |
| | A4 | 10 m après V8 | 60 m après V8 | |
| Grande-Bretagne (5,891 km) | A1 | 65 m après V18 | 115 m après V18 | sortie V17 / 95 m après V17 |
| | A2 | 55 m après V5 | 115 m après V5 | |
| | A3 | 155 m après V7 | — | |
| | A4 | 65 m après V14 | 125 m après V14 | |
| Belgique (7,004 km) | A1 | 190 m après V19 | 240 m après V19 | entrée V19 / 130 m après V19 |
| | A2 | 140 m après V1 | 195 m après V1 | |
| | A3 | 60 m après V4 | 360 m après V4 | |
| | A4 | 140 m après V15 | 190 m après V15 | |
| | A5 | 80 m après V17 | 110 m après V17 | |
| Hongrie (4,381 km) | A1 | 40 m après V14 | 100 m après V14 | entrée V14 / 30 m avant la sortie de V14 |
| | A2 | 30 m après l'entrée de V1A | 100 m après l'entrée de V1A | |
| | A3 | 50 m après V3 | 80 m après V3 | |
| | A4 | 60 m après V11 | 90 m après V11 | |
| Italie (5,793 km) | A1 | 30 m après V11 / sortie des stands | 100 m après V11 / sortie des stands | entrée V11 / V11 |
| | A2 | 70 m après V3 | 110 m après V3 | |
| | A3 | 170 m après V7 | 230 m après V7 | |
| | A4 | 130 m après V10 | 180 m après V10 | |
| Azerbaïdjan (6,003 km) | A1 | 45 m après V19 | 45 m après V20 | 90 m après V16 / 20 m avant V17 |
| | A2 | 110 m après V2 | 160 m après V2 | |
| São Paulo (4,309 km) | A1 | 40 m après V14 | 40 m avant V15 | 20 m après V12 / 30 m après V13 |
| | A2 | 10 m après V3 / sortie des stands | 60 m après V3 / sortie des stands | |
| Las Vegas (6,201 km) | A1 | 40 m après V4 | 90 m après V4 | sortie V16 / 40 m après V16 |
| | A2 | 110 m après V12 | 150 m après V12 | |
| | A3 | 45 m après V16 | 95 m après V16 | |
| Qatar (5,419 km) | A1 | 40 m après V16 / 10 m après la sortie des stands | 100 m après V16 / 10 m après la sortie des stands | sortie V16 / 40 m après V16 |
| | A2 | 60 m après V3 | 120 m après V3 | |
| | A3 | 70 m après V10 | — | |
| | A4 | 70 m après V15 | 110 m après V15 | |
| Abu Dhabi (5,281 km) | A1 | 70 m après V16 | 90 m après V16 | entrée V16 / 75 m après V16 |
| | A2 | 75 m avant V4 | — | |
| | A3 | 90 m après V5 | 140 m après V5 | |
| | A4 | 70 m après l'entrée de V8 | 50 m après V8 | |

## Cartes non encore relevées

Australie, Chine, Japon, Bahreïn (couru en Malaisie), Canada, Barcelone-Catalogne, Pays-Bas, Espagne (Madrid),
Singapour, États-Unis, Mexico. Leurs adresses figurent dans la liste officielle de la FIA, mais les fichiers ne
s'ouvrent pas sur le site de la FIA (vérifié à la main le 21/12/2026). À compléter avec une autre source ou par relevé
sur les tracés.
