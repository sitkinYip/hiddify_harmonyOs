"""Restore the selected user-level skills from pinned upstream revisions."""
import argparse
import hashlib
import io
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import urllib.request
import zipfile

DEST = Path.home() / ".agents" / "skills"
CODEX = Path(os.environ.get("CODEX_HOME") or Path.home() / ".codex")
INSTALLER = CODEX / "skills/.system/skill-installer/scripts/install-skill-from-github.py"

# Repository, revision, skill folder and names. The Vercel folder has a shorter name.
SOURCES = [
    ("anthropics/skills", "719bc4d770751e89b8937629f83a2f87bcdef070", "skills",
     ["frontend-design"]),
    ("pbakaus/impeccable", "db524262c0fb5816e768eb54929d5ff7bcd0b143", ".agents/skills",
     ["impeccable"]),
    ("emilkowalski/skills", "82d613b20ae1ef6e8c1951232d8f8edabf784f95", "skills",
     ["emil-design-eng", "break-ui"]),
    ("vercel-labs/agent-skills", "18e8440f8e9eebe072fe1617bf19af957e942a97", "skills",
     ["vercel-composition-patterns", "web-design-guidelines"]),
    ("nextlevelbuilder/ui-ux-pro-max-skill", "05005b894a4aea3a95158811623df70d3e7ce00d",
     ".claude/skills", ["ui-ux-pro-max", "design-system"]),
    ("addyosmani/agent-skills", "702dac3bb2282d8c88c003acb15070e21331cd08", "skills",
     ["code-review-and-quality", "api-and-interface-design", "ci-cd-and-automation",
      "code-simplification", "documentation-and-adrs", "deprecation-and-migration",
      "source-driven-development"]),
    ("obra/superpowers", "522986dabe61efd8bee711a6ffe30df679cf6195", "skills",
     ["verification-before-completion", "requesting-code-review", "receiving-code-review",
      "systematic-debugging"]),
]


def install_ux_writing():
    # The publisher distributes the skill separately from its website and demo videos.
    url = ("https://raw.githubusercontent.com/content-designer/ux-writing-skill/"
           "0504514ae77b79122407e3281a1514928705a0af/dist/ux-writing-skill.zip")
    with urllib.request.urlopen(url, timeout=60) as response:
        data = response.read()
    if hashlib.sha256(data).hexdigest() != "a241aa427e10bcba84df599c834a8899f80ffcb5f021b2ca59bbaa97df35a204":
        raise ValueError("ux-writing checksum mismatch")
    with tempfile.TemporaryDirectory(dir=DEST) as tmp, zipfile.ZipFile(io.BytesIO(data)) as archive:
        archive.getinfo("SKILL.md")
        folder = Path(tmp) / "ux-writing"
        archive.extractall(folder)
        folder.rename(DEST / "ux-writing")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true", help="Check presence without network or writes")
    args = parser.parse_args()
    names = [name for _, _, _, group in SOURCES for name in group] + ["ux-writing"]
    if not args.check:
        DEST.mkdir(parents=True, exist_ok=True)
        for repo, ref, prefix, group in SOURCES:
            missing = [name for name in group if not (DEST / name).exists()]
            if not missing:
                continue
            command = [sys.executable, str(INSTALLER), "--repo", repo, "--ref", ref,
                       "--method", "download", "--dest", str(DEST)]
            if "vercel-composition-patterns" in missing:
                missing.remove("vercel-composition-patterns")
                subprocess.run(command + ["--path", "skills/composition-patterns",
                                          "--name", "vercel-composition-patterns"], check=True)
            if missing:
                subprocess.run(command + ["--path", *(f"{prefix}/{name}" for name in missing)], check=True)
        if not (DEST / "ux-writing").exists():
            install_ux_writing()
    missing = [name for name in names if not (DEST / name / "SKILL.md").is_file()]
    if missing:
        raise SystemExit(f"Missing or incomplete skill folders in {DEST}: {', '.join(missing)}")
    print(f"{len(names)} community skills present in {DEST}")


if __name__ == "__main__":
    main()
