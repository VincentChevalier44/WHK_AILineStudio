"""Build the English CSP app and separate translation assets. Offline only."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import subprocess
import tempfile
from zipfile import ZIP_DEFLATED, ZipFile, ZipInfo

ROOT = Path(__file__).resolve().parents[1]
APP = "WHK_AILineStudio"
FONTS = {
    "barlow": ["Barlow-Regular", "Barlow-SemiBold"],
    "barlow-condensed": ["BarlowCondensed-Bold", "BarlowCondensed-ExtraBoldItalic"],
    "jetbrains-mono": ["JetBrainsMono-Regular"],
}


def current_version():
    manifest = (ROOT / "manifest.ini").read_text(encoding="utf-8")
    info = (ROOT / "src/core/app_info.lua").read_text(encoding="utf-8")
    versions = re.findall(r"(?m)^VERSION[ \t]*=[ \t]*((?:Beta )?\d+\.\d+\.\d+)[ \t]*$", manifest)
    if len(versions) != 1 or re.findall(r"(?m)^M\.VERSION\s*=\s*'([^']+)'", info) != versions:
        raise ValueError("Missing or conflicting package versions")
    label = versions[0]
    return label[5:] + "-beta" if label.startswith("Beta ") else label


def checksum(path):
    digest = hashlib.sha256(path.read_bytes()).hexdigest()
    Path(str(path) + ".sha256").write_bytes(f"{digest}  {path.name}\n".encode())
    print(path.relative_to(ROOT), path.stat().st_size, "bytes")


def build_language(code, name, version):
    # Only the translation tables are evaluated to flatten them into JSON.
    data = subprocess.check_output(
        ["luajit", "tools/language.lua", code], cwd=ROOT
    )
    pack = dict(lang=code, name=name, version=version, strings=json.loads(data))
    # Exact French development releases. Never replace an edited pack on startup.
    if code == "fr" and version.startswith("1."):
        pack["supersedes"] = [
            "b01544508046bd665717d85211db51985536b1824d2cc2b6f42c2522b77d7b6a",
            "461875833fe3d6d1cdb7468a097e69b8c7a493f8020514a74fa18fa02b09eacf",
            "92c74c004c2820858d8bd922a8da7583d986fdcb0ff44fdd3bb159206278429b",
            "5869a24f335922756020904f9fb73fcc588763a828b41a2838d4a61925949139",
            "86b727c748777411d77e271a331270871b77c996eb91169b82d337a185c62795",
            "eb73a089cc4716aa0971cae7e3b0203103a31b2c844ff9bd878289adbd247e9b",
            "edc46d3fc82c5ec78f867cc2f5d4172b08a40462634022660036f6fa346cb3bc",
            "6ea1ca70b3a2d00dcb80878f8efaf97adfe1a44eb434058cdb873e748efef341",
        ]
    folder = ROOT / "languages"
    folder.mkdir(exist_ok=True)
    file = folder / f"{APP}-{code}-{version}.json"
    file.write_bytes(json.dumps(pack, ensure_ascii=False, sort_keys=True,
                                separators=(",", ":")).encode())
    checksum(file)


# Blank only standalone development comments. Preserve line numbers for CSP logs,
# all notices, directives, executable lines and data. A comment-like line inside a
# Lua string must never silently change the program. Compare both compiled chunks.
COMMENT = re.compile(rb"(?im)^[ \t]*--(?![ \t]*(?:\[|[!#$]|copyright|licen[cs]e|spdx))[^\r\n]*")


def release_text(data):
    return COMMENT.sub(b"", data)


def compile_check(files, compact):
    # Load binary inputs from disk to keep Windows text mode out of the comparison.
    # Both functions are compiled with the same chunk name and full debug information.
    script = """
local f = assert(io.open('pairs.bin','rb'))
while true do
  local path = f:read('*l')
  if not path then break end
  local a,b = tonumber(f:read('*l')), tonumber(f:read('*l'))
  local original = assert(loadstring(f:read(a), '@'..path))
  local candidate = assert(loadstring(f:read(b), '@'..path))
  assert(string.dump(original)==string.dump(candidate), 'Lua code or line data changed: '..path)
end
f:close()
"""
    with tempfile.TemporaryDirectory(prefix="whk-compile-") as tmp:
        with (Path(tmp) / "pairs.bin").open("wb") as stream:
            for path, data in files.items():
                if path.endswith(".lua"):
                    candidate = compact[path]
                    stream.write(f"{path}\n{len(data)}\n{len(candidate)}\n".encode())
                    stream.write(data)
                    stream.write(candidate)
        subprocess.run(["luajit", "-e", script], cwd=tmp, check=True)


def build_app(version, repo):
    src = ROOT / "src"
    # La notice des licences tierces (licence MIT de Track Line Editor) accompagne le code repris.
    names = ["manifest.ini", "icon.png", APP + ".lua", "THIRD_PARTY_NOTICES.txt"]
    # Keep temporary files, other translations and non-runtime material out of the app.
    names.append("src/i18n/init.lua")
    for folder in ("core", "game", "ui", "i18n/en"):
        for path in (src / folder).rglob("*.lua"):
            rel = path.relative_to(ROOT).as_posix()
            if not re.fullmatch(r"src/(?:[A-Za-z0-9_]+/)+[A-Za-z0-9_]+[.]lua", rel):
                raise ValueError(f"Unexpected Lua path: {rel}")
            names.append(rel)
    for folder, faces in FONTS.items():
        base = f"assets/fonts/{folder}/"
        names.append(base + "OFL.txt")
        names.extend(base + face + ".ttf" for face in faces)
    if len(names) != len({name.casefold() for name in names}):
        raise ValueError("Case-insensitive filename collision")
    files = {}
    for name in sorted(names):
        source = ROOT / name
        if not source.resolve(strict=True).is_relative_to(ROOT):
            raise ValueError(f"File outside the application: {name}")
        files[name] = source.read_bytes()
    if repo:
        if not re.fullmatch(r"[a-zA-Z0-9_-]+/[a-zA-Z0-9_.-]+", repo) or ".." in repo:
            raise ValueError("Expected owner/repository")
        key = "src/core/langpacks.lua"
        if files[key].count(b"M.REPO = ''") != 1:
            raise ValueError("Missing or ambiguous languages repository setting")
        files[key] = files[key].replace(b"M.REPO = ''", f"M.REPO = '{repo}'".encode(), 1)
    compact = {p: release_text(data) if p.endswith(".lua") else data for p, data in files.items()}
    unique = {}
    for name, data in compact.items():
        if name.endswith(".lua"):
            digest = hashlib.sha256(data).digest()
            if digest in unique:
                raise ValueError(f"Duplicate Lua modules: {unique[digest]} and {name}")
            unique[digest] = name
    compile_check(files, compact)
    directory = ROOT / "dist"
    directory.mkdir(exist_ok=True)
    file = directory / f"{APP}-{version}.zip"
    temporary = file.with_suffix(".zip.tmp")
    with ZipFile(temporary, "w") as archive:
        for path, data in compact.items():
            entry = ZipInfo(f"apps/lua/{APP}/{path}")
            entry.external_attr = 0o100644 << 16
            archive.writestr(entry, data, compress_type=ZIP_DEFLATED, compresslevel=9)
    with ZipFile(temporary) as archive:
        if archive.testzip() is not None or len(archive.infolist()) != len(files):
            raise ValueError("Incomplete ZIP")
    temporary.replace(file)
    checksum(file)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--languages-repo", default="")
    version = current_version()
    parser.add_argument("--fr-version", default=version.split("-")[0])
    args = parser.parse_args()
    if len(args.fr_version) > 32 or not re.fullmatch(r"[0-9]+[.][0-9]+[.][0-9]+", args.fr_version):
        parser.error("Expected x.y.z for --fr-version")
    build_app(version, args.languages_repo)
    build_language("fr", "Français", args.fr_version)
