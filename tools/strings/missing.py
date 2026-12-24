#!/usr/bin/env python3
"""Lists every tr("ar", "en") whose English text has no translation in Localization/tz-<lang>.json.
usage: missing.py [folder …]   (default: the whole app)"""
import json, pathlib, re, sys

root = pathlib.Path(__file__).resolve().parents[2]
folders = [a for a in sys.argv[1:] if a != "-v"] or ["Tanzeel", "TanzeelWidgets", "TanzeelShare", "TanzeelAction", "Shared", "SharedGroup", "ShareCore"]


def literal(text, i):
    """Reads the Swift string literal starting at the quote text[i]; interpolations become %@."""
    out, i = "", i + 1
    while text[i] != '"':
        if text[i] == "\\":
            if text[i + 1] == "(":
                depth, i = 1, i + 2
                while depth:
                    if text[i] == '"':
                        _, i = literal(text, i)
                        continue
                    depth += {"(": 1, ")": -1}.get(text[i], 0)
                    i += 1
                out += "%@"
                continue
            out += {"n": "\n", "t": "\t"}.get(text[i + 1], text[i + 1])
            i += 2
            continue
        out += text[i]
        i += 1
    return out, i + 1


def calls(text):
    for m in re.finditer(r"\b(?:tr|t)\(\s*(?=\")", text):
        _, i = literal(text, m.end())
        gap = re.match(r"\s*,\s*", text[i:])
        rest = i + (gap.end() if gap else 0)
        if gap and text[rest] == '"':
            yield literal(text, rest)[0]
        elif gap:
            # a choice between two English texts: cond ? "a" : "b"
            line = text[rest:rest + 200]
            pair = re.match(r"[^\"\n]*\?\s*(?=\")", line)
            if pair:
                a, j = literal(text, rest + pair.end())
                yield a
                other = re.match(r"\s*:\s*(?=\")", text[j:])
                if other:
                    yield literal(text, j + other.end())[0]


keys = {}
for folder in folders:
    for file in sorted((root / folder).rglob("*.swift")):
        if "BarqVendor" in file.parts or "Demo" in file.parts:
            continue
        for key in calls(file.read_text()):
            keys.setdefault(key, file.name)
bad = 0
for lang in "es pt fr de tr id".split():
    table = json.loads((root / f"Localization/tz-{lang}.json").read_text())
    missing = [k for k in keys if k not in table and re.search("[A-Za-z]{2}", k.replace("%@", ""))]
    bad += len(missing)
    print(f"== {lang}: {len(missing)} missing of {len(keys)}")
    if lang == "es" or "-v" in sys.argv:
        for k in missing:
            print(f"   {keys[k]}: {k!r}")
sys.exit(1 if bad else 0)
