#!/usr/bin/env bash
# vault-autosync.sh must alert the operator once per stall episode when a pre-commit hook keeps refusing pending changes, naming the hook and file.
# Hermetic: scratch repo with a failing local hook, local bare remote, stub alert sink (LUNA_VAULT_ALERT_CMD). SKIPs loud without git or pre-commit.
# Usage: bash scripts/test-vault-autosync-stall.sh
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$HERE/vault-autosync.sh"

FAILED=0
pass() { echo "PASS $1"; }
fail() {
  echo "FAIL $1 — $2"
  FAILED=$((FAILED + 1))
}
assert_eq() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1" "expected '$2', got '$3'"; fi; }
assert_has() { case "$3" in *"$2"*) pass "$1" ;; *) fail "$1" "expected to contain '$2', got '$3'" ;; esac; }

command -v git >/dev/null 2>&1 || {
  echo "SKIP all — git not on PATH"
  exit 0
}
command -v pre-commit >/dev/null 2>&1 || {
  echo "SKIP all — pre-commit not on PATH (the stall is a pre-commit refusal)"
  exit 0
}

export GIT_AUTHOR_NAME=luna-test GIT_AUTHOR_EMAIL=luna-test@example.com
export GIT_COMMITTER_NAME=luna-test GIT_COMMITTER_EMAIL=luna-test@example.com

TMP=$(mktemp -d "${TMPDIR:-/tmp}/vault-autosync-stall.XXXXXX")
trap 'rm -rf "$TMP"' EXIT
export GIT_CONFIG_GLOBAL="$TMP/gitconfig-isolated"
: >"$GIT_CONFIG_GLOBAL"

V="$TMP/vault"
BARE="$TMP/bare.git"
SINK="$TMP/sink.sh"
ALERTS="$TMP/alerts.log"

git init -q -b main "$V"
git init -q --bare -b main "$BARE"
git -C "$V" remote add origin "$BARE"

cat >"$V/refuse-bad.sh" <<'EOF'
#!/usr/bin/env bash
rc=0
for f in "$@"; do
  case "$f" in
    */bad-*.sh | bad-*.sh) printf '\nIn %s line 1:\nnot a script\n^-- SC2148 (error): Tips depend on target shell.\n' "$f"; rc=1 ;;
  esac
done
exit "$rc"
EOF
cat >"$V/refuse-secret.sh" <<'EOF'
#!/usr/bin/env bash
rc=0
for f in "$@"; do
  case "$f" in
    Preferences | */Preferences | "Local State" | */"Local State" | leak-*.md | */leak-*.md | *-journal)
      printf 'Finding:     token\nRuleID:      generic-api-key\nFile:        %s\n\n' "$f"
      rc=1
      ;;
  esac
done
exit "$rc"
EOF
cat >"$V/refuse-silent.sh" <<'EOF'
#!/usr/bin/env bash
rc=0
for f in "$@"; do
  case "$f" in
    silent-*.md | */silent-*.md) rc=1 ;;
  esac
done
exit "$rc"
EOF
cat >"$V/.pre-commit-config.yaml" <<'EOF'
repos:
  - repo: local
    hooks:
      - id: fake-shellcheck
        name: fake-shellcheck
        entry: bash refuse-bad.sh
        language: system
        files: '\.sh$'
      - id: fake-gitleaks
        name: fake-gitleaks
        entry: bash refuse-secret.sh
        language: system
      - id: fake-silent
        name: fake-silent
        entry: bash refuse-silent.sh
        language: system
        files: 'silent-.*\.md$'
EOF
export LUNA_VAULT_QUARANTINE_DIR="$TMP/quarantine"
: >"$V/.gitignore"
printf '%s\n' 'seed' >"$V/seed.md"
git -C "$V" add -A
git -C "$V" commit -q -m "seed" --no-verify
git -C "$V" push -q origin main
(cd "$V" && pre-commit install >/dev/null 2>&1)

cat >"$SINK" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$1" >>"$ALERTS"
EOF
chmod +x "$SINK"

STATE="$V/.git/vault-autosync-stall"
run_sync() {
  (cd "$V" && LUNA_VAULT_AUTOSYNC=1 LUNA_VAULT_ALERT_CMD="${SINK_OVERRIDE:-$SINK}" \
    LUNA_VAULT_STALL_THRESHOLD_MIN="${THRESHOLD:-30}" bash "$SCRIPT") >/dev/null 2>&1
}
alert_count() { if [ -f "$ALERTS" ]; then wc -l <"$ALERTS" | tr -d ' '; else echo 0; fi; }
backdate() { printf '%s\n' "$(($(date +%s) - 3600))" >"$STATE"; }

printf 'note\n' >"$V/note.md"
run_sync
assert_eq "S1 healthy commit: no alert" "0" "$(alert_count)"
assert_eq "S1b healthy commit: no stall state" "no" "$([ -e "$STATE" ] && echo yes || echo no)"

mkdir -p "$V/handovers/x/logs"
printf 'echo scratch\n' >"$V/handovers/x/logs/bad-scratch.sh"
run_sync
assert_eq "S2 refused commit under threshold: no alert yet" "0" "$(alert_count)"
assert_eq "S2b stall episode recorded" "yes" "$([ -e "$STATE" ] && echo yes || echo no)"

backdate
run_sync
assert_eq "S3 stall past threshold: exactly one alert" "1" "$(alert_count)"
msg="$(cat "$ALERTS" 2>/dev/null)"
assert_has "S3b alert names the failing hook" "fake-shellcheck" "$msg"
assert_has "S3c alert names the offending file" "handovers/x/logs/bad-scratch.sh" "$msg"
assert_has "S3d alert names the shellcheck code as the reason" "reason: SC2148)" "$msg"

run_sync
run_sync
assert_eq "S4 same episode, more retries: still one alert" "1" "$(alert_count)"

rm -f "$V/handovers/x/logs/bad-scratch.sh"
run_sync
assert_eq "S5 recovery: stall state cleared" "no" "$([ -e "$STATE" ] && echo yes || echo no)"
printf 'echo scratch2\n' >"$V/handovers/x/logs/bad-second.sh"
run_sync
backdate
run_sync
assert_eq "S5b second episode: a second alert" "2" "$(alert_count)"
assert_has "S5c second alert names the second file" "bad-second.sh" "$(tail -n 1 "$ALERTS")"

rm -f "$V/handovers/x/logs/bad-second.sh"
run_sync
printf 'echo scratch3\n' >"$V/handovers/x/logs/bad-third.sh"
run_sync
backdate
printf '#!/usr/bin/env bash\nexit 1\n' >"$TMP/failing-sink.sh"
chmod +x "$TMP/failing-sink.sh"
SINK_OVERRIDE="$TMP/failing-sink.sh" run_sync
assert_eq "S6 failing sink: no alert recorded" "2" "$(alert_count)"
run_sync
assert_eq "S6b next run with a working sink delivers it" "3" "$(alert_count)"

rm -f "$V/handovers/x/logs/bad-third.sh"
run_sync
printf 'echo scratch-refused\n' >"$V/handovers/x/logs/bad-refused.sh"
run_sync
backdate
printf '#!/usr/bin/env bash\nexit 77\n' >"$TMP/refused-sink.sh"
# shellcheck disable=SC2016  # $1 expands when the sink runs
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$1" >>"%s"\n' "$TMP/refused-retry.log" >"$TMP/retry-sink.sh"
chmod +x "$TMP/refused-sink.sh" "$TMP/retry-sink.sh"
s6c_out="$(cd "$V" && LUNA_VAULT_AUTOSYNC=1 LUNA_VAULT_ALERT_CMD="$TMP/refused-sink.sh" LUNA_VAULT_STALL_THRESHOLD_MIN=30 bash "$SCRIPT" 2>&1)"
assert_has "S6c a refused sink is logged as refused" "alert sink refused" "$s6c_out"
case "$s6c_out" in *"alert sink failed"*) fail "S6d a refused sink is not called failed" "$s6c_out" ;; *) pass "S6d a refused sink is not called failed" ;; esac
case "$(cat "$STATE")" in *alerted*) fail "S6e a refused sink leaves the episode un-alerted" "$(cat "$STATE")" ;; *) pass "S6e a refused sink leaves the episode un-alerted" ;; esac
SINK_OVERRIDE="$TMP/retry-sink.sh" run_sync
assert_eq "S6f control: the next run with a working sink delivers" "yes" "$([ -s "$TMP/refused-retry.log" ] && echo yes || echo no)"
rm -f "$V/handovers/x/logs/bad-refused.sh"
run_sync

rm -f "$V/handovers/x/logs/bad-third.sh"
run_sync
printf 'echo scratch4\n' >"$V/handovers/x/logs/bad-fourth.sh"
backdate
s7_out="$(cd "$V" && env -u LUNA_VAULT_ALERT_CMD LUNA_VAULT_AUTOSYNC=1 LUNA_VAULT_STALL_THRESHOLD_MIN=30 bash "$SCRIPT" 2>&1)"
assert_has "S7 no sink configured: stall is logged, sync does not crash" "no operator alert sent" "$s7_out"
assert_eq "S7b no sink configured: no alert delivered" "3" "$(alert_count)"

THRESHOLD=08 run_sync
assert_eq "S8 threshold 08: alert delivered, no arithmetic abort" "4" "$(alert_count)"
assert_has "S8b alert names the file" "bad-fourth.sh" "$(tail -n 1 "$ALERTS")"

rm -f "$V/handovers/x/logs/bad-fourth.sh"
run_sync
P="$V/specs/shots/chrome"
mkdir -p "$P/Default/Cache" "$P/Default/Network"
printf '{"token":"synthetic"}\n' >"$P/Default/Preferences"
printf '{"os_crypt":"synthetic"}\n' >"$P/Local State"
printf 'blob\n' >"$P/Default/Cache/data_0"
printf 'j\n' >"$P/Default/History-journal"
printf 'ordinary note\n' >"$V/note-after-profile.md"
run_sync
tracked="$(git -C "$V" ls-files)"
case "$tracked" in *Preferences* | *"Local State"* | *Cache/data_0* | *History-journal*) fail "S9 profile files are not committed" "tracked: $tracked" ;; *) pass "S9 profile files are not committed" ;; esac
assert_has "S9b the rest of the tree commits" "note-after-profile.md" "$tracked"
assert_eq "S9c working tree is clean after the heal" "" "$(git -C "$V" status --porcelain)"
qpath="$(find "$TMP/quarantine" -path '*specs/shots/chrome/Default/Preferences' 2>/dev/null | head -n1)"
assert_eq "S9d Preferences moved to the quarantine folder" "yes" "$([ -n "$qpath" ] && echo yes || echo no)"
assert_eq "S9e the profile is gone from the vault" "no" "$([ -e "$P/Default/Preferences" ] && echo yes || echo no)"
assert_eq "S9f nothing left in the stall state" "no" "$([ -e "$STATE" ] && echo yes || echo no)"
assert_eq "S9g pushed to the remote" "$(git -C "$V" rev-parse HEAD)" "$(git -C "$BARE" rev-parse main)"

mkdir -p "$V/handovers/n"
printf 'secret\n' >"$V/handovers/n/leak-note.md"
run_sync
assert_eq "S10 secret note stays in the vault" "yes" "$([ -e "$V/handovers/n/leak-note.md" ] && echo yes || echo no)"
assert_eq "S10b nothing quarantined for it" "" "$(find "$TMP/quarantine" -name 'leak-note.md')"
assert_eq "S10c stall reason names hook and path" "fake-gitleaks:handovers/n/leak-note.md" "$(cat "$V/.git/vault-autosync-reason" 2>/dev/null)"
backdate
run_sync
assert_has "S10d the alert names the gitleaks rule id as the reason" "reason: generic-api-key)" "$(tail -n 1 "$ALERTS")"

mkdir -p "$V/specs/shots2/Default"
printf 'p\n' >"$V/specs/shots2/Default/Preferences"
run_sync
assert_eq "S11 mixed refusal: tool state not quarantined" "yes" "$([ -e "$V/specs/shots2/Default/Preferences" ] && echo yes || echo no)"

rm -f "$V/handovers/n/leak-note.md"
rm -rf "$V/specs/shots2"
run_sync
assert_eq "S12 recovery: reason cleared" "no" "$([ -e "$V/.git/vault-autosync-reason" ] && echo yes || echo no)"

mkdir -p "$V/x/Default"
printf 'v1\n' >"$V/x/Default/Preferences"
git -C "$V" add -A
git -C "$V" commit -q -m "track a preferences file" --no-verify
printf 'v2\n' >"$V/x/Default/Preferences"
head_before="$(git -C "$V" rev-parse HEAD)"
run_sync
assert_eq "S12a the hooks refused it: no commit landed" "$head_before" "$(git -C "$V" rev-parse HEAD)"
assert_eq "S12a2 the stall names the refused file" "fake-gitleaks:x/Default/Preferences" "$(cat "$V/.git/vault-autosync-reason" 2>/dev/null)"
assert_eq "S12b tracked tool-state file stays in the vault" "yes" "$([ -e "$V/x/Default/Preferences" ] && echo yes || echo no)"
assert_eq "S12c it stays tracked" "x/Default/Preferences" "$(git -C "$V" ls-files -- x/Default/Preferences)"
assert_eq "S12d it is not quarantined" "" "$(find "$TMP/quarantine" -path '*x/Default/Preferences')"
git -C "$V" checkout -q -- x/Default/Preferences
run_sync

mkdir -p "$V/notes"
printf 'diary\n' >"$V/notes/dev-journal"
head_before="$(git -C "$V" rev-parse HEAD)"
run_sync
assert_eq "S12e0 the hooks refused it: no commit landed" "$head_before" "$(git -C "$V" rev-parse HEAD)"
assert_eq "S12e1 the stall names the refused file" "fake-gitleaks:notes/dev-journal" "$(cat "$V/.git/vault-autosync-reason" 2>/dev/null)"
assert_eq "S12e journal-named file outside a profile stays in the vault" "yes" "$([ -e "$V/notes/dev-journal" ] && echo yes || echo no)"
assert_eq "S12f it is not quarantined" "" "$(find "$TMP/quarantine" -name 'dev-journal')"
rm -f "$V/notes/dev-journal"
run_sync

git -C "$V" reset -q --hard HEAD
run_sync
assert_eq "S12g0 control: the earlier refusals are gone and the episode cleared" "no" "$([ -e "$STATE" ] && echo yes || echo no)"
mkdir -p "$V/notes"
printf 'quiet\n' >"$V/notes/silent-x.md"
run_sync
backdate
run_sync
assert_has "S12g the alert names pre-commit's exit code as the reason" "reason: exit code 1)" "$(tail -n 1 "$ALERTS")"
rm -f "$V/notes/silent-x.md"
run_sync

PSTATE="$V/.git/vault-autosync-push-stall"
OTHER="$TMP/other"
git clone -q "$BARE" "$OTHER"
remote_moves() {
  git -C "$OTHER" pull -q --no-rebase origin main
  printf '%s\n' "$1" >"$OTHER/$1.md"
  git -C "$OTHER" add -A
  git -C "$OTHER" commit -q -m "$1" --no-verify
  git -C "$OTHER" push -q origin main
}
git -C "$V" config merge.ff only
base="$(alert_count)"
remote_moves other-one
printf 'mine\n' >"$V/mine-one.md"
run_sync
assert_eq "S14 first refused push: no alert yet" "$base" "$(alert_count)"
run_sync
assert_eq "S14b second refused push in a row: one alert" "$((base + 1))" "$(alert_count)"
pmsg="$(tail -n 1 "$ALERTS")"
assert_has "S14c alert says the push failed" "push to origin/main failed" "$pmsg"
assert_has "S14d alert says what to do, with a pull that works on diverged branches" "check out main, pull the remote main (git pull --no-rebase --ff origin main), then push" "$pmsg"
assert_has "S14e alert dates the episode, so a later one is not the same finding" "since 20" "$pmsg"
run_sync
assert_eq "S14f third refused push: no second alert" "$((base + 1))" "$(alert_count)"

git -C "$V" pull -q --no-rebase --ff --no-edit origin main
run_sync
assert_eq "S15 the pending commits reach the remote" "$(git -C "$V" rev-parse HEAD)" "$(git -C "$BARE" rev-parse main)"
assert_eq "S15b push-stall state cleared" "no" "$([ -e "$PSTATE" ] && echo yes || echo no)"

remote_moves other-two
printf 'mine\n' >"$V/mine-two.md"
run_sync
printf 'more\n' >"$V/mine-three.md"
SINK_OVERRIDE="$TMP/failing-sink.sh" run_sync
assert_eq "S16 failing sink: nothing delivered" "$((base + 1))" "$(alert_count)"
run_sync
assert_eq "S16b the next run delivers the new episode's alert" "$((base + 2))" "$(alert_count)"
git -C "$V" pull -q --no-rebase --ff --no-edit origin main
run_sync
assert_eq "S16c recovery clears the state again" "no" "$([ -e "$PSTATE" ] && echo yes || echo no)"

on_remote() { if git -C "$BARE" show-ref -q --verify "refs/heads/$1"; then echo yes; else echo no; fi; }
remote_moves other-three
printf 'mine\n' >"$V/mine-four.md"
run_sync
git -C "$V" checkout -q -b side
before="$(alert_count)"
run_sync
assert_eq "S17a the stalled branch is still retried from another branch" "$((before + 1))" "$(alert_count)"
assert_eq "S17 a retry on another branch does not publish that branch" "no" "$(on_remote side)"
assert_eq "S17b the stall stays recorded" "yes" "$([ -e "$PSTATE" ] && echo yes || echo no)"
printf 'side\n' >"$V/side-note.md"
run_sync
assert_eq "S17c a commit on the other branch pushes as before" "yes" "$(on_remote side)"
assert_eq "S17d and leaves the stalled branch's episode open" "yes" "$([ -e "$PSTATE" ] && echo yes || echo no)"
git -C "$V" checkout -q main
git -C "$V" pull -q --no-rebase --ff --no-edit origin main
run_sync
assert_eq "S17e the stalled branch then pushes and clears" "no" "$([ -e "$PSTATE" ] && echo yes || echo no)"

remote_moves other-four
git -C "$V" checkout -q -b gone
git -C "$V" push -q origin gone
git -C "$OTHER" fetch -q origin
git -C "$OTHER" push -q origin "$(git -C "$OTHER" commit-tree -p origin/gone -m diverge 'origin/gone^{tree}'):refs/heads/gone"
printf 'g\n' >"$V/gone-note.md"
run_sync
assert_eq "S17f control: the push on that branch is recorded as stalled" "yes" "$([ -e "$PSTATE" ] && echo yes || echo no)"
git -C "$V" checkout -q main
main_alerts() { grep -c 'push to origin/main failed' "$ALERTS"; }
before_main="$(main_alerts)"
remote_moves other-five
printf 'mine\n' >"$V/mine-five.md"
run_sync
run_sync
assert_eq "S18 another branch's open stall does not hide a stall on main" "$((before_main + 1))" "$(main_alerts)"
git -C "$V" pull -q --no-rebase --ff --no-edit origin main
run_sync
assert_eq "S18b main recovers and the other branch's stall stays" "gone" "$(cut -d' ' -f1 "$PSTATE" 2>/dev/null)"
git -C "$V" branch -q -D gone
run_sync
assert_eq "S17g a deleted branch's episode is dropped" "no" "$([ -e "$PSTATE" ] && echo yes || echo no)"

git -C "$V" branch -q 01
git -C "$OTHER" push -q origin "$(git -C "$OTHER" commit-tree -m unrelated 'HEAD^{tree}'):refs/heads/01"
printf '1 2026-01-01T00:00:00Z 1\n01 2026-01-02T00:00:00Z 1 alerted\n' >"$PSTATE"
run_sync
assert_eq "S19 dropping branch 1 keeps the record of branch 01" "01 2026-01-02T00:00:00Z 2 alerted" "$(cat "$PSTATE" 2>/dev/null)"

printf 'other 2026-01-03T00:00:00Z 1\n' >"$PSTATE"
chmod 000 "$PSTATE"
if [ -r "$PSTATE" ]; then
  echo "SKIP S20 — this user reads a mode-000 file"
else
  remote_moves other-six
  printf 'mine\n' >"$V/mine-six.md"
  run_sync
  chmod 644 "$PSTATE"
  assert_eq "S20 an unreadable record file is left as it was" "other 2026-01-03T00:00:00Z 1" "$(cat "$PSTATE" 2>/dev/null)"
  git -C "$V" pull -q --no-rebase --ff --no-edit origin main
fi
rm -f "$PSTATE"
git -C "$V" branch -q -D 01
run_sync

git -C "$V" config pull.ff only
remote_moves other-seven
printf 'mine\n' >"$V/mine-seven.md"
run_sync
assert_eq "S21 the alert's pull command works where pull.ff is only" "0" "$(git -C "$V" pull -q --no-rebase --ff --no-edit origin main >/dev/null 2>&1; echo $?)"
git -C "$V" config --unset pull.ff
run_sync

FX_OUT="$TMP/fx-out.log"
mkfix() {
  FV="$TMP/$1/vault"
  FB="$TMP/$1/bare.git"
  FO="$TMP/$1/other"
  mkdir -p "$TMP/$1"
  git init -q -b main "$FV"
  git init -q --bare -b main "$FB"
  git -C "$FV" remote add origin "$FB"
  mkdir -p "$FV/scripts/hooks" "$FV/docs"
  cp "$HERE/hooks/check-pr-lane-staged.sh" "$FV/scripts/hooks/"
  printf 'repos:\n  - repo: local\n    hooks:\n      - id: pr-lane-isolation\n' >"$FV/.pre-commit-config.yaml"
  printf 'v1\n' >"$FV/docs/guide.md"
  printf 'base\n' >"$FV/notes.md"
  git -C "$FV" add -A
  git -C "$FV" commit -q -m seed --no-verify
  git -C "$FV" push -q origin main
  git clone -q "$FB" "$FO"
}
fx_remote() {
  mkdir -p "$(dirname "$FO/$1")"
  printf '%s\n' "$2" >"$FO/$1"
  git -C "$FO" add -A
  git -C "$FO" commit -q -m "remote $1" --no-verify
  git -C "$FO" push -q origin main
}
fx_sync() { (cd "$FV" && LUNA_VAULT_AUTOSYNC=1 LUNA_VAULT_ALERT_CMD="$SINK" LUNA_VAULT_STALL_THRESHOLD_MIN=30 bash "$SCRIPT") >"$FX_OUT" 2>&1; }
fx_synced() { [ "$(git -C "$FV" rev-parse HEAD)" = "$(git -C "$FB" rev-parse main)" ] && echo yes || echo no; }
fx_has_remote() { git -C "$FV" merge-base --is-ancestor "$1" HEAD && echo yes || echo no; }
fx_merge_open() { git -C "$FV" rev-parse -q --verify MERGE_HEAD >/dev/null && echo yes || echo no; }

mkfix s22
fx_remote docs/guide.md v2
printf 'v2\n' >"$FV/docs/guide.md"
printf 'mine\n' >"$FV/mine.md"
before="$(alert_count)"
remote_tip="$(git -C "$FB" rev-parse main)"
fx_sync
assert_eq "S22 remote ahead, identical dirty PR-lane copy: the push succeeds" "yes" "$(fx_synced)"
assert_eq "S22b the local branch holds the remote commit" "yes" "$(fx_has_remote "$remote_tip")"
assert_eq "S22c no alert" "$before" "$(alert_count)"
assert_eq "S22d the lane file is the merged blob and the tree is clean" "" "$(git -C "$FV" status --porcelain)"
assert_eq "S22e no merge left open" "no" "$(fx_merge_open)"

mkfix s22n
fx_remote docs/new.md fresh
printf 'fresh\n' >"$FV/docs/new.md"
printf 'mine\n' >"$FV/mine.md"
fx_sync
assert_eq "S22f an untracked PR-lane copy identical to the remote blob: the push succeeds" "yes" "$(fx_synced)"
assert_eq "S22g and the file holds the merged bytes" "fresh" "$(cat "$FV/docs/new.md")"

mkfix s23
fx_remote docs/guide.md v2
printf 'my own edit\n' >"$FV/docs/guide.md"
printf 'mine\n' >"$FV/mine.md"
before="$(alert_count)"
fx_sync
fx_sync
assert_eq "S23 a dirty PR-lane file that differs from the remote blob is never touched" "my own edit" "$(cat "$FV/docs/guide.md")"
assert_eq "S23b the push does not happen" "no" "$(fx_synced)"
assert_eq "S23c the stall alert fires as for a refused push" "$((before + 1))" "$(alert_count)"
assert_has "S23d and says the push failed" "push to origin/main failed" "$(tail -n 1 "$ALERTS")"
assert_eq "S23e no merge left open" "no" "$(fx_merge_open)"

mkfix s24
fx_remote notes.md theirs
fx_remote docs/guide.md v2
printf 'v2\n' >"$FV/docs/guide.md"
printf 'ours\n' >"$FV/notes.md"
before="$(alert_count)"
fx_sync
fx_sync
assert_eq "S24 a conflicting merge is aborted: no merge left open" "no" "$(fx_merge_open)"
assert_eq "S24b my committed bytes are as they were" "ours" "$(cat "$FV/notes.md")"
assert_eq "S24c the identical PR-lane copy is back as it was" "v2" "$(cat "$FV/docs/guide.md")"
assert_eq "S24d only the lane file is dirty" " M docs/guide.md" "$(git -C "$FV" status --porcelain)"
assert_eq "S24e the push does not happen" "no" "$(fx_synced)"
assert_eq "S24f the stall alert fires" "$((before + 1))" "$(alert_count)"

mkfix s24x
git -C "$FV" config core.autocrlf true
fx_remote notes.md theirs
fx_remote docs/guide.md v2
printf 'v2\n' >"$FV/docs/guide.md"
printf 'ours\n' >"$FV/notes.md"
fx_sync
assert_eq "S24g a conflicting merge on a CRLF checkout: the dropped copy is back as it was" "v2" "$(tr -d '\r' <"$FV/docs/guide.md")"
assert_eq "S24h and holds no CRLF it was never given" "0" "$(grep -c "$(printf '\r')" "$FV/docs/guide.md")"

mkfix s25
printf 'local-committed\n' >"$FV/docs/guide.md"
git -C "$FV" commit -q -am "lane edit committed locally" --no-verify
fx_remote notes.md theirs
printf 'v1\n' >"$FV/docs/guide.md"
fx_sync
assert_eq "S25 a dirty PR-lane copy the remote never changed is not dropped" "v1" "$(cat "$FV/docs/guide.md")"
assert_eq "S25b the sync still merges and pushes" "yes" "$(fx_synced)"

mkfix s26
git -C "$FV" remote set-url origin "$TMP/s26/nowhere.git"
git -C "$FV" remote set-url --push origin "$FB"
printf 'mine\n' >"$FV/mine.md"
before="$(alert_count)"
fx_sync
assert_has "S26 a failed fetch is logged" "fetch from origin failed" "$(cat "$FX_OUT")"
assert_eq "S26b and nothing is pushed" "no" "$(fx_synced)"
fx_sync
assert_eq "S26c the stall alert fires on the second run" "$((before + 1))" "$(alert_count)"

fx_commit_ahead() {
  printf 'landed\n' >"$FV/landed.md"
  touch "$FV/.single-writer"
  git -C "$FV" add landed.md .single-writer
  git -C "$FV" commit -q -m "landed elsewhere" --no-verify
}

mkfix s40
git -C "$FV" branch -q -u origin/main
fx_commit_ahead
fx_sync
assert_eq "S40 main ahead with a clean tree is pushed" "yes" "$(fx_synced)"

mkfix s41
git -C "$FV" branch -q -u origin/main
fx_commit_ahead
printf 'template edit\n' >"$FV/docs/guide.md"
fx_sync
assert_eq "S41 main ahead with only a changed template file is pushed" "yes" "$(fx_synced)"
assert_eq "S41b the template file is not committed" " M docs/guide.md" "$(git -C "$FV" status --porcelain)"

mkfix s42
git -C "$FV" branch -q -u origin/main
fx_sync
assert_eq "S42 not ahead: no push" "0" "$(grep -c 'pushed to' "$FX_OUT")"

mkfix s43
git -C "$FV" branch -q -u origin/main
git -C "$FV" checkout -q -b side
git -C "$FV" branch -q -u origin/main
fx_commit_ahead
fx_sync
assert_eq "S43 another branch ahead with a clean tree: no push" "0" "$(grep -c 'pushed to' "$FX_OUT")"
assert_eq "S43b and the remote has not moved" "no" "$(fx_synced)"

G="$TMP/gi"
git init -q -b main "$G"
cp "$HERE/../.gitignore" "$G/.gitignore"
for p in "a/chrome/Default/Preferences" "a/chrome/Local State" "a/chrome/Default/Cache/data_0" "a/chrome/Default/History-journal" "a/chrome/Default/Network/Cookies-journal"; do
  if git -C "$G" check-ignore -q -- "$p"; then pass "S13 ignored: $p"; else fail "S13 ignored: $p" "not ignored"; fi
done
for p in "notes/Preferences.md" "Local State.md" "notes/Default.md" "daily-journal.md" "daily-journal/note.md" "dev-journal" "notes/Cache.md" "Default/notes.md"; do
  if git -C "$G" check-ignore -q -- "$p"; then fail "S13 note kept: $p" "ignored"; else pass "S13 note kept: $p"; fi
done

mkscan() {
  FV="$TMP/$1/vault"
  FB="$TMP/$1/bare.git"
  mkdir -p "$TMP/$1"
  git init -q -b main "$FV"
  git init -q --bare -b main "$FB"
  git -C "$FV" remote add origin "$FB"
  cp "$HERE/../.gitleaks.toml" "$FV/"
  cat >"$FV/.pre-commit-config.yaml" <<'EOF'
repos:
  - repo: local
    hooks:
      - id: gitleaks
        name: gitleaks
        entry: gitleaks git --pre-commit --staged --redact --verbose --no-banner
        language: system
        pass_filenames: false
EOF
  printf 'seed\n' >"$FV/seed.md"
  printf 'clean\n' >"$FV/tracked.md"
  seq 1 40 >"$FV/moving.md"
  git -C "$FV" add -A
  git -C "$FV" commit -q -m seed --no-verify
  git -C "$FV" push -q origin main
  (cd "$FV" && pre-commit install >/dev/null 2>&1)
}
fv_head() { git -C "$FV" rev-parse HEAD; }
fv_ever() { git -C "$FV" log --all --format= --name-only -- "$1"; }
fv_has_text() { git -C "$FV" log --all -p | grep -c -F -- "$1"; }

if ! command -v gitleaks >/dev/null 2>&1; then
  echo "SKIP S27-S36 — gitleaks not on PATH"
else
  tok="ghp_HIMMELFIXTURE$(printf 'a1b2c3d4e5%.0s' 1 2 3 | cut -c1-23)"
  gen="$(printf 'a1b2c3d4e5f6%.0s' 1 2)"
  tk="$(printf 'HIMMEL-%s' 130579)"
  leak='réfusé note.md'

  mkscan s27
  for i in 1 2 3 4 5 6 7 8 9; do printf 'note %s\n' "$i" >"$FV/n$i.md"; done
  printf 'x %s\n' "$tok" >"$FV/$leak"
  before="$(alert_count)"
  fx_sync
  assert_eq "S27j a run that leaves a file out fails" "1" "$?"
  assert_eq "S27 the other nine files are committed" "9" "$(git -C "$FV" ls-tree --name-only HEAD | grep -c '^n[1-9]\.md$')"
  assert_eq "S27b and pushed" "yes" "$(fx_synced)"
  assert_eq "S27c the refused file is in no commit" "" "$(fv_ever "$leak")"
  assert_eq "S27d it stays, unstaged" "??" "$(git -C "$FV" -c core.quotePath=false status --porcelain | cut -c1-2)"
  assert_eq "S27e and unchanged" "x $tok" "$(cat "$FV/$leak")"
  assert_eq "S27f one alarm, at once" "$((before + 1))" "$(alert_count)"
  assert_has "S27g which names the file" "$leak" "$(tail -n 1 "$ALERTS")"
  assert_eq "S27h the reason file names it" "gitleaks:$(printf '%s' "$leak" | tr -c 'A-Za-z0-9._/:+\n-' '_')" "$(cat "$FV/.git/vault-autosync-reason")"
  assert_eq "S27i no stall episode is open" "no" "$([ -e "$FV/.git/vault-autosync-stall" ] && echo yes || echo no)"

  head_before="$(fv_head)"
  fx_sync
  assert_eq "S28 the next run alarms again" "$((before + 2))" "$(alert_count)"
  assert_eq "S28b and commits nothing" "$head_before" "$(fv_head)"

  printf 'later\n' >"$FV/later.md"
  fx_sync
  assert_eq "S29 a later note is committed past the refused file" "later.md" "$(git -C "$FV" ls-tree --name-only HEAD later.md)"
  assert_eq "S29b and pushed" "yes" "$(fx_synced)"
  assert_eq "S29c the alarm comes again" "$((before + 3))" "$(alert_count)"

  printf 'x %s\n' "$tok" >>"$FV/tracked.md"
  git -C "$FV" mv moving.md moved.md
  printf 'x %s\n' "$tok" >>"$FV/moved.md"
  printf 'more\n' >"$FV/more.md"
  fx_sync
  assert_eq "S30 a refused edit of a tracked file keeps the committed bytes" "clean" "$(git -C "$FV" show HEAD:tracked.md)"
  assert_eq "S31 a refused rename commits neither the new name" "" "$(fv_ever moved.md)"
  assert_eq "S31b nor the deletion of the old one" "moving.md" "$(git -C "$FV" ls-tree --name-only HEAD moving.md)"
  assert_eq "S31c the note beside them is committed" "more.md" "$(git -C "$FV" ls-tree --name-only HEAD more.md)"
  amsg="$(tail -n 1 "$ALERTS")"
  assert_has "S31d the alarm names the tracked file" "tracked.md" "$amsg"
  assert_has "S31e and the renamed one" "moved.md" "$amsg"
  assert_eq "S31f no commit holds the secret" "0" "$(fv_has_text "$tok")"

  rm -f "$FV/$leak"
  printf 'clean again\n' >"$FV/tracked.md"
  printf 'moved\n' >"$FV/moved.md"
  before="$(alert_count)"
  fx_sync
  assert_eq "S32e a run that leaves nothing out succeeds" "0" "$?"
  assert_eq "S32 once fixed they are committed" "" "$(git -C "$FV" status --porcelain)"
  assert_eq "S32b and pushed" "yes" "$(fx_synced)"
  assert_eq "S32c no further alarm" "$before" "$(alert_count)"
  assert_eq "S32d the reason file is gone" "no" "$([ -e "$FV/.git/vault-autosync-reason" ] && echo yes || echo no)"

  mkscan s33
  printf 'api_key = %s\n' "$tk" >"$FV/ticket.md"
  fx_sync
  assert_eq "S33 a bare ticket number passes the scan" "ticket.md" "$(git -C "$FV" ls-tree --name-only HEAD ticket.md)"
  printf 'api_key = %s-%s\n' "$tk" "$gen" >"$FV/tail.md"
  printf '%s\napi_key = %s\n' "$tk" "$gen" >"$FV/beside.md"
  fx_sync
  assert_eq "S33b a ticket number with a secret-like tail is refused" "" "$(fv_ever tail.md)"
  assert_eq "S33c a key beside a ticket number is refused" "" "$(fv_ever beside.md)"
  assert_has "S33d and both are named" "beside.md, tail.md" "$(tail -n 1 "$ALERTS")"

  mkdir -p "$TMP/stub"
  cat >"$TMP/stub/gitleaks" <<EOF
#!/usr/bin/env bash
rep=""
while [ \$# -gt 0 ]; do
  [ "\$1" != --report-path ] || rep="\$2"
  shift
done
if [ -z "\$rep" ]; then
  names=\$(git diff --cached --name-only) || exit 2
  grep -Fxq a.md <<<"\$names"
  case \$? in 1) exit 0 ;; 0) exit 1 ;; *) exit 2 ;; esac
fi
case "\$(cat "$TMP/stub/mode")" in
  broken) exit 2 ;;
  empty) : >"\$rep" ;;
  cut) printf 'a.md' >"\$rep" ;;
  foreign) printf 'nowhere.md\0' >"\$rep" ;;
  again) printf 'a.md\0' >"\$rep" ;;
  partial) printf 'a.md\0nowhere.md\0' >"\$rep" ;;
esac
exit 77
EOF
  chmod +x "$TMP/stub/gitleaks"
  mkscan s34
  (cd "$FV" && "$TMP/stub/gitleaks")
  assert_eq "S34 the scan accepts an index without a.md" 0 "$?"
  GIT_DIR="$TMP/absent.git" "$TMP/stub/gitleaks" 2>/dev/null
  assert_eq "S34 a failed Git read is a scan error" 2 "$?"
  mkdir -p "$TMP/grep-error"
  printf '#!/bin/sh\nexit 2\n' >"$TMP/grep-error/grep"
  chmod +x "$TMP/grep-error/grep"
  (cd "$FV" && PATH="$TMP/grep-error:$PATH" "$TMP/stub/gitleaks")
  assert_eq "S34 a failed grep is a scan error" 2 "$?"
  printf 'a\n' >"$FV/a.md"
  printf 'b\n' >"$FV/b.md"
  git -C "$FV" add a.md || fail "S34 fixture" "could not stage a.md"
  (cd "$FV" && "$TMP/stub/gitleaks")
  assert_eq "S34 the scan refuses a staged a.md" 1 "$?"
  head_before="$(fv_head)"
  for mode in broken empty cut foreign again; do
    printf '%s\n' "$mode" >"$TMP/stub/mode"
    PATH="$TMP/stub:$PATH" fx_sync
    assert_eq "S34 scan report '$mode': the run fails" "1" "$?"
    assert_eq "S34b scan report '$mode': nothing is committed" "$head_before" "$(fv_head)"
  done
  before="$(alert_count)"
  printf 'partial\n' >"$TMP/stub/mode"
  PATH="$TMP/stub:$PATH" fx_sync
  assert_eq "S34d a half-matched report: nothing is committed" "$head_before" "$(fv_head)"
  case "$(tail -n "+$((before + 1))" "$ALERTS")" in
    *"left out"*) fail "S34d" "a file was alarmed as left out though none was unstaged" ;;
    *) pass "S34d no file is alarmed as left out" ;;
  esac
  fx_sync
  assert_eq "S34c control: the same files commit under the real scan" "" "$(git -C "$FV" status --porcelain)"

  mkscan s35
  cat >"$FV/.git/other.sh" <<'EOF'
#!/usr/bin/env bash
names=$(git diff --cached --name-only -- leak.md other.md) || exit 2
if [ "$names" = other.md ]; then touch .git/other-retry; fi
exit 1
EOF
  printf '      - id: other\n        name: other\n        entry: bash .git/other.sh\n        language: system\n        pass_filenames: false\n        files: "^other"\n' >>"$FV/.pre-commit-config.yaml"
  git -C "$FV" commit -q -am "a second hook" --no-verify
  printf 'x %s\n' "$tok" >"$FV/leak.md"
  printf 'o\n' >"$FV/other.md"
  head_before="$(fv_head)"
  before="$(alert_count)"
  fx_sync
  assert_eq "S35 the second hook blocks the retry" 1 "$?"
  if [ -f "$FV/.git/other-retry" ]; then pass "S35 the hook ran without leak.md"; else fail "S35 retry" "other.md alone never reached the hook"; fi
  assert_eq "S35 another hook still blocks: nothing is committed" "$head_before" "$(fv_head)"
  assert_eq "S35b the refused file is alarmed all the same" "$((before + 1))" "$(alert_count)"
  assert_has "S35c and named" "leak.md" "$(tail -n 1 "$ALERTS")"

  mkscan s36
  git -C "$FV" mv moving.md moved.md
  printf 'x %s\n' "$tok" >>"$FV/moved.md"
  if git -C "$FV" add -- moved.md &&
      git -C "$FV" diff --cached --name-status -M | grep -Eq '^R[0-9]+[[:space:]]moving\.md[[:space:]]moved\.md$'; then
    pass "S36 Git still sees a rename after the edit"
  else
    fail "S36 fixture" "expected a staged rename from moving.md to moved.md"
  fi
  fx_sync
  assert_eq "S36 the reason file names the new name of a refused rename" "gitleaks:moved.md" "$(cat "$FV/.git/vault-autosync-reason")"
fi

echo "----"
if [ "$FAILED" -eq 0 ]; then
  echo "PASS: vault-autosync-stall ($0)"
else
  echo "FAIL: vault-autosync-stall — $FAILED failed ($0)" >&2
  exit 1
fi
