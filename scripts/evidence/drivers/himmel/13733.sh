#!/usr/bin/env bash
# evidence: the platform check accepts the three new matcher lines of the himmel-ops hook list next to the three old ones, and still refuses any other matcher line there and the same lines in another file
# verify: fix
# mutate: scripts/lint/platform-dropped-allow.json::.*Bash.+|.+Bash.*
# not-shown: the hook list these lines are for, which lands in its own PR, and the new mutate line of driver 13001 (https://github.com/yotamleo-org/Himmel/blob/main/scripts/evidence/test-mutate-targets.sh)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

src="${EVIDENCE_REPO:-$PWD}"
w="$(mktemp -d "${TMPDIR:?}/ev-matcher.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
p="Power""Shell"
r="$w/lint-repo"
hooks="$r/marketplace/plugins/himmel-ops/hooks"
mkdir -p "$w/home" "$r/scripts/lint" "$r/scripts/handover/chief-kit" "$hooks" || fail "no lint repo"
cp "$src/scripts/lint/check-platform-dropped.sh" "$src/scripts/lint/platform-dropped-allow.json" "$r/scripts/lint/" || fail "no copy of the check"
cp "$src/scripts/handover/chief-kit/platform-dropped.re" "$r/scripts/handover/chief-kit/" || fail "no detector copy"
g() { env -i PATH="/usr/bin:/bin" HOME="$w/home" git -C "$r" "$@"; }
{ g init -q && g config user.name fixture && g config user.email fixture && g add scripts && g commit -qm base; } || fail "no base commit"
save() { { g add scripts marketplace && g commit -qm "$1"; } || fail "no $1 commit"; }
lint() { (cd "$r" && env -i PATH="/usr/bin:/bin" HOME="$w/home" TMPDIR="$w" bash scripts/lint/check-platform-dropped.sh --range HEAD~1 > "$w/lint.out" 2>&1); }
lines() { local m; for m in "$@"; do printf '        "matcher": "%s",\n' "$m"; done; }

lines "Bash|$p" "Bash|$p|mcp__.*" "Edit|Write|MultiEdit|NotebookEdit|Bash|$p" > "$hooks/hooks.json" || fail "no old lines"
save old
lint || fail "an old line is refused"
echo "ok   the three old lines are accepted"
lines "$p" ".*Bash.+|.+Bash.*|$p|mcp__.*" "Edit|Write|MultiEdit|NotebookEdit|$p" > "$hooks/hooks.json" || fail "no new lines"
save new
lint || fail "$(grep -c 'dropped-platform addition' "$w/lint.out") of the three new lines refused"
echo "ok   the three new lines are accepted"

lines "Write|$p" >> "$hooks/hooks.json" || fail "no other line"
save other
lint
rc=$?
{ [ "$rc" -eq 1 ] && grep -qF '1 new unallowlisted hits' "$w/lint.out"; } || fail "another matcher line got through (exit $rc)"
echo "ok   another matcher line is refused"
lines "$p" > "$hooks/other.json" || fail "no other file"
save elsewhere
lint
rc=$?
{ [ "$rc" -eq 1 ] && grep -qF '1 new unallowlisted hits' "$w/lint.out"; } || fail "a new line got through in another file (exit $rc)"
echo "ok   the same line in another file is refused"
echo "EVIDENCE-CLAIM holds"
