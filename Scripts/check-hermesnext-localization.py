#!/usr/bin/env python3
"""Validate our translation resource; missing translations never gate a release."""
import collections
import json
import pathlib
import re

ROOT = pathlib.Path(__file__).resolve().parents[1]
CATALOG = ROOT / "Customizations/Localization/Localizable.xcstrings"

def unique(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError("Duplicate key: " + key)
        result[key] = value
    return result

# Preserve argument types and order. Positional forms may reorder them explicitly.
# The reviewed resource uses %@ and %lld; support other standard printf forms too.
FORMAT = re.compile(r"%%|%(?:(\d+)\$)?([-+ #0]*\d*(?:\.\d+)?(?:hh|ll|h|l|z|t|j|L)?[diouxXfFeEgGaAcCsSp@])")

def signature(text):
    matches = [m for m in FORMAT.finditer(text) if m.group(0) != "%%"]
    positional = any(m.group(1) for m in matches)
    if positional and not all(m.group(1) for m in matches):
        raise ValueError("Mixed positional and sequential format arguments")
    # Include width, precision, length and type. Exact compatibility is intentional.
    return collections.Counter((int(m.group(1)) if positional else i, m.group(2))
                               for i, m in enumerate(matches, 1))

def validate(catalog):
    assert catalog["sourceLanguage"] == "en"
    translated = 0
    missing = 0
    for key, entry in catalog["strings"].items():
        if not entry.get("shouldTranslate", True):
            continue
        zh = entry.get("localizations", {}).get("zh-Hans")
        if not zh:
            missing += 1
            continue
        # Current fork resource is a reviewed flat catalog. Do not silently accept
        # complex substitutions/plurals until their format semantics are reviewed.
        unit = zh.get("stringUnit")
        if not unit:
            raise ValueError(f"Unsupported translation shape; review before importing: {key}")
        if unit.get("state") != "translated":
            missing += 1
            continue
        value = unit.get("value", "")
        if not value.strip():
            raise ValueError(f"Empty translation: {key}")
        if signature(key) != signature(value):
            raise ValueError(f"Format argument mismatch: {key!r}")
        translated += 1
    return translated, missing

OVERLAY_CATALOG = ROOT / "Customizations/Localization/Localizable.overlay.xcstrings"

if __name__ == "__main__":
    data = json.loads(CATALOG.read_text(), object_pairs_hook=unique)
    translated, missing = validate(data)
    if OVERLAY_CATALOG.is_file():
        overlay_data = json.loads(OVERLAY_CATALOG.read_text(), object_pairs_hook=unique)
        ov_t, ov_m = validate(overlay_data)
        translated += ov_t
        missing += ov_m
    extra_count = 0
    for extra_json in sorted((ROOT / "Customizations/Localization").glob("zh-Hans-*.json")):
        mapping = json.loads(extra_json.read_text(), object_pairs_hook=unique)
        for key, value in mapping.items():
            if not isinstance(value, str) or not value.strip():
                raise ValueError(f"Empty or invalid translation in {extra_json.name}: {key!r}")
            if signature(key) != signature(value):
                raise ValueError(f"Format argument mismatch in {extra_json.name}: {key!r}")
            extra_count += 1
    print(f"Reviewed Chinese catalog: {translated} translated, {missing} missing/unfinished, {extra_count} extra zh-Hans JSON entries validated; missing translations are allowed.")
