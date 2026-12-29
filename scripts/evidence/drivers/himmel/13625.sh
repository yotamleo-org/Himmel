#!/usr/bin/env bash
# evidence: a results line that looks like a secret is refused whatever random name the scan gets, and a plain line is still written.
# verify: fix
# mutate: scripts/handover/chief-kit/append-results.sh::exit 7
# not-shown: the random names a real run draws (the run fixes the ending of the name), a vault's own scanner settings, macOS
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup() { echo "setup: $1"; exit 2; }
repo="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-13625.XXXXXX")" || setup "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
export HOME="$w"
command -v gitleaks >/dev/null 2>&1 || setup "no gitleaks"

mkdir -p "$w/bin" "$w/t" "$w/vault" || setup "no fixture folders"
(cd "$repo/templates/luna-second-brain" && cp .gitleaks.toml "$w/vault/") || setup "no scanner settings"
export TICK_VAULT_DIR="$w/vault" APPEND_RESULTS_BUS="$w/bus"

real="$(command -v mktemp)"
cat >"$w/bin/mktemp" <<EOF || setup "no stand-in for mktemp"
#!/bin/sh
case "\$1 \$2" in
    "-d "*/prim.XXXXXX) d="\${2%XXXXXX}gzgKkc"; : >"$w/forced"; mkdir "\$d" && echo "\$d" ;;
    */append-results?XXXXXX" ") f="\${1%XXXXXX}gzgKkc"; : >"$w/forced"; : >"\$f"; echo "\$f" ;;
    *) exec "$real" "\$@" ;;
esac
EOF
chmod +x "$w/bin/mktemp" || setup "stand-in not executable"

doc="$w/doc.md"
printf '# worker\n\n## Results (newest at the bottom)\n\n- 10:00 LIVE up\n' >"$doc" || setup "no document"
(cd "$w" && cp doc.md before.md) || setup "no copy of the document"
add() { TMPDIR="$w/t" PATH="$w/bin:$PATH" bash "$repo/scripts/handover/chief-kit/append-results.sh" "$doc" "$1" >/dev/null 2>&1; }

made="AKIA$(printf '%s' {Q..Z} {2..7})"
echo "1. a line shaped like a secret, the scan name ending fixed"
add "FINDING aws_access_key_id = $made"
rc=$?
[ -f "$w/forced" ] || fail "the fixed name was not used"
if cmp -s "$doc" "$w/before.md"; then kept=unchanged; else kept=appended; fi
echo "   exit $rc, document $kept"
[ "$rc" -eq 7 ] || fail "the line was not refused"
[ "$kept" = unchanged ] || fail "the refused line reached the document"

echo "2. a plain line, the scan name ending fixed"
add "FINDING a plain note"
rc=$?
echo "   exit $rc, lines with it: $(grep -c 'a plain note' "$doc")"
[ "$rc" -eq 0 ] || fail "the plain line was refused"
grep -q 'a plain note' "$doc" || fail "the plain line was not written"

echo "EVIDENCE-CLAIM holds"
