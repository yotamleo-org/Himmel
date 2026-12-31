#!/usr/bin/env bash
# Promise: a review round and a judge brief start only when the change's packet names a real use at this head and a run line for every changed test.
# selector: names real-use.py review-round.sh gen-judge-brief.py
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
KIT="$HERE/../handover/chief-kit"
# shellcheck source=../lib/fixture-tempdir.sh
# shellcheck disable=SC1091
. "$HERE/../lib/fixture-tempdir.sh"
tmp="$(fixture_mktemp_dir)" || exit 1
trap 'rm -rf "$tmp"' EXIT
fails=0
pass() { printf 'ok - %s\n' "$1"; }
fail() { printf 'FAIL - %s\n' "$1" >&2; fails=$((fails + 1)); }
assert_eq() { if [ "$1" = "$2" ]; then pass "$3"; else fail "$3 (got '$1', want '$2')"; fi; }
assert_has() { case "$1" in *"$2"*) pass "$3" ;; *) fail "$3 (missing '$2'; got: $1)" ;; esac; }

export HIMMEL_CEILINGS_LEDGER="$tmp/no-ceilings-ledger.tsv"
unset FB_DELETE FB_SETNUM CLAUDECODE GH_TOKEN GITHUB_TOKEN CREDENTIALS_DIRECTORY HIMMEL_BUCKET_DIR \
    HIMMEL_CONSOLE_LEG HIMMEL_CONSOLE_RELAY HIMMEL_CONSOLE_JUDGE HIMMEL_CONSOLE_JUDGE_NOVERDICT HIMMEL_SIGNER
export HIMMEL_SECRETS_KEYRING=off

fx="$tmp/fx"
mkdir -p "$fx/scripts/cr" "$fx/scripts/guardrails" "$fx/scripts/lib"
for f in anchor-handoff.sh base-resolver.sh review-round.sh ledger-append.sh ledger-amend-auth.js \
         known-findings.sh known-findings.json critic-pre-existing-tag.py real-use.py \
         panel-first-pass.sh pr-check-step0-head.sh critic-context-pack.sh; do
    [ ! -f "$HERE/$f" ] || cp "$HERE/$f" "$fx/scripts/cr/$f"
done
for f in station-id.cjs policy-home.cjs chokepoint-seam-guard.sh load-dotenv.sh shared-branch-lock.sh go-gate.sh handover-path.sh user-slug.sh \
         forge.sh forge-github.sh forge-bitbucket.sh git-clean.sh gate-repo-resolver.sh outside-contributors.sh himmel-tmp.sh \
         config-seam-gate.sh prim.sh session-lane.sh timeout-bin.sh; do
    cp "$HERE/../lib/$f" "$fx/scripts/lib/$f"
done
mkdir -p "$fx/scripts/ledger"
cp "$HERE/../ledger/ceiling-lookup.sh" "$HERE/../ledger/ledger-lib.sh" "$fx/scripts/ledger/"
cp "$HERE/../guardrails/lib.sh" "$fx/scripts/guardrails/lib.sh"
cp "$HERE/../chokepoints.json" "$fx/scripts/chokepoints.json"
git -C "$fx" -c init.defaultBranch=main init -q --separate-git-dir="$tmp/fx.git"
RR="$fx/scripts/cr/review-round.sh"

mkdir -p "$tmp/hroot" "$tmp/home/.config/himmel" "$tmp/stub-bin"
printf '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef\n' > "$tmp/home/.config/himmel/go-hmac.key"
chmod 600 "$tmp/home/.config/himmel/go-hmac.key"
export HOME="$tmp/home" HANDOVER_DIR="$tmp/hroot" USER_SLUG=tuser
export HIMMEL_REPO="$fx"
cat > "$tmp/stub-bin/gh" <<'STUB'
#!/usr/bin/env bash
case "${1:-} ${2:-}" in
    'api repos/{owner}/{repo}') printf 'main\n' ;;
    'api repos/{owner}/{repo}/compare/'*) printf 'ahead\n' ;;
    *) exit 1 ;;
esac
STUB
cat > "$tmp/stub-bin/judge-gh" <<'STUB'
#!/usr/bin/env bash
printf '%s %s false\n' "$JG_HEAD" "$JG_BRANCH"
STUB
printf 'process.stdout.write("")\n' > "$tmp/stub-bin/jira.js"
chmod +x "$tmp/stub-bin/gh" "$tmp/stub-bin/judge-gh"
export PATH="$tmp/stub-bin:$PATH" GEN_JUDGE_BRIEF_GH="$tmp/stub-bin/judge-gh" GEN_JUDGE_BRIEF_INTERACTION=off
export BRIEF_LINT_JIRA_CLI="$tmp/stub-bin/jira.js"

repo="$tmp/repo"
mkdir -p "$repo"
(
    fixture_enter_git_init_dir "$repo" || exit 1
    git -c init.defaultBranch=main init -q
    git config user.email t@t.test
    git config user.name tester
    git config commit.gpgsign false
    printf 'base\n' > README
    printf 'review-packet.md\n' > .gitignore
    git add README .gitignore
    git commit -q -m base
    git tag before
    mkdir -p scripts/cr
    printf 'this repository holds the rule\n' > scripts/cr/real-use.py
    git add scripts/cr/real-use.py
    git commit -q -m rule
    git update-ref refs/remotes/origin/main HEAD
) || { printf 'FAIL - fixture setup\n' >&2; exit 1; }

branch() {
    local name="$1" from="$2" file="$3"
    git -C "$repo" checkout -q -b "$name" "$from" || return 1
    mkdir -p "$repo/$(dirname "$file")"
    printf 'x\n' > "$repo/$file"
    git -C "$repo" add "$file"
    git -C "$repo" commit -q -m "$name"
}
h() { git -C "$repo" rev-parse HEAD; }
start() {
    local name="$1"
    out="$(cd "$repo" && bash "$RR" start --branch "$name" --head "$(h)" 2>&1)"; rc=$?
}
judge() {
    local name="$1" pr="$2" packet="${3:-}" head
    head="${4:-$(git -C "$repo" rev-parse "refs/heads/$name")}"
    python3 -I - "$tmp/spec.json" "$pr" "$head" "$packet" "$name" <<'PY'
import json, sys
path, pr, head, packet, branch = sys.argv[1:]
spec = {"qid": "j7a", "ticket": "ACME-1",
        "question": "Is the change right?", "reason": "A protected change needs a judge.",
        "prior": "ACME-2. Source: qmd jira-himmel.",
        "tier": {"category": "unverified-finding", "reason": "a finding the chief could not verify"}}
if pr == "branch":
    spec.update(branch=branch, head=head)
elif pr == "no-head":
    spec["completion"] = "Answer the question."
else:
    spec.update(qid="j" + pr + "a", pr=int(pr), head=head)
if packet:
    spec["packet"] = packet
json.dump(spec, open(path, "w"))
PY
    out="$(cd "$repo" && JG_HEAD="$head" JG_BRANCH="$name" GEN_JUDGE_BRIEF_REMOTE="$repo" python3 "$KIT/gen-judge-brief.py" \
        "$tmp/spec.json" --chief HIMMEL-nextleg-2026-10-13Z-roadmap-chief --dispatch-json 2>&1)"; rc=$?
}
panel() {
    local name="$1"
    shift
    out="$(cd "$repo" && bash "$fx/scripts/cr/panel-first-pass.sh" --branch "$name" --head "$(h)" "$@" 2>&1)"; rc=$?
}
sum=0123456789abcdef
real_use() {
    local log="$1"
    printf '## real use\nmachine: a rented or separate test machine\ncommand: bash scripts/x.sh\nlog: %s\neffect: it printed the new line.\n' "$log"
}
packet() {
    { printf '## test runs\n- %s green %s\n' "$1" "$sum"; real_use "$2"; } > "$repo/review-packet.md"
}

branch feat/a main scripts/test-thing.sh
start feat/a
assert_eq "$rc" 8 "round: no packet is refused"
assert_has "$out" "real use" "round: the refusal names the missing section"
judge feat/a 1
assert_eq "$rc" 1 "judge: no packet is refused"
assert_has "$out" "real use" "judge: the refusal names the missing section"

printf 'run of %s\n' "$(h)" > "$tmp/use.log"
packet other.sh "$tmp/use.log"
start feat/a
assert_eq "$rc" 8 "round: a changed test without a run line is refused"
assert_has "$out" "scripts/test-thing.sh" "round: the refusal names the test"
judge feat/a 2
assert_eq "$rc" 1 "judge: a changed test without a run line is refused"
assert_has "$out" "scripts/test-thing.sh" "judge: the refusal names the test"

packet test-thing.sh "$tmp/no.log"
start feat/a
assert_eq "$rc" 8 "round: a missing log is refused"
printf 'run of %s\n' 1111111111111111111111111111111111111111 > "$tmp/old.log"
packet test-thing.sh "$tmp/old.log"
start feat/a
assert_eq "$rc" 8 "round: a log of another head is refused"
assert_has "$out" "does not name" "round: the refusal says the log does not name the head"

packet test-thing.sh "$tmp/use.log"
judge feat/a 3
assert_eq "$rc" 0 "judge: a full packet goes through ($out)"
start feat/a
assert_eq "$rc" 0 "round: a full packet goes through ($out)"
assert_eq "$out" 1 "round: it is round 1, the refusals counted nothing"

branch feat/b main scripts/test-other.sh
printf '## test runs\nnone, because the machine is down\n## real use\nmachine: m\ncommand: c\nrun: run-42\neffect: e\n' > "$repo/review-packet.md"
start feat/b
assert_eq "$rc" 8 "round: a run id without the head is refused"
printf 'test runs: none, because the machine is down\n\nreal use:\nmachine: m\ncommand: c\nrun: run-42\nhead: %s\neffect: e\n' "$(h)" > "$repo/review-packet.md"
start feat/b
assert_eq "$rc" 0 "round: a run id with the head goes through ($out)"

branch feat/c main docs/page.md
printf 'real use: none, because\n' > "$repo/review-packet.md"
start feat/c
assert_eq "$rc" 8 "round: none without a reason is refused"
printf 'real use: none, because the change is text only\n' > "$repo/review-packet.md"
judge feat/c 4
assert_eq "$rc" 0 "judge: no test and none with its reason goes through ($out)"
start feat/c
assert_eq "$rc" 0 "round: no test and none with its reason goes through ($out)"

branch feat/d main docs/other.md
rm -f "$repo/review-packet.md"
printf 'real use: none, because the change is text only\n' > "$tmp/elsewhere.md"
judge feat/d 5 "$tmp/elsewhere.md"
assert_eq "$rc" 0 "judge: the spec may name the packet ($out)"

branch feat/e main scripts/test-e.sh
rm -f "$repo/review-packet.md"
out="$(cd "$repo" && bash "$RR" start --branch feat/e 2>&1)"; rc=$?
assert_eq "$rc" 8 "round: a start without --head is held to the checked-out head"
panel feat/e
assert_eq "$rc" 8 "panel: a first pass with no packet stops before any critic"
assert_has "$out" "review-round.sh refused the round on feat/e: the three-round cap or the real-use check" "panel: and names the real-use check"
panel feat/e --full
assert_has "$out" "means write the note it names" "panel: a --full refusal also points at the packet"
judge feat/e branch
assert_eq "$(printf '%s\n' "$out" | tail -n 1 | grep -c 'there is no "real use" section')" 1 "judge: the last line says what is missing"
assert_eq "$rc" 1 "judge: a branch spec with no packet is refused"
assert_has "$out" "real use" "judge: the branch spec refusal names the missing section"
printf 'test runs: none, because the machine is down\nreal use: none, because the change is text only\n' > "$repo/review-packet.md"
judge feat/e branch
assert_eq "$rc" 0 "judge: a branch spec with a full packet goes through ($out)"
judge feat/e no-head
assert_eq "$rc" 0 "judge: a spec with no head is not checked ($out)"
judge feat/e 7 " "
assert_eq "$rc" 1 "judge: a blank packet key is refused"
assert_has "$out" "packet must be non-blank" "judge: and names the key"

judge feat/e 9 "" 9999999999999999999999999999999999999999
assert_eq "$rc" 1 "judge: a head git cannot resolve is refused"
assert_has "$out" "git fetch" "judge: and says to fetch"

branch feat/names main core/x_test.go
for f in scripts/test-y.mjs scripts/test_z.sh a/test-same.sh b/test-same.sh; do
    mkdir -p "$repo/$(dirname "$f")"; printf 'x\n' > "$repo/$f"; git -C "$repo" add "$f"
done
git -C "$repo" commit -q -m more-tests
real_use_none='real use: none, because the change is a test only'
printf '%s\n' "$real_use_none" > "$repo/review-packet.md"
start feat/names
for f in x_test.go test-y.mjs test_z.sh; do
    assert_has "$out" "$f" "round: a changed $f needs a run line"
done
names_packet() {
    { printf '## test runs\n'; for f in x_test.go test-y.mjs test_z.sh "$@"; do printf -- '- %s green %s\n' "$f" "$sum"; done
      printf '%s\n' "$real_use_none"; } > "$repo/review-packet.md"
}
names_packet test-same.sh
start feat/names
assert_eq "$rc" 8 "round: one line does not answer for two tests of one name"
names_packet a/test-same.sh b/test-same.sh
start feat/names
assert_eq "$rc" 0 "round: each path of the same name goes through ($out)"

branch feat/url main docs/url.md
printf '## real use\nmachine: a rented machine\ncommand: bash scripts/x.sh\nrun: https://github.com/o/r/actions/runs/1\nhead: %s\neffect: it ran.\n' "$(h)" > "$repo/review-packet.md"
start feat/url
assert_eq "$rc" 0 "round: a run address with the head goes through ($out)"

branch feat/f main docs/f.md
git -C "$repo" checkout -q main
git -C "$repo" worktree add -q "$tmp/wt-f" feat/f
rm -f "$repo/review-packet.md"
printf 'real use: none, because the change is text only\n' > "$tmp/wt-f/review-packet.md"
judge feat/f 8
assert_eq "$rc" 0 "judge: the packet is found in the branch's own worktree ($out)"

packets="$HOME/himmel_tmp/review-packets"
mkdir -p "$packets/feat"
branch feat/g main docs/g.md
git -C "$repo" checkout -q main
git -C "$repo" worktree add -q "$tmp/wt-g" feat/g
g_head="$(git -C "$repo" rev-parse feat/g)"
ask_g() { out="$(cd "$repo" && python3 -I "$fx/scripts/cr/real-use.py" --head "$g_head" "$@" 2>&1)"; rc=$?; }
ask_g --branch feat/g
assert_has "$out" "Write $packets/feat/g.md:" "outside: a refusal names the place outside the worktree"
printf 'real use: none, because the change is text only\n' > "$packets/feat/g.md"
ask_g --branch feat/g
assert_eq "$rc" 0 "outside: the note outside the worktree counts ($out)"
ask_g
assert_eq "$rc" 0 "outside: and is found from the head alone ($out)"
printf 'real use: none, because\n' > "$tmp/wt-g/review-packet.md"
ask_g --branch feat/g
assert_eq "$rc" 0 "outside: it goes before an old one in the worktree ($out)"
rm -f "$tmp/wt-g/review-packet.md"
branch feat-g main docs/g2.md
ask_g2="$(cd "$repo" && python3 -I "$fx/scripts/cr/real-use.py" --head "$(h)" --branch feat-g 2>&1)"; rc=$?
assert_eq "$rc" 1 "outside: the note of another branch does not count ($ask_g2)"

branch feat/old before scripts/test-old.sh
start feat/old
assert_eq "$rc" 0 "round: a branch cut before the rule goes on ($out)"
git -C "$repo" merge -q --no-edit main
judge feat/old 6
assert_eq "$rc" 0 "judge: a branch cut before the rule goes on after merging main ($out)"
branch feat/old-merged before scripts/test-old-merged.sh
git -C "$repo" merge -q --no-edit main
start feat/old-merged
assert_eq "$rc" 0 "round: an older branch that merged main goes on ($out)"
assert_has "$out" "cut before" "round: and says why"

ledger="$HOME/.himmel/state/real-use.jsonl"
assert_eq "$([ -s "$ledger" ] && echo rows)" rows "ledger: judged packets left rows"

git -C "$repo" checkout -q main
printf 'FIXED_WAIVERS\n' > "$repo/scripts/cr/real-use.py"
git -C "$repo" commit -q -am substance
git -C "$repo" update-ref refs/remotes/origin/main HEAD
branch feat/s main docs/s.md
ask() {
    out="$(cd "$repo" && python3 -I "$fx/scripts/cr/real-use.py" --head "$(h)" --branch feat/s 2>&1)"; rc=$?
}
printf 'run of %s\nthe tool printed the new line\n' "$(h)" > "$tmp/s.log"
use() {
    printf '## real use\nmachine: m\ncommand: %s\nlog: %s\neffect: it printed it.\nseen: %s\n' "$1" "$tmp/s.log" "$2" > "$repo/review-packet.md"
}
use 'bash scripts/x.sh' 'printed the new line'
start feat/s
assert_eq "$rc" 0 "substance: a round starts on a good packet ($out)"
ask
assert_eq "$rc" 0 "substance: a real command whose effect is in the log goes through ($out)"
for c in 'bash scripts/x.sh --help' 'bash scripts/test-x.sh' 'node --test tests/a.test.mjs' 'python3 -m pytest tests' 'x-tool -h' 'x-tool -h --head abc' 'CI=1 npm test' 'env A=b pytest'; do
    use "$c" 'printed the new line'
    ask
    assert_eq "$rc" 1 "substance: '$c' is refused"
    assert_has "$out" "start the feature itself" "substance: '$c' names the change to make"
done
use 'bash scripts/x.sh' 'printed something else'
ask
assert_eq "$rc" 1 "substance: an effect the log does not show is refused"
assert_has "$out" "does not show" "substance: and says so"
use 'bash scripts/x.sh' "HEAD: $(h)"
printf 'HEAD: %s\n' "$(h)" >> "$tmp/s.log"
ask
assert_eq "$rc" 1 "substance: the head line of the log is no effect"
printf '## real use\nmachine: m\ncommand: c\nlog: review-packet.md\neffect: e\nseen: machine: m, the head %s\n' "$(h)" > "$repo/review-packet.md"
ask
assert_has "$out" "its own log" "substance: the packet is not its own log"
use 'bash scripts/x.sh' ''
ask
assert_eq "$rc" 1 "substance: no seen line is refused"
printf '## real use\nmachine: m\ncommand: c\nrun: run-42\nhead: %s\neffect: e\nseen: printed the new line\n' "$(h)" > "$repo/review-packet.md"
ask
assert_eq "$rc" 1 "substance: a run id with no log is refused"
printf 'real use: none, because the change is text only\n' > "$repo/review-packet.md"
ask
assert_eq "$rc" 1 "substance: a waiver in free words is refused"
assert_has "$out" "tests-only, text-only, after-merge" "substance: and lists the fixed words"
printf 'real use: none, because text-only\n' > "$repo/review-packet.md"
before="$(grep -c . "$ledger")"
ask
assert_eq "$rc" 0 "substance: a fixed waiver word goes through ($out)"
judge feat/s 20
assert_eq "$rc" 0 "ledger: the judge call itself goes through ($out)"
assert_eq "$(($(grep -c . "$ledger") - before))" 1 "ledger: one row for one packet at one head"
assert_has "$(tail -n 1 "$ledger")" '"waiver": "text-only"' "ledger: the row names the waiver word"

branch feat/code main scripts/x.sh
for w in text-only tests-only; do
    printf 'real use: none, because %s\n' "$w" > "$repo/review-packet.md"
    out="$(cd "$repo" && python3 -I "$fx/scripts/cr/real-use.py" --head "$(h)" --branch feat/code 2>&1)"; rc=$?
    assert_eq "$rc" 1 "substance: $w does not waive a code change"
    assert_has "$out" "does not cover scripts/x.sh" "substance: $w names the file"
done

printf 'real use: none, because after-merge\n' > "$repo/review-packet.md"
out="$(cd "$repo" && python3 -I "$fx/scripts/cr/real-use.py" --head "$(h)" --branch feat/code 2>&1)"; rc=$?
assert_eq "$rc" 1 "substance: after-merge with no ticket key is refused"
assert_has "$out" "needs the ticket key" "substance: and says what is missing"
printf 'real use: none, because after-merge ACME-7\n' > "$repo/review-packet.md"
out="$(cd "$repo" && python3 -I "$fx/scripts/cr/real-use.py" --head "$(h)" --branch feat/code 2>&1)"; rc=$?
assert_eq "$rc" 0 "substance: after-merge with the key goes through ($out)"

branch feat/mixed main docs/m.md
printf 'echo ok\n' > "$repo/scripts/test-m.sh"
git -C "$repo" add scripts/test-m.sh && git -C "$repo" commit -q -m tests
printf '## test runs\nnone, because the row is about the waiver\n## real use\nnone, because text-only, tests-only\n' > "$repo/review-packet.md"
out="$(cd "$repo" && python3 -I "$fx/scripts/cr/real-use.py" --head "$(h)" --branch feat/mixed 2>&1)"; rc=$?
assert_eq "$rc" 0 "substance: text and tests are covered by both words together ($out)"

git -C "$repo" checkout -q feat/s
printf 'run of %s\nsum 4f0c9a1b77e2 lines 1234567890\n' "$(h)" > "$tmp/s.log"
use 'bash scripts/x.sh' 'sum 4f0c9a1b77e2 lines 1234567890'
ask
assert_eq "$rc" 0 "substance: a sum or a number is an effect ($out)"
short="$(h)"; short="HEAD: ${short:0:8}"
printf '%s\n' "$short" >> "$tmp/s.log"
use 'bash scripts/x.sh' "$short"
ask
assert_eq "$rc" 1 "substance: a short head line is no effect"

branch feat/doccode main docs/build.sh
printf 'real use: none, because text-only\n' > "$repo/review-packet.md"
out="$(cd "$repo" && python3 -I "$fx/scripts/cr/real-use.py" --head "$(h)" --branch feat/doccode 2>&1)"; rc=$?
assert_eq "$rc" 1 "substance: a script under docs is no text"
assert_eq "$(python3 -c 'import os,sys; print(oct(os.stat(sys.argv[1]).st_mode & 0o777))' "$ledger")" 0o600 "ledger: only its owner reads it"
assert_has "$(tail -n 1 "$ledger")" '"source": "real-use", "kind": "packet"' "ledger: a row carries the envelope"
head -c 1000000 /dev/zero > "$ledger"
ask
assert_eq "$(wc -c < "$ledger.1" | tr -d ' ')" 1000000 "ledger: a full file is moved aside"
assert_eq "$(grep -c . "$ledger")" 1 "ledger: and the new one starts with this row"

git -C "$repo" checkout -q feat/s
printf 'run of %s\ndeployed %s to the demo host\n' "$(h)" "$(h)" > "$tmp/s.log"
use 'bash scripts/x.sh' "deployed $(h) to the demo host"
ask
assert_eq "$rc" 0 "substance: a true line that names the head is an effect ($out)"
printf 'run of %040d\nan older run printed this\nrun of %s\nthe new run\n' 0 "$(h)" > "$tmp/s.log"
use 'bash scripts/x.sh' 'an older run printed this'
ask
assert_eq "$rc" 1 "substance: a line of an older run is no effect of this head"
assert_has "$out" "only before this head" "substance: and says where it stands"

printf 'run of %s\nthis head printed the new line\nrun of %040d\nanother head printed this\n' "$(h)" 0 > "$tmp/s.log"
use 'bash scripts/x.sh' 'another head printed this'
ask
assert_eq "$rc" 1 "substance: a line of a later run of another head is no effect of this head"
assert_has "$out" "later run of another head" "substance: and says where it stands"
use 'bash scripts/x.sh' 'this head printed the new line'
ask
assert_eq "$rc" 0 "substance: a line of this head's own run stays an effect beside a later run ($out)"
printf 'run of %s\nCompared commit %s\nCompared commit %040d\nthe page shows the merge\n' "$(h)" "$(h)" 0 > "$tmp/s.log"
use 'bash scripts/x.sh' 'the page shows the merge'
ask
assert_eq "$rc" 0 "substance: a comparison with another commit opens no run ($out)"
printf 'run of %s\nrun of %040d\nCompared commit %s\nanother head printed this\n' "$(h)" 0 "$(h)" > "$tmp/s.log"
use 'bash scripts/x.sh' 'another head printed this'
ask
assert_eq "$rc" 1 "substance: a later run that only mentions this head stays the later run"
printf '%s\nthis head printed the new line\n%040d\nanother head printed this\n' "$(h)" 0 > "$tmp/s.log"
use 'bash scripts/x.sh' 'another head printed this'
ask
assert_eq "$rc" 1 "substance: the same with heads that stand alone on their line"
printf 'run of %s\nmerged %040d\nthe page shows the merge\n' "$(h)" 0 > "$tmp/s.log"
use 'bash scripts/x.sh' 'the page shows the merge'
ask
assert_eq "$rc" 0 "substance: another hash that opens no run ends nothing ($out)"

for l in 'commit %s\ncommit %040d\n' 'commit %.12s\ncommit %012d (main)\n' '%s\n%040d\n'; do
    # shellcheck disable=SC2059
    printf "run by hand\n${l}the page shows the merge\n" "$(h)" 0 > "$tmp/s.log"
    use 'bash scripts/x.sh' 'the page shows the merge'
    ask
    assert_eq "$rc" 0 "substance: a list of commits opens no run ($out)"
done

for l in "Checked out $(h) (feat/s)" "checkout $(h) branch feat/s" "run of $(h) from branch feat/s"; do
    printf '%s\n' "$l" > "$tmp/s.log"
    use 'bash scripts/x.sh' "$l"
    ask
    assert_eq "$rc" 1 "substance: '$l' names only the head and its branch"
done
printf 'HEAD: %s on branch feat/s\nHEAD: %s on branch feat/s: 3 pages rebuilt\n' "$(h)" "$(h)" > "$tmp/s.log"
use 'bash scripts/x.sh' "HEAD: $(h) on branch feat/s"
ask
assert_eq "$rc" 1 "substance: a line that only names the head and its branch is no effect"
use 'bash scripts/x.sh' "HEAD: $(h) on branch feat/s: 3 pages rebuilt"
ask
assert_eq "$rc" 0 "substance: the same line with an effect behind it is one ($out)"

printf 'run of %s\nthe tool printed the new line\n' "$(h)" > "$tmp/s.log"
for c in 'cd /srv/x && bash scripts/test-x.sh' 'cd /srv/x; CI=1 npm test' "bash -c 'cd /srv/x && pytest'" '(cd /srv/x && export A=b && node --test)' \
    'cd /srv/x && timeout -k 5 600 bash scripts/test-x.sh' 'cd /srv/x && time bash scripts/test-x.sh' 'cd /srv/x && bash scripts/test-x.sh; echo rc=$?' \
    "bash -c 'cd /srv/x && pytest' 2>&1 | tail -5" "bash -c 'cd /srv/x && pytest' | /usr/bin/tee tests.log" "bash -c 'cd /srv/x && pytest' >tests.log 2>&1; echo rc=\$?" "env A=b bash -c 'cd /srv/x && pytest'" \
    "bash -e -c 'pytest'" "bash -o pipefail -c 'pytest' >\"test output.log\"" "bash -c 'pytest' |& tee tests.log" "bash -c 'pytest' | tee>tests.log" \
    "cd /srv/x && bash -c 'pytest'" 'cd /srv/x && pytest; echo "rc=$?" | tee tests.log' 'source .venv/bin/activate && pytest'; do
    use "$c" 'printed the new line'
    ask
    assert_eq "$rc" 1 "substance: '$c' is a suite run"
    assert_has "$out" "runs a test suite" "substance: '$c' is refused as one"
done
for c in 'cd /srv/x && bash scripts/x.sh' "bash -c 'cd /srv/x && x-tool run'" 'bash scripts/x.sh && bash scripts/test-x.sh' 'cd /srv/x && timeout 600 bash scripts/x.sh; echo rc=$?' \
    "bash -c 'cd /srv/x && pytest' >tests.log && bash scripts/x.sh" "bash -c 'cd /srv/x && pytest' | tail -5; bash scripts/x.sh" "bash -c 'cd /srv/x && pytest' | bash scripts/x.sh" "bash -c 'cd /srv/x && pytest' | ./scripts/x.sh|/usr/bin/tee tests.log" \
    "echo '{}' | bash scripts/hooks/x.sh && bash scripts/test-x.sh" "printf '{}' | bash scripts/x.sh; bash scripts/test-x.sh" \
    "bash -c 'pytest' | bash -c 'scripts/x.sh'" "bash -c 'cd /srv/x && pytest | bash scripts/x.sh'" "bash -c 'pytest'; echo \"\$(scripts/x.sh)\"" \
    "bash -c 'pytest' && source scripts/x.sh dev.env" "bash -c 'pytest' && . ./scripts/x.sh" "bash -c 'pytest' | tee >(./scripts/x.sh)"; do
    use "$c" 'printed the new line'
    ask
    assert_eq "$rc" 0 "substance: '$c' starts the feature ($out)"
done

branch feat/umlaut main 'docs/über.md'
printf 'real use: none, because text-only\n' > "$repo/review-packet.md"
out="$(cd "$repo" && python3 -I "$fx/scripts/cr/real-use.py" --head "$(h)" --branch feat/umlaut 2>&1)"; rc=$?
assert_eq "$rc" 0 "substance: a page with an umlaut in its name is text ($out)"

[ "$fails" = 0 ] || { printf '%s failed\n' "$fails" >&2; exit 1; }
printf 'all passed\n'
