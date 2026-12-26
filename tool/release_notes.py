#!/usr/bin/env python3
"""Print the GitHub Release notes for a version: its CHANGELOG.md section,
then which file is for which phone.

    python3 tool/release_notes.py 1.2.0        # notes as Markdown
    python3 tool/release_notes.py 1.2.0 --check  # exit 1 if no section
"""
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent

FILES = """
## Install

| File | For |
|---|---|
| `pocket-decisions-VERSION.apk` | **Android**: download and open it (allow installs from that source). |
| `pocket-decisions-VERSION-unsigned.ipa` | **iPhone**: has to be signed first. Sideload it with AltStore or Sideloadly using a free Apple ID (7-day signing), or build with Xcode (see the [README](https://github.com/saullocastro/pocket-decisions)). |
| `SHA256SUMS.txt` | Checksums of the files above. |

Implementation by Claude (Anthropic). Conceptualisation and requirements definition by Saullo G. P. Castro.
"""


def section(version: str) -> str | None:
    text = (ROOT / "CHANGELOG.md").read_text(encoding="utf-8")
    m = re.search(
        rf"^## {re.escape(version)} \(\d{{4}}-\d{{2}}-\d{{2}}\)\s*$(.*?)(?=^## |\Z)",
        text,
        re.M | re.S,
    )
    return m.group(1).strip() if m else None


def main() -> int:
    if len(sys.argv) < 2:
        print(__doc__, file=sys.stderr)
        return 2
    body = section(sys.argv[1])
    if body is None:
        print(f"CHANGELOG.md has no section for {sys.argv[1]}", file=sys.stderr)
        return 1
    if "--check" not in sys.argv[2:]:
        print(body + "\n" + FILES.replace("VERSION", sys.argv[1]), end="")
    return 0


if __name__ == "__main__":
    sys.exit(main())
