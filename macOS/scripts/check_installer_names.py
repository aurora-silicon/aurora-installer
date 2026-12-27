"""Reject new installer names borrowed from the distribution.

Compare tracked paths and text with the PR base, including renamed files.
Existing distribution names, original credits and published contracts do not
need annotations. New occurrences need a reviewed category, path and spelling
in installer-name-exceptions.tsv. Never allow a whole directory or extension.
"""

from collections import Counter
from pathlib import Path
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]
POLICY = Path("macOS/scripts/installer-name-exceptions.tsv")
TOKEN = re.compile(r"[\w-]+")
NAME = re.compile("omarchy", re.IGNORECASE)


def names(path, data):
    found = Counter()
    if data is not None:
        if NAME.search(path):
            found["<path>"] += 1
        if b"\0" not in data:
            text = data.decode("utf-8", errors="replace")
            found.update(word for word in TOKEN.findall(text) if NAME.search(word))
    return found


def exceptions(lines):
    allowed = {}
    for line in lines:
        if not line.strip() or line.startswith("#"):
            continue
        group, path, name, count = line.rstrip().split("\t")
        if (group not in {"B", "C", "D"} or not path or not count.isdecimal()
                or int(count) < 1 or (name != "<path>" and not (TOKEN.fullmatch(name) and NAME.search(name)))
                or (path, name) in allowed):
            raise ValueError(f"invalid name exception for {path}")
        allowed[path, name] = int(count)
    return allowed


def violations(path, before, after, allowed):
    original = names(path, before)
    for name, count in names(path, after).items():
        if count > max(original[name], allowed.get((path, name), 0)):
            yield name


def git(*args):
    return subprocess.check_output(["git", *args], cwd=ROOT)


def contents(mode, oid):
    if mode == b"000000":
        return None
    if mode == b"160000":
        # A gitlink names a commit in another repository. Check its path
        # even when the submodule has never been checked out.
        return b""
    return git("cat-file", "blob", oid)


def check(base, head="HEAD"):
    allowed = exceptions((ROOT / POLICY).read_text().splitlines())
    # Compare the two trees, not just their diff hunks. A removed occurrence
    # in one file cannot pay for an added occurrence in another.
    changed = git("diff", "--raw", "--no-abbrev", "--no-renames", "--ignore-submodules=none",
                  "--diff-filter=AMT", "-z", base, head).split(b"\0")
    errors = 0
    for header, raw in zip(changed[::2], changed[1::2]):
        if raw == bytes(POLICY):
            continue
        old_mode, new_mode, old_oid, new_oid, _ = header.removeprefix(b":").split()
        path = raw.decode("utf-8")
        before = contents(old_mode, old_oid)
        after = contents(new_mode, new_oid)
        for name in violations(path, before, after, allowed):
            print(f"{path}: new {name!r}. Use Aurora or document the exact exception.")
            errors += 1
    return int(errors > 0)


if __name__ == "__main__":
    sys.exit(check(sys.argv[1]))
