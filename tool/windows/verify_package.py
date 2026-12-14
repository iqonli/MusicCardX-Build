"""Read back CI artifacts before launch; never extract unverified ZIP entries."""

import hashlib
import json
import os
from pathlib import Path
from zipfile import ZipFile

DIST = Path("dist")
APP = "MusicCardX-Windows-app-x64.zip"
ENGINE = "MusicCardX-Flutter-runtime-x64.zip"
SOURCE = "MusicCardX-Windows-source.zip"
DLL = "flutter_windows.dll"


def require(ok, message):
    if not ok:
        raise ValueError(message)


def digest(data):
    return hashlib.sha256(data).hexdigest()


def inventory(archive):
    names = set()
    seen = set()
    for item in archive.infolist():
        path = item.filename
        parts = path.rstrip("/").split("/")
        require(not any(p in ("", ".", "..") for p in parts)
                and "\\" not in path and ":" not in path, f"Nonportable path: {path}")
        require(path.casefold() not in seen, f"Duplicate entry: {path}")
        seen.add(path.casefold())
        if not item.is_dir():
            require(parts[0].casefold() != "config", f"Developer config in {path}")
            names.add(path)
    return names


def verify():
    files = (APP, ENGINE, SOURCE)
    expected = (DIST / "SHA256SUMS.txt").read_text(encoding="utf-8-sig").splitlines()
    actual = [f"{digest((DIST / name).read_bytes())}  {name}" for name in files]
    require(sorted(expected) == sorted(actual), "SHA256SUMS.txt does not match ZIPs")
    with ZipFile(DIST / APP) as app, ZipFile(DIST / ENGINE) as engine:
        app_files, runtime_files = inventory(app), inventory(engine)
        require(not (app_files & runtime_files), "APP and runtime ZIP overlap")
        require(runtime_files == {DLL, "flutter-runtime.json", "LICENSE.flutter.txt"},
                "Unexpected Flutter runtime inventory")
        require({"MusicCardX.exe", "mcx_background.dll", "data/app.so",
                 "data/icudtl.dat", "data/flutter_assets/AssetManifest.bin",
                 "msvcp140.dll", "vcruntime140.dll", "LICENSE", "NOTICE",
                 "Windows说明.md"} <= app_files, "Incomplete APP package")
        metadata = json.loads(engine.read("flutter-runtime.json"))
        required = json.loads(app.read("required-flutter-runtime.json"))
        require(metadata == required, "Different APP and engine metadata")
        require(metadata["file"] == DLL and metadata["platform"] == "windows-x64",
                "Unexpected engine target")
        require(metadata["sha256"] == digest(engine.read(DLL)), "Wrong engine hash")
        manifest = json.loads(app.read("files.sha256.json"))
        commit = manifest["commit"]
        require(commit == metadata["commit"] == os.getenv("GITHUB_SHA", commit),
                "Commit mismatch")
        require(manifest["format"] == "mcx-file-manifest" and manifest["version"] == 1,
                "Unsupported manifest format")
        entries = {f["path"]: f for f in manifest["files"]}
        require(len(entries) == len(manifest["files"])
                and set(entries) == (app_files - {"files.sha256.json"}) | {DLL},
                "Missing, duplicated or untracked runtime entry")
        for name, info in entries.items():
            content = (engine if name == DLL else app).read(name)
            require(len(content) == info["size"] and digest(content) == info["sha256"],
                    f"File hash/size mismatch: {name}")
    with ZipFile(DIST / SOURCE) as source:
        require(source.comment == commit.encode("ascii"), "Not the same git archive commit")
        require(source.testzip() is None, "Corrupt source ZIP")
        require({"pubspec.lock", "lib/main.dart", "windows/runner/main.cpp",
                 ".github/workflows/build-windows.yml"} <= inventory(source),
                "Incomplete source package")
    print(f"Verified {len(entries)} runtime files, three archives, and commit {commit}.")


if __name__ == "__main__":
    verify()
