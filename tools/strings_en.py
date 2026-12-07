"""RETIRED in S20 step 2 (EN-source migration) — do not use.

The Polish-literal -> English data that used to live here now lives in
tools/strings_pl.py, keyed by EN source keys (PL / PLURALS / EN_EXCEPTIONS /
VERBATIM / CODE_SIDE_ONLY), and tools/build_xcstrings.py generates
PreWorkout/Resources/Localizable.xcstrings with sourceLanguage "en" from it.

This shim fails loudly on import so stale callers break immediately instead
of silently reading Polish keys. tools/migrate_strings_to_en.py step 1
(--dry-run plan) is the only historical consumer; it now reports this shim
and exits. Step 2 (--step2) does not import this module after migration.
"""

raise RuntimeError(
    "tools/strings_en.py is retired (S20 step 2): use tools/strings_pl.py "
    "and tools/build_xcstrings.py (EN source -> PL) instead."
)
