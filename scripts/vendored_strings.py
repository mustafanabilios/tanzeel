"""Barq's and Merula's texts live in one table, because SwiftUI only looks in `Localizable`.

Each sync hands its own texts in with `save`; `merge` writes Tanzeel/<language>.lproj from both.
Where both use the same English text, Barq's translation stays (it was here first).
"""
import json
import pathlib
from xml.sax.saxutils import escape

REPO = pathlib.Path(__file__).resolve().parents[1]
STORE = REPO / "scripts/strings"
# Tanzeel's in-app languages and the .lproj folder of each.
LANGUAGES = ["ar", "en", "es", "pt-BR", "fr", "de", "tr", "id"]
ORDER = ["merula", "barq"]  # the later one wins


def quoted(text):
    return text.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n")


def save(name, tables):
    """`tables`: language → English text → translation, or {"one": …, "other": …} for a counted one."""
    STORE.mkdir(exist_ok=True)
    (STORE / f"{name}.json").write_text(json.dumps(tables, ensure_ascii=False, indent=1, sort_keys=True) + "\n", encoding="utf-8")
    merge()


def merge():
    both = [json.loads((STORE / f"{name}.json").read_text(encoding="utf-8")) for name in ORDER if (STORE / f"{name}.json").exists()]
    for lang in LANGUAGES:
        table = {}
        for source in both:
            table.update(source.get(lang, {}))
        folder = REPO / "Tanzeel" / f"{lang}.lproj"
        folder.mkdir(exist_ok=True)
        lines = [f'"{quoted(k)}" = "{quoted(v)}";\n' for k, v in sorted(table.items()) if isinstance(v, str)]
        (folder / "Localizable.strings").write_text(
            "/* Barq's and Merula's screens. Written by scripts/sync_barq.sh and scripts/sync_merula.sh; don't edit here. */\n" + "".join(lines), encoding="utf-8")
        counted = {k: v for k, v in sorted(table.items()) if not isinstance(v, str)}
        path = folder / "Localizable.stringsdict"
        if not counted:
            path.unlink(missing_ok=True)
            continue
        body = ['<?xml version="1.0" encoding="UTF-8"?>\n<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">\n<plist version="1.0"><dict>\n']
        for key, forms in counted.items():
            body.append(f"<key>{escape(key)}</key><dict><key>NSStringLocalizedFormatKey</key><string>%#@count@</string><key>count</key><dict>"
                        "<key>NSStringFormatSpecTypeKey</key><string>NSStringPluralRuleType</string><key>NSStringFormatValueTypeKey</key><string>lld</string>")
            body += [f"<key>{form}</key><string>{escape(text)}</string>" for form, text in sorted(forms.items())]
            body.append("</dict></dict>\n")
        body.append("</dict></plist>\n")
        path.write_text("".join(body), encoding="utf-8")
