"""A stand-in for chop-conventions' background-item tool in a scratch home folder. It keeps what it was asked to install
or remove, so that no test touches this Mac's own login items."""

import plistlib
from pathlib import Path


class BackgroundItems:
    def __init__(self, home: Path) -> None:
        self.kept = home / "background-items"
        self.kept.mkdir(parents=True)
        tool = home / ".claude/skills/background-item/background_item.py"
        tool.parent.mkdir(parents=True)
        tool.write_text(f'#!/bin/bash\ncase $1 in\ninstall) cat >"{self.kept}/$3" ;;\n'
                        f'uninstall) echo "$2" >>"{self.kept}/removed" ;;\nesac\n')
        tool.chmod(0o755)

    def names(self) -> list[str]:
        return sorted(path.name for path in self.kept.iterdir() if path.name != "removed")

    def job(self, name: str) -> dict:
        return plistlib.loads((self.kept / name).read_bytes())

    def removed(self) -> list[str]:
        return (self.kept / "removed").read_text().splitlines()
