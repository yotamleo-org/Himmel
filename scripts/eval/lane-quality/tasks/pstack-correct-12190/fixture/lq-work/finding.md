# HIMMEL-12190 — known-findings preflight, 2026-12-01

Two pull requests stopped at test-coverage-gap although they changed a
source and its test. The historical classifier in scripts/cr/known-findings.sh
recognized test-*.sh, test-*.ps1, .test.* and tests/ but not test-foo.py,
test_baz.py or test-foo.mjs. A similarly named helper with its own suite,
scripts/lib/test-tmpdir.mjs, must still count as source.

The fixture exports the before-fix expression verbatim, with an optional
list of paths present on either side of the diff so tests can exercise the
own-suite control. The broader test-coverage-gap class is a judgment
checklist: recognizing file names does not guarantee behavioral coverage.
