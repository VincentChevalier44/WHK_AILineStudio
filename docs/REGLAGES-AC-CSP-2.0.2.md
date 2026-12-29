# Inventaire local des réglages d’Assetto Corsa et de CSP

Relevé du 28 décembre 2026 à 09 h 07, heure de Paris, pour LineStudio 2.0.2. Le contenu de race.ini change à chaque session, en particulier le nombre de sections de voitures. Les cinq dossiers totalisent **169 fichiers**, **1 539 sections** et **5 353 entrées**, dont **6 répétitions**. [Voir les constats et leur portée](AUDIT-2.0.2.md).

Lecture des fichiers INI directement dans les cinq dossiers de configuration. Les catalogues `data_*.ini` de CSP et ses sections d’information sont exclus. Une répétition désigne une clé présente plusieurs fois dans une même section logique. Le décompte ne permet pas de déduire la valeur retenue par le moteur.

Les profils, identifiants, touches, valeurs et chemins personnels restent sur le poste. La commande `python -B tools/audit_installation.py --documents DOSSIER_AC --inventory` régénère ce tableau sans modifier les configurations.

## Assetto Corsa · système

| Fichier | Sections | Entrées | Clés distinctes par section | Répétitions |
| --- | ---: | ---: | ---: | ---: |
| `assetto_corsa.ini` | 23 | 34 | 34 | 0 |
| `audio_engine.ini` | 1 | 5 | 5 | 0 |
| `camera_drivable.ini` | 1 | 2 | 2 | 0 |
| `camera_free.ini` | 1 | 7 | 7 | 0 |
| `camera_onboard_free.ini` | 1 | 10 | 10 | 0 |
| `camera_start_mode.ini` | 1 | 2 | 2 | 0 |
| `camera_track.ini` | 1 | 4 | 4 | 0 |
| `chase_cam.ini` | 2 | 6 | 6 | 0 |
| `chat.ini` | 1 | 3 | 3 | 0 |
| `chat_app.ini` | 2 | 39 | 39 | 0 |
| `colorCurves.ini` | 5 | 11 | 11 | 0 |
| `damage_displayer.ini` | 1 | 5 | 5 | 0 |
| `driver_performances.ini` | 1 | 6 | 6 | 0 |
| `engine_smoke.ini` | 3 | 21 | 21 | 0 |
| `fades.ini` | 5 | 5 | 5 | 0 |
| `fanatec.ini` | 1 | 5 | 5 | 0 |
| `ghost_car.ini` | 1 | 7 | 7 | 0 |
| `graphics.ini` | 1 | 7 | 7 | 0 |
| `hdr.ini` | 1 | 4 | 4 | 0 |
| `ig_config.ini` | 6 | 11 | 11 | 0 |
| `inireaderdocuments.ini` | 1 | 3 | 3 | 0 |
| `lighting.ini` | 2 | 3 | 3 | 0 |
| `map.ini` | 4 | 7 | 7 | 0 |
| `messages.ini` | 2 | 14 | 14 | 0 |
| `mouse_hider.ini` | 1 | 3 | 3 | 0 |
| `name_displayer.ini` | 1 | 9 | 9 | 0 |
| `options.ini` | 1 | 5 | 5 | 0 |
| `physics.ini` | 1 | 3 | 3 | 0 |
| `pitstop.ini` | 1 | 23 | 23 | 0 |
| `proximity_indicator.ini` | 1 | 1 | 1 | 0 |
| `random_camera.ini` | 6 | 7 | 7 | 0 |
| `replay_steer_driver.ini` | 1 | 1 | 1 | 0 |
| `scene_dimmer.ini` | 1 | 2 | 2 | 0 |
| `session_info.ini` | 1 | 5 | 5 | 0 |
| `skidmarks.ini` | 1 | 7 | 7 | 0 |
| `sparks.ini` | 1 | 19 | 19 | 0 |
| `sparks_backup.ini` | 1 | 19 | 19 | 0 |
| `telemetry_presets.ini` | 27 | 140 | 135 | 5 |
| `temp_blister.ini` | 2 | 4 | 4 | 0 |
| `track_skins.ini` | 1 | 1 | 1 | 0 |
| `tyre_pieces_grass.ini` | 1 | 19 | 19 | 0 |
| `tyre_smoke.ini` | 2 | 20 | 20 | 0 |
| `tyre_smoke_grass.ini` | 1 | 19 | 19 | 0 |
| `tyres_app.ini` | 1 | 9 | 9 | 0 |
| `vr.ini` | 56 | 60 | 60 | 0 |
| `weather.ini` | 2 | 11 | 11 | 0 |
| **46 fichiers** | **179** | **608** | **603** | **5** |

## Assetto Corsa · valeurs livrées

| Fichier | Sections | Entrées | Clés distinctes par section | Répétitions |
| --- | ---: | ---: | ---: | ---: |
| `assists.ini` | 1 | 14 | 14 | 0 |
| `audio.ini` | 3 | 11 | 11 | 0 |
| `camera_manager.ini` | 3 | 7 | 7 | 0 |
| `camera_onboard.ini` | 4 | 9 | 9 | 0 |
| `controls.ini` | 43 | 187 | 187 | 0 |
| `ff_post_process.ini` | 3 | 5 | 5 | 0 |
| `gameplay.ini` | 13 | 19 | 19 | 0 |
| `launcher.ini` | 4 | 29 | 29 | 0 |
| `oculus.ini` | 2 | 3 | 3 | 0 |
| `openvr.ini` | 1 | 1 | 1 | 0 |
| `python.ini` | 3 | 3 | 3 | 0 |
| `race.ini` | 11 | 43 | 43 | 0 |
| `replay.ini` | 3 | 7 | 7 | 0 |
| `showroom_start.ini` | 5 | 26 | 26 | 0 |
| `time_limited_test.ini` | 1 | 1 | 1 | 0 |
| `trackir.ini` | 1 | 1 | 1 | 0 |
| `triple_screen.ini` | 4 | 10 | 10 | 0 |
| `video.ini` | 8 | 31 | 31 | 0 |
| **18 fichiers** | **113** | **407** | **407** | **0** |

## Assetto Corsa · utilisateur

| Fichier | Sections | Entrées | Clés distinctes par section | Répétitions |
| --- | ---: | ---: | ---: | ---: |
| `acos.ini` | 209 | 638 | 638 | 0 |
| `assists.ini` | 1 | 14 | 14 | 0 |
| `audio.ini` | 4 | 16 | 16 | 0 |
| `camera_manager.ini` | 3 | 7 | 7 | 0 |
| `camera_onboard.ini` | 4 | 9 | 9 | 0 |
| `controls.ini` | 434 | 1184 | 1184 | 0 |
| `exposure.ini` | 1 | 1 | 1 | 0 |
| `ff_post_process.ini` | 3 | 5 | 5 | 0 |
| `gameplay.ini` | 14 | 21 | 21 | 0 |
| `launcher.ini` | 5 | 33 | 33 | 0 |
| `oculus.ini` | 2 | 3 | 3 | 0 |
| `openvr.ini` | 1 | 1 | 1 | 0 |
| `python.ini` | 5 | 5 | 5 | 0 |
| `race.ini` | 18 | 74 | 74 | 0 |
| `race_vao.ini` | 17 | 52 | 52 | 0 |
| `replay.ini` | 3 | 9 | 9 | 0 |
| `showroom_start.ini` | 5 | 26 | 26 | 0 |
| `telemetry_user.ini` | 1 | 1 | 1 | 0 |
| `time_limited_test.ini` | 1 | 1 | 1 | 0 |
| `trackir.ini` | 1 | 1 | 1 | 0 |
| `triple_screen.ini` | 5 | 11 | 11 | 0 |
| `user_ff.ini` | 98 | 98 | 98 | 0 |
| `video.ini` | 9 | 37 | 37 | 0 |
| **23 fichiers** | **844** | **2247** | **2247** | **0** |

## CSP · valeurs livrées

| Fichier | Sections | Entrées | Clés distinctes par section | Répétitions |
| --- | ---: | ---: | ---: | ---: |
| `brakedisc_fx.ini` | 1 | 1 | 1 | 0 |
| `car_instruments.ini` | 4 | 25 | 25 | 0 |
| `chaser_camera.ini` | 5 | 9 | 9 | 0 |
| `chat_shortcuts.ini` | 3 | 23 | 23 | 0 |
| `colorful_shadowing.ini` | 1 | 1 | 1 | 0 |
| `custom_rendering_modes.ini` | 3 | 11 | 11 | 0 |
| `dxgi_tweaks.ini` | 6 | 34 | 34 | 0 |
| `extra_fx.ini` | 12 | 79 | 79 | 0 |
| `fake_shadows_fx.ini` | 1 | 1 | 1 | 0 |
| `ffb_tweaks.ini` | 9 | 29 | 29 | 0 |
| `freer_camera.ini` | 6 | 42 | 42 | 0 |
| `g27_lights.ini` | 2 | 6 | 6 | 0 |
| `gamepad_fx.ini` | 8 | 52 | 52 | 0 |
| `general.ini` | 32 | 261 | 261 | 0 |
| `graphics_adjustments.ini` | 20 | 142 | 142 | 0 |
| `grass_fx.ini` | 9 | 48 | 48 | 0 |
| `gui.ini` | 11 | 81 | 81 | 0 |
| `lighting_fx.ini` | 5 | 58 | 58 | 0 |
| `lua_tools.ini` | 1 | 1 | 1 | 0 |
| `module_lw.ini` | 1 | 1 | 1 | 0 |
| `mumble_plugin.ini` | 1 | 1 | 1 | 0 |
| `music.ini` | 4 | 18 | 18 | 0 |
| `neck.ini` | 14 | 94 | 94 | 0 |
| `new_behaviour.ini` | 13 | 74 | 74 | 0 |
| `nice_screenshots.ini` | 9 | 54 | 54 | 0 |
| `particles_fx.ini` | 18 | 114 | 114 | 0 |
| `rain_fx.ini` | 5 | 24 | 24 | 0 |
| `reflections_fx.ini` | 7 | 12 | 12 | 0 |
| `shadowed_wheels.ini` | 1 | 1 | 1 | 0 |
| `skidmarks_fx.ini` | 5 | 16 | 16 | 0 |
| `small_tweaks.ini` | 14 | 71 | 71 | 0 |
| `smart_mirror.ini` | 16 | 66 | 66 | 0 |
| `smart_shadows.ini` | 7 | 27 | 27 | 0 |
| `spectating.ini` | 1 | 1 | 1 | 0 |
| `splashscreen.ini` | 9 | 43 | 43 | 0 |
| `surfaces_fx.ini` | 3 | 12 | 12 | 0 |
| `taskbar.ini` | 7 | 44 | 44 | 0 |
| `track_adjustments.ini` | 7 | 24 | 24 | 0 |
| `triple_custom.ini` | 6 | 23 | 23 | 0 |
| `tyres_fx.ini` | 11 | 63 | 63 | 0 |
| `vr_tweaks.ini` | 20 | 160 | 159 | 1 |
| `walking_out.ini` | 2 | 6 | 6 | 0 |
| `weather_fx.ini` | 9 | 27 | 27 | 0 |
| `windscreen_fx.ini` | 5 | 13 | 13 | 0 |
| `yebisest.ini` | 0 | 0 | 0 | 0 |
| **45 fichiers** | **334** | **1893** | **1892** | **1** |

## CSP · préférences locales

| Fichier | Sections | Entrées | Clés distinctes par section | Répétitions |
| --- | ---: | ---: | ---: | ---: |
| `car_instruments.ini` | 0 | 0 | 0 | 0 |
| `chaser_camera.ini` | 1 | 1 | 1 | 0 |
| `chat_shortcuts.ini` | 0 | 0 | 0 | 0 |
| `custom_rendering_modes.ini` | 0 | 0 | 0 | 0 |
| `dxgi_tweaks.ini` | 2 | 5 | 5 | 0 |
| `extra_fx.ini` | 2 | 3 | 3 | 0 |
| `ffb_tweaks.ini` | 0 | 0 | 0 | 0 |
| `freer_camera.ini` | 0 | 0 | 0 | 0 |
| `g27_lights.ini` | 0 | 0 | 0 | 0 |
| `gamepad_fx.ini` | 0 | 0 | 0 | 0 |
| `general.ini` | 19 | 84 | 84 | 0 |
| `graphics_adjustments.ini` | 5 | 14 | 14 | 0 |
| `grass_fx.ini` | 1 | 1 | 1 | 0 |
| `gui.ini` | 1 | 1 | 1 | 0 |
| `lighting_fx.ini` | 2 | 2 | 2 | 0 |
| `music.ini` | 0 | 0 | 0 | 0 |
| `neck.ini` | 1 | 1 | 1 | 0 |
| `new_behaviour.ini` | 4 | 5 | 5 | 0 |
| `nice_screenshots.ini` | 0 | 0 | 0 | 0 |
| `particles_fx.ini` | 14 | 54 | 54 | 0 |
| `rain_fx.ini` | 1 | 1 | 1 | 0 |
| `reflections_fx.ini` | 5 | 8 | 8 | 0 |
| `skidmarks_fx.ini` | 0 | 0 | 0 | 0 |
| `small_tweaks.ini` | 0 | 0 | 0 | 0 |
| `smart_mirror.ini` | 2 | 4 | 4 | 0 |
| `smart_shadows.ini` | 1 | 2 | 2 | 0 |
| `splashscreen.ini` | 0 | 0 | 0 | 0 |
| `surfaces_fx.ini` | 0 | 0 | 0 | 0 |
| `taskbar.ini` | 0 | 0 | 0 | 0 |
| `track_adjustments.ini` | 0 | 0 | 0 | 0 |
| `triple_custom.ini` | 0 | 0 | 0 | 0 |
| `tyres_fx.ini` | 0 | 0 | 0 | 0 |
| `vr_tweaks.ini` | 0 | 0 | 0 | 0 |
| `weather_fx.ini` | 6 | 10 | 10 | 0 |
| `window_position.ini` | 0 | 0 | 0 | 0 |
| `windscreen_fx.ini` | 1 | 1 | 1 | 0 |
| `yebisest.ini` | 1 | 1 | 1 | 0 |
| **37 fichiers** | **69** | **198** | **198** | **0** |
