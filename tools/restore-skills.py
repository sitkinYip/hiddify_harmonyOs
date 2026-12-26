"""Install pinned HarmonyOS releases from OpenHarmony Matrix, without running bundled scripts."""
import argparse
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import re
import shutil
import stat
import tempfile
import urllib.request
import zipfile

TOOLS = Path(__file__).resolve().parent
PUBLIC = Path.home() / ".agents" / "skills"
PROJECT = TOOLS.parent / ".agents" / "skills"
CACHE = Path(os.environ.get("LOCALAPPDATA", Path.home() / ".cache")) / "HarmonyOS" / "SkillArchives"
SOURCE = "https://matrix.openharmony.cn/api/registry/skill"


def obtain(name, entry, offline):
    version = entry["version"]
    if not re.fullmatch(r"[a-z0-9-]+", name) or not re.fullmatch(r"\d+\.\d+\.\d+", version):
        raise ValueError(f"Invalid name or version: {name} {version}")
    path = CACHE / f"{name}-{version}.zip"
    if not path.exists():
        if offline:
            raise FileNotFoundError(path)
        with urllib.request.urlopen(f"{SOURCE}/{name}/install?format=zip", timeout=90) as response:
            data = response.read()
        if hashlib.sha256(data).hexdigest() != entry["sha256"]:
            raise ValueError(f"{name} download differs from lock. Review upstream release before updating.")
        path.write_bytes(data)
    if hashlib.sha256(path.read_bytes()).hexdigest() != entry["sha256"]:
        raise ValueError(f"Invalid cached archive: {path}")
    return path


def install(name, archive, root):
    dest = root / name
    with zipfile.ZipFile(archive) as release:
        release.getinfo("SKILL.md")
        for item in release.infolist():
            path = PurePosixPath(item.filename)
            if (path.is_absolute() or ".." in path.parts or "\\" in item.filename or ":" in item.filename
                    or stat.S_ISLNK(item.external_attr >> 16)):
                raise ValueError(f"Invalid ZIP entry: {item.filename}")
        if dest.exists():
            for item in release.infolist():
                # The SDK search tool rebuilds its machine-specific index on first use.
                if name == "hmos-one-sdk-skill" and item.filename.startswith("scripts/index/"):
                    continue
                if not item.is_dir() and (dest / item.filename).read_bytes() != release.read(item):
                    raise ValueError(f"Local changes in {dest / item.filename}. No overwrite.")
            return
        root.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(dir=root) as tmp:
            contents = Path(tmp) / name
            release.extractall(contents)
            if not (contents / "LICENSE").exists():
                shutil.copyfile(TOOLS / "HarmonyOS-Skills.LICENSE", contents / "LICENSE")
            contents.rename(dest)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--offline", action="store_true", help="Use verified local archives only")
    parser.add_argument("--all", action="store_true", help="Also enable optional skills for this project")
    parser.add_argument("--cache-all", action="store_true", help="Cache even optional skills for offline use")
    args = parser.parse_args()
    CACHE.mkdir(parents=True, exist_ok=True)
    groups = json.loads((TOOLS / "harmony-skills.lock.json").read_text(encoding="utf-8"))
    for scope, entries in groups.items():
        enable = scope != "optional" or args.all
        if not enable and not args.cache_all:
            continue
        root = PUBLIC if scope == "public" else PROJECT
        for name, entry in entries.items():
            archive = obtain(name, entry, args.offline)
            if enable:
                install(name, archive, root)
        print(f"{scope}: {len(entries)} verified in {root if enable else CACHE}")
    local = TOOLS / "harmonyos-windows"
    target = PUBLIC / local.name
    if not target.exists():
        shutil.copytree(local, target)
    for item in local.rglob("*"):
        if item.is_file() and item.read_bytes() != (target / item.relative_to(local)).read_bytes():
            raise ValueError(f"Local skill differs in {target}. Review before replacing.")
    print(f"Local Windows guidance: {target}")


if __name__ == "__main__":
    main()
