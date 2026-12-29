"""Inventaire local AC/CSP en lecture seule. Aucune valeur libre ou donnée de compte affichée."""
from __future__ import annotations

import argparse
import hashlib
import json
from zipfile import ZipFile, BadZipFile
import re
from collections import Counter
from decimal import Decimal
from pathlib import Path

APP = Path(__file__).resolve().parents[1]
NUMERIC = re.compile(r"[+-]?(?:\d+(?:\.\d*)?|\.\d+)")
KEY = re.compile(r"[\w.:-]+")


def rows(path: Path):
    if not path.is_file():
        return
    yield from parse_rows(path.read_bytes())


def parse_rows(data: bytes):
    section = ""
    for raw in data.decode("utf-8-sig", "replace").splitlines():
        head, _, description = raw.partition(";")
        line = head.strip()
        if line.startswith("[") and "]" in line:
            section = line[1:line.index("]")].strip().upper()
        elif "=" in line and not line.startswith(("#", "//")):
            key, value = line.split("=", 1)
            key = key.strip().upper()
            if KEY.fullmatch(key):
                yield (section, key), value.strip(), description


def settings(path: Path):
    for key, value, _ in rows(path):
        yield key, value


def configs(folder: Path, csp=False):
    for path in sorted(folder.glob("*.ini")):
        if csp and path.name.lower().startswith("data_"):
            continue
        if not path.is_symlink() and path.is_file():
            yield path


def inventory(label: str, folder: Path, csp=False, details=False):
    # Les catalogues data_*.ini ne sont pas des options de CSP.
    files = sections = entries = duplicates = 0
    if details:
        print(f"\n## {label}\n")
        print("| Fichier | Sections | Entrées | Clés distinctes par section | Répétitions |")
        print("| --- | ---: | ---: | ---: | ---: |")
    for path in configs(folder, csp):
        keys = [k for k, _ in settings(path) if k[0] != "ℹ"]
        distinct = len(set(keys))
        groups = len({s for s, _ in keys})
        repeated = len(keys) - distinct
        if details:
            name = path.name if re.fullmatch(r"[a-zA-Z0-9._-]+", path.name) else "fichier personnalisé"
            print(f"| \x60{name}\x60 | {groups} | {len(keys)} | {distinct} | {repeated} |")
        sections += groups
        entries += len(keys)
        duplicates += repeated
        files += 1
    if details:
        print(f"| **{files} fichiers** | **{sections}** | **{entries}** | **{entries-duplicates}** | **{duplicates}** |")
    else:
        print(label, "INI", files, "sections", sections, "entries", entries, "repeated", duplicates)


def installation_inventory(system: Path, cfg: Path, ext: Path, details=False):
    if details:
        print("# Inventaire local des réglages d’Assetto Corsa et de CSP\n")
        print("Lecture des fichiers INI directement dans les cinq dossiers de configuration. "
              "Les catalogues data_*.ini de CSP et ses sections d’information sont exclus. "
              "Une répétition désigne une clé présente plusieurs fois dans une même section logique. "
              "Le décompte ne permet pas de déduire la valeur retenue par le moteur.\n")
        print("Les profils, identifiants, touches, valeurs et chemins personnels restent sur le poste. "
              "La commande python -B tools/audit_installation.py --documents DOSSIER_AC --inventory "
              "régénère ce tableau sans modifier les configurations.")
    inventory("Assetto Corsa · système", system, False, details)
    inventory("Assetto Corsa · valeurs livrées", system.parents[1] / "cfg", False, details)
    inventory("Assetto Corsa · utilisateur", cfg, False, details)
    inventory("CSP · valeurs livrées", ext, True, details)
    inventory("CSP · préférences locales", cfg / "extension", True, details)


def check_options(ext: Path, user: Path):
    # CM PythonAppConfigValue et PythonAppConfigRangeValue. Une plage peut inclure
    # une unité ou un coefficient pour l'affichage. Conserver les bornes brutes.
    # Ignorer les bornes calculées par référence à une autre option.
    numeric_range = re.compile(r"(?:^|;)\s*from\s+(-?\d+(?:\.\d*)?)(?: ?[^\s;,]+)?\s+to\s+"
                               r"(-?\d+(?:\.\d*)?)(?=,|;|\s|$)", re.I)
    boolean = re.compile(r"(?:^|;)\s*(?:1 or 0|0 or 1)\s*(?:;|$)", re.I)
    count = Counter()
    for path in configs(ext, True):
        overrides = dict(settings(user / path.name))
        for name, value, comment in rows(path):
            if name[0] == "ℹ":
                continue
            bounds = numeric_range.search(comment)
            flag = boolean.search(comment)
            custom = name in overrides
            if custom:
                count["overrides"] += 1
            if not (bounds or flag):
                continue
            raw = overrides.get(name, value)
            if not NUMERIC.fullmatch(raw):
                count["uninterpreted"] += 1
                continue
            val = Decimal(raw)
            if flag:
                count["on_off"] += 1
                ok = val in (0, 1)
            else:
                lo, hi = Decimal(bounds[1]), Decimal(bounds[2])
                count["ranges"] += 1
                ok = min(lo, hi) <= val <= max(lo, hi)
            if custom:
                count["tested_overrides"] += 1
            if not ok:
                count["review"] += 1
                print("CSP review", path.name, *name, "override" if custom else "default")
    print("CSP checks", dict(count))


def show(label, entries, section, keys, overrides=None):
    overrides = overrides or {}
    fields = []
    for key in keys.split():
        name = (section, key)
        value = overrides.get(name, entries.get(name, ""))
        if NUMERIC.fullmatch(value):
            fields.append(f"{key}={value}{'*' if name in overrides else ''}")
    if fields:
        print(label, section, *fields)


def native_rules():
    # Valeurs représentables dans l'interface CM publique. Les réglages de mods
    # et les versions plus récentes peuvent dépasser ces plages légitimement.
    checks = {}

    def add(file, section, names, bounds=None, *, allowed=None):
        for name in names.split():
            checks[file, section, name] = (bounds, allowed)

    a, g, v, t = "assists", "gameplay", "video", "assetto_corsa"
    add(a, "ASSISTS", "IDEAL_LINE AUTO_BLIP AUTO_BRAKE AUTO_SHIFTER AUTO_CLUTCH VISUALDAMAGE TYRE_BLANKETS")
    add(a, "ASSISTS", "ABS TRACTION_CONTROL", allowed=(0, 1, 2))
    add(a, "ASSISTS", "STABILITY_CONTROL DAMAGE", (0, 100))
    add(a, "ASSISTS", "FUEL_RATE", (0, 50))
    add(a, "ASSISTS", "TYRE_WEAR", (0, 5))
    add(a, "ASSISTS", "SLIPSTREAM", (0, 10))
    for section, key in [("OPTIONS", "USE_MPH"), ("PYTHON", "ENABLE_PYTHON"), ("TIME_DIFFERENCE", "IS_ACTIVE"),
                         ("DAMAGE_DISPLAYER", "IS_ACTIVE"), ("OVERLAY_LEADERBOARD", "ACTIVE"),
                         ("VIRTUAL_MIRROR", "ACTIVE"), ("DRIVER_NAME_DISPLAYER", "IS_ACTIVE"),
                         ("GUI", "ALLOW_OVERLAPPING_FORMS"), ("DOWNSHIFT_PROTECTION_NOTIFICATION", "ACTIVE")]:
        add(g, section, key)
    add(g, "STEER_ANIMATION", "MAX_DEGREES", (0, 1200))
    add(v, "VIDEO", "WIDTH HEIGHT", (0, 131072))
    add(v, "VIDEO", "FULLSCREEN VSYNC")
    add(v, "VIDEO", "AASAMPLES", allowed=(1, 2, 4, 8))
    add(v, "VIDEO", "ANISOTROPIC", allowed=(0, 2, 4, 8, 16))
    add(v, "VIDEO", "SHADOW_MAP_SIZE", allowed=(-1, 32, 64, 128, 256, 512, 1024, 2048, 3072, 4096, 6144, 8192))
    add(v, "ASSETTOCORSA", "HIDE_ARMS HIDE_STEER LOCK_STEER")
    add(v, "ASSETTOCORSA", "WORLD_DETAIL", allowed=range(6))
    add(v, "EFFECTS", "RENDER_SMOKE_IN_MIRROR")
    add(v, "EFFECTS", "MOTION_BLUR", (0, 12))
    add(v, "EFFECTS", "SMOKE", allowed=range(6))
    add(v, "POST_PROCESS", "ENABLED RAYS_OF_GOD FXAA HEAT_SHIMMER")
    add(v, "POST_PROCESS", "QUALITY GLARE DOF", allowed=range(6))
    add(v, "SATURATION", "LEVEL", (0, 400))
    add(v, "MIRROR", "HQ")
    for section in ("MIRROR", "CUBEMAP"):
        add(v, section, "SIZE", allowed=(0, 256, 512, 1024, 2048))
    add(v, "CUBEMAP", "FARPLANE", (0, 10000))
    add(v, "CUBEMAP", "FACES_PER_FRAME", allowed=range(7))
    add(t, "AC_APPS", "ENABLE_DEV_APPS")
    add(t, "CAMERA", "ALLOW_FREE_CAMERA")
    add(t, "LOG", "SUPPRESS")
    add(t, "DRIVER", "HIDE")
    add(t, "ASSETTO_CORSA", "SIMULATION_VALUE", (0, 1))
    add(t, "MIRRORS", "FOV", (1, 180))
    add(t, "MIRRORS", "FAR_PLANE", (10, 2000))
    add(t, "SOFT_LOCK", "ENABLED")
    add(t, "VR", "ENABLE_CAMERA_SHAKE")
    add(t, "FF_EXPERIMENTAL", "ENABLE_GYRO")
    add(t, "FF_EXPERIMENTAL", "DAMPER_MIN_LEVEL DAMPER_GAIN", (0, 1))
    add(t, "LOW_SPEED_FF", "MIN_VALUE", (0, 1))
    return checks


def check_native(system: Path, cfg: Path):
    checks = native_rules()
    for name, folder in (("system", system), ("factory", system.parents[1] / "cfg"), ("local", cfg)):
        count = Counter()
        for file in sorted({k[0] for k in checks}):
            if (file == "assetto_corsa") != (name == "system"):
                continue
            for (section, key), raw in settings(folder / (file + ".ini")):
                rule = checks.get((file, section, key))
                if not rule:
                    continue
                bounds, allowed = rule
                if not NUMERIC.fullmatch(raw):
                    count["uninterpreted"] += 1
                    continue
                val = Decimal(raw)
                if allowed is not None:
                    count["enum"] += 1
                    ok = val in allowed
                elif bounds is not None:
                    count["range"] += 1
                    ok = bounds[0] <= val <= bounds[1]
                else:
                    count["boolean"] += 1
                    ok = val in (0, 1)
                if not ok:
                    count["review"] += 1
                    print("CM range review", name, file, section, key)
        print("CM range checks", name, dict(count))


def driver_settings(cfg: Path):
    race = dict(settings(cfg / "race.ini"))
    show("AC", race, "RACE", "AI_LEVEL AI_AGGRESSION CARS PENALTIES RACE_LAPS FIXED_SETUP")
    show("AC", race, "LAP_INVALIDATOR", "ALLOWED_TYRES_OUT")
    for field in ("AI_LEVEL", "AI_AGGRESSION", "AI_CONTROLLED"):
        vals = [float(v) for (s, k), v in race.items()
                if k == field and re.fullmatch(r"CAR_[1-9]\d*", s) and NUMERIC.fullmatch(v)]
        if vals:
            print("AC opponents", field, len(vals), min(vals), max(vals))
    show("AC", dict(settings(cfg / "assists.ini")), "ASSISTS",
         "IDEAL_LINE AUTO_BLIP AUTO_BRAKE AUTO_SHIFTER ABS TRACTION_CONTROL AUTO_CLUTCH "
         "STABILITY_CONTROL DAMAGE FUEL_RATE TYRE_WEAR TYRE_BLANKETS SLIPSTREAM")
    video = dict(settings(cfg / "video.ini"))
    show("AC", video, "VIDEO", "WIDTH HEIGHT FULLSCREEN REFRESH VSYNC AASAMPLES FPS_CAP_MS")
    cap = video.get(("VIDEO", "FPS_CAP_MS"), "")
    if NUMERIC.fullmatch(cap):
        ms = Decimal(cap)
        print("CM native FPS limit", "off" if abs(ms) < Decimal("0.1") else round(1000 / ms))
    show("AC", dict(settings(cfg / "gameplay.ini")), "OPTIONS", "USE_MPH")
    show("AC", dict(settings(cfg / "triple_screen.ini")), "TRIPLE_SCREEN", "ACTIVE")
    show("AC", race, "DYNAMIC_TRACK", "LAP_GAIN RANDOMNESS SESSION_START SESSION_TRANSFER")
    show("AC", race, "TEMPERATURE", "AMBIENT ROAD")
    show("AC", race, "WIND", "SPEED_KMH_MIN SPEED_KMH_MAX")
    show("AC", video, "POST_PROCESS", "ENABLED QUALITY")


def csp_settings(ext: Path, override: Path):
    def module(name, options):
        defaults = dict(settings(ext / f"{name}.ini"))
        custom = dict(settings(override / f"{name}.ini"))
        for section, keys in options.items():
            show(name, defaults, section, keys, custom)

    module("new_behaviour", {
        "BASIC": "ENABLED",
        "AI_SPLINES": "ALT_GRID ALT_DRAG_SPLINE CACHE_PAYLOADS SAFE_NORMALS_RAYCASTING FIX_REVERSED "
                      "LINEAR_METADATA_FOR_LARGE_SPLINES",
        "AI_TWEAKS": "NEW_LATERAL_GRIP_ESTIMATION FIX_GRIP_MULT FIX_SHORT_AXLE FIX_SHORT_AXLE_TRACK "
                     "FIX_LOW_LEVEL START_REDUCE_REDLINING START_STRAIGHTEN_TRAJECTORY ACT_IMPATIENT "
                     "TRAJECTORIES_FOR_DUMMIES CAUTIOUS_STEERING REMOVE_STEER_LOOKAHEAD_SPEED_LIMIT "
                     "FIX_UPSHIFT_THRESHOLD FIX_DOWNSHIFT_THRESHOLD ADJUST_SHIFTING_FOR_SLOW "
                     "STOP_TELEPORTING_STUCK NEW_AI_SMOOTHING REDUCE_STABILIZATION",
        "AI_FLOOD": "ENABLED MIN_TRACK_LENGTH MIN_DISTANCE_TO_AI PUSH_SPEED",
        "AI_RACE_COOLDOWN": "ENABLED TIME_LIMIT_MIN LIMITER SPEED_LIMIT",
        "AI_RACE_RETIREMENT": "REJOIN PIT_WITH_DAMAGE TELEPORT_WITH_DAMAGE",
        "AI_RACE_RUBBERBANDING": "ENABLED",
        "AI2": "ENABLED",
        "CUSTOM_AI": "ENABLED",
        "WRONG_WAY": "ALLOW_IN_PRACTICE ALLOW_IN_TRACKDAY",
    })
    module("general", {
        "BASIC": "ENABLED",
        "DEV": "SILENT_LUA",
        "OPTIMIZATIONS_CPU": "USE_CHUNKS LIMIT_AUDIO_FOR_OTHER_CARS POSTPONABLE_OPTIONALS HYPERTHREADING_FIX",
        "NEW_KN5_LOADER": "SHARED_MATERIALS SHARED_MESHES COMPRESSED_MESHES SKIP_OVERLY_DETAILED "
                          "STRIP_PHYSICS_DATA LAZY_TEXTURES_LOADING KN5_STREAMING",
        "PHYSICS_EXPERIMENTS": "PRECISE_TRANSPONDER ARM_FIRST_LAP EXTENDED_PHYSICS POSTPONE_WALLS_INIT "
                               "EQUALIZE_PITS_CHECK OPTIMIZE_COLLIDERS",
        "APPS": "ENABLE_CACHE CUSTOM_ERRORS_HANDLING CUSTOM_ERRORS_HANDLING_MESSAGES WRAP_HOOKS",
    })
    for name in ("lua_tools", "gui", "taskbar", "track_adjustments", "graphics_adjustments",
                 "weather_fx", "rain_fx", "grass_fx", "extra_fx", "lighting_fx", "surfaces_fx"):
        module(name, {"BASIC": "ENABLED"})


def track_inventory(tracks: Path):
    totals = Counter()
    types = Counter()
    for circuit in tracks.iterdir():
        if not circuit.is_dir() or circuit.is_symlink() or circuit.is_junction():
            continue
        dirs = [circuit] if (circuit / "ui/ui_track.json").is_file() else []
        for ui in circuit.glob("ui/*/ui_track.json"):
            layout = circuit / ui.parent.name
            if layout.is_dir() and not layout.is_symlink() and not layout.is_junction():
                dirs.append(layout)
        for directory in dirs:
            totals["layouts"] += 1
            for key in ("ai/fast_lane.ai", "ai/pit_lane.ai", "data/ideal_line.ai", "data/ai_hints.ini",
                        "data/drs_zones.ini", "data/surfaces.ini", "data/sections.ini", "ai/fast_lane.ai.candidate",
                        "ai/pit_lane.ai.candidate", "ai/fast_lane_payloads.bin", "ai/pit_lane_payloads.bin"):
                if (directory / key).is_file():
                    totals[key] += 1
            for (section, key), _ in settings(directory / "data/ai_hints.ini"):
                if key == "START":
                    kind = re.sub(r"_\d+$", "", section)
                    types[kind if kind in {"HINT", "DANGER", "BRAKEHINT", "MAXSPEED", "MAX_SPEED",
                                           "ULTRA_DANGER", "GEAR", "SHIFT"} else "other"] += 1
    print("track files", dict(totals))
    print("hint START fields", dict(types))


SDK = "extension/internal/lua-sdk/ac_apps/lib.lua"
SIM_FIELDS = {
    "StateSim": "carsCount isOnlineRace isReplayActive customAISplinesAllowed pitsSpeedLimit speedLimitKmh "
                "isPaused currentSessionIndex trackLengthM isAltOnlineRace isPitsSpeedLimiterForced "
                "isShowroomMode isPreviewsGenerationMode",
    "StateCar": "previousLapTimeMs lastLapCutsCount isLastLapValid isLapValid wheelsOutside lapCutsCount "
                "steer steerLock lapCount speedKmh isAIControlled isUserControlled isActive isConnected "
                "physicsAvailable brake gas collidedWith isInPit isInPitlane lapTimeMs position racePosition "
                "splinePosition pitTransform",
}


def signatures(text):
    return dict(re.findall(r"^function ([\w.:]+)\(([^)]*)\)", text, re.M))


def module_values(data: bytes):
    return {name: v for name, v, _ in parse_rows(data) if name[0] != "ℹ"}


def patch_settings(archive: ZipFile, root: Path, label: str):
    installed = {f.name: module_values(f.read_bytes()) for f in configs(root, True)}
    old = {}
    for item in archive.infolist():
        m = re.search(r"(?:^|/)extension/config/([\w.-]+\.ini)$", item.filename)
        if m and not m[1].startswith("data_") and 0 < item.file_size <= 2_000_000:
            old[m[1]] = module_values(archive.read(item))
    rows_old = {(f, *k): v for f, values in old.items() for k, v in values.items()}
    rows_now = {(f, *k): v for f, values in installed.items() for k, v in values.items()}
    added = rows_now.keys() - rows_old.keys()
    removed = rows_old.keys() - rows_now.keys()
    changed = {k for k in rows_old.keys() & rows_now.keys() if rows_old[k] != rows_now[k]}
    print(label, "vs installed", "INI", len(old), "keys", len(rows_old), "added", len(added),
          "removed", len(removed), "different", len(changed))
    print("CSP modules now only", sorted(installed.keys() - old.keys()),
          "archive only", sorted(old.keys() - installed.keys()))
    for kind, delta in (("added", added), ("removed", removed), ("different", changed)):
        keys = sorted(s + "." + k for f, s, k in delta if f == "new_behaviour.ini"
                      and re.fullmatch(r"[A-Z0-9_]+", s) and KEY.fullmatch(k))
        if keys:
            print("CSP AI", kind, len(keys), *keys)


def check_sdk(game: Path, cache: Path | None):
    sdk = game / SDK
    if not sdk.is_file():
        print("SDK absent")
        return
    files = [APP / "WHK_AILineStudio.lua", *(APP / "src").rglob("*.lua")]
    code = "\n".join(re.sub(r"--.*", "", path.read_text("utf-8-sig"))
                     for path in files if "i18n" not in path.parts)
    symbols = set(re.findall(r"(?<![\w.])(?:ac|physics|render|web|ui)\.[A-Za-z_]\w*", code))
    symbols -= {"ui.editor", "ui.name"}
    members = set(re.findall(r"(?<![\w.])(?:ac|render|ui)\.[A-Z]\w+\.\w+", code))
    installed = sdk.read_bytes()
    reference = signatures(installed.decode("utf-8-sig"))
    methods = set(re.findall(r":(\w+)\(", code))
    used = {k for k in reference if (k.startswith(("_ac_GeometryShot:", "_ui_ExtraCanvas:", "mat4x4:"))
                                    and k.split(":")[-1] in methods)}
    print("SDK symbols", len(symbols), "members", len(members), "methods", len(used),
          "fields", sum(len(v.split()) for v in SIM_FIELDS.values()))

    def compare(label, data):
        text = data.decode("utf-8-sig")
        names = set(re.findall(r"\b(?:ac|physics|render|web|ui)\.\w+(?:\.\w+)?", text))
        names.update(".".join(x.split(".")[:2]) for x in list(names))
        declared = signatures(text)
        fields = set()
        current = None
        for line in text.splitlines():
            if line.startswith("---@class "):
                current = line.split()[1]
            elif current and line.startswith("---@field "):
                fields.add(current + "." + line.split()[1])
        absent = (symbols | members) - names
        absent.update(used - declared.keys())
        absent.update("ac." + cls + "." + f for cls, values in SIM_FIELDS.items() for f in values.split()
                      if "ac." + cls + "." + f not in fields)
        changed = sorted(k for k in symbols | members | used if k in declared and k in reference
                         and reference[k] != declared[k])
        print(label, hashlib.sha256(data).hexdigest()[:16], "absent", sorted(absent),
              "signature changes", changed, "same SDK bytes", data == installed)

    compare("SDK installed", installed)
    if cache is None:
        return
    versions = cache / "Manifest.json"
    if versions.is_file() and versions.stat().st_size <= 8_000_000:
        for entry in json.loads(versions.read_text("utf-8-sig")):
            version, build = str(entry.get("version")), str(entry.get("build"))
            if re.fullmatch(r"\d+\.\d+\.\d+", version) and build.isdigit():
                tags = [x for x in entry.get("tags", []) if x in {"recommended", "buggy", "untested"}]
                print("CM manifest", version, build, *tags)
    for path in configs_zip(cache):
        try:
            with ZipFile(path) as patch:
                patch_settings(patch, game / "extension/config", path.stem)
                found = [i for i in patch.infolist() if i.filename == SDK or i.filename.endswith("/" + SDK)]
                if len(found) == 1 and 0 < found[0].file_size < 8_000_000:
                    compare(path.stem, patch.read(found[0]))
                else:
                    print(path.stem, "SDK unavailable")
        except (BadZipFile, UnicodeError, OSError):
            print(path.stem, "unreadable")


def configs_zip(cache: Path):
    # Ne lire que les SDK en clair de versions présentes. Aucune extraction ni exécution.
    for path in sorted(cache.glob("patch-*.zip")):
        if not path.is_symlink() and re.fullmatch(r"patch-\d+\.\d+\.\d+(?:-preview\d+)?\.zip", path.name):
            yield path


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--game", type=Path, default=APP.parents[2])
    parser.add_argument("--documents", type=Path, required=True, help="Documents/Assetto Corsa")
    parser.add_argument("--inventory", action="store_true", help="Tableaux Markdown par fichier, sans valeurs")
    parser.add_argument("--cm-patch", type=Path, help="Cache Temporary/Patch de Content Manager")
    args = parser.parse_args()
    system = args.game / "system/cfg"
    cfg = args.documents / "cfg"
    ext = args.game / "extension/config"
    if not (system / "assetto_corsa.ini").is_file() or not cfg.is_dir():
        parser.error("Dossier du jeu ou des paramètres introuvable")
    installation_inventory(system, cfg, ext, args.inventory)
    if args.inventory:
        return
    check_native(system, cfg)
    check_options(ext, cfg / "extension")
    ac = dict(settings(system / "assetto_corsa.ini"))
    for section in ("AC_APPS", "ASSETTO_CORSA", "TELEMETRY", "PHYSICS_THREADING"):
        show("AC", ac, section, "ENABLE_DEV_APPS DEBUG_AI THREADS")
    show("AC", dict(settings(system / "pitstop.ini")), "SETTINGS", "AUTO_APP_ON_PITLANE STAY_IN_CAR")
    driver_settings(cfg)
    print("* = override in user CSP file")
    csp_settings(ext, cfg / "extension")
    track_inventory(args.game / "content/tracks")
    check_sdk(args.game, args.cm_patch)


if __name__ == "__main__":
    main()
