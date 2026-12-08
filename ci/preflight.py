#!/usr/bin/env python3
"""Preflight before pushing: catch references to symbols a change just removed.

The build costs 15-70 minutes and there is no local Mac, so a dangling reference is expensive.
This script reads the diff against the previous commit, collects the identifiers that were
removed (enum cases, functions, properties), and greps the tree for remaining uses.

Usage:
    python ci/preflight.py            # diff against HEAD
    python ci/preflight.py HEAD~1     # diff against a specific revision
"""

import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent

# A removed declaration: `case name(`, `case name:`, `func name(`, `let name:`, `var name:`
DECL = re.compile(
    r"^\s*(?:case\s+([A-Za-z_]\w*)|func\s+([A-Za-z_]\w*)|(?:public\s+|private\s+|internal\s+)?(?:let|var)\s+([A-Za-z_]\w*))"
)

# Identifiers too common to be worth grepping.
NOISE = {
    "self", "true", "false", "nil", "return", "if", "else", "let", "var", "func", "case",
    "default", "value", "name", "id", "text", "title", "image", "index", "count", "data",
    "init", "frame", "color", "size", "width", "height", "section", "row", "item", "node",
}


def git(*args: str) -> str:
    return subprocess.run(
        ["git", *args], cwd=ROOT, capture_output=True, text=True, check=True
    ).stdout


def removed_symbols(revision: str) -> dict[str, tuple[str, str]]:
    """Identifiers whose declaration disappeared, as name -> (file, kind).

    kind is "case" for enum cases, "func" for functions, "prop" for properties. It decides how
    the reference is searched: a case is only ever reached through a dot, a function through a
    call, so grepping the bare word would drown the report in unrelated identifiers.
    """
    diff = git("diff", "-U0", revision, "--", "*.swift")
    removed: dict[str, tuple[str, str]] = {}
    current = "?"
    for line in diff.splitlines():
        if line.startswith("+++ b/"):
            current = line[6:]
        elif line.startswith("-") and not line.startswith("---"):
            match = DECL.match(line[1:])
            if not match:
                continue
            kind = ("case", "func", "prop")[match.groups().index(next(g for g in match.groups() if g))]
            name = next(group for group in match.groups() if group)
            if name not in NOISE and len(name) > 2:
                removed[name] = (current, kind)
    return removed


def module_root(origin: str) -> str:
    """Directory that owns the file: Swiftgram/<Module>, submodules/<Module>, else the top dir."""
    parts = origin.split("/")
    if len(parts) >= 2 and parts[0] in ("Swiftgram", "submodules", "Telegram", "ci"):
        return "/".join(parts[:2])
    return parts[0] if parts else ""


def references(name: str, origin: str, kind: str = "prop") -> list[str]:
    """Remaining uses of `name` inside the module that lost it.

    A case name is not unique across the tree (`channel` belongs to a dozen unrelated enums), so
    the search is limited to the module directory and the hits are printed for a human to judge.
    """
    if kind == "case":
        pattern = rf"\.{name}\b"
    elif kind == "func":
        pattern = rf"(?<![A-Za-z0-9_.]){name}\s*\("
    else:
        pattern = rf"\.{name}\b"
    # A property name is not unique either: `view.safeAreaInsets` is UIKit's, not the member this
    # module just lost. Only a hit whose receiver is the object itself counts.
    own_receivers = {"self", "strongSelf", "weakSelf", "unownedSelf", "that", "controller", "component"}
    hits: list[str] = []
    for path in ROOT.rglob("*.swift"):
        rel = str(path.relative_to(ROOT)).replace("\\", "/")
        if rel.startswith("third-party/") or rel.startswith(".git"):
            continue
        scope = module_root(origin)
        if scope and not rel.startswith(scope + "/"):
            continue
        try:
            text = path.read_text(encoding="utf-8", errors="replace")
        except OSError:
            continue
        if not re.search(pattern, text):
            continue
        for number, line in enumerate(text.splitlines(), 1):
            stripped = line.strip()
            if stripped.startswith("//"):
                continue
            if re.search(pattern, stripped):
                # A declaration of the same name is fine; a use is not.
                if re.match(rf"\s*(?:case|func|let|var|public|private|internal)\s+{name}\b", stripped):
                    continue
                if kind == "prop":
                    receiver = re.search(rf"([A-Za-z_]\w*)?\.{re.escape(name)}\b", stripped)
                    if receiver and (receiver.group(1) or "") not in own_receivers:
                        continue
                hits.append(f"{rel}:{number}: {stripped[:100]}")
                break
    return hits


def declared_names(scope: str) -> set[str]:
    """Every name still declared in the module's sources, so an overload that only changed
    signature (or a property that moved to another file) is not read as removed."""
    names: set[str] = set()
    for path in ROOT.rglob("*.swift"):
        rel = str(path.relative_to(ROOT)).replace("\\", "/")
        if scope and not rel.startswith(scope + "/"):
            continue
        try:
            text = path.read_text(encoding="utf-8", errors="replace")
        except OSError:
            continue
        for line in text.splitlines():
            if line.lstrip().startswith("//"):
                continue
            m = DECL.match(line)
            if m:
                names.add(next(g for g in m.groups() if g))
    return names


def main() -> int:
    revision = sys.argv[1] if len(sys.argv) > 1 else "HEAD"
    removed = removed_symbols(revision)
    if not removed:
        print("preflight: no removed declarations in the diff")
        return 0

    problems = 0
    for name, (origin, kind) in sorted(removed.items()):
        scope = module_root(origin)
        if name in declared_names(scope):
            continue
        hits = references(name, origin, kind)
        if not hits:
            continue
        problems += 1
        print(f"\n[{name}] ({kind}) removed from {origin}, still referenced:")
        for hit in hits[:6]:
            print(f"   {hit}")

    if problems:
        print(f"\npreflight: {problems} symbol(s) still referenced — fix before pushing")
        return 1
    print(f"preflight: {len(removed)} removed declaration(s), no dangling references")
    return 0


if __name__ == "__main__":
    sys.exit(main())
