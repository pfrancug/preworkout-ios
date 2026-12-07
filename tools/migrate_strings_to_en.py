#!/usr/bin/env python3
"""S20 string migration: step 1 dry-run plan + step 2 applier (EN source).

Step 1 (`--dry-run`, historical): reads PreWorkout/Resources/Localizable.
xcstrings, tools/strings_en.py data (EN / PLURALS / VERBATIM) and every Swift
literal in PreWorkout/, Shared/ and PreWorkoutLiveActivity/, then emits a
deterministic mapping plan: each Polish key -> proposed English key, with
collisions, identical pairs, plural variants, verbatim entries, decision keys
and missing literals flagged, plus the Swift call sites to rewrite per key.
Step-1 mode never writes the catalog, strings_en.py, build_xcstrings.py or
any Swift file; the only files it may write are the explicit --plan / --report
outputs. It requires the pre-migration strings_en.py and fails loudly once
that module is retired (step 2).

Step 2 (`--step2` dry-run report, `--step2 --apply` writes): executes the
verified mapping in .agents/s20-key-mapping.json. It rewrites Swift literals
from Polish keys to the mapped EN/symbolic keys (interpolation expressions
preserved 1:1; symbolic keys whose EN/PL values carry placeholders but whose
key carries none are rewritten only as a sole String(localized:) argument to
String(format: String(localized: "key"), args...)), then writes a
deterministic tools/strings_pl.py. Catalog regeneration itself stays with
tools/build_xcstrings.py. The applier prints its dry-run report (changed
files count) before writing anything, aborts without writes on any
unresolvable site, and is idempotent: a second run plans zero Swift edits
and regenerates byte-identical strings_pl.py. HealthSync.swift, WCSession
files and PreWorkoutWatch/ are excluded from rewriting by design.
"""
import argparse
import ast
import collections
import glob
import hashlib
import importlib.util
import json
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, "tools"))
import build_xcstrings as builder  # noqa: E402  (to_key / LIT parity)

strings_en = None  # loaded lazily by load_strings_en() (step 1 / step 2 pre-flight)


def load_strings_en():
    """Import the pre-migration strings_en data, or fail loudly if retired."""
    global strings_en
    if strings_en is not None:
        return strings_en
    try:
        import strings_en as module
    except RuntimeError as exc:  # retired shim (S20 step 2)
        raise SystemExit(
            "tools/strings_en.py is retired (S20 step 2): use "
            "tools/strings_pl.py / tools/build_xcstrings.py instead. "
            f"Original error: {exc}")
    strings_en = module
    return module


CATALOG = os.path.join(ROOT, "PreWorkout", "Resources", "Localizable.xcstrings")
STRINGS_EN = os.path.join(ROOT, "tools", "strings_en.py")
STRINGS_PL = os.path.join(ROOT, "tools", "strings_pl.py")
KEY_MAPPING = os.path.join(ROOT, ".agents", "s20-key-mapping.json")
BUILDER = os.path.join(ROOT, "tools", "build_xcstrings.py")
SWIFT_GLOBS = ("PreWorkout/**/*.swift", "Shared/**/*.swift",
               "PreWorkoutLiveActivity/**/*.swift")

# Extended UI-call vocabulary (build_xcstrings.CALLS plus the patterns the
# S20 audit exercised: accessibilityLabel/Value, help, Link, verbatim).
EXT_CALLS = (
    r"(?:Text|Label|Button|Section|navigationTitle|TextField|SecureField|Toggle|"
    r"Picker|LabeledContent|DatePicker|Tag|ContentUnavailableView|"
    r"confirmationDialog|alert|accessibilityHint|accessibilityLabel|"
    r"accessibilityValue|help|Link|IconRow|IntField|DecimalField|DurationField|"
    r"chainRow|planRow|DisclosureGroup|NavigationLink|String\(localized:|"
    r"LocalizedStringResource\()"
)
PH_RE = re.compile(r"%\d+\$lld|%\d+\$@|%lld|%@|%d|%f")
DIACRITICS_RE = re.compile(r"[ąćęłńśźżĄĆĘŁŃŚŹŻ]")
DECISION_KEYS = ("Cross training", "Start", "Stop")
# Audit (.agents/audit-strings.md) spot-checks, recomputed live every run.
AUDIT_WATCHLIST = ("Koniec", "Aplikacja", "Czas utrzymań", "Czas utrzymania",
                   "Umiejętności", "Czas start", "Dzień")
NEEDS_DECISION_STATUSES = {
    "blocker-data-mismatch", "collision-needs-decision", "plural-needs-decision",
    "verbatim-no-translation", "decision-key", "dead-needs-decision",
    "data-only-not-in-catalog", "catalog-only-not-in-data",
}


def placeholders(text):
    return PH_RE.findall(text or "")


def strip_comment(line):
    """Cut a trailing // comment that is outside a double-quoted literal."""
    in_str, escaped, i = False, False, 0
    while i < len(line):
        c = line[i]
        if in_str:
            if escaped:
                escaped = False
            elif c == "\\":
                escaped = True
            elif c == '"':
                in_str = False
        else:
            if c == '"':
                in_str = True
            elif c == "/" and line[i + 1:i + 2] == "/":
                return line[:i]
        i += 1
    return line


def classify_context(prefix):
    """Kind of the syntactic slot a literal sits in, from the text before it."""
    if "DispatchQueue" in prefix:
        return "queue-label"
    if re.search(r"String\(localized:\s*$|LocalizedStringResource\([^)]*$", prefix):
        return "ui-call"
    if re.search(EXT_CALLS + r"\s*\(?\s*[^()\"]*$", prefix):
        return "ui-call"
    if re.search(r"\breturn\b[^()\"]*$", prefix):
        return "return"
    if re.search(r"\b(?:title|detail|label|subtitle)\s*:\s*$", prefix):
        return "field"
    if re.search(r"(?<![=!<>])=(?!=)\s*$", prefix) or re.search(r"\b(?:let|var)\b[^()\"]*$", prefix):
        return "assignment"
    return "other"


def strip_interpolations(literal):
    out, i = [], 0
    while i < len(literal):
        if literal.startswith("\\(", i):
            depth, j = 1, i + 2
            while j < len(literal) and depth:
                depth += {"(": 1, ")": -1}.get(literal[j], 0)
                j += 1
            i = j
        else:
            out.append(literal[i])
            i += 1
    return "".join(out)


def is_linguistic_missing(literal, prefix):
    """Filter for missing-UI scan: a plausible user-facing phrase, excluding
    SF Symbol names, storage/format identifiers and neutral unit formulas
    (numeric + kg/bpm/kcal compositions the audit classified as neutral)."""
    if "systemName" in prefix[-80:]:
        return False
    # Strip Swift interpolations first: variable names inside \(...) are not
    # user-facing static text and must not make a format string "linguistic".
    literal = strip_interpolations(literal)
    if DIACRITICS_RE.search(literal) and not re.fullmatch(r"[A-Za-z0-9_.\-]+", literal):
        return True
    if " " not in literal:
        return False
    words = re.findall(r"[^\W\d_]+", literal, flags=re.UNICODE)
    units = {"kg", "bpm", "kcal", "min", "cm", "m", "g", "sec"}
    verbatim = strings_en.VERBATIM if strings_en is not None else frozenset()
    return any(len(w) >= 3 and w not in verbatim
               and w.lower() not in units for w in words)


def scan_swift():
    """All double-quoted Swift literals, converted with builder.to_key().

    Returns (occurrences, missing_ui, verbatim_literals, triple_quote_files)
    where occurrences maps converted key -> [site dicts]. Line based (the
    repo has no triple-quoted literals; that is verified, not assumed).
    """
    files = sorted(
        p for pat in SWIFT_GLOBS
        for p in glob.glob(os.path.join(ROOT, pat), recursive=True))
    occurrences = collections.defaultdict(list)
    missing_ui = collections.defaultdict(list)
    verbatim_literals = []
    triple = []
    known = set(strings_en.EN) | set(strings_en.PLURALS) | set(strings_en.VERBATIM)
    for path in files:
        rel = os.path.relpath(path, ROOT).replace(os.sep, "/")
        prev = []
        with open(path, encoding="utf-8") as fh:
            lines = fh.read().splitlines()
        if any('"""' in ln for ln in lines):
            triple.append(rel)
        for lineno, raw in enumerate(lines, 1):
            line = strip_comment(raw)
            for m in re.finditer(builder.LIT, line):
                literal = m.group(1)
                key = builder.to_key(literal)
                prefix = "\n".join(prev[-2:] + [line[:m.start()]])
                kind = classify_context(prefix)
                site = {"file": rel, "line": lineno, "literal": literal,
                        "context": kind}
                occurrences[key].append(site)
                if (key not in known and kind in ("ui-call", "return", "field")
                        and is_linguistic_missing(literal, prefix)):
                    missing_ui[key].append(site)
            vm = re.search(r"Text\(verbatim:\s*" + builder.LIT, line)
            if vm and is_linguistic_missing(vm.group(1), line[:vm.start()]):
                verbatim_literals.append(
                    {"file": rel, "line": lineno, "literal": vm.group(1)})
            prev.append(line)
    return occurrences, missing_ui, verbatim_literals, triple, files


def source_duplicates():
    """Duplicate keys in the EN / PLURALS dict literals of strings_en.py.

    A plain dict silently keeps the last value, so AST is the only way to
    see definitions that Python already collapsed (audit X1).
    """
    with open(STRINGS_EN, encoding="utf-8") as fh:
        tree = ast.parse(fh.read())
    out = {}
    for node in tree.body:
        if not (isinstance(node, ast.Assign) and isinstance(node.value, ast.Dict)):
            continue
        for target in node.targets:
            if isinstance(target, ast.Name) and target.id in ("EN", "PLURALS"):
                keys = [k.value for k in node.value.keys
                        if isinstance(k, ast.Constant)]
                counts = collections.Counter(keys)
                dups = {k: c for k, c in sorted(counts.items()) if c > 1}
                values = {}
                for k, v in zip(node.value.keys, node.value.values):
                    if isinstance(k, ast.Constant):
                        values.setdefault(k.value, []).append(
                            ast.literal_eval(v) if target.id == "EN" else "...")
                out[target.id] = {
                    "literal_entries": len(keys), "unique_keys": len(set(keys)),
                    "duplicates": [{"key": k, "count": c, "values": values[k]}
                                   for k, c in dups.items()]}
    return out


def load_catalog():
    with open(CATALOG, encoding="utf-8") as fh:
        return json.load(fh)


def plural_values(entry, lang):
    """{form: value} for a plural localization, unwrapping stringUnit."""
    try:
        forms = entry["localizations"][lang]["variations"]["plural"]
        return {k: v["stringUnit"]["value"] for k, v in forms.items()}
    except (KeyError, TypeError):
        return {}


def build_plan():
    load_strings_en()  # step 1 needs the pre-migration data module
    catalog_doc = load_catalog()
    catalog = catalog_doc["strings"]
    occurrences, missing_ui, verbatim_literals, triple, files = scan_swift()
    duplicates = source_duplicates()

    en_data = strings_en.EN
    # EN value -> old Polish keys (collision groups among unit keys).
    by_en = collections.defaultdict(list)
    for old_key in sorted(en_data):
        by_en[en_data[old_key]].append(old_key)
    collision_groups = {v: ks for v, ks in sorted(by_en.items()) if len(ks) > 1}

    entries = []
    for old_key in sorted(catalog):
        entry = catalog[old_key]
        sites = occurrences.get(old_key, [])
        flags = []
        en_text = None
        candidate = None
        if entry.get("shouldTranslate") is False:
            kind, status = "verbatim", "verbatim-no-translation"
            candidate = old_key
            flags.append("verbatim-shouldTranslate-false")
            if old_key not in strings_en.VERBATIM:
                flags.append("verbatim-not-in-strings_en-VERBATIM")
        elif any("variations" in loc for loc in entry.get("localizations", {}).values()):
            kind, status = "plural", "plural-needs-decision"
            flags.append("plural-variant")
            pl_forms = plural_values(entry, "pl")
            en_forms = plural_values(entry, "en")
            data_pl, data_en = strings_en.PLURALS.get(old_key, ({}, {}))
            en_text = en_forms.get("other")
            candidate = en_forms.get("other")  # analogue of the PL many/other key
            if old_key not in strings_en.PLURALS:
                flags.append("plural-not-in-strings_en-PLURALS")
            elif data_pl != pl_forms or data_en != en_forms:
                flags.append("plural-catalog-data-mismatch")
        else:
            kind = "unit"
            loc_en = entry.get("localizations", {}).get("en", {})
            en_text = loc_en.get("stringUnit", {}).get("value")
            flags_for_unit = []
            if en_text is None:
                flags_for_unit.append("catalog-en-missing")
            if old_key not in en_data:
                flags_for_unit.append("catalog-only-not-in-data")
            elif en_data[old_key] != en_text:
                flags_for_unit.append("catalog-data-en-mismatch")
            if en_text is not None:
                if en_text in collision_groups:
                    flags_for_unit.append("collision-en-value")
                if en_text != old_key and en_text in catalog:
                    flags_for_unit.append("en-value-equals-other-old-key")
                if en_text in DECISION_KEYS and old_key not in DECISION_KEYS:
                    flags_for_unit.append("en-value-is-decision-key")
                if en_text == old_key:
                    flags_for_unit.append("identical-pl-en")
                if placeholders(old_key) != placeholders(en_text):
                    flags_for_unit.append("placeholder-sequence-mismatch")
                if DIACRITICS_RE.search(en_text):
                    flags_for_unit.append("en-contains-polish-diacritics")
            flags.extend(flags_for_unit)
            blockers = {"catalog-en-missing", "catalog-only-not-in-data",
                        "catalog-data-en-mismatch", "placeholder-sequence-mismatch",
                        "en-contains-polish-diacritics"}
            if blockers & set(flags_for_unit):
                status, candidate = "blocker-data-mismatch", None
            elif "collision-en-value" in flags_for_unit:
                status, candidate = "collision-needs-decision", None
            elif old_key in DECISION_KEYS:
                status, candidate = "decision-key", en_text
            elif en_text == old_key:
                status, candidate = "identical-legit", en_text
            else:
                status, candidate = "ready-en-key", en_text
        if not sites:
            flags.append("no-swift-literal-found")
            if status in ("ready-en-key", "identical-legit"):
                status = "dead-needs-decision"
        if old_key in DECISION_KEYS and "decision-key" not in flags:
            flags.append("decision-key")
        entries.append({
            "old_key": old_key, "type": kind, "status": status, "flags": flags,
            "proposed_key": candidate, "proposed_en_text": en_text,
            "en_value_in_data": en_data.get(old_key),
            "collision_group": collision_groups.get(en_text) if kind == "unit" else None,
            "call_site_count": len(sites), "call_sites": sites,
        })

    # Data entries that never reached the catalog (or plural data gaps).
    data_only = []
    for old_key in sorted(set(en_data) - set(catalog)):
        data_only.append({"old_key": old_key, "type": "unit",
                          "status": "data-only-not-in-catalog",
                          "proposed_en_text": en_data[old_key],
                          "call_site_count": len(occurrences.get(old_key, [])),
                          "call_sites": occurrences.get(old_key, [])})
    for old_key in sorted(set(strings_en.VERBATIM) - set(catalog)):
        data_only.append({"old_key": old_key, "type": "verbatim-data-only",
                          "status": "data-only-not-in-catalog",
                          "proposed_en_text": None,
                          "call_site_count": len(occurrences.get(old_key, [])),
                          "call_sites": occurrences.get(old_key, [])})
    for old_key in sorted(set(strings_en.PLURALS) - set(catalog)):
        data_only.append({"old_key": old_key, "type": "plural",
                          "status": "data-only-not-in-catalog",
                          "proposed_en_text": strings_en.PLURALS[old_key][1].get("other"),
                          "call_site_count": len(occurrences.get(old_key, [])),
                          "call_sites": occurrences.get(old_key, [])})

    builder_keys = builder.code_keys()
    builder_missing = sorted(
        k for k in builder_keys
        if k not in en_data and k not in strings_en.PLURALS
        and k not in strings_en.VERBATIM)
    builder_unused = sorted(
        k for k in list(en_data) + list(strings_en.PLURALS) if k not in builder_keys)

    def count(pred):
        return sum(1 for e in entries if pred(e))

    rewrite_sites = sum(e["call_site_count"] for e in entries
                        if e["type"] == "unit" and e["proposed_en_text"] is not None
                        and e["proposed_en_text"] != e["old_key"])
    summary = {
        "catalog_keys_total": len(catalog),
        "catalog_by_type": dict(collections.Counter(e["type"] for e in entries)),
        "source_language_current": catalog_doc.get("sourceLanguage"),
        "strings_en_entries": len(en_data),
        "strings_en_plural_entries": len(strings_en.PLURALS),
        "strings_en_verbatim_entries": len(strings_en.VERBATIM),
        "source_duplicates": duplicates,
        "collision_groups": len(collision_groups),
        "collision_keys_involved": sum(len(v) for v in collision_groups.values()),
        "identical_pl_en": count(lambda e: "identical-pl-en" in e["flags"]),
        "plural_keys": count(lambda e: e["type"] == "plural"),
        "verbatim_keys": count(lambda e: e["type"] == "verbatim"),
        "needs_decision_entries": count(lambda e: e["status"] in NEEDS_DECISION_STATUSES),
        "ready_en_key_entries": count(lambda e: e["status"] == "ready-en-key"),
        "dead_by_extended_scan": [e["old_key"] for e in entries
                                  if "no-swift-literal-found" in e["flags"]],
        "builder_code_keys_count": len(builder_keys),
        "builder_missing_translations": builder_missing,
        "builder_unused_note": builder_unused,
        "data_only_not_in_catalog": [d["old_key"] for d in data_only],
        "missing_ui_literals": {k: len(v) for k, v in sorted(missing_ui.items())},
        "verbatim_text_literals_with_words": verbatim_literals,
        "swift_files_scanned": len(files),
        "triple_quote_files": triple,
        "unit_literal_occurrences": sum(
            e["call_site_count"] for e in entries if e["type"] == "unit"),
        "rewrite_literal_occurrences": rewrite_sites,
        "rewrite_distinct_keys": count(
            lambda e: e["type"] == "unit" and e["proposed_en_text"] is not None
            and e["proposed_en_text"] != e["old_key"] and e["call_site_count"] > 0),
        "identical_literal_occurrences_untouched": sum(
            e["call_site_count"] for e in entries
            if "identical-pl-en" in e["flags"]),
        "decision_keys": [
            {"key": k, "en": en_data.get(k),
             "call_sites": occurrences.get(k, [])} for k in DECISION_KEYS],
        "audit_watchlist_live": [
            {"key": k, "en_in_data": en_data.get(k),
             "in_catalog": k in catalog,
             "call_site_count": len(occurrences.get(k, [])),
             "call_sites": occurrences.get(k, [])} for k in AUDIT_WATCHLIST],
        "inputs_sha256": {
            "Localizable.xcstrings": sha256(CATALOG),
            "tools/strings_en.py": sha256(STRINGS_EN),
            "tools/build_xcstrings.py": sha256(BUILDER),
        },
    }
    return {
        "schema": "s20-migration-plan/1",
        "mode": "dry-run (no catalog / strings_en / builder / Swift writes)",
        "summary": summary,
        "collision_groups": [{"en_value": v, "old_keys": ks} for v, ks in
                             sorted(collision_groups.items())],
        "entries": entries,
        "data_only": data_only,
        "missing_ui_literals": [
            {"converted_key": k, "call_sites": missing_ui[k]}
            for k in sorted(missing_ui)],
        "successor_design": SUCCESSOR_DESIGN,
        "step2_ordered_steps": STEP2_STEPS,
    }


def sha256(path):
    with open(path, "rb") as fh:
        return hashlib.sha256(fh.read()).hexdigest()


SUCCESSOR_DESIGN = {
    "new_data_module": "tools/strings_pl.py",
    "schema": {
        "PL": "dict[str, str]: new EN key (or symbolic key) -> Polish translation; "
              "the exact old Polish literal for unambiguous keys.",
        "PLURALS": "dict[str, tuple[dict, dict]]: new EN key -> (PL forms "
                   "{one,few,many,other}, EN forms {one,other}); same tuple "
                   "shape as today, keyed by EN instead of PL.",
        "EN_EXCEPTIONS": "dict[str, str]: only for symbolic keys whose EN "
                         "source text differs from the key (collision splits); "
                         "absent key means EN source text == key.",
        "VERBATIM": "unchanged set, moved next to the PL data.",
    },
    "builder_changes": [
        "sourceLanguage: 'pl' -> 'en' (and project.yml developmentLanguage "
        "pl -> en in the same step).",
        "unit entry: {localizations: {en: unit(EN_EXCEPTIONS.get(k, k)), "
        "pl: unit(PL[k])}}; plural entry from PLURALS (pl + en forms); "
        "verbatim entries unchanged ({shouldTranslate: False}).",
        "code_keys() stays the parity guard: its CALLS patterns now match "
        "EN literals in Swift; the generic '(title|detail|label):' pattern "
        "must exclude DispatchQueue(label:) false positives, and "
        "accessibilityLabel/accessibilityValue/help should be added.",
    ],
    "byte_stability": [
        "Keep the exact serialization: json.dump(catalog, ensure_ascii=False, "
        "indent=2) + trailing newline, top-level order sourceLanguage/strings/"
        "version, version '1.0'.",
        "Sort the strings dict by the NEW key with Python sorted() (Unicode "
        "code points), exactly as today sorts by the PL key; the one-time "
        "reorder diff is expected and reviewable via the plan JSON.",
        "Emit plural forms in fixed insertion order (PL one/few/many/other, "
        "EN one/other) and verbatim keys through the same sorted dict; no "
        "timestamps, no set-iteration order leaks into the file.",
        "Verify: generate twice, sha256 must be identical; then a third run "
        "after a no-op data touch must still match (git diff empty).",
    ],
}

STEP2_STEPS = [
    "0. Decyzje człowieka z raportu kroku 1: kolizje (merge vs klucz symboliczny "
    "per grupa), konwencja klucza plural (kandydat: forma EN 'other'), wartości "
    "PL dla Cross training / Start / Stop, brakujący literał UI spoza katalogu, "
    "ew. duplikaty definicji w strings_en.py. Zapisać jako dated entry w "
    "docs/decisions/decisions.md.",
    "1. Wygenerować tools/strings_pl.py z planu (PL wg kluczy EN/symbolicznych, "
    "PLURALS klucz EN -> (formy PL, formy EN), EN_EXCEPTIONS tylko dla kluczy "
    "symbolicznych, VERBATIM bez zmian); round-trip: dla każdego starego klucza "
    "odzyskane PL == stary literał PL, dla plural identyczne słowniki form.",
    "2. Przepisać tools/build_xcstrings.py na generowanie EN -> PL "
    "(sourceLanguage en, serializacja bez zmian bajtowo), łącznie z poprawką "
    "false-positive DispatchQueue(label:) w code_keys() i dodaniem "
    "accessibilityLabel/accessibilityValue/help do wzorców.",
    "3. Przepisać literały Swift wg planu JSON: tylko statyczne segmenty "
    "literału PL -> EN, wyrażenia interpolacji bez zmian, kolejność "
    "placeholderów po konwersji zgodna z planem (skrypt kroku 1: 0 niezgodności); "
    "identyczne i verbatim bez zmian; kolizje wg decyzji z kroku 0 "
    "(merge albo klucz symboliczny).",
    "4. project.yml: developmentLanguage pl -> en (regeneracja .xcodeproj "
    "dopiero na Macu/CI; nie edytować wygenerowanego projektu).",
    "5. Wygenerować katalog (python tools/build_xcstrings.py), zweryfikować "
    "bajtowo: dwukrotne generowanie -> identyczny sha256, JSON parsuje się, "
    "sourceLanguage == en, każdy klucz unit ma en+pl, każdy plural ma formy "
    "pl one/few/many/other i en one/other, builder nie zgłasza missing/unused.",
    "6. Weryfikacja statyczna: grep nie znajduje starych kluczy PL jako "
    "literałów UI (poza identycznymi/verbatim/danymi PL), sekwencje "
    "placeholderów PL↔EN zgodne per wpis, tester przegląda pełny diff; "
    "runtime potwierdza dopiero macOS CI po zatwierdzonym pushu/tagu.",
    "7. Commit/push dopiero po werdykcie testera i osobnej zgodzie "
    "użytkownika; bez TestFlight/signon bez wyraźnej instrukcji.",
]


def render_report(plan):
    s = plan["summary"]
    L = []
    L.append("# S20 krok 1: plan migracji stringów PL-source -> EN-source (dry-run)")
    L.append("")
    L.append("Wygenerowano przez: `python tools/migrate_strings_to_en.py --dry-run "
             "--report .agents/s20-migration-plan.md --plan "
             ".agents/s20-migration-plan.json`. Tryb dry-run: skrypt nie modyfikuje "
             "`Localizable.xcstrings`, `tools/strings_en.py`, `tools/build_xcstrings.py` "
             "ani żadnego pliku Swift; zapisuje wyłącznie jawnie wskazane wyjścia. "
             "Pełny plan maszynowy (każdy klucz + miejsca wywołań) jest w "
             "`s20-migration-plan.json` obok tego raportu.")
    L.append("")
    L.append("## Metoda")
    L.append("")
    L.append("- Źródła: katalog `PreWorkout/Resources/Localizable.xcstrings`, dane "
             "`tools/strings_en.py` (`EN`, `PLURALS`, `VERBATIM`), skan wszystkich "
             f"plików Swift ({s['swift_files_scanned']} plików), konwersja literałów "
             "przez tę samą `to_key()` co `build_xcstrings.py` (interpolacje -> "
             "`%@`/`%lld` wg ostatniej nazwy w wyrażeniu).")
    L.append("- Miejsca wywołań liczone szerzej niż w builderze: każdy literał "
             "`\"...\"`, którego skonwertowany klucz jest w katalogu, z klasyfikacją "
             "kontekstu (ui-call / return / field / assignment / other / "
             "queue-label). Komentarze `//` są odcinane; skrypt weryfikuje brak "
             "literałów trójcudzysłowowych i zgłasza pliki, gdyby się pojawiły "
             f"(obecnie: {s['triple_quote_files'] or 'brak'}).")
    L.append("- Proponowany klucz = istniejące tłumaczenie EN, gdy: brak kolizji, "
             "sekwencja placeholderów PL == EN, brak blokera danych. Kolizje, "
             "pluraly i wpisy verbatim wymagają nazwania/decyzji człowieka "
             "(proponowany klucz = null, kandydat podany osobno).")
    L.append("")
    L.append("## Liczby bazowe")
    L.append("")
    L.append(f"- Katalog: {s['catalog_keys_total']} kluczy "
             f"(unit {s['catalog_by_type'].get('unit', 0)}, plural "
             f"{s['catalog_by_type'].get('plural', 0)}, verbatim "
             f"{s['catalog_by_type'].get('verbatim', 0)}), "
             f"`sourceLanguage: {s['source_language_current']}`.")
    dupe_txt = "; ".join(
        f"{name}: {d['literal_entries']} wpisów, {d['unique_keys']} unikalnych, "
        f"duplikaty: {[x['key'] for x in d['duplicates']] or 'brak'}"
        for name, d in s["source_duplicates"].items())
    L.append(f"- Dane `strings_en.py`: EN {s['strings_en_entries']}, PLURALS "
             f"{s['strings_en_plural_entries']}, VERBATIM "
             f"{s['strings_en_verbatim_entries']}. Duplikaty definicji (AST): {dupe_txt}.")
    L.append(f"- Placeholdery: sekwencje PL↔EN niezgodne dla "
             f"{sum(1 for e in plan['entries'] if 'placeholder-sequence-mismatch' in e['flags'])} "
             "kluczy unit; EN z polskimi diakrytykami: "
             f"{sum(1 for e in plan['entries'] if 'en-contains-polish-diacritics' in e['flags'])}.")
    L.append(f"- Literały w Swift: wystąpień kluczy unit "
             f"{s['unit_literal_occurrences']}, w tym do przepisania "
             f"(EN != PL) {s['rewrite_literal_occurrences']} wystąpień w "
             f"{s['rewrite_distinct_keys']} kluczach; identyczne ({s['identical_pl_en']} "
             f"kluczy) {s['identical_literal_occurrences_untouched']} wystąpień bez zmian.")
    queue_fp = [k for k in s["builder_missing_translations"]
                if k.startswith("preworkout.")]
    L.append(f"- Builder (wąskie wzorce): `code_keys()` = {s['builder_code_keys_count']}, "
             f"missing: {s['builder_missing_translations']}"
             + (f" (w tym {len(queue_fp)} etykiet DispatchQueue — false-positive "
                "wzorca `label:` buildera, nie tekst UI)" if queue_fp else "")
             + f", nieużyte wg buildera: {s['builder_unused_note']}. "
             "Wykryte queue-label to false-positive wzorca `label:` (patrz Ryzyka).")
    L.append(f"- Martwe klucze wg skanu rozszerzonego: "
             f"{s['dead_by_extended_scan'] or 'brak'} (builder zgłasza więcej, bo nie "
             "obejmuje np. `accessibilityLabel` ani literałów-wartości pól).")
    L.append(f"- Wpisy w danych, których nie ma w katalogu: "
             f"{s['data_only_not_in_catalog'] or 'brak'}.")
    L.append("")
    L.append("## Kolizje (ta sama wartość EN dla kilku kluczy PL)")
    L.append("")
    L.append(f"{s['collision_groups']} grup, {s['collision_keys_involved']} kluczy. "
             "Każda grupa: decyzja merge (PL traci rozróżnienie) albo osobne klucze "
             "symboliczne (wtedy EN != klucz i potrzebny wpis w `EN_EXCEPTIONS`).")
    L.append("")
    by_old = {e["old_key"]: e for e in plan["entries"]}
    for g in plan["collision_groups"]:
        parts = "; ".join(
            f"`{k}` (wywołań: {by_old[k]['call_site_count']}, "
            f"miejsca: {', '.join(site['file'] + ':' + str(site['line']) for site in by_old[k]['call_sites'][:3])})"
            for k in g["old_keys"])
        L.append(f"- EN `{g['en_value']}` <- {parts}")
    L.append("")
    L.append("## Kategorie do decyzji")
    L.append("")
    L.append(f"### Plural ({s['plural_keys']})")
    L.append("")
    for e in plan["entries"]:
        if e["type"] == "plural":
            sites = ", ".join(f"{x['file']}:{x['line']}" for x in e["call_sites"])
            L.append(f"- `{e['old_key']}` -> kandydat EN `{e['proposed_key']}` "
                     f"(forma other), wywołań: {e['call_site_count']} ({sites})")
    L.append("")
    L.append(f"### Verbatim ({s['verbatim_keys']} w katalogu)")
    L.append("")
    verb = [e["old_key"] for e in plan["entries"] if e["type"] == "verbatim"]
    L.append("- W katalogu bez tłumaczenia, klucz bez zmian: "
             + ", ".join(f"`{v}`" for v in verb) + ".")
    data_only_verb = [d["old_key"] for d in plan["data_only"]
                      if d["type"] == "verbatim-data-only"]
    if data_only_verb:
        L.append("- Tylko w `VERBATIM` danych (builder emituje je wyłącznie, gdy "
                 "`code_keys()` je znajdzie): " + ", ".join(f"`{v}`" for v in data_only_verb) + ".")
    L.append("")
    L.append(f"### Identyczne PL=EN ({s['identical_pl_en']})")
    L.append("")
    ident = [e["old_key"] for e in plan["entries"] if "identical-pl-en" in e["flags"]]
    L.append("- Klucz i wartość PL bez zmian po migracji: "
             + ", ".join(f"`{v}`" for v in ident) + ".")
    L.append("")
    L.append("### Klucze decyzyjne Cross training / Start / Stop")
    L.append("")
    for d in s["decision_keys"]:
        sites = ", ".join(f"{x['file']}:{x['line']}" for x in d["call_sites"]) or "brak"
        L.append(f"- `{d['key']}` (EN `{d['en']}`, wywołań: {len(d['call_sites'])}) "
                 f"miejsca: {sites}. Po migracji PL dostaje tę samą wartość — "
                 "zapis zapożyczenia do decyzji.")
    start_collision = [g for g in plan["collision_groups"] if g["en_value"] == "Start"]
    if start_collision:
        others = ", ".join(f"`{k}`" for k in start_collision[0]["old_keys"]
                           if k != "Start")
        L.append("- Uwaga: EN `Start` jest też wartością klucza " + others +
                 " — grupa kolizji powyżej, nie tylko decyzja o zapożyczeniu.")
    L.append("")
    L.append("### Literały UI spoza katalogu/danych")
    L.append("")
    if plan["missing_ui_literals"]:
        for m in plan["missing_ui_literals"]:
            sites = ", ".join(f"{x['file']}:{x['line']}" for x in m["call_sites"])
            L.append(f"- `{m['converted_key']}` — {len(m['call_sites'])} wywołań: {sites}")
    else:
        L.append("- Brak.")
    if s["verbatim_text_literals_with_words"]:
        L.append("- `Text(verbatim:)` ze słowami (formuły/etykiety poza katalogiem): "
                 + "; ".join(f"`{v['literal']}` ({v['file']}:{v['line']})"
                             for v in s["verbatim_text_literals_with_words"]) + ".")
    L.append("")
    L.append("### Kontrola audytu (.agents/audit-strings.md) na żywych danych")
    L.append("")
    for w in s["audit_watchlist_live"]:
        L.append(f"- `{w['key']}`: EN w danych = `{w['en_in_data']}`, "
                 f"w katalogu: {w['in_catalog']}, wywołań: {w['call_site_count']}"
                 + (f" ({', '.join(x['file'] + ':' + str(x['line']) for x in w['call_sites'][:3])})"
                    if w["call_sites"] else ""))
    L.append("- Rozjazdy audyt↔żywe dane (m.in. duplikaty X1, martwe klucze X2, "
             "uwagi X3, brakujące `Dzień` z F) rozstrzyga ten raport liczony z "
             "bieżącego repo, nie tekst audytu.")
    L.append("")
    L.append("## Ryzyka")
    L.append("")
    L.append("- Placeholder specifiers: `builder.to_key()` nadaje `%@`/`%lld` wg "
             "ostatniej nazwy w interpolacji (heurystyka `INT_NAMES`). Ten sam "
             "tekst UI z inną nazwą zmiennej daje inny klucz — np. żywy przypadek "
             "`Ćwiczenie z interpolacją session.current + 1` (patrz missing powyżej). "
             "Przepisywanie w kroku 2 musi zachować wyrażenia interpolacji "
             "1:1 i sprawdzać sekwencję `%lld`/`%@` po konwersji, nie tylko liczbę.")
    L.append("- Kolejność podstawień: przykładowo makro `B/%@ g · T/%@ g · W/%@ g` "
             "-> `P/F/C` zmienia statyczne litery, nie kolejność; skrypt flaguje "
             "każdą zmianę sekwencji placeholderów jako blocker, bo po migracji "
             "nie ma bezpiecznej automatycznej zamiany.")
    L.append("- Plural variants: PL ma formy one/few/many/other, EN tylko "
             "one/other; klucz Swift musi po konwersji trafić dokładnie w klucz "
             "katalogu. Kandydat (forma EN other) wymaga decyzji, bo dla "
             "`Ćwiczeń: %lld` dzisiejszy klucz PL to forma many, a EN gubi/zmienia "
             "etykietę względem PL — rozstrzygnąć przed krokiem 2.")
    L.append("- Verbatim formulas: `Text(verbatim:` z tekstem słownym omija "
             "katalog; lista powyżej jest wejściem do decyzji (zlokalizować albo "
             "świadomie zostawić). Symbole SF w `VERBATIM` danych, których "
             "builder nie emituje, nie są tekstem UI.")
    L.append("- Decision keys: `Start` należy jednocześnie do kolizji "
             "(`Początek`, `Start`) — merge vs symboliczny klucz rozstrzyga obie "
             "kwestie naraz; `Cross training` i `Stop` to zapożyczenia PL do "
             "świadomego zapisania w decisions.md.")
    L.append("- Kolizje skrót↔pełna forma (np. `Tydz.`/`Tydzień`, `Mies.`/`Miesiąc`): "
             "merge kasuje PL rozróżnienie skrótu; klucze symboliczne je zachowują "
             "kosztem założenia klucz != EN w tych wpisach.")
    L.append("- Bajtowa stabilność: sortowanie po nowym kluczu EN zmieni kolejność "
             "całego katalogu (oczekiwany, jednorazowy diff). Bez zmian serializacji "
             "(indent=2, ensure_ascii=False, końcowy newline, `version: 1.0`) "
             "ponowne generowanie musi dawać identyczny sha256.")
    L.append("- Skan jest liniowy (pojedyncze linie, komentarz `//` odcinany "
             "poza literałem); konkatenacje literałów przez `+` i literały "
             "budowane dynamicznie wymagają ręcznego przeglądu diffu w kroku 2, "
             "a literały `var`/`let` trzymane w przypisaniach są liczone jako miejsca "
             "wywołań, nie tylko bezpośrednie `Text(...)`.")
    L.append("")
    L.append("## Projekt następcy generowania (EN -> PL)")
    L.append("")
    L.append("- Nowy moduł danych: `tools/strings_pl.py` z `PL` (klucz EN/symboliczny "
             "-> PL), `PLURALS` (klucz EN -> (formy PL, formy EN)), `EN_EXCEPTIONS` "
             "(tylko klucze symboliczne, gdzie EN != klucz) i `VERBATIM` bez zmian.")
    L.append("- `build_xcstrings.py`: `sourceLanguage: en`, wpisy unit = "
             "`{en: unit(EN_EXCEPTIONS.get(k, k)), pl: unit(PL[k])}`, pluraly z "
             "`PLURALS`, serializacja bez zmian; `code_keys()` bez "
             "false-positive `DispatchQueue(label:)`, z dodanymi "
             "`accessibilityLabel/accessibilityValue/help`.")
    L.append("- Bajtowa stabilność: ten sam `json.dump(..., ensure_ascii=False, "
             "indent=2)` + końcowy newline, sortowanie po nowym kluczu, stała "
             "kolejność form plural, verbatim przez ten sam posortowany słownik; "
             "weryfikacja = dwukrotne generowanie i identyczny sha256.")
    L.append("")
    L.append("## Dokładna kolejność wdrożenia (krok 2)")
    L.append("")
    for step in plan["step2_ordered_steps"]:
        L.append(f"- {step}")
    L.append("")
    L.append("## Dowód kroku 1")
    L.append("")
    L.append("- Pliki wejściowe (sha256): " + "; ".join(
        f"`{k}` = `{v}`" for k, v in sorted(s["inputs_sha256"].items())) + ".")
    L.append("- Komenda: `python tools/migrate_strings_to_en.py --dry-run "
             "--plan .agents/s20-migration-plan.json "
             "--report .agents/s20-migration-plan.md`. Krok 1 nie zmienia katalogu, "
             "danych, buildera ani Swift; runtime/build tylko macOS CI po "
             "zatwierdzonym pushu (brak Xcode na tym hoście).")
    L.append("")
    return "\n".join(L)


# ---------------------------------------------------------------------------
# S20 step 2 applier: execute .agents/s20-key-mapping.json on Swift + emit
# tools/strings_pl.py. Pure planning first (dry-run report), writes only on
# --apply, aborts without writes on any unresolvable site.
# ---------------------------------------------------------------------------

STEP2_EXCLUDED_BASENAMES = {"HealthSync.swift"}
STEP2_PL_FORMS = ("one", "few", "many", "other")
STEP2_EN_FORMS = ("one", "other")


def fail_step2(message):
    raise SystemExit(f"step2: {message}")


def comment_index(line):
    """Index where a trailing // comment starts (outside a literal), or len."""
    in_str, escaped, i = False, False, 0
    while i < len(line):
        c = line[i]
        if in_str:
            if escaped:
                escaped = False
            elif c == "\\":
                escaped = True
            elif c == '"':
                in_str = False
        else:
            if c == '"':
                in_str = True
            elif c == "/" and line[i + 1:i + 2] == "/":
                return i
        i += 1
    return len(line)


def parse_literal(literal):
    """Split a Swift literal body into (statics, interpolation sources, inners)."""
    statics, sources, inners, buf = [], [], [], []
    i = 0
    while i < len(literal):
        if literal.startswith("\\(", i):
            depth, j = 1, i + 2
            while j < len(literal) and depth:
                depth += {"(": 1, ")": -1}.get(literal[j], 0)
                j += 1
            if depth:
                raise ValueError(f"unbalanced interpolation in {literal!r}")
            statics.append("".join(buf))
            buf = []
            sources.append(literal[i:j])
            inners.append(literal[i + 2:j - 1])
            i = j
        else:
            buf.append(literal[i])
            i += 1
    statics.append("".join(buf))
    rebuilt = "".join(
        s + (sources[n] if n < len(sources) else "")
        for n, s in enumerate(statics))
    if rebuilt != literal:
        raise ValueError(f"literal round-trip mismatch: {literal!r}")
    return statics, sources, inners


def template_statics(template):
    return PH_RE.split(template)


def has_top_level_comma(expr):
    depth, in_str, esc = 0, False, False
    for c in expr:
        if in_str:
            if esc:
                esc = False
            elif c == "\\":
                esc = True
            elif c == '"':
                in_str = False
        elif c == '"':
            in_str = True
        elif c in "([":
            depth += 1
        elif c in ")]":
            depth -= 1
        elif c == "," and depth == 0:
            return True
    return False


def load_existing_strings_pl():
    if not os.path.exists(STRINGS_PL):
        return None
    spec = importlib.util.spec_from_file_location("s20_strings_pl_existing", STRINGS_PL)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return {
        "pl": dict(module.PL),
        "plurals": {k: (dict(p), dict(e)) for k, (p, e) in module.PLURALS.items()},
        "exceptions": dict(module.EN_EXCEPTIONS),
        "verbatim": set(module.VERBATIM),
        "code_side": set(getattr(module, "CODE_SIDE_ONLY", ())),
    }


def queue_label_keys(swift_files):
    keys = set()
    for path in swift_files:
        with open(path, encoding="utf-8") as fh:
            keys.update(re.findall(
                r'DispatchQueue\s*\(\s*label:\s*"([^"]*)"', fh.read()))
    return keys


def swift_files_step2():
    files = sorted({p for pat in SWIFT_GLOBS
                    for p in glob.glob(os.path.join(ROOT, pat), recursive=True)})
    return files


def build_effective_step2():
    if not os.path.exists(KEY_MAPPING):
        fail_step2(f"brak pliku mappingu: {os.path.relpath(KEY_MAPPING, ROOT)}")
    with open(KEY_MAPPING, encoding="utf-8") as fh:
        mapping = json.load(fh)
    catalog_doc = load_catalog()
    catalog = catalog_doc.get("strings", {})
    pre = catalog_doc.get("sourceLanguage") == "pl"
    existing = load_existing_strings_pl()
    if not pre and existing is None:
        fail_step2("katalog jest już EN-source, ale brak tools/strings_pl.py")
    se = load_strings_en() if pre else None

    derived_pl, derived_plurals, derived_exc = {}, {}, {}
    verbatim_keep, code_side, rewrite = set(), set(), {}
    # SF Symbol names used via Image(systemName:) stay code-side only
    # (mapping how_to_consume: VERBATIM data-only arrows, never catalog).
    code_side.update({"arrow.down.circle", "arrow.up.circle"})
    excluded_dead, extensions = [], []

    def put_unit(new_key, pl_value, old_key):
        if new_key in derived_pl and derived_pl[new_key] != pl_value:
            fail_step2(f"kolizja nowego klucza {new_key!r} dla {old_key!r}: "
                       f"{derived_pl[new_key]!r} != {pl_value!r}")
        derived_pl[new_key] = pl_value

    def put_plural(new_key, pl_forms, en_forms, old_key):
        value = (dict(pl_forms), dict(en_forms))
        if new_key in derived_plurals and derived_plurals[new_key] != value:
            fail_step2(f"kolizja klucza plural {new_key!r} dla {old_key!r}")
        if new_key in derived_pl:
            fail_step2(f"klucz {new_key!r} jest jednocześnie unit i plural ({old_key!r})")
        derived_plurals[new_key] = value

    for e in mapping["entries"]:
        old_key, new_key = e["old_key"], e["new_key"]
        action = e["catalog_action"]
        if action == "drop":
            code_side.add(old_key)
            continue
        if action == "verbatim":
            verbatim_keep.add(new_key)
            continue
        if pre:
            if old_key not in catalog:
                excluded_dead.append(old_key)
                continue
        elif new_key not in existing["pl"] and new_key not in existing["plurals"]:
            excluded_dead.append(old_key)
            continue
        if action == "unit":
            if new_key is None or e["pl_value"] is None:
                fail_step2(f"wpis unit bez new_key/pl_value: {old_key!r}")
            put_unit(new_key, e["pl_value"], old_key)
            if e["en_exception"]:
                if new_key in derived_exc and derived_exc[new_key] != e["en_text"]:
                    fail_step2(f"kolizja EN_EXCEPTIONS dla {new_key!r}")
                derived_exc[new_key] = e["en_text"]
            if new_key != old_key:
                rewrite[old_key] = (new_key, e["en_text"], bool(e["en_exception"]))
        elif action == "plural":
            if new_key is None or not e["pl_forms"] or not e["en_forms"]:
                fail_step2(f"wpis plural bez form: {old_key!r}")
            put_plural(new_key, e["pl_forms"], e["en_forms"], old_key)
            if new_key != old_key:
                rewrite[old_key] = (new_key, e["en_forms"].get("other"), False)
        else:
            fail_step2(f"nieznany catalog_action {action!r} dla {old_key!r}")

    if pre:
        # Keys added to catalog/data after the mapping snapshot (same rule:
        # new_key = EN value / EN plural 'other', PL = old key). This covers
        # the planned missing literal "Ćwiczenie %@ z %lld" too.
        qkeys = queue_label_keys(swift_files_step2())
        mapping_old = {e["old_key"] for e in mapping["entries"]}
        for old_key in sorted(set(catalog) - mapping_old):
            if old_key in qkeys:
                code_side.add(old_key)
                extensions.append(old_key + " [queue-label: code-side]")
                continue
            entry = catalog[old_key]
            if entry.get("shouldTranslate") is False:
                verbatim_keep.add(old_key)
                extensions.append(old_key + " [verbatim]")
                continue
            locs = entry.get("localizations", {})
            if any("variations" in loc for loc in locs.values()):
                pl_forms, en_forms = plural_values(entry, "pl"), plural_values(entry, "en")
                new_key = en_forms.get("other")
                if not new_key or not pl_forms:
                    fail_step2(f"plural spoza mappingu bez formy EN other: {old_key!r}")
                put_plural(new_key, pl_forms, en_forms, old_key)
                rewrite[old_key] = (new_key, new_key, False)
                extensions.append(old_key)
            else:
                en_text = locs.get("en", {}).get("stringUnit", {}).get("value")
                if en_text is None:
                    fail_step2(f"unit spoza mappingu bez wartości EN: {old_key!r}")
                if old_key in se.EN and se.EN[old_key] != en_text:
                    fail_step2(f"rozjazd strings_en vs katalog dla {old_key!r}")
                if old_key not in se.EN:
                    fail_step2(f"katalog-only klucz bez danych strings_en: {old_key!r}")
                if en_text in derived_pl and derived_pl[en_text] != old_key:
                    fail_step2(f"kolizja rozszerzenia {old_key!r} -> {en_text!r}")
                put_unit(en_text, old_key, old_key)
                if en_text != old_key:
                    rewrite[old_key] = (en_text, en_text, False)
                extensions.append(old_key)

    final_pl = dict(existing["pl"]) if existing else {}
    final_plurals = dict(existing["plurals"]) if existing else {}
    final_exc = dict(existing["exceptions"]) if existing else {}
    final_verb = set(existing["verbatim"]) if existing else set()
    final_code = set(existing["code_side"]) if existing else set()
    for k, v in derived_pl.items():
        if k in final_pl and final_pl[k] != v:
            fail_step2(f"konflikt PL {k!r}: strings_pl={final_pl[k]!r} mapping={v!r}")
        final_pl[k] = v
    for k, v in derived_plurals.items():
        if k in final_plurals and final_plurals[k] != v:
            fail_step2(f"konflikt PLURALS {k!r} ze strings_pl.py")
        final_plurals[k] = v
    for k, v in derived_exc.items():
        if k in final_exc and final_exc[k] != v:
            fail_step2(f"konflikt EN_EXCEPTIONS {k!r} ze strings_pl.py")
        final_exc[k] = v
    # Catalog verbatim = the mapping's keep set; pre-existing strings_pl
    # verbatim only merges in the already-migrated (post) case.
    final_verb |= verbatim_keep
    final_code |= code_side

    problems = []
    for k, v in final_pl.items():
        en_value = final_exc.get(k, k)
        if placeholders(en_value) != placeholders(v):
            problems.append(f"placeholdery PL != EN dla {k!r}: {v!r} vs {en_value!r}")
    for k, (pl_forms, en_forms) in final_plurals.items():
        seqs = {tuple(placeholders(f)) for f in list(pl_forms.values()) + list(en_forms.values())}
        if len(seqs) != 1:
            problems.append(f"placeholdery form plural niespójne dla {k!r}: {sorted(seqs)}")
    for old_key, (new_key, en_text, exc) in rewrite.items():
        if '"' in new_key or "\\" in new_key or "\n" in new_key:
            problems.append(f"nowy klucz z niebezpiecznym znakiem: {old_key!r} -> {new_key!r}")
        if exc:
            if placeholders(en_text or "") != placeholders(old_key):
                problems.append(f"symboliczny {old_key!r}: placeholdery EN != starego klucza")
        elif placeholders(new_key) != placeholders(old_key):
            problems.append(f"szablon {old_key!r} -> {new_key!r}: sekwencja placeholderów inna")
    if problems:
        fail_step2("problemy walidacji:\n  " + "\n  ".join(sorted(problems)))
    return {
        "pre": pre, "pl": final_pl, "plurals": final_plurals,
        "exceptions": final_exc, "verbatim": final_verb, "code_side": final_code,
        "rewrite": rewrite, "extensions": extensions, "excluded_dead": excluded_dead,
    }


def plan_step2_rewrites(rewrite):
    changed, sites, aborted = {}, [], []
    skipped_excluded = skipped_verbatim = skipped_queue = 0
    for path in swift_files_step2():
        rel = os.path.relpath(path, ROOT).replace(os.sep, "/")
        with open(path, encoding="utf-8", newline="") as fh:
            original = fh.read()
        excluded = (os.path.basename(path) in STEP2_EXCLUDED_BASENAMES
                    or "WCSession" in original
                    or rel.startswith("PreWorkoutWatch/"))
        out_lines = []
        for lineno, raw_line in enumerate(original.splitlines(keepends=True), 1):
            m_end = re.search(r"(\r\n|\n|\r)?$", raw_line)
            ending = m_end.group(1) or ""
            core = raw_line[:len(raw_line) - len(ending)] if ending else raw_line
            cut = comment_index(core)
            code, suffix = core[:cut], core[cut:]
            edits = []
            for m in re.finditer(builder.LIT, code):
                literal = m.group(1)
                key = builder.to_key(literal)
                if key not in rewrite:
                    continue
                if excluded:
                    skipped_excluded += 1
                    continue
                prefix = code[:m.start()]
                if re.search(r"Text\(verbatim:\s*$", prefix):
                    skipped_verbatim += 1
                    continue
                if "DispatchQueue" in prefix[-120:]:
                    skipped_queue += 1
                    continue
                new_key, en_text, exc = rewrite[key]
                try:
                    _statics, sources, inners = parse_literal(literal)
                except ValueError as exc2:
                    aborted.append(f"{rel}:{lineno} {key!r}: {exc2}")
                    continue
                if placeholders(new_key) == placeholders(key):
                    new_statics = template_statics(new_key)
                    if len(new_statics) != len(sources) + 1:
                        aborted.append(f"{rel}:{lineno} {key!r}: szablon {new_key!r} "
                                       f"nie pasuje do liczby interpolacji")
                        continue
                    new_literal = new_statics[0] + "".join(
                        src + st for src, st in zip(sources, new_statics[1:]))
                    edits.append((m.start(), m.end(), f'"{new_literal}"'))
                    sites.append({"file": rel, "line": lineno,
                                  "old_key": key, "new_key": new_key})
                elif exc and not placeholders(new_key) \
                        and placeholders(en_text or "") == placeholders(key):
                    call = re.search(r"String\(localized:\s*$", prefix)
                    after = code[m.end():]
                    close = re.match(r"\s*\)", after)
                    if not call or not close or any(
                            has_top_level_comma(e) for e in inners):
                        aborted.append(f"{rel}:{lineno} {key!r}: klucz symboliczny "
                                       f"{new_key!r} wymaga wyłącznego String(localized:) "
                                       f"bez przecinków w interpolacjach")
                        continue
                    args = ", ".join(e.strip() for e in inners)
                    replacement = (f'String(format: String(localized: "{new_key}"), {args})')
                    edits.append((call.start(), m.end() + close.end(), replacement))
                    sites.append({"file": rel, "line": lineno,
                                  "old_key": key, "new_key": new_key})
                else:
                    aborted.append(f"{rel}:{lineno} {key!r}: brak reguły przepisu "
                                   f"na {new_key!r}")
            for start, end, repl in sorted(edits, reverse=True):
                code = code[:start] + repl + code[end:]
            out_lines.append(code + suffix + ending)
        new_text = "".join(out_lines)
        if new_text != original:
            changed[path] = new_text
    if aborted:
        print("step2: nierozstrzygalne miejsca (nic nie zapisano):", file=sys.stderr)
        for a in aborted:
            print(f"  {a}", file=sys.stderr)
        raise SystemExit(2)
    stats = {
        "keys": len({s["old_key"] for s in sites}),
        "skipped_excluded": skipped_excluded,
        "skipped_verbatim": skipped_verbatim,
        "skipped_queue": skipped_queue,
        "per_file": dict(sorted(collections.Counter(
            s["file"] for s in sites).items())),
    }
    return changed, sites, stats


def render_strings_pl(eff):
    q = lambda s: json.dumps(s, ensure_ascii=False)  # noqa: E731
    L = [
        "# English-source catalog data (S20 step 2): Polish translations keyed by",
        "# EN source keys. Regenerate PreWorkout/Resources/Localizable.xcstrings with:",
        "#   python tools/build_xcstrings.py",
        "# Generated deterministically by tools/migrate_strings_to_en.py --step2 --apply",
        "# from .agents/s20-key-mapping.json (+ catalog keys added after that snapshot).",
        "# Hand edits to PL values are fine; keep keys sorted, no duplicate keys.",
        "",
        "PL = {",
    ]
    for k in sorted(eff["pl"]):
        L.append(f"    {q(k)}: {q(eff['pl'][k])},")
    L += ["}", "", "# Plural keys: (Polish forms one/few/many/other, English one/other).", "PLURALS = {"]
    for k in sorted(eff["plurals"]):
        pl_forms, en_forms = eff["plurals"][k]
        pl_txt = ", ".join(f"{q(f)}: {q(pl_forms[f])}" for f in STEP2_PL_FORMS if f in pl_forms)
        en_txt = ", ".join(f"{q(f)}: {q(en_forms[f])}" for f in STEP2_EN_FORMS if f in en_forms)
        L.append(f"    {q(k)}: ({{{pl_txt}}}, {{{en_txt}}}),")
    L += ["}", "", "# Symbolic keys whose EN source text differs from the key.", "EN_EXCEPTIONS = {"]
    for k in sorted(eff["exceptions"]):
        L.append(f"    {q(k)}: {q(eff['exceptions'][k])},")
    L += ["}", "", "# Catalog entries with shouldTranslate=false (never localized).", "VERBATIM = {"]
    for k in sorted(eff["verbatim"]):
        L.append(f"    {q(k)},")
    L += ["}", "", "# Code-side literals only (DispatchQueue labels, SF Symbol names);",
          "# never catalog entries and never rewritten as UI strings.", "CODE_SIDE_ONLY = {"]
    for k in sorted(eff["code_side"]):
        L.append(f"    {q(k)},")
    L += ["}", ""]
    return "\n".join(L)


def step2_main(args):
    eff = build_effective_step2()
    changed, sites, stats = plan_step2_rewrites(eff["rewrite"])
    # Dry-run report FIRST (before any write), per dispatch.
    print(f"step2 dry-run: {len(changed)} plików Swift do zmiany, "
          f"{len(sites)} miejsc wywołań, {stats['keys']} odrębnych starych kluczy")
    for f, c in stats["per_file"].items():
        print(f"  {f}: {c}")
    total = len(eff["pl"]) + len(eff["plurals"]) + len(eff["verbatim"])
    print(f"step2 dane: PL={len(eff['pl'])} PLURALS={len(eff['plurals'])} "
          f"EN_EXCEPTIONS={len(eff['exceptions'])} VERBATIM={len(eff['verbatim'])} "
          f"CODE_SIDE_ONLY={len(eff['code_side'])} -> katalog docelowy {total} wpisów")
    print(f"step2 rozszerzenia spoza mappingu ({len(eff['extensions'])}): "
          f"{eff['extensions'] or 'brak'}")
    print(f"step2 pominięte wpisy mappingu (stary klucz nieobecny): "
          f"{eff['excluded_dead'] or 'brak'}")
    print(f"step2 pominięte miejsca: excluded-files={stats['skipped_excluded']} "
          f"Text(verbatim:)={stats['skipped_verbatim']} DispatchQueue={stats['skipped_queue']}")
    if args.show:
        for s in sites[:args.show]:
            print(f"  {s['file']}:{s['line']} {s['old_key']!r} -> {s['new_key']!r}")
    if not args.apply:
        print("step2 dry-run only: nic nie zapisano (brak --apply)")
        return 0
    for path, new_text in changed.items():
        with open(path, "w", encoding="utf-8", newline="") as fh:
            fh.write(new_text)
    with open(STRINGS_PL, "w", encoding="utf-8", newline="\n") as fh:
        fh.write(render_strings_pl(eff))
    print(f"step2 apply: zapisano {len(changed)} plików Swift + tools/strings_pl.py "
          f"({len(sites)} miejsc przepisanych)")
    return 0


def check_output_path(path):
    """Refuse any output that is not an explicit plan/report artifact."""
    resolved = os.path.abspath(path)
    forbidden = {os.path.abspath(p) for p in (CATALOG, STRINGS_EN, BUILDER)}
    inside_root_swift = resolved.endswith(".swift")
    if resolved in forbidden or inside_root_swift or resolved == os.path.abspath(__file__):
        raise SystemExit(f"refusing to write forbidden target: {path}")
    return resolved


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--dry-run", action="store_true",
                    help="default mode: never touch catalog/data/builder/Swift")
    ap.add_argument("--plan", help="optional JSON plan output path")
    ap.add_argument("--report", help="optional Markdown report output path")
    ap.add_argument("--strict", action="store_true",
                    help="exit 3 when blocker/data-mismatch entries exist")
    ap.add_argument("--step2", action="store_true",
                    help="step 2 applier: dry-run report only (no writes)")
    ap.add_argument("--apply", action="store_true",
                    help="step 2 applier: write Swift rewrites + tools/strings_pl.py "
                         "(implies --step2; dry-run report is printed first)")
    ap.add_argument("--show", type=int, default=0,
                    help="step 2: print the first N planned edits")
    args = ap.parse_args(argv)

    if args.step2 or args.apply:
        return step2_main(args)
    plan = build_plan()
    if args.plan:
        out = check_output_path(args.plan)
        with open(out, "w", encoding="utf-8") as fh:
            json.dump(plan, fh, ensure_ascii=False, indent=2, sort_keys=True)
            fh.write("\n")
    if args.report:
        out = check_output_path(args.report)
        with open(out, "w", encoding="utf-8") as fh:
            fh.write(render_report(plan))
    s = plan["summary"]
    print(f"dry-run S20: katalog={s['catalog_keys_total']} kluczy "
          f"(unit={s['catalog_by_type'].get('unit', 0)}, "
          f"plural={s['catalog_by_type'].get('plural', 0)}, "
          f"verbatim={s['catalog_by_type'].get('verbatim', 0)})")
    print(f"kolizje: {s['collision_groups']} grup / "
          f"{s['collision_keys_involved']} kluczy; "
          f"identyczne={s['identical_pl_en']}; "
          f"needs-decision={s['needs_decision_entries']} wpisów; "
          f"ready={s['ready_en_key_entries']}")
    print(f"miejsca wywołań do przepisania: {s['rewrite_literal_occurrences']} "
          f"wystąpień / {s['rewrite_distinct_keys']} kluczy; "
          f"missing-ui={s['missing_ui_literals']}; "
          f"builder-missing={s['builder_missing_translations']}")
    if args.plan or args.report:
        print(f"zapisano: plan={args.plan or '-'} report={args.report or '-'}")
    blockers = sum(1 for e in plan["entries"]
                   if e["status"] == "blocker-data-mismatch")
    if args.strict and blockers:
        print(f"strict: {blockers} blocker(s)")
        return 3
    return 0


if __name__ == "__main__":
    sys.exit(main())
