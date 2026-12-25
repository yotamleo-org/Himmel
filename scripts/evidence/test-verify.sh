#!/usr/bin/env bash
# Promise: verify.py is the one verifier - prepublish, the rehearsal and Check 26 give one verdict for one driver, receipts and the before cache are signed, and every record.sh refusal word has one class.
# Layer: shell CLI over a fixture repo that is its own anchor, a record.sh shim replaying side results, real required.sh, secret-scan.mjs and go-gate.sh. Nearest test: test-record.sh (real sides).
# selector: tree-scan
# shellcheck disable=SC2015,SC2034,SC2016,SC1090,SC2043,SC2012,SC2329
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
P=0 FAILN=0
pass() { P=$((P + 1)); printf 'ok - %s\n' "$1"; }
bad() { FAILN=$((FAILN + 1)); printf 'FAIL - %s\n' "$1" >&2; }
check() { [ "$2" = "$3" ] && pass "$1" || bad "$1 (got: $2 | want: $3)"; }
has() { case "$2" in *"$3"*) pass "$1" ;; *) bad "$1 (missing: $3 | in: $2)" ;; esac; }
lacks() { case "$2" in *"$3"*) bad "$1 (found: $3 | in: $2)" ;; *) pass "$1" ;; esac; }

. "$ROOT/scripts/lib/himmel-tmp.sh"
SUITE="$(himmel_tmp_mkdir test-verify)" || { echo "FAIL - no disk-backed scratch" >&2; exit 1; }
SUITE="$(cd "$SUITE" && pwd -P)"
trap 'chmod -R u+rwX "$SUITE" 2>/dev/null; rm -rf "$SUITE"' EXIT
export TMPDIR="$SUITE" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null HIMMEL_TMP_ROOT="$SUITE/tmproot"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
export HOME="$SUITE/home" JIRA_PROJECT_KEY=TEST
mkdir -p "$HOME/.config/himmel" "$SUITE/shim" "$SUITE/stub" "$SUITE/mirror" "$HIMMEL_TMP_ROOT"
openssl rand -hex 32 > "$HOME/.config/himmel/go-hmac.key"
unset HIMMEL_JIRA_MIRROR EVIDENCE_RUN_DIR

printf '#!/bin/sh\necho Linux\n' > "$SUITE/shim/uname"
printf '#!/bin/sh\nexit 0\n' > "$SUITE/shim/bwrap"
if ! command -v flock >/dev/null 2>&1; then
    printf '#!/usr/bin/env python3\nimport fcntl, os, subprocess, sys\na = sys.argv[1:]\nwhile a and a[0].startswith("-"):\n    a = a[2:] if a[0] == "-w" else a[1:]\nfd = int(a[0])\nfcntl.flock(fd, fcntl.LOCK_EX)\nsys.exit(0)\n' > "$SUITE/shim/flock"
fi
if [ "$(uname -s)" != Linux ]; then
    printf '#!/bin/sh\nif [ "$1" = -f ] && [ "$2" = -c ] && [ "$3" = %%T ]; then echo apfs; exit 0; fi\nexec /usr/bin/stat "$@"\n' > "$SUITE/shim/stat"
fi
chmod +x "$SUITE"/shim/*
export PATH="$SUITE/shim:$PATH"

R="$SUITE/repo"
git init -q -b main "$R"
cd "$R" || exit 1
put() { mkdir -p "$(dirname "$1")"; printf '%s\n' "${2:-x}" > "$1"; }
for f in evidence/required.sh evidence/mutate-resolve.awk evidence/secret-scan.mjs evidence/verify.py ci/verify-pr-evidence.sh lib/go-gate.sh lib/dev-receipt.sh lib/himmel-tmp.sh verify/paths.tsv; do
    mkdir -p "scripts/$(dirname "$f")"
    cp "$ROOT/scripts/$f" "scripts/$f"
done
mkdir -p marketplace/plugins/himmel-ops/scripts
cp "$ROOT"/marketplace/plugins/himmel-ops/scripts/ticket-policy*.mjs marketplace/plugins/himmel-ops/scripts/
cp "$ROOT/scripts/verify/check26.sh" scripts/verify/check26.sh
echo observe > scripts/verify/gate-mode
export REAL_RECORD="$ROOT/scripts/evidence/record.sh" STUB_DIR="$SUITE/stub" STUB_LOG="$SUITE/stub.log"
cat > scripts/evidence/record.sh <<'STUB'
#!/usr/bin/env bash
exec python3 -I - "$@" <<'PY'
import hashlib, json, os, subprocess, sys, time
from pathlib import Path
args = sys.argv[1:]
if args[:1] == ['--print-header']:
    sys.exit(subprocess.call(['bash', os.environ['REAL_RECORD'], '--print-header', args[1]]))
opts = dict(zip(args[::2], args[1::2]))
out = Path(opts['--out'])
name = out.parent.name
parent = subprocess.run(['ps', '-o', 'command=', '-p', str(os.getppid())], capture_output=True, text=True).stdout.strip()
with open(os.environ['STUB_LOG'], 'a') as f:
    f.write('%s\t%s\t%s\n' % (name, opts['--side'], parent))
scenario = Path(os.environ['STUB_DIR']) / name
sc = json.loads(scenario.read_text()) if scenario.exists() else {}
if sc.get('nap'):
    time.sleep(sc['nap'])
if 'refuse' in sc:
    print('EVIDENCE-REFUSED ' + sc['refuse'], file=sys.stderr)
    sys.exit(sc.get('rc', 2))
if sc.get('rc', 0) != 0:
    sys.exit(sc['rc'])
expect, side = opts['--expect'], opts['--side']
transcript = sc.get('transcript') or ('EVIDENCE-CLAIM holds' if expect == 'holds' else 'EVIDENCE-CLAIM fails: ' + ('mutant' if side == 'mutant' else 'setup'))
out.mkdir(parents=True, exist_ok=True)
(out / 'transcript.txt').write_text(transcript + '\n')
raw = b''
if not sc.get('no_opened'):
    raw = ''.join(p + '\n' for p in sc.get('opened', ['scripts/x/run.sh'])).encode()
    (out / 'opened.txt').write_bytes(raw)
driver = 'scripts/evidence/drivers/' + opts['--ticket'].split('-')[0].lower() + '/' + opts['--ticket'].split('-')[1] + '.sh'
blob = subprocess.check_output(['git', 'rev-parse', opts['--driver-ref'] + ':' + driver], text=True).strip()
data = dict(mode='verify', side=side, ref=opts['--ref'], test=False, exit=int(expect == 'fails'),
            claim='holds' if expect == 'holds' else 'fails: setup', sandbox='bwrap', driver_blob=blob,
            opened_sha256=hashlib.sha256(raw).hexdigest())
data.update(sc.get('extra', {}))
(out / 'side.json').write_text(json.dumps(data))
PY
STUB
chmod +x scripts/evidence/record.sh
put scripts/x/run.sh "echo base"
put scripts/x/old.sh "echo old"
put docs/a.md "doc"
git add -A && git commit -q -m "chore: base"
C0=$(git rev-parse HEAD)
git update-ref refs/remotes/origin/main "$C0"
MIRROR="$SUITE/mirror"
TITLEF="$SUITE/title"
NAMES="$SUITE/names"
HEAD="" BASE="$C0" TITLE="fix: [TEST-1] thing"
proof() { printf '## Proof\n%s\n' "$1" > "$MIRROR/TEST-1.md"; mkdir -p "$HOME/.himmel/state/jira-mirror/TEST"; cp "$MIRROR/TEST-1.md" "$HOME/.himmel/state/jira-mirror/TEST/TEST-1.md"; }
proof "Evidence: before-after"

drv() {
    local cls="$1" mut="${2:-}"
    mkdir -p scripts/evidence/drivers/test
    { echo '#!/usr/bin/env bash'; echo '# evidence: demo'; echo '# not-shown: nothing'; [ -z "$cls" ] || echo "# verify: $cls"; [ -z "$mut" ] || echo "# mutate: $mut"; echo ': driver'; } > scripts/evidence/drivers/test/1.sh
}
pr_begin() { git reset -q --hard; git checkout -q --detach "${1:-$C0}"; git clean -fdq; BASE="${1:-$C0}"; }
pr_end() { git add -A; git commit -q -m "feat: pr"; HEAD=$(git rev-parse HEAD); git diff --name-status -M -z "$BASE" "$HEAD" > "$NAMES"; printf '%s\n' "$TITLE" > "$TITLEF"; }
clear_stub() { rm -f "${STUB_DIR:?}"/*; : > "$STUB_LOG"; rm -rf "$R/.git/evidence"; }
side() { printf '%s\n' "$2" > "$STUB_DIR/$1"; }
OUT="" RC=0 ERR=""
vrun() {
    OUT="$(python3 -I "$R/scripts/evidence/verify.py" --head "$HEAD" --base "$BASE" --title-file "$TITLEF" --names "$NAMES" --anchor "$R" --proof-dir "$MIRROR" "$@" 2>"$SUITE/err")"; RC=$?
    ERR="$(cat "$SUITE/err")"
}
calls() { wc -l < "$STUB_LOG" | tr -d ' '; }
side_called() { grep -c "^$1	" "$STUB_LOG" | tr -d ' '; }
receipt_file() { ls "$R/.git/evidence/receipts"/*.json 2>/dev/null | head -n 1; }
receipt_for_head() { local f; for f in "$R/.git/evidence/receipts"/*.json; do [ "$(jq -r '.key.head_sha' "$f")" = "$HEAD" ] && { printf '%s\n' "$f"; return 0; }; done; return 1; }
fix_pr() { pr_begin "${1:-}"; put scripts/x/run.sh "echo changed"; drv "${2:-fix}" "${3:-}"; pr_end; }

echo "--- the three callers: one verdict"
EV_FN="$SUITE/evidence_fns.sh"
awk '/^evidence_[a-z_]*\(\) \{/ { p = 1 } p { print } p && /^}/ { p = 0 }' "$ROOT/scripts/cr/pr-check-prepublish.sh" > "$EV_FN"
prepublish_evidence() {
    (
        export HIMMEL_REPO="$R" tmp="$SUITE/ptmp"
        mkdir -p "$tmp"
        anchor="$R/scripts" tip="$HEAD" mb="$BASE" evidence_status=skip
        git diff --name-only --no-renames "$BASE" "$HEAD" > "$tmp/changed"
        git diff --name-status -M -z "$BASE" "$HEAD" > "$tmp/names"
        printf '%s\n' "$TITLE" > "$tmp/title"
        mutate=""
        fail() { printf 'FAIL %s: %s -> %s\n' "$1" "$2" "$3"; }
        skip() { printf 'SKIP %s %s\n' "$1" "$2"; }
        die() { echo "die: $*"; exit 2; }
        . "$EV_FN"
        : > "$tmp/ev-required"
        evidence_key TEST-1
        if grep -Fxq TEST-1 "$tmp/ev-required"; then evidence_run TEST-1; fi
    ) 2>&1
}
rehearsal_evidence() {
    rm -rf "$SUITE/rehearsal-out"
    bash "$R/scripts/ci/verify-pr-evidence.sh" --base "$BASE" --head "$HEAD" --title-file "$TITLEF" --proof-dir "$MIRROR" --out "$SUITE/rehearsal-out" 2>&1
}
check26_evidence() {
    bash "$R/scripts/verify/check26.sh" --pr 7 --head "$HEAD" --base "$BASE" --title "$TITLE" --keys TEST-1 --names "$NAMES" --anchor "$R" --git-dir "$R/.git" --proof-dir "$MIRROR" 2>&1
}
clear_stub
fix_pr "" fix ""
PRE="$(prepublish_evidence)"
clear_stub
REH="$(rehearsal_evidence)"
clear_stub
C26="$(check26_evidence)"
has "unified-verdict: prepublish says the touched fix driver has no mutate line" "$PRE" "touched fix driver has no # mutate:"
has "unified-verdict: the rehearsal says it too" "$REH" "touched fix driver has no # mutate:"
has "unified-verdict: Check 26 says it too" "$C26" "touched fix driver has no # mutate:"
lacks "unified-verdict: Check 26 does not pass it" "$C26" "verified"
EXPL="$(python3 -I "$R/scripts/evidence/verify.py" --explain-policy --class fix --touched yes --headers verify)"
check "unified-verdict: the policy function prints the one verdict" "$EXPL" "fail: touched fix driver has no # mutate:"

echo "--- single-verifier"
clear_stub
fix_pr "" fix "scripts/x/run.sh:1"
prepublish_evidence > /dev/null
rehearsal_evidence > /dev/null
check26_evidence > /dev/null
check "single-verifier: the three callers ran sides" "$([ "$(calls)" -ge 9 ] && echo yes)" "yes"
check "single-verifier: every --mode verify caller is verify.py" "$(grep -vc 'verify.py' "$STUB_LOG")" "0"
BAD_CALLERS="$(cd "$ROOT" && git ls-files scripts | grep -v -E '(^|/)(test-[^/]*|[^/]*\.test\.[a-z]+)$' | grep -v -E '^scripts/evidence/(record|verify)\.|^scripts/evidence/(record-sides|parity)\.sh$|^scripts/evidence/drivers/|^scripts/evidence/test-' | while IFS= read -r f; do [ -f "$ROOT/$f" ] && grep -l -E 'record\.sh["'"'"' ]+.*--mode[= ]verify|--mode verify.*record\.sh' "$ROOT/$f" 2>/dev/null; done | grep -v -E 'docs/|README|prove\.sh|check-live-caller')"
check "single-verifier: no other non-test file runs record.sh --mode verify" "$BAD_CALLERS" ""

echo "--- policy"
for row in "touched-fix-no-mutate|fix|fix" "touched-feature-no-mutate|feature|feat" "touched-refactor-no-mutate|refactor|refactor"; do
    name="${row%%|*}"; rest="${row#*|}"; cls="${rest%%|*}"; ty="${rest#*|}"
    TITLE="$ty: [TEST-1] thing"
    clear_stub
    fix_pr "" "$cls" ""
    vrun --profile prepublish
    check "$name: fails" "$RC" "1"
    has "$name: names the rule" "$OUT" "touched $cls driver has no # mutate:"
    check "$name: no side ran" "$(calls)" "0"
done
TITLE="fix: [TEST-1] thing"
TITLE="refactor: [TEST-1] thing"
clear_stub
pr_begin; git rm -q scripts/x/old.sh; drv refactor ""; pr_end
side before '{"transcript": "EVIDENCE-CLAIM holds", "opened": ["scripts/x/old.sh"]}'
side after1 '{"opened": []}'
side after2 '{"opened": []}'
vrun --profile prepublish
has "deletions-only-refactor: passes with no mutate line" "$OUT" "pass"
check "deletions-only-refactor: before, after1, after2 ran, no mutant" "$(calls)/$(side_called mutant)" "3/0"
TITLE="fix: [TEST-1] thing"
clear_stub
pr_begin; git rm -q scripts/x/old.sh; drv fix ""; pr_end
side before '{"opened": ["scripts/x/old.sh"]}'
side after1 '{"opened": []}'
side after2 '{"opened": []}'
vrun --profile prepublish
has "deletions-only-fix: passes with no mutate line" "$OUT" "pass"
check "deletions-only-fix: no mutant side ran" "$(side_called mutant)" "0"
check "explain-policy-deletions-only-fix: passes" "$(python3 -I "$R/scripts/evidence/verify.py" --explain-policy --class fix --touched yes --headers verify --deletions-only)" "pass"
TITLE="fix: [TEST-1] thing"
clear_stub
pr_begin; put scripts/x/run.sh "echo changed"; mkdir -p scripts/evidence/drivers/test; printf '#!/usr/bin/env bash\n# evidence: demo\n# not-shown: nothing\n: x\n' > scripts/evidence/drivers/test/1.sh; git add -A; git commit -q -m "chore: driver"; CB=$(git rev-parse HEAD); git update-ref refs/remotes/origin/main "$CB"
pr_begin "$CB"; put scripts/x/run.sh "echo changed again"; pr_end
vrun --profile prepublish
has "untouched-no-headers: a grandfathered driver passes as fix" "$OUT" "pass"
check "untouched-no-headers: before, after1, after2 ran and no mutant" "$(calls)/$(side_called mutant)" "3/0"
check "untouched-no-headers: the receipt records grandfathered" "$(jq -r '.grandfathered' "$(receipt_file)")" "true"
clear_stub
pr_begin; put scripts/x/run.sh "echo changed"; mkdir -p scripts/evidence/drivers/test; printf '#!/usr/bin/env bash\n# evidence: demo\n# not-shown: nothing\n# verify: fix\n# mutate: scripts/x/run.sh:1\n: x\n' > scripts/evidence/drivers/test/1.sh; git add -A; git commit -q -m "chore: driver"; CB2=$(git rev-parse HEAD)
pr_begin "$CB2"; put scripts/x/run.sh "echo changed again"; pr_end
vrun --profile prepublish
has "unchanged-title-driver-runs: an unchanged title-key driver runs and is not refused" "$OUT" "pass"
check "unchanged-title-driver-runs: the mutant ran" "$(side_called mutant)" "1"
clear_stub
pr_begin; put scripts/x/run.sh "echo changed"; mkdir -p scripts/evidence/drivers/test; printf '#!/usr/bin/env bash\n# evidence: demo\n# not-shown: nothing\n# verify: fix\n: x\n' > scripts/evidence/drivers/test/2.sh; git add -A; git commit -q -m "chore: other driver"; CB3=$(git rev-parse HEAD)
pr_begin "$CB3"; git mv scripts/evidence/drivers/test/2.sh scripts/evidence/drivers/test/1.sh; put scripts/x/run.sh "echo changed again"; pr_end
vrun --profile prepublish
has "git-mv-onto-driver-is-touched: a rename onto the path is touched and needs a mutate line" "$OUT" "touched fix driver has no # mutate:"
clear_stub
fix_pr "" fix ""
python3 -I "$R/scripts/evidence/verify.py" --explain-policy --class fix --touched yes --headers verify > "$SUITE/ex.out"; EXRC=$?
check "explain-policy-touched-fix-no-mutate: prints the verdict" "$(cat "$SUITE/ex.out")" "fail: touched fix driver has no # mutate:"
check "explain-policy-touched-fix-no-mutate: exits 1" "$EXRC" "1"
check "explain-policy-touched-fix-no-mutate: reads no git and calls no record.sh" "$(calls)" "0"
check "explain-policy-deletions-only-refactor: passes" "$(python3 -I "$R/scripts/evidence/verify.py" --explain-policy --class refactor --touched yes --headers verify --deletions-only)" "pass"
python3 -I "$R/scripts/evidence/verify.py" --explain-policy --class fix --touched yes --headers verify --profile prepublish > /dev/null 2>&1
check "explain-policy-refused-with-profile: exits 2" "$?" "2"
check "explain-policy-untouched: a grandfathered driver passes" "$(cd "$SUITE" && python3 -I "$R/scripts/evidence/verify.py" --explain-policy --class fix --touched no --headers none)" "pass"
python3 -I "$R/scripts/evidence/verify.py" --replay --profile collect --head "$HEAD" --base "$BASE" --keys TEST-1 --names "$NAMES" > /dev/null 2>&1
check "replay-refused-under-profile: exits 2" "$?" "2"

echo "--- receipts"
clear_stub
fix_pr "" fix "scripts/x/run.sh:1"
vrun --profile prepublish
check "receipt-first: passes" "$RC" "0"
check "receipt-first: three sides plus a mutant ran" "$(calls)" "4"
RID="$(printf '%s' "$OUT" | awk '{print $4}')"
check "receipt-first: a receipt file is written under the common directory" "$([ -f "$R/.git/evidence/receipts/$RID.json" ] && echo yes)" "yes"
check "receipt-first: it carries a 64 hex mac" "$(jq -r '.mac' "$R/.git/evidence/receipts/$RID.json" | grep -cE '^[0-9a-f]{64}$')" "1"
check "receipt-first: it records the schema fields" "$(jq -r '[.key.head_sha == "'"$HEAD"'", .class, .decision, .platform, .sandbox, .profile, .trace.status, (.sides.mutant.refusal == null)] | join(",")' "$R/.git/evidence/receipts/$RID.json")" "true,fix,required,linux,bwrap,prepublish,ok,true"
: > "$STUB_LOG"
vrun --profile collect
check "receipt-reuse: a second run makes no shim call" "$(calls)" "0"
check "receipt-reuse: and passes with the same receipt id" "$(printf '%s' "$OUT" | awk '{print $3 " " $4}')" "pass $RID"
TITLE="refactor: [TEST-1] thing"; printf '%s\n' "$TITLE" > "$TITLEF"
vrun --profile collect
check "reuse-refits-title: a reuse is refused when the class no longer fits the title" "$RC" "1"
has "reuse-refits-title: and says why" "$OUT" "does not fit title type refactor"
check "reuse-refits-title: no shim call" "$(calls)" "0"
TITLE="fix: [TEST-1] thing"; printf '%s\n' "$TITLE" > "$TITLEF"
cp scripts/evidence/record.sh "$SUITE/record.keep"
printf '\n' >> scripts/evidence/record.sh
vrun --profile collect
check "receipt-miss-record-blob: a changed record.sh blob runs every side" "$(calls)" "4"
cp "$SUITE/record.keep" scripts/evidence/record.sh
: > "$STUB_LOG"
vrun --profile collect
check "receipt-restored: the receipt for the restored toolchain is rewritten, and after1 ran" "$(side_called after1)" "1"
cp scripts/evidence/required.sh "$SUITE/required.keep"
printf '\n# changed\n' >> scripts/evidence/required.sh
: > "$STUB_LOG"
vrun --profile collect
check "receipt-miss-pinned-tool: a changed required.sh runs every side again" "$(calls)" "4"
cp "$SUITE/required.keep" scripts/evidence/required.sh
vrun --profile collect
: > "$STUB_LOG"
vrun --profile collect
check "receipt-restored: reused" "$(calls)" "0"
cp scripts/evidence/verify.py "$SUITE/verify.keep"
printf '\n' >> scripts/evidence/verify.py
vrun --profile collect
check "receipt-miss-verify-blob: a changed verify.py blob runs every side" "$(calls)" "4"
cp "$SUITE/verify.keep" scripts/evidence/verify.py
proof "Evidence: before-after
Different words"
: > "$STUB_LOG"
vrun --profile collect
check "receipt-miss-decision-input: a changed Proof runs the sides again" "$(side_called after1)" "1"
proof "Evidence: before-after"
rm -f "$R"/.git/evidence/receipts/*.json
: > "$STUB_LOG"
vrun --profile collect
f="$(receipt_file)"
jq '.verdict = "pass" | .reasons = ["forged"]' "$f" > "$SUITE/forged.json" && cp "$SUITE/forged.json" "$f"
: > "$STUB_LOG"
vrun --profile collect
check "receipt-bad-mac: a hand-edited receipt is not reused" "$(side_called after1)" "1"
check "receipt-bad-mac: and is replaced by a signed one" "$(jq -r '.reasons | length' "$(receipt_file)")/$(jq -r '.mac | length' "$(receipt_file)")" "0/64"
rm -f "$R"/.git/evidence/receipts/*.json
mv "$HOME/.config/himmel/go-hmac.key" "$SUITE/key.keep"
: > "$STUB_LOG"
vrun --profile collect
check "receipt-no-key: with no key every side runs" "$(calls)" "4"
check "receipt-no-key: and the receipt is written with a null mac" "$(jq -r '.mac' "$(receipt_file)")" "null"
: > "$STUB_LOG"
vrun --profile collect
check "receipt-no-key: an unsigned receipt is never reused" "$(calls)" "4"
mv "$SUITE/key.keep" "$HOME/.config/himmel/go-hmac.key"
clear_stub
pr_begin; put scripts/x/run.sh "echo changed"; drv fix "scripts/x/run.sh:1"; pr_end
vrun --profile collect
HEAD_A="$HEAD"
pr_begin; put scripts/x/run.sh "echo changed"; drv fix "scripts/x/run.sh:1"; put scripts/x/extra.txt "echo extra"; pr_end
: > "$STUB_LOG"
vrun --profile collect
check "receipt-miss-head: a new head runs every side" "$(side_called after1)" "1"
check "receipt-miss-head: two receipts exist" "$(ls "$R"/.git/evidence/receipts/*.json | wc -l | tr -d ' ')" "2"

echo "--- mutate form"
clear_stub
fix_pr "" fix "scripts/x/run.sh:1"
vrun --profile collect
cp scripts/evidence/mutate-resolve.awk "$SUITE/resolve.keep"
printf '\n' >> scripts/evidence/mutate-resolve.awk
: > "$STUB_LOG"
vrun --profile collect
check "toolchain pins the resolver: a changed mutate-resolve.awk runs every side again" "$(calls)" "4"
cp "$SUITE/resolve.keep" scripts/evidence/mutate-resolve.awk

cat > "$SUITE/parse-mutate.py" <<'PY'
import importlib.util, sys
spec = importlib.util.spec_from_file_location('v', sys.argv[1])
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)
for line in open(sys.argv[2], encoding='utf-8'):
    line = line.rstrip('\n')
    if not line or line.startswith('#'):
        continue
    r = m.parse_mutate(line.split('\t')[0].replace('<TAB>', '\t'))
    print('invalid' if r is None else ('line %s %s' % (r[1], r[2]) if r[0] == 'line' else 'text %s' % r[1]))
PY
exec 3< <(python3 -I "$SUITE/parse-mutate.py" "$ROOT/scripts/evidence/verify.py" "$ROOT/scripts/evidence/fixtures/mutate-grammar.tsv")
while IFS=$'\t' read -r gvalue gexpect gresolve; do
    case "$gvalue" in ''|'#'*) continue ;; esac
    IFS= read -r ggot <&3
    check "grammar table: '$gvalue'" "$ggot" "$gexpect"
done < "$ROOT/scripts/evidence/fixtures/mutate-grammar.tsv"
exec 3<&-

ORPH="$(git commit-tree "$(git rev-parse "$C0^{tree}")" -m orphan)"
GONE=0000000000000000000000000000000000000001
cp scripts/evidence/verify.py "$SUITE/verify.cutoff-keep"
cutoff_run() {
    sed "s/^MUTATE_TEXT_CUTOFF = ''/MUTATE_TEXT_CUTOFF = '$1'/" "$SUITE/verify.cutoff-keep" > scripts/evidence/verify.py
    clear_stub
    vrun --profile prepublish
    cp "$SUITE/verify.cutoff-keep" scripts/evidence/verify.py
}
fix_pr "" fix "scripts/x/run.sh:1"
cutoff_run ""
check "line form, empty cutoff, warns: passes" "$RC" "0"
has "line form, empty cutoff, warns: the warning is on stderr" "$ERR" "WARN mutate-line-form-deprecated scripts/evidence/drivers/test/1.sh (name the target by text: scripts/x/run.sh::<text>)"
cutoff_run "$ORPH"
check "line form, base before cutoff, warns: passes" "$RC" "0"
has "line form, base before cutoff, warns: the warning is on stderr" "$ERR" "WARN mutate-line-form-deprecated"
cutoff_run "$GONE"
check "line form, missing cutoff object, warns: passes" "$RC" "0"
has "line form, missing cutoff object, warns: the warning is on stderr" "$ERR" "WARN mutate-line-form-deprecated"
cutoff_run "$C0"
check "line form, base after cutoff, fails mutate-invalid: exit 1" "$RC" "1"
has "line form, base after cutoff, fails mutate-invalid: names the text form" "$OUT" "mutate-invalid (a touched driver names its target by text: scripts/x/run.sh::<text>)"
fix_pr "" fix "scripts/x/run.sh::echo changed"
for cut in "" "$ORPH" "$C0"; do
    cutoff_run "$cut"
    check "text form passes under every cutoff: '${cut:-empty}'" "$RC" "0"
    lacks "text form passes under every cutoff: no warning for '${cut:-empty}'" "$ERR" "WARN mutate-line-form-deprecated"
done
pr_begin; put scripts/x/run.sh "echo changed"; mkdir -p scripts/evidence/drivers/test; printf '#!/usr/bin/env bash\n# evidence: demo\n# not-shown: nothing\n# verify: fix\n# mutate: scripts/x/run.sh:1\n: x\n' > scripts/evidence/drivers/test/1.sh; git add -A; git commit -q -m "chore: driver"; CB=$(git rev-parse HEAD)
pr_begin "$CB"; put scripts/x/run.sh "echo changed again"; pr_end
cutoff_run "$C0"
check "line form on an untouched driver passes" "$RC" "0"
lacks "line form on an untouched driver passes: no warning" "$ERR" "WARN mutate-line-form-deprecated"

echo "--- before cache"
clear_stub
pr_begin; put scripts/x/run.sh "echo changed"; drv fix "scripts/x/run.sh:1"; pr_end
vrun --profile prepublish
check "before-cache-first: before ran" "$(side_called before)" "1"
check "before-cache-first: an entry with a mac was stored" "$(find "$R/.git/evidence/before-cache" -name entry.json | wc -l | tr -d ' ')" "1"
check "before-cache-first: its mac is 64 hex" "$(jq -r '.mac' "$(find "$R/.git/evidence/before-cache" -name entry.json | head -n 1)" | grep -cE '^[0-9a-f]{64}$')" "1"
pr_begin; put scripts/x/run.sh "echo changed"; drv fix "scripts/x/run.sh:1"; put scripts/x/extra.txt "echo extra"; pr_end
: > "$STUB_LOG"
vrun --profile prepublish
check "before-cache-hit: a new head with the same merge base tree and driver reuses before" "$(side_called before)" "0"
check "before-cache-hit: after1, after2 and the mutant ran" "$(calls)" "3"
check "before-cache-hit: the receipt marks the side cached" "$(jq -r '.sides.before.cached' "$(receipt_for_head)")" "true"
: > "$STUB_LOG"
vrun --profile rehearsal
check "before-cache-rehearsal: the rehearsal never reads the cache" "$(side_called before)" "1"
: > "$STUB_LOG"
cp scripts/evidence/record.sh "$SUITE/record.keep"
printf '\n' >> scripts/evidence/record.sh
vrun --profile prepublish
check "before-cache-miss-record-blob: a changed record.sh runs before again" "$(side_called before)" "1"
cp "$SUITE/record.keep" scripts/evidence/record.sh
cp scripts/evidence/verify.py "$SUITE/verify.keep"
printf '\n' >> scripts/evidence/verify.py
: > "$STUB_LOG"
vrun --profile prepublish
check "before-cache-miss-verify-blob: a changed verify.py runs before again" "$(side_called before)" "1"
cp "$SUITE/verify.keep" scripts/evidence/verify.py
pr_begin; put scripts/x/run.sh "echo changed"; drv fix "scripts/x/run.sh:1"; put scripts/x/extra.txt "echo extra"; put scripts/x/more.txt "m"; pr_end
: > "$STUB_LOG"
vrun --profile prepublish
check "before-cache-restored: the original toolchain hits the original entry" "$(side_called before)" "0"
pr_begin; put scripts/x/run.sh "echo changed"; drv fix "scripts/x/run.sh:2"; put scripts/x/more.txt "m"; pr_end
: > "$STUB_LOG"
vrun --profile prepublish
check "before-cache-miss-driver: a changed driver blob runs before again" "$(side_called before)" "1"
git reset -q --hard
git checkout -q --detach "$C0"; git clean -fdq
put scripts/x/run.sh "echo base2"
git add -A; git commit -q -m "chore: base2"; CBT=$(git rev-parse HEAD)
pr_begin "$CBT"; put scripts/x/run.sh "echo changed"; drv fix "scripts/x/run.sh:1"; put scripts/x/more.txt "m"; pr_end
: > "$STUB_LOG"
vrun --profile prepublish
check "before-cache-miss-mb-tree: a changed merge base tree runs before again" "$(side_called before)" "1"
for e in "$R"/.git/evidence/before-cache/*/entry.json; do jq '.exit = 0' "$e" > "$SUITE/forged.json" && cp "$SUITE/forged.json" "$e"; done
pr_begin "$CBT"; put scripts/x/run.sh "echo changed"; drv fix "scripts/x/run.sh:1"; put scripts/x/more.txt "m"; put scripts/x/third.txt "t"; pr_end
: > "$STUB_LOG"
vrun --profile prepublish
check "before-cache-bad-mac: a tampered entry is not reused" "$(side_called before)" "1"
[ "$RC" = 0 ] && pass "before-cache-bad-mac: and the verdict is unchanged" || bad "before-cache-bad-mac: and the verdict is unchanged ($OUT | $ERR)"

echo "--- refusal words"
fix_pr "" fix "scripts/x/run.sh:1"
for w in side-read driver-secret-path driver-header nul-byte text-shape provider-key secret-in-raw-output header-invalid mutate-invalid no-claim flow-missing exit-mismatch driver-missing output-cap control-sequence too-many-frames; do
    clear_stub
    side before "{\"refuse\": \"$w\"}"
    vrun --profile rehearsal
    check "refusal-word-table: $w is fail with the word as the reason" "$(printf '%s' "$OUT" | awk '{print $3 " " $5}')/$RC" "fail $w/1"
done
for w in "control-sequence csi-m"; do
    clear_stub
    side before "{\"refuse\": \"$w\"}"
    vrun --profile rehearsal
    check "refusal-word-table: '$w' reads as its first token" "$(printf '%s' "$OUT" | awk '{print $3 " " $5}')" "fail control-sequence"
done
for w in timeout tool-missing trace-unavailable no-sandbox-available scratch-unavailable toolchain-not-main checkout-failed script-error scanner-error 'platform:' timing-mismatch; do
    clear_stub
    side before "{\"refuse\": \"$w\"}"
    vrun --profile rehearsal
    check "refusal-word-table: $w is unread" "$(printf '%s' "$OUT" | awk '{print $3 " " $5}')/$RC" "unread $w/3"
done
clear_stub
side before '{"refuse": "tool-missing git"}'
vrun --profile rehearsal
check "refusal-word-table: tool-missing keeps its first token as the reason" "$(printf '%s' "$OUT" | awk '{print $3 " " $5}')" "unread tool-missing"
clear_stub
side before '{"refuse": "sandbox-exploded"}'
vrun --profile rehearsal
check "refusal-word-table: an unknown word is fail unknown-<word>" "$(printf '%s' "$OUT" | awk '{print $3 " " $5}')" "fail unknown-sandbox-exploded"
clear_stub
side before '{"refuse": "claim-mismatch side=before exit=0", "rc": 1}'
vrun --profile rehearsal
check "refusal-word-table: a claim-mismatch side exiting 1 is fail" "$(printf '%s' "$OUT" | awk '{print $3 " " $5}')/$RC" "fail claim-mismatch/1"
clear_stub
side before '{"rc": 1}'
vrun --profile rehearsal
check "refusal-word-table: exit 1 with no word is still a claim mismatch" "$(printf '%s' "$OUT" | awk '{print $3 " " $5}')" "fail claim-mismatch"
clear_stub
vrun --profile rehearsal --deadline-at "$(( $(date +%s) + 30 ))"
check "refusal-word-table: a deadline with no room is unread budget" "$(printf '%s' "$OUT" | awk '{print $3 " " $5}')/$RC" "unread budget/3"
check "refusal-word-table: no side ran under budget" "$(calls)" "0"
clear_stub
side before '{"refuse": "timeout"}'
side after1 '{"refuse": "no-claim"}'
vrun --profile rehearsal
check "refusal-word-table: a fail beats an unread across sides" "$(printf '%s' "$OUT" | awk '{print $3 " " $5}')" "fail no-claim"
KNOWN="$(python3 -I - "$R/scripts/evidence/verify.py" <<'PY'
import re, sys
src = open(sys.argv[1]).read()
def block(name):
    return set(re.findall(r"'([^']+)'", re.search(name + r" = frozenset\(\[(.*?)\]\)", src, re.S).group(1)))
print('\n'.join(sorted(block('REFUSAL_FAIL') | block('REFUSAL_UNREAD'))))
PY
)"
WORDS="$(
    {
        grep -o 'refuse "[a-z][a-z:-]*' "$ROOT/scripts/evidence/record.sh" | sed 's/^refuse "//'
        grep -o "refuse('[a-z][a-z-]*" "$ROOT/scripts/evidence/render.mjs" | sed "s/^refuse('//"
        grep -o "add('[a-z][a-z-]*'" "$ROOT/scripts/evidence/secret-scan.mjs" | sed "s/^add('//; s/'\$//"
        grep -o "c: '[a-z][a-z-]*'" "$ROOT/scripts/evidence/secret-scan.mjs" | sed "s/^c: '//; s/'\$//"
    } | sort -u
)"
NOT_VERIFY=" invalid-test-gh pr-metadata-unavailable fork-pr not-merged ref-mismatch media-failed unstable-still hash-mismatch probe-failed high-entropy-variant title-mismatch machine-not-rented "
MISSING=""
for w in $WORDS; do
    case "$NOT_VERIFY" in *" $w "*) continue ;; esac
    grep -qxF -- "$w" <<<"$KNOWN" || MISSING="$MISSING $w"
done
check "refusal-table-covers-record-sh: every literal refusal word in record.sh, render.mjs and secret-scan.mjs is classified" "$MISSING" ""
check "refusal-table-covers-record-sh: the extractor found the words" "$([ "$(printf '%s\n' "$WORDS" | wc -l | tr -d ' ')" -gt 25 ] && echo yes)" "yes"

echo "--- decide"
clear_stub
fix_pr "" fix "scripts/x/run.sh:1"
OUT="$(python3 -I "$R/scripts/evidence/verify.py" --decide --head "$HEAD" --base "$BASE" --keys TEST-1 --anchor "$R" --proof-dir "$MIRROR" 2>&1)"; RC=$?
check "decide-required: one decision line" "$OUT" "decision TEST-1 required required"
check "decide-required: exits 0" "$RC" "0"
proof "Evidence: none (class: host-tool; paths: scripts/x/) — needs a host service"
OUT="$(python3 -I "$R/scripts/evidence/verify.py" --decide --head "$HEAD" --base "$BASE" --title-file "$TITLEF" --anchor "$R" --proof-dir "$MIRROR" 2>&1)"; RC=$?
has "decide-opt-out: reads opt-out" "$OUT" "decision TEST-1 opt-out evidence: not required (opt-out:"
check "decide-opt-out: exits 0" "$RC" "0"
proof "Evidence: before-after"
OUT="$(python3 -I "$R/scripts/evidence/verify.py" --decide --head "$HEAD" --base "$BASE" --keys "TEST-1 TEST-2" --anchor "$R" --proof-dir "$MIRROR" 2>&1)"; RC=$?
has "decide-unreadable-mirror-exit-3: the key with no mirror is unreadable" "$OUT" "decision TEST-2 unreadable mirror-unreadable"
has "decide-unreadable-mirror-exit-3: the readable key is still decided" "$OUT" "decision TEST-1 required"
check "decide-unreadable-mirror-exit-3: exits 3" "$RC" "3"
check "decide-writes-nothing: no receipt and no cache entry" "$(find "$R/.git/evidence" -type f 2>/dev/null | wc -l | tr -d ' ')" "0"
check "decide-writes-nothing: and no shim call" "$(calls)" "0"

echo "--- unread-never-cached"
fix_pr "" fix "scripts/x/run.sh:1"
clear_stub
side before '{"refuse": "timeout"}'
vrun --profile prepublish
check "unread-never-cached: a timeout side is unread" "$(printf '%s' "$OUT" | awk '{print $3 " " $5}')" "unread timeout"
check "unread-never-cached: and writes no receipt" "$(ls "$R/.git/evidence/receipts" 2>/dev/null | wc -l | tr -d ' ')" "0"
rm -f "${STUB_DIR:?}"/*; : > "$STUB_LOG"
vrun --profile prepublish
check "unread-never-cached: the next run records again and passes" "$(printf '%s' "$OUT" | awk '{print $3}')" "pass"
check "unread-never-cached: sides ran on the next run" "$([ "$(calls)" -ge 3 ] && echo yes)" "yes"

echo "--- ready-missing-mirror"
fix_pr "" fix "scripts/x/run.sh:1"
clear_stub
EMPTY_MIRROR="$SUITE/no-mirror"; mkdir -p "$EMPTY_MIRROR"
OUT="$(HIMMEL_JIRA_MIRROR="$EMPTY_MIRROR" python3 -I "$R/scripts/evidence/verify.py" --head "$HEAD" --base "$BASE" --title-file "$TITLEF" --names "$NAMES" --anchor "$R" --profile ready 2>&1)"; RC=$?
check "ready-missing-mirror: a mirrorless host judges by running the driver" "$(printf '%s\n' "$OUT" | awk '$1 == "evidence" { print $3 }')" "pass"
check "ready-missing-mirror: and ran the sides" "$([ "$(calls)" -ge 3 ] && echo yes)" "yes"
clear_stub
OUT="$(HIMMEL_JIRA_MIRROR="$EMPTY_MIRROR" python3 -I "$R/scripts/evidence/verify.py" --head "$HEAD" --base "$BASE" --title-file "$TITLEF" --names "$NAMES" --anchor "$R" --profile prepublish 2>&1)"; RC=$?
check "ready-missing-mirror: prepublish still refuses a missing mirror" "$(printf '%s' "$OUT" | awk '{print $3 " " $5}')" "unread mirror-unreadable"
TITLE="fix: [TEST-1] [TEST-2] thing"
fix_pr "" fix "scripts/x/run.sh:1"
clear_stub
OUT="$(HIMMEL_JIRA_MIRROR="$EMPTY_MIRROR" python3 -I "$R/scripts/evidence/verify.py" --head "$HEAD" --base "$BASE" --title-file "$TITLEF" --names "$NAMES" --anchor "$R" --profile ready 2>&1)"; RC=$?
check "ready-missing-mirror-multi-key: the driver key is judged" "$(printf '%s\n' "$OUT" | awk '$2=="TEST-1" {print $3}')" "pass"
check "ready-missing-mirror-multi-key: a driverless secondary key is not required" "$(printf '%s\n' "$OUT" | awk '$2=="TEST-2" {print $3}')" "not-required"
check "ready-missing-mirror-multi-key: exits 0" "$RC" "0"
TITLE="fix: [TEST-1] thing"
fix_pr "" fix "scripts/x/run.sh:1"
vrun --profile prepublish
proof "Evidence: none (class: host-tool; paths: scripts/x/) — needs a host service"
clear_stub
vrun --profile prepublish
has "opt-out-no-receipt: an opt-out key is not-required with no receipt" "$OUT" "evidence TEST-1 not-required - evidence: not required (opt-out:"
check "opt-out-no-receipt: and exits 0" "$RC" "0"
proof "Evidence: before-after"

echo "--- trace on Darwin"
clear_stub
fix_pr "" fix "scripts/x/run.sh:1"
side before '{"no_opened": true, "extra": {"platform": "darwin", "trace": "deferred-linux"}}'
side after1 '{"no_opened": true, "extra": {"platform": "darwin", "trace": "deferred-linux"}}'
side after2 '{"no_opened": true, "extra": {"platform": "darwin", "trace": "deferred-linux"}}'
side mutant '{"no_opened": true, "extra": {"platform": "darwin", "trace": "deferred-linux"}}'
vrun --profile prepublish
check "deferred-linux-only-darwin: a darwin side with a deferred trace and no opened.txt is accepted" "$RC" "0"
check "deferred-linux-only-darwin: the receipt records deferred-linux" "$(jq -r '.trace.status' "$(receipt_file)")" "deferred-linux"
clear_stub
side before '{"no_opened": true, "extra": {"platform": "linux", "trace": "deferred-linux"}}'
vrun --profile prepublish
check "deferred-linux-only-darwin: the same side on linux is unread trace-unavailable" "$(printf '%s' "$OUT" | awk '{print $3 " " $5}')" "unread trace-unavailable"
clear_stub
side before '{"no_opened": true, "extra": {"platform": "darwin"}}'
vrun --profile prepublish
check "deferred-linux-only-darwin: a darwin side with no trace field is unread trace-unavailable" "$(printf '%s' "$OUT" | awk '{print $3 " " $5}')" "unread trace-unavailable"
clear_stub
side before '{"no_opened": true}'
vrun --profile prepublish
check "deferred-linux-only-darwin: a side with no platform fields is unread trace-unavailable" "$(printf '%s' "$OUT" | awk '{print $3 " " $5}')" "unread trace-unavailable"

echo "--- gate mode"
G="$SUITE/gate"
mkdir -p "$G/scripts/evidence" "$G/scripts/cr/perspectives"
gm() { python3 -I "$R/scripts/evidence/verify.py" --gate-mode --anchor "$G" 2>"$SUITE/gm.err"; }
check "gate-mode-observe: no mode file reads observe" "$(gm)" "observe"
printf 'enforce\n' > "$G/scripts/evidence/precritic-mode"
check "gate-mode-enforce-refused-no-report: enforce without a report runs observe" "$(gm)" "observe"
has "gate-mode-enforce-refused-no-report: and says why" "$(cat "$SUITE/gm.err")" "precritic-mode: enforce refused (no passing precritic-report.json) - running observe"
cp "$R/scripts/evidence/verify.py" "$G/scripts/evidence/verify.py"
printf 'rubric\n' > "$G/scripts/cr/perspectives/evidence-claim.md"
VB="$(git hash-object --no-filters "$G/scripts/evidence/verify.py")"
RB="$(git hash-object --no-filters "$G/scripts/cr/perspectives/evidence-claim.md")"
printf '{"acceptance":"pass","verify_blob":"%s","rubric_blob":"%s"}\n' "$VB" "$RB" > "$G/scripts/evidence/precritic-report.json"
check "gate-mode-enforce-honoured: a passing report with matching blobs enforces" "$(gm)" "enforce"
printf '{"acceptance":"pass","verify_blob":"%s","rubric_blob":"%s"}\n' "0000000000000000000000000000000000000000" "$RB" > "$G/scripts/evidence/precritic-report.json"
check "gate-mode-enforce-refused-stale-verify-blob: a stale verify blob runs observe" "$(gm)" "observe"
has "gate-mode-enforce-refused-stale-verify-blob: and says so" "$(cat "$SUITE/gm.err")" "stale verify_blob"
printf '{"acceptance":"pass","verify_blob":"%s","rubric_blob":"%s"}\n' "$VB" "0000000000000000000000000000000000000000" > "$G/scripts/evidence/precritic-report.json"
check "gate-mode-enforce-refused-stale-rubric-blob: a stale rubric blob runs observe" "$(gm)" "observe"
has "gate-mode-enforce-refused-stale-rubric-blob: and says so" "$(cat "$SUITE/gm.err")" "stale rubric_blob"
printf '{"acceptance":"fail","verify_blob":"%s","rubric_blob":"%s"}\n' "$VB" "$RB" > "$G/scripts/evidence/precritic-report.json"
check "gate-mode-enforce-refused-failing-report: a failing report runs observe" "$(gm)" "observe"

echo "--- refactoring rows"
TITLE="refactor: [TEST-1] thing"
VERIFY=''
git reset -q --hard; git checkout -q --detach "$C0"; git clean -fdq
put scripts/x/two.sh "echo one
echo two"
put scripts/x/conf.json '{"a": 1}'
put scripts/x/gen.mjs "/*
 old words
*/
class A {
  *old() { yield 1 }
}"
put scripts/x/tpl.mjs "const t = \`
/*
 old words
*/
\`"
put scripts/x/tplesc.mjs "const t = \`a \\\`
/*
 old words
*/
\`"
put scripts/x/tplline.mjs "const t = \`
//cdn.example/old.js
\`"
git add -A; git commit -q -m "chore: seed"; VB=$(git rev-parse HEAD)
rdrv() {
    mkdir -p scripts/evidence/drivers/test
    { printf '#!/usr/bin/env bash\n# evidence: %s\n# verify: %s\n' "${CLAIM:-demo}" "${VERIFY:-refactor}"; printf '%s\n' "$@"; echo ': driver'; } > scripts/evidence/drivers/test/1.sh
}
M1='# mutate: scripts/x/run.sh::echo'
M2='# mutate: scripts/x/two.sh::echo'
opened_all() { local s; for s in before after1 after2; do side "$s" "{\"opened\": $1}"; done; }
vcheck() {
    local label="$1" want="$2" word="${3:-}"
    local got
    vrun --profile prepublish
    got="$(printf '%s' "$OUT" | awk '{print $3}')"
    if [ "$got" = "$want" ] && { [ -z "$word" ] || [[ $OUT == *"$word"* ]]; }; then pass "$label"; else bad "$label (got: $OUT)"; fi
}
del_pr() { pr_begin "$VB"; put scripts/x/run.sh "echo changed"; put scripts/x/two.sh "echo one"; rdrv "$@"; pr_end; clear_stub; opened_all '["scripts/x/run.sh"]'; }
del_pr '# not-shown: nothing' "$M1"
vcheck "V1 a second changed code file that no side opens fails and is named" fail "changed file scripts/x/two.sh was not opened by the Before run"
del_pr '# not-shown: scripts/x/two.sh' "$M1"
vcheck "V2 naming the code file on not-shown does not exempt it" fail "changed file scripts/x/two.sh was not opened"
json_pr() { pr_begin "$VB"; put scripts/x/run.sh "echo changed"; put scripts/x/conf.json '{"a": 2}'; rdrv "$1" "$M1"; pr_end; clear_stub; opened_all '["scripts/x/run.sh"]'; }
json_pr '# not-shown: nothing'
vcheck "V3 an unopened settings file that is not named fails" fail "changed file scripts/x/conf.json was not opened"
json_pr '# not-shown: scripts/x/conf.json is only data'
vcheck "V3 an unopened settings file named first on the line passes" pass
json_pr '# not-shown: only data in scripts/x/conf.json'
vcheck "V3 a name further on in the line does not exempt" fail "changed file scripts/x/conf.json was not opened"
json_pr '# not-shown: nothing else <!-- scripts/x/conf.json -->'
vcheck "V3 a name in an HTML comment does not exempt" fail "changed file scripts/x/conf.json was not opened"
json_pr '# not-shown: scripts/x/conf.json <!-- it changes the limit -->'
vcheck "V3 a line with an HTML comment does not exempt" fail "changed file scripts/x/conf.json was not opened"
json_pr $'# not-shown: <!--\n# not-shown: scripts/x/conf.json is only data'
vcheck "V3 a name on the line after an opened HTML comment does not exempt" fail "changed file scripts/x/conf.json was not opened"
CLAIM='<!-- demo'
json_pr '# not-shown: scripts/x/conf.json is only data'
CLAIM=''
vcheck "V3 a name below a claim that opens an HTML comment does not exempt" fail "changed file scripts/x/conf.json was not opened"
json_pr $'# not-shown: nothing else\n# not-shown:\342\200\250scripts/x/conf.json'
vcheck "V3 a name behind a Unicode line separator does not exempt" fail "changed file scripts/x/conf.json was not opened"
json_pr '# not-shown: scripts/x/conf.json.bak'
vcheck "V3 a longer name that contains it does not exempt" fail "changed file scripts/x/conf.json was not opened"
pr_begin "$VB"; put scripts/x/run.sh "echo changed"; git mv scripts/x/old.sh scripts/x/new.sh; rdrv '# not-shown: nothing' "$M1"; pr_end; clear_stub
side before '{"opened": ["scripts/x/run.sh"], "transcript": "EVIDENCE-CLAIM holds"}'
side after1 '{"opened": ["scripts/x/run.sh", "scripts/x/new.sh"]}'
side after2 '{"opened": ["scripts/x/run.sh", "scripts/x/new.sh"]}'
vcheck "V4 a moved file that Before does not open fails" fail "changed file scripts/x/old.sh was not opened by the Before run"
pr_begin "$VB"; put scripts/x/run.sh "echo changed"; put scripts/x/added.sh "# added"; rdrv '# not-shown: scripts/x/added.sh' "$M1"; pr_end; clear_stub
opened_all '["scripts/x/run.sh"]'
vcheck "V5 an added code file on not-shown that is not opened fails" fail "scripts/x/added.sh"
pr_begin "$VB"; git rm -q scripts/x/conf.json; rdrv '# not-shown: scripts/x/conf.json'; pr_end; clear_stub
opened_all '[]'
vcheck "V6 a deleted settings file that is named and not opened fails main's floor" fail "base never reached the deleted code"
pr_begin "$VB"; put scripts/x/conf.json '{"a": 2}'; rdrv '# not-shown: scripts/x/conf.json' '# mutate: scripts/x/conf.json::"a"'; pr_end; clear_stub
opened_all '[]'
vcheck "V12 a changed settings file that is named and not opened fails main's floor" fail "the After run opened none of the changed runtime files"
two_pr() { pr_begin "$VB"; put scripts/x/run.sh "echo changed"; put scripts/x/two.sh "echo one
echo three"; rdrv '# not-shown: nothing' "$@"; pr_end; clear_stub; opened_all '["scripts/x/run.sh", "scripts/x/two.sh"]'; }
two_pr "$M1"
vcheck "V7 a second code file with new code and no mutant fails and is named" fail "changed code file scripts/x/two.sh has no # mutate: target"
two_pr "$M1" '# mutate: scripts/x/two.sh::echo three'
side mutant2 '{"refuse": "claim-mismatch side=mutant exit=0", "rc": 1}'
vcheck "V7 the second mutant holds and the key fails" fail claim-mismatch
check "V7 the second mutant ran" "$(side_called mutant2)" "1"
two_pr "$M1" '# mutate: scripts/x/two.sh::echo three'
vcheck "V7 both mutants fail and the key passes" pass
check "V7 the receipt carries both mutants" "$(jq -r '[.sides.mutant.claim != null, .sides.mutant2.claim != null] | join(",")' "$(receipt_file)")" "true,true"
two_pr "$M1" '# mutate: scripts/x/two.sh::echo three'
side after1 '{"opened": ["scripts/x/run.sh"]}'
side after2 '{"opened": ["scripts/x/two.sh"]}'
vcheck "V15 two After runs that open one changed file each fail" fail "was not opened by the After run"
pr_begin "$VB"; put scripts/x/run.sh "echo changed"; put scripts/x/two.sh "echo one
# only a comment

echo two"; rdrv '# not-shown: nothing' "$M1"; pr_end; clear_stub
opened_all '["scripts/x/run.sh", "scripts/x/two.sh"]'
vcheck "V8 a file whose new lines are only comments needs no mutant" pass
gen_pr() { pr_begin "$VB"; put scripts/x/run.sh "echo changed"; put scripts/x/gen.mjs "$1"; rdrv '# not-shown: nothing' "$M1"; pr_end; clear_stub; opened_all '["scripts/x/run.sh", "scripts/x/gen.mjs"]'; }
gen_pr "/*
 old words
*/
class A {
  *new() { yield 1 }
}"
vcheck "V13 a changed generator method needs a mutant" fail "changed code file scripts/x/gen.mjs has no # mutate: target"
gen_pr "/*
 new words
*/
class A {
  *old() { yield 1 }
}"
vcheck "V14 new text inside a block comment needs no mutant" pass
gen_pr "/*
 old words
*/ let b = 2
class A {
  *old() { yield 1 }
}"
vcheck "V14 code behind the end of a block comment needs a mutant" fail "changed code file scripts/x/gen.mjs has no # mutate: target"
gen_pr "/* old words
class A {
  *old() { yield 1 }
}"
vcheck "V14 a block comment that never ends hides no code" fail "changed code file scripts/x/gen.mjs has no # mutate: target"
pr_begin "$VB"; put scripts/x/run.sh "echo changed"; put scripts/x/tpl.mjs "const t = \`
/*
 new words
*/
\`"; rdrv '# not-shown: nothing' "$M1"; pr_end; clear_stub; opened_all '["scripts/x/run.sh", "scripts/x/tpl.mjs"]'
vcheck "V16 text inside a template literal is not a comment" fail "changed code file scripts/x/tpl.mjs has no # mutate: target"
pr_begin "$VB"; put scripts/x/run.sh "echo changed"; put scripts/x/tplesc.mjs "const t = \`a \\\`
/*
 new words
*/
\`"; rdrv '# not-shown: nothing' "$M1"; pr_end; clear_stub; opened_all '["scripts/x/run.sh", "scripts/x/tplesc.mjs"]'
vcheck "V16 an escaped backtick does not turn template text into a comment" fail "changed code file scripts/x/tplesc.mjs has no # mutate: target"
pr_begin "$VB"; put scripts/x/run.sh "echo changed"; put scripts/x/tplline.mjs "const t = \`
//cdn.example/new.js
\`"; rdrv '# not-shown: nothing' "$M1"; pr_end; clear_stub; opened_all '["scripts/x/run.sh", "scripts/x/tplline.mjs"]'
vcheck "V19 a double slash inside a template literal is not a comment" fail "changed code file scripts/x/tplline.mjs has no # mutate: target"
pr_begin "$VB"; put scripts/x/run.sh "echo changed"; rdrv '# not-shown: nothing' "$M1" '# mutate:'; pr_end; clear_stub; opened_all '["scripts/x/run.sh"]'
vcheck "V20 an empty mutate line is refused" fail "header-invalid"
gen_pr "/*
 old words
*/
/* note */ // explanation
class A {
  *old() { yield 1 }
}"
vcheck "V21 a line comment behind a block comment needs no mutant" pass
check "V17 the wide hunk setting is on" "$(git config diff.interHunkContext 10; git config --get diff.interHunkContext)" "10"
pr_begin "$VB"; put scripts/x/run.sh "echo changed"; put scripts/x/two.sh "# above
echo one
echo two
# below"; rdrv '# not-shown: nothing' "$M1"; pr_end; clear_stub; opened_all '["scripts/x/run.sh", "scripts/x/two.sh"]'
vcheck "V17 comment edits around unchanged code need no mutant under a wide hunk setting" pass
git config --unset diff.interHunkContext
VERIFY=$'refactor\342\200\250x'
pr_begin "$VB"; put scripts/x/run.sh "echo changed"; rdrv '# not-shown: nothing' "$M1"; pr_end; clear_stub; opened_all '["scripts/x/run.sh"]'
VERIFY=''
vcheck "V18 refactor followed by a Unicode line separator is not the class refactor" fail "header-invalid verify"
pr_begin "$VB"; put scripts/x/run.sh "echo changed"; put scripts/x/api.d.ts "export type A = string;"; rdrv '# not-shown: nothing' "$M1"; pr_end; clear_stub
opened_all '["scripts/x/run.sh", "scripts/x/api.d.ts"]'
vcheck "V8 a declaration file needs no mutant" pass
pr_begin "$VB"; put scripts/x/run.sh "echo changed"; rdrv '# not-shown: nothing' "$M1"; pr_end; clear_stub
side before '{"transcript": "other\nEVIDENCE-CLAIM holds"}'
vcheck "V9 both sides hold with different output" fail "Before and After transcripts differ"
clear_stub
vrun --profile prepublish
side before '{"transcript": "other\nEVIDENCE-CLAIM holds"}'
: > "$STUB_LOG"
vrun --profile ready
has "V10 the spot check sees that Before's output differs from the receipt" "$(jq -r '.reasons | join(",")' "$(receipt_file)")" "receipt-mismatch"
TITLE="fix: [TEST-1] thing"
pr_begin "$VB"; put scripts/x/run.sh "echo changed"; put scripts/x/two.sh "echo one"; drv fix "scripts/x/run.sh::echo"; pr_end; clear_stub
vcheck "V11 a fix that opens one of two files passes" pass

echo "--- E1: the real chain"
E="$SUITE/e1repo"
if command -v gitleaks >/dev/null 2>&1 && command -v ffprobe >/dev/null 2>&1 && ffmpeg -hide_banner -encoders 2>/dev/null | grep libx264 >/dev/null \
    && { /usr/bin/bwrap --ro-bind / / true && /usr/bin/systemd-run --user --scope --quiet true; } >/dev/null 2>&1; then
    PATH="${PATH#"$SUITE/shim:"}"
    git init -q -b main "$E"
    cd "$E" || exit 1
    for f in evidence/record.sh evidence/verify.py evidence/required.sh evidence/mutate-resolve.awk evidence/secret-scan.mjs evidence/render.mjs evidence/gate.sh evidence/compose.mjs evidence/opened-trace.py \
        handover/chief-kit/redact.mjs handover/chief-kit/bucket-gitleaks.sh guardrails/leak-classes.sh lib/session-lane.sh lib/himmel-tmp.sh lib/go-gate.sh verify/paths.tsv; do
        mkdir -p "scripts/$(dirname "$f")"; cp "$ROOT/scripts/$f" "scripts/$f"
    done
    cp "$ROOT/.gitleaks.toml" .gitleaks.toml
    mkdir -p marketplace/plugins/himmel-ops/scripts
    cp "$ROOT"/marketplace/plugins/himmel-ops/scripts/ticket-policy*.mjs marketplace/plugins/himmel-ops/scripts/
    put scripts/x/run.sh 'echo hello'
    git add -A; git commit -q -m "chore: base"; EB=$(git rev-parse HEAD)
    git update-ref refs/remotes/origin/main "$EB"
    : > "$SUITE/denylist"; printf 'canary-operator-name\ncanary-host\n' > "$SUITE/identity"
    M="$SUITE/media"; mkdir -p "$M"
    ( cd "$M" || exit 1
        ffmpeg -hide_banner -loglevel error -f lavfi -i color=c=black:s=1920x1080 -frames:v 1 -y shot.png \
            && printf 'ffconcat version 1.0\nfile shot.png\nduration 0.125\nfile shot.png\nduration 0.125\nfile shot.png\n' > frames.ffconcat \
            && ffmpeg -hide_banner -loglevel error -f concat -safe 0 -i frames.ffconcat -c:v libx264 -pix_fmt yuv420p -r 8 -map_metadata -1 -metadata:s:v:0 encoder= -fflags +bitexact -flags:v +bitexact -bsf:v filter_units=remove_types=6 -movflags +faststart -y raw.mp4 \
            && ffmpeg -y -v error -i raw.mp4 -c copy -map_metadata -1 -map_metadata:s:v -1 -metadata:s:v:0 encoder= -fflags +bitexact -movflags +faststart rec.mp4 ) || bad "E1 media fixtures"
    printf '#!/usr/bin/env bash\nfor a; do last="$a"; done\ncp "%s/rec.mp4" "$last"\n' "$M" > "$M/ffmpeg"
    printf '#!/usr/bin/env bash\nfor a; do case "$a" in --screenshot=*) shot="${a#--screenshot=}" ;; esac; done\ncp "%s/shot.png" "$shot"\n' "$M" > "$M/chromium"
    chmod +x "$M/ffmpeg" "$M/chromium"
    e1() {
        local name="$1" line="$2" check="$3"
        git reset -q --hard; git checkout -q --detach "$EB"; git clean -fdq
        printf 'say() { echo %s; }\nsay\n' "$line" > scripts/x/run.sh
        mkdir -p scripts/evidence/drivers/test
        { printf '#!/usr/bin/env bash\n# evidence: the greeting is the same\n# not-shown: nothing else\n# size: 160x45\n# verify: refactor\n# mutate: scripts/x/run.sh::say() {\n'
          printf 'out="$(bash scripts/x/run.sh 2>/dev/null)"\n%s\n' "$check"
          printf 'echo "EVIDENCE-CLAIM holds"\n'; } > scripts/evidence/drivers/test/1.sh
        git add -A; git commit -q -m "refactor: $name"
        HEAD=$(git rev-parse HEAD); BASE="$EB"
        git diff --name-status -M -z "$EB" "$HEAD" > "$NAMES"
        printf 'refactor: [TEST-1] %s\n' "$name" > "$TITLEF"
        E_GH="$SUITE/e1gh-$name"; mkdir -p "$E_GH"
        printf '{"state":"OPEN","isCrossRepository":false,"baseRefOid":"%s","headRefOid":"%s","mergeCommit":null,"title":"refactor: [TEST-1] %s"}\n' "$EB" "$HEAD" "$name" > "$E_GH/pr.json"
        rm -rf "$E/.git/evidence"
        FINAL="$(python3 -I "$E/scripts/evidence/verify.py" --head "$HEAD" --base "$EB" --title-file "$TITLEF" --names "$NAMES" --anchor "$E" --proof-dir "$MIRROR" --profile rehearsal 2>"$SUITE/e1.err")"
        REC=""
        for s in before after; do
            r="$HEAD"; [ "$s" = before ] && r="$EB"
            o="$(HIMMEL_LEAK_DENYLIST="$SUITE/denylist" EVIDENCE_IDENTITY_EXTRA="$SUITE/identity" EVIDENCE_CHROMIUM="$M/chromium" EVIDENCE_FFMPEG="$M/ffmpeg" bash "$E/scripts/evidence/record.sh" --mode pr --ticket TEST-1 --side "$s" --ref "$r" --driver-ref "$HEAD" --pr 7 --slug fixture-org/fixture-repo --out "$SUITE/e1-$name/$s" --pin-ref HEAD --test-gh "$E_GH" 2>&1)"
            REC="$REC$s=$?:$(printf '%s' "$o" | tail -n 1) "
        done
        BUILD="$(HIMMEL_LEAK_DENYLIST="$SUITE/denylist" EVIDENCE_IDENTITY_EXTRA="$SUITE/identity" EVIDENCE_STATE_DIR="$SUITE/e1state" node "$E/scripts/evidence/compose.mjs" build --ticket TEST-1 --pr 7 --slug fixture-org/fixture-repo --base "$EB" --head "$HEAD" --before "$SUITE/e1-$name/before" --after "$SUITE/e1-$name/after" --pin-ref HEAD 2>&1)"; BRC=$?
    }
    e1 good hello '[ "$out" = hello ] || { echo "EVIDENCE-CLAIM fails: greeting"; exit 1; }'
    if [[ $FINAL == "evidence TEST-1 pass "* && $REC == "before=0:"* && $REC == *" after=0:"* && $BRC -eq 0 ]]; then pass "E1 one refactor driver passes the final check, the recording and the build"; else bad "E1 good (final=$FINAL; rec=$REC; build=$BRC $(printf '%s' "$BUILD" | tail -n 3 | tr '\n' '|'); err=$(tail -n 3 "$SUITE/e1.err" | tr '\n' '|'))"; fi
    e1 fake hallo '[ "$EVIDENCE_SIDE" = before ] || [ "$out" = hallo ] || { echo "EVIDENCE-CLAIM fails: greeting"; exit 1; }'
    if [[ $FINAL == "evidence TEST-1 fail "* && $REC == "before=1:EVIDENCE-REFUSED claim-mismatch"* ]]; then pass "E1 a behaviour change that skips its check on Before passes neither"; else bad "E1 fake (final=$FINAL; rec=$REC)"; fi
    cd "$R" || exit 1
else
    echo "SKIP E1: sandbox, gitleaks or ffmpeg missing"
fi

printf '%s passed, %s failed\n' "$P" "$FAILN"
[ "$FAILN" -eq 0 ] && [ "$P" -gt 0 ]
