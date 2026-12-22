#!/usr/bin/env python3
"""Fork CI: keep file dates between runs, so a restored build folder rebuilds only what changed.

A checkout gives every file today's date, and the build system reads that as "everything changed".
usage: fork_mtimes.py save|restore <record.json> <folder>...
"""
import hashlib, json, os, sys


def files(folders):
    for folder in folders:
        for root, dirs, names in os.walk(folder):
            dirs[:] = [d for d in dirs if d not in (".git", ".build")]
            for name in names:
                path = os.path.join(root, name)
                if not os.path.islink(path):
                    yield path


def digest(path):
    with open(path, "rb") as f:
        return hashlib.sha256(f.read()).hexdigest()


mode, record, folders = sys.argv[1], sys.argv[2], sys.argv[3:]
if mode == "save":
    with open(record, "w") as f:
        json.dump({p: [digest(p), os.stat(p).st_mtime_ns] for p in files(folders)}, f)
elif os.path.exists(record):
    with open(record) as f:
        known = json.load(f)
    same = changed = 0
    for path in files(folders):
        old = known.get(path)
        if old and old[0] == digest(path):
            os.utime(path, ns=(old[1], old[1]))
            same += 1
        else:
            changed += 1
            print("changed:", path)
    print(f"{same} files unchanged, {changed} new or changed")
else:
    print("no record: everything will be built")
