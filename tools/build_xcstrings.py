#!/usr/bin/env python3
"""Builds PreWorkout/Resources/Localizable.xcstrings (en source + pl) from
tools/strings_pl.py and checks that every localizable literal in the Swift
code has a Polish translation. S20 step 2: English is the source language;
tools/strings_en.py (Polish-literal keys) is retired.

Data shape (tools/strings_pl.py): PL (EN/symbolic key -> Polish text),
PLURALS (EN key -> (Polish forms, English forms)), EN_EXCEPTIONS (symbolic
key -> English source text, only where it differs from the key), VERBATIM
(shouldTranslate=false catalog entries) and CODE_SIDE_ONLY (DispatchQueue
labels / SF Symbol names: never catalog entries, never UI strings).

code_keys() parity scope: PreWorkout/, Shared/ and PreWorkoutLiveActivity/
Swift literals in UI-call contexts, `return` literals in the three files
whose string-returning helpers feed localized fields, and title/detail/label
fields. DispatchQueue(label:) literals are excluded (queue identifiers, not
UI text). HealthSync.swift is excluded from the scan: S20 step 2 was
instructed not to touch it, so its one remaining Polish literal stays
unmigrated until a follow-up (see migrate_strings_to_en.py step 2 report,
skipped_excluded count).
"""
import glob, json, os, re, sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, "tools"))
from strings_pl import PL, PLURALS, EN_EXCEPTIONS, VERBATIM, CODE_SIDE_ONLY  # noqa: E402

# Word-boundary on Tag so header names like ETag are not treated as UI calls.
CALLS = r'(?:Text|Label|Button|Section|navigationTitle|TextField|SecureField|Toggle|Picker|LabeledContent|DatePicker|\bTag\b|ContentUnavailableView|confirmationDialog|alert|accessibilityHint|accessibilityLabel|accessibilityValue|help|Link|IconRow|IntField|DecimalField|DurationField|chainRow|planRow|DisclosureGroup|NavigationLink|String\(localized:|LocalizedStringResource\()'
LIT = r'"((?:[^"\\]|\\.|\\\([^)]*(?:\([^)]*\))?[^)]*\))*)"'
PH_RE = re.compile(r"%\d+\$lld|%\d+\$@|%lld|%@|%d|%f")
# Interpolations whose last identifier is one of these are integers (%lld).
INT_NAMES = {"count", "number", "minutes", "reps", "deficit", "age", "exercisecount", "setcount", "statuscode", "n", "total", "setnumber", "done", "planned", "index", "setindex", "setno", "plannedsets", "pending"}
SCAN_GLOBS = ("PreWorkout/**/*.swift", "Shared/**/*.swift", "PreWorkoutLiveActivity/**/*.swift")
RETURN_LITERAL_FILES = ("Labels.swift", "SetEntry.swift", "StepsView.swift")
EXCLUDED_BASENAMES = {"HealthSync.swift"}


def to_key(literal: str) -> str:
    """Replaces each `\\(expr)` (balanced parentheses) with %lld / %@."""
    out, i = [], 0
    while i < len(literal):
        if literal.startswith("\\(", i):
            depth, j = 1, i + 2
            while j < len(literal) and depth:
                depth += {"(": 1, ")": -1}.get(literal[j], 0)
                j += 1
            expr = literal[i + 2:j - 1].lower().strip()
            names = re.findall(r"[a-z_][a-z0-9_]*", expr)
            last = names[-1] if names else ""
            out.append("%lld" if last in INT_NAMES else "%@")
            i = j
        else:
            out.append(literal[i])
            i += 1
    return "".join(out)


def placeholders(text):
    return PH_RE.findall(text or "")


def code_keys():
    keys = set()
    files = sorted({p for pat in SCAN_GLOBS
                    for p in glob.glob(os.path.join(ROOT, pat), recursive=True)})
    for f in files:
        if os.path.basename(f) in EXCLUDED_BASENAMES:
            continue
        src = open(f, encoding="utf-8").read()
        for m in re.finditer(CALLS + r'\s*\(?\s*' + LIT, src):
            keys.add(to_key(m.group(1)))
        if f.endswith(RETURN_LITERAL_FILES):
            for m in re.finditer(r'return ' + LIT, src):
                keys.add(to_key(m.group(1)))
        # LocalizedStringResource fields (e.g. calculator activity levels);
        # DispatchQueue(label:) is a queue identifier, not UI text: skip a
        # field match when DispatchQueue appears earlier on the same line.
        for m in re.finditer(r'(?:title|detail|label): ' + LIT, src):
            seg_start = max(src.rfind("\n", 0, m.start()) + 1, m.start() - 200)
            if "DispatchQueue" in src[seg_start:m.start()]:
                continue
            keys.add(to_key(m.group(1)))
        for m in re.finditer(r'Text\(' + LIT + r'\) : Text\(' + LIT + r'\)', src):
            keys.update({to_key(m.group(1)), to_key(m.group(2))})
    return keys


def unit(value):
    return {"stringUnit": {"state": "translated", "value": value}}


def plural(forms):
    return {"variations": {"plural": {k: unit(v) for k, v in forms.items()}}}


def validate_placeholders():
    problems = []
    for key, pl_value in PL.items():
        en_value = EN_EXCEPTIONS.get(key, key)
        if placeholders(en_value) != placeholders(pl_value):
            problems.append(f"unit {key!r}: EN {en_value!r} != PL {pl_value!r}")
    for key, (pl_forms, en_forms) in PLURALS.items():
        seqs = {tuple(placeholders(f)) for f in list(pl_forms.values()) + list(en_forms.values())}
        if len(seqs) != 1:
            problems.append(f"plural {key!r}: inconsistent placeholder sequences {sorted(seqs)}")
    overlaps = (set(PL) & set(PLURALS)) | (set(PL) & set(VERBATIM)) | (set(PLURALS) & set(VERBATIM))
    if overlaps:
        problems.append(f"overlapping keys across PL/PLURALS/VERBATIM: {sorted(overlaps)}")
    return problems


def main():
    problems = validate_placeholders()
    if problems:
        print("Placeholder/overlap problems:", *problems, sep="\n  ")
        sys.exit(1)
    keys = code_keys()
    known = set(PL) | set(PLURALS) | set(VERBATIM) | set(CODE_SIDE_ONLY)
    missing = sorted(k for k in keys if k not in known)
    if missing:
        print("Missing Polish translations:", *missing, sep="\n  ")
        sys.exit(1)
    unused = sorted(k for k in list(PL) + list(PLURALS) if k not in keys)
    if unused:
        print("Note: translations not found in code by builder patterns (kept):", *unused, sep="\n  ")

    strings = {}
    for key, pl_value in PL.items():
        strings[key] = {"localizations": {"en": unit(EN_EXCEPTIONS.get(key, key)), "pl": unit(pl_value)}}
    for key, (pl_forms, en_forms) in PLURALS.items():
        strings[key] = {"localizations": {"en": plural(en_forms), "pl": plural(pl_forms)}}
    for key in VERBATIM:
        strings[key] = {"shouldTranslate": False}

    catalog = {"sourceLanguage": "en", "strings": dict(sorted(strings.items())), "version": "1.0"}
    out = os.path.join(ROOT, "PreWorkout", "Resources", "Localizable.xcstrings")
    with open(out, "w", encoding="utf-8") as fh:
        json.dump(catalog, fh, ensure_ascii=False, indent=2)
        fh.write("\n")
    print(f"Wrote {len(strings)} strings to {os.path.relpath(out, ROOT)} "
          f"(unit={len(PL)}, plural={len(PLURALS)}, verbatim={len(VERBATIM)})")


if __name__ == "__main__":
    main()
