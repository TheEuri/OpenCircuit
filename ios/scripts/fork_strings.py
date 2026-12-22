#!/usr/bin/env python3
"""Fork only: add new strings, with their five translations, to a string catalog.

    python3 ios/scripts/fork_strings.py ios/OpenCircuit/Localizable.xcstrings new.json [more.json ...]

Each JSON file maps the English key to its translations and an optional comment:
    {"Saved on the strap at %@": {"comment": "Smart alarm, tonight", "es": "…", "de": "…", "pt-BR": "…", "it": "…", "fr": "…"}}
"en" gives the English of a key that isn't its own text (`defaultValue:`).
A key that exists already is left alone unless "replace": true. The file is written back in Xcode's own format,
so the difference is only the new keys. Anything incomplete is refused and nothing is written.
"""
import json, re, sys

LANGUAGES = ["de", "es", "fr", "it", "pt-BR"]
SPECIFIER = re.compile(r"%(?:\d+\$)?(?:lld|@|d|%|\.\d+f|lf|f)")


def order(key):
    """Close to the order Xcode writes: letters and digits first, punctuation ignored, numbers by value."""
    words = re.findall(r"[0-9]+|[^\W0-9_]+", key.casefold())
    return [(0, int(w), "") if w[0] in "0123456789" else (1, 0, w) for w in words]


def specifiers(text):
    return sorted(re.sub(r"^%\d+\$", "%", s) for s in SPECIFIER.findall(text) if s != "%%")


catalog_path, sources = sys.argv[1], sys.argv[2:]
with open(catalog_path, encoding="utf-8", newline="") as f:
    raw = f.read()
catalog = json.loads(raw)
strings, problems, new = catalog["strings"], [], {}
for path in sources:
    with open(path, encoding="utf-8") as f:
        for key, entry in json.load(f).items():
            missing = [l for l in LANGUAGES if not entry.get(l, "").strip()]
            if missing:
                problems.append(f"{key!r}: missing {', '.join(missing)}")
            for language in LANGUAGES:
                if language in entry and specifiers(entry[language]) != specifiers(entry.get("en", key)):
                    problems.append(f"{key!r}: {language} has different placeholders")
            if key in strings and not entry.get("replace"):
                print("already there:", key)
                continue
            if key in new and new[key] != entry:
                problems.append(f"{key!r}: given twice with different texts")
            new[key] = entry
if problems:
    print("\n".join(problems))
    sys.exit(1)

keys = [k for k in strings if k not in new]
for key, entry in new.items():
    value = {"comment": entry["comment"]} if entry.get("comment") else {}
    units = {l: {"stringUnit": {"state": "translated", "value": entry[l]}} for l in LANGUAGES}
    if "en" in entry:
        # As Xcode writes it.
        units["en"] = {"stringUnit": {"state": "new", "value": entry["en"]}}
    value["localizations"] = dict(sorted(units.items()))
    strings[key] = value
    mine = order(key)
    spot = next((i for i, other in enumerate(keys) if order(other) > mine), len(keys))
    keys.insert(spot, key)
catalog["strings"] = {k: strings[k] for k in keys}
with open(catalog_path, "w", encoding="utf-8", newline="") as f:
    f.write(json.dumps(catalog, ensure_ascii=False, indent=2, separators=(",", " : ")) + ("\n" if raw.endswith("\n") else ""))
print(f"{len(new)} added, {len(keys)} in all")
