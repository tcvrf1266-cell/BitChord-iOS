#!/usr/bin/env python3
"""Give every build input a modification time that depends only on its content.

A CI checkout writes every file afresh, so to Xcode every source looks edited and a build cache
restored from the last run is thrown away. Stamping each file with a time derived from its bytes
makes an unchanged file look exactly as it did when the cached build saw it, and a changed one
different, so only what really changed is compiled again. The stamps all lie between 2000 and
2019: in the past, and never equal to the time a build product was written.

    scripts/ci-stamp-inputs.py [extra-directory ...]

Stamps the files git tracks, plus every file under each extra directory (fetched or generated
inputs such as Vendor/onnxruntime or the Swift package checkouts). Symlinks are left alone.
"""
import hashlib
import os
import subprocess
import sys

BASE = 946_684_800       # 2000-01-01T00:00:00Z
SPAN = 600_000_000       # about 19 years


def stamp_of(path: str) -> int:
    digest = hashlib.sha1()
    with open(path, "rb") as handle:
        for chunk in iter(lambda: handle.read(1 << 20), b""):
            digest.update(chunk)
    return BASE + int.from_bytes(digest.digest()[:8], "big") % SPAN


def tracked_files() -> list[str]:
    out = subprocess.run(["git", "ls-files", "-z"], capture_output=True, check=True).stdout
    return [name.decode("utf-8", "surrogateescape") for name in out.split(b"\0") if name]


def files_under(root: str) -> list[str]:
    found = []
    for directory, subdirectories, names in os.walk(root):
        # A package checkout's own git data isn't a build input.
        subdirectories[:] = [d for d in subdirectories if d != ".git"]
        found.extend(os.path.join(directory, name) for name in names)
    return found


def main() -> None:
    paths = tracked_files()
    for root in sys.argv[1:]:
        if os.path.isdir(root):
            paths.extend(files_under(root))
    stamped = 0
    for path in paths:
        if os.path.islink(path) or not os.path.isfile(path):
            continue
        when = stamp_of(path)
        os.utime(path, (when, when))
        stamped += 1
    print(f"stamped {stamped} files by content")


if __name__ == "__main__":
    main()
