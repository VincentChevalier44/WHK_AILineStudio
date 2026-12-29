"""Check the generated files, then exercise the extracted app with a simulated CSP."""
import argparse
import hashlib
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
from zipfile import ZipFile

from package import APP, ROOT, FONTS, current_version, release_text, compile_check


def check(condition, message):
    if not condition:
        raise ValueError(message)


def verify_digest(path):
    digest = hashlib.sha256(path.read_bytes()).hexdigest()
    check(Path(str(path) + ".sha256").read_bytes() == f"{digest}  {path.name}\n".encode(), path)


def verify(path, language, repo, folder):
    verify_digest(path)
    verify_digest(language)
    prefix = f"apps/lua/{APP}/"
    expected = {"manifest.ini", APP + ".lua", "icon.png", "THIRD_PARTY_NOTICES.txt"}
    for lua in (ROOT / "src").rglob("*.lua"):
        name = lua.relative_to(ROOT).as_posix()
        if not name.startswith("src/i18n/") or name.startswith("src/i18n/en/") or name == "src/i18n/init.lua":
            expected.add(name)
    for family, faces in FONTS.items():
        expected.add(f"assets/fonts/{family}/OFL.txt")
        expected.update(f"assets/fonts/{family}/{face}.ttf" for face in faces)
    with ZipFile(path) as z:
        names = z.namelist()
        check(len(names) == len(set(n.casefold() for n in names)), "Duplicate entry")
        targets = {prefix + f for f in expected}
        check(set(names) == targets, sorted(targets.symmetric_difference(names)))
        check(z.testzip() is None, "CRC")
        sources, archived = {}, {}
        for entry in names:
            rel = entry[len(prefix):]
            data = (ROOT / rel).read_bytes()
            if rel == "src/core/langpacks.lua" and repo:
                data = data.replace(b"M.REPO = ''", f"M.REPO = '{repo}'".encode(), 1)
            sources[rel], archived[rel] = data, z.read(entry)
            check((release_text(data) if rel.endswith(".lua") else data) == archived[rel], rel)
        compile_check(sources, archived)
        z.extractall(folder)
    app = folder / prefix
    (app / "tests").mkdir()
    for name in ("mockfs.lua", "fakecsp.lua", "synth.lua"):
        shutil.copyfile(ROOT / "tests" / name, app / "tests" / name)
    compile_lua = "for p in io.lines() do assert(loadfile(p)) end"
    subprocess.run(["luajit", "-e", compile_lua], cwd=app, text=True, check=True,
                   input="".join(f + "\n" for f in expected if f.endswith(".lua")))
    subprocess.run(["luajit", ROOT / "tools/check_release.lua", language, repo], cwd=app, check=True)
    print(path.name, len(names), "entries,", path.stat().st_size, "bytes", flush=True)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--languages-repo", default="")
    version = current_version()
    parser.add_argument("--fr-version", default=version.split("-")[0])
    args = parser.parse_args()
    archive = Path("dist") / f"{APP}-{version}.zip"
    language = Path("languages") / f"{APP}-fr-{args.fr_version}.json"
    with tempfile.TemporaryDirectory(prefix="whk-verify-") as tmp:
        base = Path(tmp)
        verify(ROOT / archive, ROOT / language, args.languages_repo, base / "installed")
        stage = base / "stage"
        for name in ("src", "assets/fonts"):
            shutil.copytree(ROOT / name, stage / name)
        (stage / "tools").mkdir()
        for name in ("tools/package.py", "tools/language.lua", "icon.png", "manifest.ini", APP + ".lua",
                     "THIRD_PARTY_NOTICES.txt"):
            shutil.copyfile(ROOT / name, stage / name)
        for repo in [args.languages_repo, "" if args.languages_repo else "example/test-languages"]:
            subprocess.run([sys.executable, "tools/package.py", "--languages-repo", repo,
                            "--fr-version", args.fr_version], cwd=stage, check=True, stdout=subprocess.DEVNULL)
            check((stage / language).read_bytes() == (ROOT / language).read_bytes(), "Language changed")
            if repo == args.languages_repo:
                check((stage / archive).read_bytes() == (ROOT / archive).read_bytes(), "Non-repeatable ZIP")
            else:
                verify(stage / archive, stage / language, repo, base / "alternate")
    print("Release verification passed")


if __name__ == "__main__":
    main()
