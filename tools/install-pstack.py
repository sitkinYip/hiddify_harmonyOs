"""Install Lauren Tan's pstack skills for Codex without enabling Cursor automations."""
import argparse
import hashlib
import io
from pathlib import Path
import tempfile
import urllib.request
import zipfile

REV = "3f7f415a493a0d5d42c8a178469f0146e8e7f6a1"
SHA256 = "735d072d996ada5c673f1afb3d6f5c749a48e9a810836aa6755dae47447f06f5"
DEST = Path.home() / ".agents" / "skills" / "pstack"


def install(data, dest):
    if hashlib.sha256(data).hexdigest() != SHA256:
        raise ValueError("Unexpected cursor/plugins archive. Review the pinned release.")
    dest.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=dest.parent) as tmp, zipfile.ZipFile(io.BytesIO(data)) as archive:
        prefix = f"plugins-{REV}/pstack/"
        root = Path(tmp) / "pstack"
        for item in archive.infolist():
            if item.is_dir() or not item.filename.startswith(prefix):
                continue
            relative = Path(item.filename[len(prefix):])
            if relative.parts[0] not in {"skills", "agents", "docs", "assets", "LICENSE", "README.md"}:
                continue
            output = root / relative
            output.resolve().relative_to(root.resolve())
            output.parent.mkdir(parents=True, exist_ok=True)
            output.write_bytes(archive.read(item))
            if (item.external_attr >> 16) & 0o111:
                output.chmod(0o755)
        for file in (root / "skills").glob("*/SKILL.md"):
            name = file.parent.name
            text = file.read_bytes()
            # Keep original directories for sibling links in the playbooks.
            if name in {"tdd", "teach"}:
                file.write_bytes(text.replace(f"name: {name}\n".encode(), f"name: pstack-{name}\n".encode(), 1))
            if b"disable-model-invocation: true" in text.split(b"---", 2)[1]:
                config = file.parent / "agents" / "openai.yaml"
                config.parent.mkdir(exist_ok=True)
                config.write_text(f'interface:\n  display_name: "pstack / {name}"\n'
                                  'policy:\n  allow_implicit_invocation: false\n', encoding="utf-8")
        verify(root)
        root.rename(dest)


def verify(root):
    skills = root / "skills"
    ok = (len(list(skills.glob("*/SKILL.md"))) == 60
          and len(list(skills.glob("*/agents/openai.yaml"))) == 59
          and len(list((skills / "poteto-mode/playbooks").glob("*.md"))) == 22
          and all(f"name: pstack-{n}" in (skills / n / "SKILL.md").read_text(encoding="utf-8")
                  for n in ("tdd", "teach")))
    if not ok:
        raise SystemExit(f"Missing or incomplete pstack installation at {root}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true", help="Check presence without installing")
    if not parser.parse_args().check and not DEST.exists():
        with urllib.request.urlopen(f"https://codeload.github.com/cursor/plugins/zip/{REV}", timeout=90) as response:
            install(response.read(), DEST)
    verify(DEST)
    print(f"pstack: 60 skills and 22 playbooks in {DEST}")
