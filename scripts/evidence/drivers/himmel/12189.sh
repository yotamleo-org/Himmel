#!/usr/bin/env bash
# evidence: A worker document that says "your RETASK nonce is" is read as a worker document by append-results, role-profile and the brief reader, and the old wording still is.
# verify: fix
# mutate: scripts/handover/chief-kit/append-results.sh::RETASK token|[Yy]our RETASK nonce is
# not-shown: the vault save and its leak scan, which test-handover-token-grammar.sh covers where gitleaks is installed (https://github.com/yotamleo-org/Himmel)
set -u

setup() { echo "setup: $1"; exit 2; }
src="$PWD"
[ -f scripts/handover/chief-kit/append-results.sh ] || setup "append-results.sh is absent"
w="$(mktemp -d "${TMPDIR:?}/ev-12189.XXXXXX")" || setup "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
export HOME="$w/home"
mkdir -p "$HOME" || setup "no scratch home"

bad=""
for word in token nonce; do
    doc="$w/ACME-9-N1-$word.md"
    # shellcheck disable=SC2016  # backticks are literal doc text
    printf '# worker\n\nYour RETASK %s is `X-1`.\n\n## Results (newest at the bottom)\n\n- 10:00 LIVE up\n' "$word" > "$doc" || setup "cannot write the document"

    bash "$src/scripts/handover/chief-kit/append-results.sh" "$doc" "SHIPPED the thing" >/dev/null 2>&1; rc=$?
    echo "$word wording: append-results rc=$rc on a coined marker"
    [ "$rc" -eq 6 ] || bad="$bad append-results($word)"

    profile="$(bash "$src/scripts/lanes/role-profile.sh" "$doc" 2>/dev/null)"
    echo "$word wording: role-profile=$profile"
    [ "$profile" = worker-impl ] || bad="$bad role-profile($word)"

    read_back="$(python3 -I -B -c 'import sys
sys.path.insert(0, sys.argv[1])
import transcript_deliveries as t
print(t.start_parse(open(sys.argv[2]).read())[1])' "$src/scripts/lib" "$doc" 2>/dev/null)"
    echo "$word wording: the brief reader reads $read_back"
    [ "$read_back" = X-1 ] || bad="$bad brief-reader($word)"
done

if [ -z "$bad" ]; then echo "EVIDENCE-CLAIM holds"; exit 0; fi
echo "EVIDENCE-CLAIM fails: not read as a worker document by:$bad"
exit 1
