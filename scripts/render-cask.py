"""Render a cask from the final signed (and optionally notarized) release DMG."""

import hashlib
import os
import re
import sys
from pathlib import Path

dmg = Path(sys.argv[1])
version = re.fullmatch(r"Glossa-(\d+\.\d+\.\d+)\.dmg", dmg.name)
repository = os.environ["GLOSSA_RELEASE_REPOSITORY"]
if not version or not re.fullmatch(r"[A-Za-z0-9-]+/[A-Za-z0-9_][A-Za-z0-9._-]*", repository):
    raise SystemExit("Expected a versioned DMG and GitHub owner/repository")
with dmg.open("rb") as file:
    digest = hashlib.file_digest(file, "sha256").hexdigest()
template = Path("packaging/homebrew/glossa.rb").read_text()
if os.environ.get("GLOSSA_NOTARIZE") == "1":
    template = template.split("  caveats ", 1)[0] + "end\n"
print(
    template[template.index('cask "glossa"'):]
    .replace("__REPOSITORY__", repository)
    .replace("__VERSION__", version[1])
    .replace("__SHA256__", digest),
    end="",
)
