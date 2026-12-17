# Fixtures — provenance

Copies en lecture seule depuis `assettocorsa/content/tracks/` (installation de référence, CSP 0.3.2-preview2), le 17/12/2026. SHA-256 vérifié identique sur la source avant copie, sur la source après copie et sur la copie. **Ne jamais modifier ces fichiers** : les tests travaillent sur des copies temporaires.

| Fichier | Origine | Taille (o) | SHA-256 | Raison du choix |
|---|---|---|---|---|
| `ks_laguna_seca/ai/fast_lane.ai` | Kunos | 1296096 | `a8a91ab4684284f0610b3508142d0d3e08fa2904e573e58601f77acb109fef6a` | tracé unique (fichiers à la racine du circuit), grille présente |
| `ks_laguna_seca/ai/pit_lane.ai` | Kunos | 96900 | `1bded5654f59a26cf0b15ce1a40eca7641270fcf9f16efd3f8b310d4c977b4bb` | tracé unique (fichiers à la racine du circuit), grille présente |
| `ks_laguna_seca/data/ai_hints.ini` | Kunos | 223 | `cc91ec5a947ef8ddd854568d977ee894ae5acaad9ec6b704915a2d9ec3963b8b` | tracé unique (fichiers à la racine du circuit), grille présente |
| `ks_laguna_seca/data/drs_zones.ini` | Kunos | 46 | `6665bfa66baef05c4c572ac79b6f20710c2ccaf6398a0d7619b8cc2e3d39bd1b` | tracé unique (fichiers à la racine du circuit), grille présente |
| `ks_laguna_seca/data/ideal_line.ai` | Kunos | 1291496 | `95d29e9de55f8e51ec7d3699eb6a1003d47ae39f0ca837583510d669de608314` | tracé unique (fichiers à la racine du circuit), grille présente |
| `ks_brands_hatch/gp/ai/fast_lane.ai` | Kunos | 1319636 | `76884182c8a322600cc3863e49dc882714a49f41315ee4ddb1ae5af778c05aab` | multi-tracés (1/2) |
| `ks_brands_hatch/gp/ai/pit_lane.ai` | Kunos | 71784 | `056b6092939746cb47e9634a248d024f064014606271fbf017fde02b4d95915d` | multi-tracés (1/2) |
| `ks_brands_hatch/gp/data/drs_zones.ini` | Kunos | 51 | `8572e1a2804a8b8cb97d8657212623171595b286c52cc1cec2fb00202483245e` | multi-tracés (1/2) |
| `ks_brands_hatch/gp/data/ideal_line.ai` | Kunos | 1319636 | `cc63e5eb00b2d4102b41d0520160fd9e5b5c62d54ed5671ade3edce3e4dbe03c` | multi-tracés (1/2) |
| `ks_brands_hatch/indy/ai/fast_lane.ai` | Kunos | 755412 | `aa8314230c6762fe8f7c7cd592c6f94a9eabf0a1727c2c3e6f232b259c8d4115` | multi-tracés (2/2), court |
| `ks_brands_hatch/indy/ai/pit_lane.ai` | Kunos | 74176 | `90fa25c2001009c3f1078cd334a0c3b0356d825c8dac0e61197e0757af515296` | multi-tracés (2/2), court |
| `ks_brands_hatch/indy/data/drs_zones.ini` | Kunos | 51 | `e37b33501901d497b2735f74df6c14410bde586bc0cd01e838a37e1cff63ca90` | multi-tracés (2/2), court |
| `ks_brands_hatch/indy/data/ideal_line.ai` | Kunos | 755412 | `15b264ff4506d6b2a4d07d5a028e9f0a6cb2f662bf7bed08bb770c6678d3c2af` | multi-tracés (2/2), court |
| `ks_nordschleife/nordschleife/ai/fast_lane.ai` | Kunos | 17738664 | `03743afae9bb06aa53505dd6e88b04315344c8a1bb00d7826edec883dbfec4ab` | très long (~20 km) |
| `ks_nordschleife/nordschleife/ai/pit_lane.ai` | Kunos | 62676 | `aed54301bb793a694f443ebd6941e15d1d97cee1fb6b76b5740a71e1c4abfcf3` | très long (~20 km) |
| `ks_nordschleife/nordschleife/data/ai_hints.ini` | Kunos | 303 | `105d1748f14561f2de0613316620c2940c0e70ac4eefa2c4cdef1cdd23cb9c74` | très long (~20 km) |
| `ks_nordschleife/nordschleife/data/drs_zones.ini` | Kunos | 55 | `9feb71bc718e8cce4e3ddfe2022922ef49f32171445355c413f9c0dbc8246873` | très long (~20 km) |
| `ks_nordschleife/nordschleife/data/ideal_line.ai` | Kunos | 17722472 | `ee4bb5bea055387a8e65685767c13738c40d354453a53038032a5101c647ca38` | très long (~20 km) |
| `ks_vallelunga/club_circuit/ai/fast_lane.ai` | Kunos | 557524 | `ecfc99d4b15123086d18c3c0ecda6e49d1d96f4440ebd134fde992f6d19a2aef` | court ; circuit dont un autre tracé a un ideal_line.ai v6 |
| `ks_vallelunga/club_circuit/ai/pit_lane.ai` | Kunos | 69392 | `3fc010f78541d1cea9e42aa58d17a6691d33ba77ea6af8a1a02b8955eb6020d7` | court ; circuit dont un autre tracé a un ideal_line.ai v6 |
| `ks_vallelunga/club_circuit/data/drs_zones.ini` | Kunos | 51 | `a46a07fe1725ea0a3b2a1fa52dc2513eb31be3711eeff030657e13131e425944` | court ; circuit dont un autre tracé a un ideal_line.ai v6 |
| `ks_vallelunga/club_circuit/data/ideal_line.ai` | Kunos | 557524 | `f984acaecc898f1171f25a8ded05eaa6acf53fcbacd0cb43011749d944806478` | court ; circuit dont un autre tracé a un ideal_line.ai v6 |
| `ks_vallelunga/extended_circuit/ai/fast_lane.ai` | Kunos | 1234884 | `a8cb2bcaa5ae92178e7d269748e839e6e4f16d5e0da23089a1fba8375ce55bc3` | data/ideal_line.ai version 6 (format inconnu) |
| `ks_vallelunga/extended_circuit/ai/pit_lane.ai` | Kunos | 83100 | `be17b20261f999a564e77648cea4ddcb118b6180c23c8b1786a901be19f79fe1` | data/ideal_line.ai version 6 (format inconnu) |
| `ks_vallelunga/extended_circuit/data/ai_hints.ini` | Kunos | 53 | `d9dd83eb57476463f910e6e1639d7aa65595f7bcb25ca99804a4eb5c53463920` | data/ideal_line.ai version 6 (format inconnu) |
| `ks_vallelunga/extended_circuit/data/drs_zones.ini` | Kunos | 55 | `b56f17f26774b91059951d66e29ab8786288c54cab34856be8688501e87eed9a` | data/ideal_line.ai version 6 (format inconnu) |
| `ks_vallelunga/extended_circuit/data/ideal_line.ai` | Kunos | 165452 | `056123bf355742ed65928f93e797a819f8e2980c38113971418a4c3f73e5b779` | data/ideal_line.ai version 6 (format inconnu) |
| `ks_silverstone/gp/ai/fast_lane.ai` | Kunos | 2159460 | `dd3f76d673e1c9f475748a63cd16f4a0bdc283cef8cded57aebe8019d6a1b741` | data/ideal_line.ai version 2 (format inconnu) |
| `ks_silverstone/gp/ai/pit_lane.ai` | Kunos | 89540 | `b66d259c978af447e5a84ce57d2a1d6bdef5a52bb0abdca4c47df7c78a5aed05` | data/ideal_line.ai version 2 (format inconnu) |
| `ks_silverstone/gp/data/ai_hints.ini` | Kunos | 49 | `5e750736d7332d847632d2882628e979ec958bf6d764a4dc4993a48378e84a94` | data/ideal_line.ai version 2 (format inconnu) |
| `ks_silverstone/gp/data/drs_zones.ini` | Kunos | 104 | `06241aec5e872d1437af1a536e7a53e5d1965d358b3b2172158e348d9549bc50` | data/ideal_line.ai version 2 (format inconnu) |
| `ks_silverstone/gp/data/ideal_line.ai` | Kunos | 292136 | `c76dbef08af93bbd522281a35388ad50ce2d71fd04cc982a7a18bad4744ab935` | data/ideal_line.ai version 2 (format inconnu) |
| `drift/ai/fast_lane.ai` | Kunos | 12 | `82f63b935a385c7a6e1176aec3307db0df131cd469b491b666e01d47d91a02d1` | fast_lane.ai et pit_lane.ai de 12 octets (aucune ligne exploitable) |
| `drift/ai/pit_lane.ai` | Kunos | 12 | `82f63b935a385c7a6e1176aec3307db0df131cd469b491b666e01d47d91a02d1` | fast_lane.ai et pit_lane.ai de 12 octets (aucune ligne exploitable) |
| `monaco_2020/ai/fast_lane.ai` | mod | 1246448 | `1725937bc2cbd33b83d8a7180f4276732ce2f6e86febb288255f264a94ad82d7` | pit_lane_with_grid.ai, fichiers .candidate tiers à côté |
| `monaco_2020/ai/pit_lane.ai` | mod | 50440 | `b79dbaf60ca63307c6ba43e6188ed4635169afdb2cf88b3261dba9b6e4b9dff2` | pit_lane_with_grid.ai, fichiers .candidate tiers à côté |
| `monaco_2020/ai/pit_lane_with_grid.ai` | mod | 623776 | `53b482cb8fc9460b99e58ae34a9e53c79365c483c0596edbeaacfd2812fd9669` | pit_lane_with_grid.ai, fichiers .candidate tiers à côté |
| `monaco_2020/data/ai_hints.ini` | mod | 221 | `e2dccfb21a06f644dea1d2fd96464a429111a1bb50851e2c85a253a575c31c4c` | pit_lane_with_grid.ai, fichiers .candidate tiers à côté |
| `monaco_2020/data/drs_zones.ini` | mod | 62 | `4b290506c21d9663199d0950939b58a151b1e871398720291bc41ca24ad442b9` | pit_lane_with_grid.ai, fichiers .candidate tiers à côté |
| `monaco_2020/data/ideal_line.ai` | mod | 1244332 | `03b3b5147e0b8d4d86acf63ba0bfcf8cb51a7e4ed7fc55623f9b029274a8f6b7` | pit_lane_with_grid.ai, fichiers .candidate tiers à côté |
| `fn_donington/layout_national/ai/fast_lane.ai` | mod | 654364 | `a9b28a144a02c20102697251103c67e8cd798c8749a9fe1a343557b9fa033522` | variante de grille plate (nx, nz, puis nx·nz cellules), seule de ce type sur l'installation |
| `fn_donington/layout_national/ai/pit_lane.ai` | mod | 35076 | `5bca716d9fe08a260e34b077b21b3e53bebc6e959a090e9f0a129fbceb401a95` | variante de grille plate (nx, nz, puis nx·nz cellules), seule de ce type sur l'installation |
| `fn_nurburgring/nordschleife_gp_arena/ai/fast_lane.ai` | mod | 1507328 | `ce14f7949c1972f11c6e304b06cb0ab50d1126375ecd806247bfe7bc443148fc` | fast_lane.ai tronqué (1 507 328 o, bloc extra incomplet) |
| `fn_nurburgring/nordschleife_gp_arena/ai/pit_lane.ai` | mod | 86688 | `a4a80567d9534ec49583013cbfbac7b90de1f322db57728f6e1434c1858bbf76` | fast_lane.ai tronqué (1 507 328 o, bloc extra incomplet) |
| `fn_nurburgring/nordschleife_gp_arena/data/ai_hints.ini` | mod | 447 | `a158a2c668b67e04c8fbcbf8e127590d4b94a5385babcabf8ab739a28dfbdddb` | fast_lane.ai tronqué (1 507 328 o, bloc extra incomplet) |
| `fn_nurburgring/nordschleife_gp_arena/data/drs_zones.ini` | mod | 55 | `a29fb1d38c6850dace8bd3d9d1dc3c8e4ff198c8f14ccb7a21ce81552b4de368` | fast_lane.ai tronqué (1 507 328 o, bloc extra incomplet) |
| `fn_nurburgring/nordschleife_gp_arena/data/ideal_line.ai` | mod | 22434772 | `f95f1704dd280a096cf6a7da69ff0108b8ffa0fcd53fe6d0808326e09e9a5422` | fast_lane.ai tronqué (1 507 328 o, bloc extra incomplet) |
| `pays-de-retz-2026/` | mod | 0 | `-` | aucune ligne IA (ai/ absent) — aucun fichier IA copié |

## Fixtures synthétiques

- `controls/controls.ini` : écrit à la main (J8), aucune donnée copiée. Reproduit seulement la structure constatée du `Documents/Assetto Corsa/cfg/controls.ini` de référence (sections natives avec ou sans `BUTTON_MODIFICATOR`, `__CM_*`, `__EXT_*` avec `KEY_MODIFICATOR`, `ENABLED=0`, `KEY=-1`, `KEY_MODIFICATOR=-1`, `[KEYBOARD]`, `__CM_ALT_BUTTON`) plus des sections `espace/nom` d'`ac.ControlButton` et des valeurs malformées.
