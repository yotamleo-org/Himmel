#!/usr/bin/env bash
# evidence: the chief's drift program counts the rows of a made-up drift report that need work, leaves out a hold that still stands, refuses the removed order writer and writes nothing for it, and no page or help text tells anybody to run that writer
# verify: fix
# mutate: scripts/handover/chief-kit/drift-brief.py::tick.sh runs it on a copy of the open issue's body it re-reads at most once an hour
# mutate-with: write the order with drift-brief.py brief, tick.sh runs the count at most once an hour
# not-shown: the real nightly drift issue (https://github.com/yotamleo-org/Himmel/issues?q=label%3Afork-drift); the report and the holds file are made up
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

. scripts/lib/prim.sh || fail "scripts/lib/prim.sh is missing"
D="$(tmpdir)" || fail "no scratch folder"
trap 'rm -rf "$D"' EXIT
export HOME="$D"
export DRIFT_NOW="2026-11-24T12:00Z"
kit='scripts/handover/chief-kit'
prog="$kit/drift-brief.py"

cat > "$D/body.md" <<'MD'
### Needs update (1)

| Name | Kind | Current pin | Target | Action |
|---|---|---|---|---|
| one-skill | upstream pin | f6b7657 | 6c0b5c7 | bump the pin |

<details>
<summary>Current and other rows (2)</summary>

  npm:waited 1.0.0 (site): HELD     (latest 1.1.0 reviewed and held back: 72 h buffer)
  npm:waiting 2.0.0 (site): HELD     (latest 2.1.0 reviewed and held back: 72 h buffer)

</details>
MD
printf '{"holds": [{"eco": "npm", "key": "waited", "current": "1.0.0", "latest_reviewed": "1.1.0", "reason": "buffer", "eligible": "2026-11-24T08:00Z"}, {"eco": "npm", "key": "waiting", "current": "2.0.0", "latest_reviewed": "2.1.0", "reason": "buffer", "eligible": "2026-11-25T08:00Z"}]}\n' > "$D/holds.json"

n="$(python3 -I "$prog" count --body-file "$D/body.md" --holds "$D/holds.json")" || fail "the count does not run"
echo "one row to update, one hold that ended, one hold that stands: count = $n"
[ "$n" = 2 ] || fail "the count is not 2"

said="$(python3 -I "$prog" brief --body-file "$D/body.md" --holds "$D/holds.json" --out "$D/out" --worktree "$D/w" --chief c --worker w --date 2026-11-24 2>&1)"
rc=$?
echo "the removed order writer: exit $rc"
case "$rc:$said" in
    2:*"invalid choice"*) ;;
    *) fail "the order writer is still there" ;;
esac
[ ! -e "$D/out" ] || fail "the order writer wrote a file"

hits="$(grep -rnE 'drift-brief\.py`? brief' docs/handover docs/internals scripts/handover/chief-kit)"
case $? in
    0) printf '%s\n' "$hits" | cut -c1-200; fail "a page or help text still tells somebody to run the order writer" ;;
    1) ;;
    *) fail "a page or program cannot be read" ;;
esac
echo "pages and help texts: nobody is told to run it"
echo "EVIDENCE-CLAIM holds"
