#!/usr/bin/env bash
# scripts/luna/vault-stall-cadence.sh detects a luna vault
# auto-commit stall and remediates ONLY the known-benign classes under
# handovers/ (a shellcheck/check-json path exclude; a gitleaks finding whose
# secret fully matches a CLOSED machine-generated shape). Anything else alerts
# with no commit, and no alert, log or state file ever carries the secret.
#
# Every fixture is a scratch git repo under a temp dir; the live vault is never
# touched. Its .git/hooks/pre-commit is a small stand-in for the vault's
# no-stash pre-commit wrapper: it honours each hook's `exclude:` in the
# fixture's .pre-commit-config.yaml, runs the REAL shellcheck and the REAL
# gitleaks against the fixture's .gitleaks.toml, and prints pre-commit's own
# `- hook id: <id>` failure format.
# shellcheck disable=SC2016  # fixture bodies and backtick-quoted tokens are literal on purpose
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SUT="$ROOT/scripts/luna/vault-stall-cadence.sh"
FAILED=0
pass() { echo "PASS $1"; }
fail() { echo "FAIL $1 — $2"; FAILED=$((FAILED + 1)); }
assert_eq() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1" "expected '$2', got '$3'"; fi; }
assert_has() { case "$3" in *"$2"*) pass "$1" ;; *) fail "$1" "missing '$2' in: $3" ;; esac; }
assert_not_has() { case "$3" in *"$2"*) fail "$1" "unexpected '$2' in: $3" ;; *) pass "$1" ;; esac; }

for t in git jq gitleaks shellcheck python3 flock; do
    command -v "$t" >/dev/null 2>&1 || { echo "SKIP all — $t not on PATH"; exit 0; }
done

TMP="$(mktemp -d "${TMPDIR:-/tmp}/vault-stall-cadence.XXXXXX")" || exit 1
trap 'rm -rf "$TMP"' EXIT

mkdir -p "$TMP/safebin"
cat >"$TMP/safebin/cp" <<SHIM
#!/usr/bin/env bash
for a; do [ "\$a" != /. ] || { : >"$TMP/root-copy"; exit 1; }; done
exec "$(command -v cp)" "\$@"
SHIM
chmod +x "$TMP/safebin/cp"
PATH="$TMP/safebin:$PATH"

LOCK_TOKEN="cachyos-x8664-pid$(printf '80%.0s' 1 2 3)"
AWS_KEY="AKIA$(printf 'Z7Q2M5HX%.0s' 1 2)"

cat >"$TMP/sender.sh" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$1" >>"$TMP/sent.log"
EOF
chmod +x "$TMP/sender.sh"

printf '{"allowFrom":["4242"]}\n' >"$TMP/access.json"
printf 'slug=u__himmel__X-chief session=s host=h age=5s status=OK\n' >"$TMP/sweep.txt"
cat >"$TMP/sweep.sh" <<EOF
#!/usr/bin/env bash
cat "$TMP/sweep.txt" 2>/dev/null
EOF
cat >"$TMP/inbox-send.sh" <<EOF
#!/usr/bin/env bash
printf '%s|%s\n' "\$1" "\$2" >>"$TMP/inbox.log"
EOF
cat >"$TMP/telegram.sh" <<EOF
#!/usr/bin/env bash
printf '%s|%s\n' "\$1" "\$2" >>"$TMP/telegram.log"
EOF
chmod +x "$TMP/sweep.sh" "$TMP/inbox-send.sh" "$TMP/telegram.sh"

cat >"$TMP/fake-pre-commit" <<'HOOK'
#!/usr/bin/env bash
cd "$(git rev-parse --show-toplevel)" || exit 2
files=()
while IFS= read -r f; do files+=("$f"); done < <(git diff --cached --name-only --diff-filter=ACMR)
[ "${#files[@]}" -eq 0 ] && exit 0
excl() { awk -v id="$1" '
    blk { sub(/^[ \t]*/, ""); print; exit }
    $0 ~ "- id: "id"$" { on = 1; next }
    /- id: / { on = 0 }
    on && /exclude:/ { sub(/^[^:]*:[ \t]*/, ""); gsub(/^'\''|'\''$/, ""); if ($0 ~ /^[|>]/) { blk = 1; next } print; exit }
' .pre-commit-config.yaml; }
skipped() { case ",${SKIP:-}," in *",$1,"*) return 0 ;; esac; return 1; }
rc=0
sc_ex="$(excl shellcheck)"; cj_ex="$(excl check-json)"
sc_out=""; cj_out=""
for f in "${files[@]}"; do
    case "$f" in
        *.sh) if [ -z "$sc_ex" ] || [ -z "$(printf '%s' "$f" | grep -E "$sc_ex")" ]; then
                  o="$(shellcheck "$f" 2>&1)" || sc_out="$sc_out$o"$'\n'
              fi ;;
        *.json) if [ -z "$cj_ex" ] || [ -z "$(printf '%s' "$f" | grep -E "$cj_ex")" ]; then
                  python3 -c 'import json,sys; json.load(open(sys.argv[1]))' "$f" 2>/dev/null \
                      || cj_out="$cj_out$f: Failed to json decode (Expecting value)"$'\n'
              fi ;;
    esac
done
if [ -n "$sc_out" ]; then
    printf 'shellcheck...Failed\n- hook id: shellcheck\n- exit code: 1\n\n%s\n' "$sc_out"; rc=1
fi
if [ -n "$cj_out" ]; then
    printf 'check json...Failed\n- hook id: check-json\n- exit code: 1\n\n%s\n' "$cj_out"; rc=1
fi
if ! gl_out="$(gitleaks git --pre-commit --redact --staged --verbose --no-banner --log-level error --config .gitleaks.toml . 2>&1)"; then
    printf 'Detect hardcoded secrets...Failed\n- hook id: gitleaks\n- exit code: 1\n\n%s\n' "$gl_out"; rc=1
fi
if ! skipped end-of-file-fixer; then
    eof_out=""; eof_ex="$(excl end-of-file-fixer)"
    for f in "${files[@]}"; do
        case "$f" in *.sh|*.json|*.yaml|*.toml) ;; *) continue ;; esac
        [ -n "$eof_ex" ] && [ -n "$(printf '%s' "$f" | grep -E "$eof_ex")" ] && continue
        if [ -s "$f" ] && [ -n "$(tail -c 1 "$f")" ]; then echo >>"$f"; eof_out="${eof_out}Fixing $f"$'\n'; fi
    done
    if [ -n "$eof_out" ]; then
        printf 'fix end of files...Failed\n- hook id: end-of-file-fixer\n- exit code: 1\n- files were modified by this hook\n\n%s\n' "$eof_out"; rc=1
    fi
fi
if ! skipped trailing-whitespace; then
    echo "fixer-ran" >>.git/fixer-ran.log
fi
exit "$rc"
HOOK
chmod +x "$TMP/fake-pre-commit"

N=0 V="" VA=""
mkvault() {
    case "${V:-}" in '' | "$TMP/v1" | "${VA:-}") ;; *) rm -rf "$V" ;; esac
    N=$((N + 1))
    V="$TMP/v$N"
    mkdir -p "$V/handovers" "$V/scripts"
    git -C "$V" init -q -b main
    git -C "$V" config user.email t@example.invalid
    git -C "$V" config user.name t
    cat >"$V/.pre-commit-config.yaml" <<'EOF'
repos:
  - repo: https://github.com/pre-commit/pre-commit-hooks
    rev: v5.0.0
    hooks:
      - id: trailing-whitespace
        files: '\.(sh|ps1|yaml|yml|json|toml)$'
      - id: check-json
        exclude: '^handovers/.*/verdicts/'
      - id: end-of-file-fixer
        files: '\.(sh|ps1|yaml|yml|json|toml)$'
        exclude: '^\.manifest\.json$'

  - repo: https://github.com/shellcheck-py/shellcheck-py
    rev: v0.10.0.1
    hooks:
      - id: shellcheck
        exclude: ^handovers/.*/(verdicts|logs)/

  - repo: https://github.com/gitleaks/gitleaks
    rev: v8.30.1
    hooks:
      - id: gitleaks
EOF
    cat >"$V/.gitleaks.toml" <<'EOF'
[extend]
useDefault = true

[allowlist]
description = "fixture"
regexes = [
  '''^himmel-local-claudex$''',
]
EOF
    echo seed >"$V/README.md"
    git -C "$V" add -A
    GIT_COMMITTER_DATE="@$(($(date +%s) - 7200)) +0000" GIT_AUTHOR_DATE="@$(($(date +%s) - 7200)) +0000" \
        git -C "$V" commit -q -m seed
    mkdir -p "$V/.git/hooks"
    cp "$TMP/fake-pre-commit" "$V/.git/hooks/pre-commit"
    : >"$TMP/sent.log"; : >"$TMP/inbox.log"; : >"$TMP/telegram.log"
    S="$TMP/state$N"
    rm -f "$TMP/alerts.log"; rm -rf "$TMP/dedupe"
}

run_sut() {
    HOME="$TMP/home" VAULT_STALL_STATE_DIR="$S" \
        CADENCE_ALERT_SEND_CMD="$TMP/sender.sh" CADENCE_ALERT_FILE="$TMP/alerts.log" \
        CADENCE_ALERT_DEDUPE_DIR="$TMP/dedupe" VAULT_STALL_ALERT_STATE="$TMP/alert-last" \
        FAILURE_ROUTE_SWEEP_CMD="$TMP/sweep.sh" FAILURE_ROUTE_INBOX_SEND="$TMP/inbox-send.sh" \
        TELEGRAM_ACCESS_PATH="$TMP/access.json" MERGE_BLOCK_ALERT_CMD="$TMP/telegram.sh" \
        bash "$SUT" run --vault "$V" "$@" 2>&1
}
head_sha() { git -C "$V" rev-parse HEAD; }
head_files() { git -C "$V" show --name-only --format= HEAD | sort | tr '\n' ' '; }
staged() { git -C "$V" diff --cached --name-only | sort | tr '\n' ' '; }
want_rec() { printf '%s\n' "$V"; git -C "$V" diff --cached --raw --no-abbrev --no-renames | tr '\t' ' ' | LC_ALL=C sort; }
have_rec() { cat "$S"/autocommit-owned* 2>/dev/null; }
hook_rc() { (cd "$V" && SKIP=trailing-whitespace,end-of-file-fixer git hook run pre-commit >/dev/null 2>&1); echo $?; }
sent() { cat "$TMP/sent.log" 2>/dev/null; }
inbox() { cat "$TMP/inbox.log" 2>/dev/null; }

mkvault
printf '#!/usr/bin/env bash\nfor f in $(cat list); do echo $f; done\n' >"$V/handovers/x.sh"
git -C "$V" add handovers/x.sh
out="$(run_sut)"; rc=$?
assert_eq "T1 run exits 0" "0" "$rc"
assert_has "T1 commit message names the class" "chore(vault): remediate stall class shellcheck" "$(git -C "$V" log -1 --format=%s)"
assert_eq "T1 commit holds ONLY the config" ".pre-commit-config.yaml " "$(head_files)"
assert_eq "T1 backlog still staged, untouched" "handovers/x.sh " "$(staged)"
assert_has "T1 shellcheck exclude now covers handovers/" "exclude: '^handovers/|" "$(sed -n '/id: shellcheck/,/id: gitleaks/p' "$V/.pre-commit-config.yaml")"
assert_eq "T1 the hook now passes on the backlog" "0" "$(hook_rc)"
assert_eq "T1 no alert sent" "" "$(sent)"
assert_eq "T1 the cadence never ran the content fixers" "no" "$([ -f "$V/.git/fixer-ran.log" ] && echo yes || echo no)"
assert_eq "T1 the chief's inbox got exactly one line" "1" "$(inbox | grep -c .)"
assert_has "T1 it goes to the live chief" "X-chief|" "$(inbox)"
assert_has "T1 it says REPAIRED" "vault-stall REPAIRED" "$(inbox)"
assert_has "T1 it names the hook and the file" "shellcheck handovers/x.sh" "$(inbox)"
assert_has "T1 it says what was changed" "added ^handovers/ to the shellcheck exclude in .pre-commit-config.yaml" "$(inbox)"
assert_eq "T1 Telegram was not used for the repair" "0" "$(grep -c . "$TMP/telegram.log")"

mkvault
printf -- '- 10:00 LIVE — release-token: `%s`\n' "$LOCK_TOKEN" >"$V/handovers/b.md"
git -C "$V" add handovers/b.md
out="$(run_sut)"; rc=$?
assert_eq "T2 run exits 0" "0" "$rc"
assert_has "T2 commit names the gitleaks handover-token class" "remediate stall class gitleaks:handover-token" "$(git -C "$V" log -1 --format=%s)"
assert_eq "T2 commit holds ONLY the gitleaks config" ".gitleaks.toml " "$(head_files)"
assert_has "T2 canonical handover-token regex present" "'''$(sed -n "s/^CLOSED_SHAPES='handover-token	\(.*\)'\$/\1/p" "$SUT")'''" "$(cat "$V/.gitleaks.toml")"
assert_eq "T2 backlog still staged" "handovers/b.md " "$(staged)"
assert_eq "T2 the hook now passes" "0" "$(hook_rc)"
assert_eq "T2 no alert sent" "" "$(sent)"

mkvault
before="$(head_sha)"; toml_before="$(cat "$V/.gitleaks.toml")"
printf 'aws_key = "%s"\n' "$AWS_KEY" >"$V/handovers/c.md"
git -C "$V" add handovers/c.md
out="$(run_sut)"; rc=$?
assert_eq "T3 run exits 0" "0" "$rc"
assert_eq "T3 no commit" "$before" "$(head_sha)"
assert_eq "T3 gitleaks config untouched" "$toml_before" "$(cat "$V/.gitleaks.toml")"
assert_has "T3 alert names the rule" "aws-access-token" "$(sent)"
assert_has "T3 alert names file:line" "handovers/c.md:1" "$(sent)"
assert_not_has "T3 alert never carries the secret" "$AWS_KEY" "$(sent)"
assert_not_has "T3 alert log never carries the secret" "$AWS_KEY" "$(cat "$TMP/alerts.log" 2>/dev/null)"
assert_not_has "T3 run output never carries the secret" "$AWS_KEY" "$out"
assert_eq "T3 no state file carries the secret" "" "$(grep -rl "$AWS_KEY" "$S" "$TMP/home" 2>/dev/null)"

mkvault
before="$(head_sha)"; toml_before="$(cat "$V/.gitleaks.toml")"
printf 'release-token: `%s`\naws_key = "%s"\n' "$LOCK_TOKEN" "$AWS_KEY" >"$V/handovers/d.md"
git -C "$V" add handovers/d.md
out="$(run_sut)"
assert_eq "T4 no commit" "$before" "$(head_sha)"
assert_eq "T4 benign half NOT applied either" "$toml_before" "$(cat "$V/.gitleaks.toml")"
assert_has "T4 alert sent" "aws-access-token" "$(sent)"

mkvault
before="$(head_sha)"
printf 'release-token: `%s`\n' "$LOCK_TOKEN" >"$V/notes.md"
git -C "$V" add notes.md
out="$(run_sut)"
assert_eq "T5 no commit" "$before" "$(head_sha)"
assert_has "T5 alert names the file" "notes.md:1" "$(sent)"

mkvault
before="$(head_sha)"
printf '#!/usr/bin/env bash\nfor f in $(cat list); do echo $f; done\n' >"$V/scripts/y.sh"
git -C "$V" add scripts/y.sh
out="$(run_sut)"
assert_eq "T6 no commit" "$before" "$(head_sha)"
assert_has "T6 alert names hook and file" "shellcheck scripts/y.sh" "$(sent)"

mkvault
printf '#!/usr/bin/env bash\nfor f in $(cat list); do echo $f; done\n' >"$V/handovers/x.sh"
git -C "$V" add handovers/x.sh
cp "$V/.pre-commit-config.yaml" "$TMP/clobbered.yaml"
run_sut >/dev/null
assert_has "T7 first remediation committed" "remediate stall class shellcheck" "$(git -C "$V" log -1 --format=%s)"
cp "$TMP/clobbered.yaml" "$V/.pre-commit-config.yaml"
GIT_COMMITTER_DATE="@$(($(date +%s) - 7200)) +0000" git -C "$V" commit -q --only -m clobber -- .pre-commit-config.yaml
before="$(head_sha)"; : >"$TMP/sent.log"
out="$(run_sut)"
assert_eq "T7 no second remediation commit" "$before" "$(head_sha)"
assert_has "T7 alert says the fix did not hold" "did-not-hold shellcheck" "$(sent)"

mkvault
printf '#!/usr/bin/env bash\nfor f in $(cat list); do echo $f; done\n' >"$V/handovers/x.sh"
git -C "$V" add handovers/x.sh
: >"$V/.git/index.lock"
before="$(head_sha)"
out="$(run_sut)"; rc=$?
assert_eq "T8 exits 0" "0" "$rc"
assert_has "T8 reports busy" "busy" "$out"
assert_eq "T8 no commit" "$before" "$(head_sha)"
rm -f "$V/.git/index.lock"

mkdir -p "$S"
exec 8>"$S/run.lock"
flock 8
out="$(run_sut)"; rc=$?
exec 8>&-
assert_eq "T9 exits 0" "0" "$rc"
assert_has "T9 reports busy" "busy" "$out"
assert_eq "T9 no commit" "$before" "$(head_sha)"

exec 8>"$V/.git/vault-writer.lock"
flock 8
out="$(run_sut)"; rc=$?
exec 8>&-
assert_eq "T9b exits 0" "0" "$rc"
assert_has "T9b says the sweeper holds the lock" "busy (the vault sweeper holds vault-writer.lock)" "$out"
assert_eq "T9b no commit" "$before" "$(head_sha)"
assert_eq "T9b config untouched" "" "$(git -C "$V" diff -- .pre-commit-config.yaml)"
assert_eq "T9b nothing reported to the chief" "" "$(inbox)"

mkdir -p "$TMP/badlock"
printf '#!/bin/sh\n[ "$2" != "$BAD_FD" ] || exit 65\n' >"$TMP/badlock/flock"; chmod +x "$TMP/badlock/flock"
out="$(BAD_FD=9 PATH="$TMP/badlock:$PATH" run_sut)"; rc=$?
assert_eq "T9c a run lock call that fails exits 2" "2" "$rc"
assert_eq "T9c and is reported, not read as busy" "ERR vault-stall: cannot take $S/run.lock (lock call exit 65)" "$out"
out="$(BAD_FD=8 PATH="$TMP/badlock:$PATH" run_sut)"; rc=$?
assert_eq "T9d a writer lock call that fails exits 2" "2" "$rc"
assert_has "T9d and is reported" "/.git/vault-writer.lock (lock call exit 65)" "$out"
assert_not_has "T9d it is not read as busy" "busy" "$out"
assert_eq "T9d no commit" "$before" "$(head_sha)"

out="$(run_sut --dry-run)"; rc=$?
assert_eq "T10 exits 0" "0" "$rc"
assert_has "T10 prints the classification" "benign shellcheck shellcheck handovers/x.sh:2" "$out"
assert_has "T10 prints the planned edit" "would" "$out"
assert_eq "T10 no commit" "$before" "$(head_sha)"
assert_eq "T10 config untouched" "" "$(git -C "$V" diff -- .pre-commit-config.yaml)"
assert_eq "T10 no remediation state written" "no" "$([ -f "$S/remediated.tsv" ] && echo yes || echo no)"
assert_eq "T10 no alert" "" "$(sent)"

mkvault
git -C "$V" commit -q --allow-empty -m fresh
printf '#!/usr/bin/env bash\nfor f in $(cat list); do echo $f; done\n' >"$V/handovers/x.sh"
git -C "$V" add handovers/x.sh
before="$(head_sha)"
out="$(run_sut)"
assert_has "T11 reports ok" "ok" "$out"
assert_eq "T11 no commit" "$before" "$(head_sha)"

cat >"$TMP/crontab" <<EOF
#!/usr/bin/env bash
if [ "\${1:-}" = "-l" ]; then cat "$TMP/cron.tab" 2>/dev/null || { echo "no crontab for t" >&2; exit 1; }; else cat >"$TMP/cron.tab"; fi
EOF
chmod +x "$TMP/crontab"
cadence() {
    HOME="$TMP/home" VAULT_STALL_CRONTAB="$TMP/crontab" VAULT_STALL_RUNNER_DIR="$TMP/runner" \
        HIMMEL_OBSERVABILITY_CONFIG="$TMP/obs.json" bash "$SUT" "$@" 2>&1
}
out="$(cadence arm --vault "$TMP/v1")"; rc=$?
assert_eq "T12 arm exits 0" "0" "$rc"
assert_has "T12 crontab row four times an hour" "7,22,37,52 * * * *" "$(cat "$TMP/cron.tab")"
save_step="$(sed -n 's/.*entry="\*\/\([0-9]*\) \* \* \* \*.*/\1/p' "$(dirname "$SUT")/vault-sweep-cadence.sh")"
shared="$(grep 'vault-stall' "$TMP/cron.tab" | awk -v s="${save_step:-1}" '{ n = split($1, m, ","); for (i = 1; i <= n; i++) if (m[i] % s == 0) printf "%s ", m[i] }')"
assert_eq "T12 no minute of the check is a minute of the save" "10:" "$save_step:$shared"
assert_has "T12 crontab row tag" "# HIMMEL-VaultStall" "$(cat "$TMP/cron.tab")"
assert_has "T12 runner bakes the vault path" "$TMP/v1" "$(cat "$TMP/runner/vault-stall-cadence.sh")"
assert_has "T12 registered for doctor C24" "HIMMEL-VaultStall" "$(cat "$TMP/obs.json" 2>/dev/null)"
assert_has "T12 status ARMED" "ARMED" "$(cadence status)"
assert_eq "T12 a single entry is not flagged duplicate" "0" "$(cadence status | grep -cF DUPLICATE)"
assert_has "T12 status says the run log is absent before the runner has run" "run log    $TMP/runner/vault-stall-cadence.log (absent" "$(cadence status)"
cp "$TMP/cron.tab" "$TMP/cron.tab.single"
grep -F "# HIMMEL-VaultStall" "$TMP/cron.tab.single" | head -1 >>"$TMP/cron.tab"
assert_has "T12 a doubled entry is flagged with its count" "[DUPLICATE: 2 cron entries]" "$(cadence status)"
cp "$TMP/cron.tab.single" "$TMP/cron.tab"
printf '  # %s\n' "$(grep -F '# HIMMEL-VaultStall' "$TMP/cron.tab.single" | head -1)" >>"$TMP/cron.tab"
assert_eq "T12 a commented copy beside a live row is not flagged duplicate" "0" "$(cadence status | grep -cF DUPLICATE)"
printf '  # %s\n' "$(grep -F '# HIMMEL-VaultStall' "$TMP/cron.tab.single" | head -1)" >"$TMP/cron.tab"
assert_has "T12 a commented-out row alone reads not armed" "not armed" "$(cadence status)"
cadence arm --vault "$TMP/v1" >/dev/null 2>&1; rc=$?
assert_eq "T12 arm without --force still refuses a commented-out row" "3" "$rc"
cp "$TMP/cron.tab.single" "$TMP/cron.tab"
HOME="$TMP/home" VAULT_STALL_STATE_DIR="$TMP/state-t12" "$TMP/runner/vault-stall-cadence.sh" >/dev/null 2>&1
assert_eq "T12 the runner returns the stamped exit code" "0" "$?"
assert_eq "T12 the runner stamps its exit code as the log's last line" "[exit rc=0]" "$(tail -n 1 "$TMP/runner/vault-stall-cadence.log")"
st="$(cadence status)"
assert_has "T12 status names the run log and its last write" "run log    $TMP/runner/vault-stall-cadence.log (last write: " "$st"
assert_has "T12 status shows the run log's last line" "last line: [exit rc=0]" "$st"
out="$(cadence disarm)"
assert_eq "T12 disarm removes the row" "" "$(grep -F HIMMEL-VaultStall "$TMP/cron.tab")"
assert_has "T12 status not armed" "not armed" "$(cadence status)"

mkvault
printf '#!/usr/bin/env bash\nfor f in $(cat list); do echo $f; done\n' >"$V/handovers/x.sh"
git -C "$V" add handovers/x.sh
printf '# operator edit\n' >>"$V/.pre-commit-config.yaml"
before="$(head_sha)"; cfg_before="$(cat "$V/.pre-commit-config.yaml")"
out="$(run_sut)"
assert_eq "T13 no commit over a dirty config" "$before" "$(head_sha)"
assert_eq "T13 the operator's edit is left as it was" "$cfg_before" "$(cat "$V/.pre-commit-config.yaml")"
assert_has "T13 alert names the dirty config" "config-dirty" "$(sent)"

mkdir -p "$TMP/noflock"
old_ifs="$IFS"; IFS=:
for d in $PATH; do
    [ -d "$d" ] || continue
    for x in "$d"/*; do
        b="${x##*/}"
        case "$b" in flock|perl) continue ;; esac
        [ -x "$x" ] && [ ! -e "$TMP/noflock/$b" ] && ln -s "$x" "$TMP/noflock/$b"
    done
done
IFS="$old_ifs"
mkvault
printf '#!/usr/bin/env bash\nfor f in $(cat list); do echo $f; done\n' >"$V/handovers/x.sh"
git -C "$V" add handovers/x.sh
out="$(PATH="$TMP/noflock" run_sut)"; rc=$?
assert_eq "T14 no flock and no perl exits 2" "2" "$rc"
assert_has "T14 names flock" "flock" "$out"
assert_not_has "T14 never reports busy" "busy" "$out"

rm -f "$TMP/cron.tab"; rm -rf "$TMP/runner"
out="$(cd "$TMP" && cadence arm --vault v1)"; rc=$?
assert_eq "T15 arm with a relative vault exits 0" "0" "$rc"
assert_has "T15 runner carries the absolute vault path" "run --vault $(cd "$TMP/v1" && pwd -P)" "$(cat "$TMP/runner/vault-stall-cadence.sh")"
cadence disarm >/dev/null

rm -f "$TMP/cron.tab"; rm -rf "$TMP/runner"
out="$(PATH="$TMP/noflock" cadence arm --vault "$TMP/v1")"; rc=$?
assert_eq "T16 arm with no flock and no perl exits 2" "2" "$rc"
assert_has "T16 arm names flock" "flock" "$out"
assert_eq "T16 no crontab row written" "" "$(cat "$TMP/cron.tab" 2>/dev/null)"

mkvault
printf '#!/usr/bin/env bash\nfor f in $(cat list); do echo $f; done\n' >"$V/handovers/x.sh"
git -C "$V" add handovers/x.sh
mv "$V/.git/hooks/pre-commit" "$V/.git/hooks/pre-commit.real"
cat >"$V/.git/hooks/pre-commit" <<'HOOK'
#!/usr/bin/env bash
# Runs the stand-in hook; on its first pass it plays the vault sync, which
# stages everything and commits it between the cadence's hook re-run and its
# own commit.
"$(git rev-parse --git-dir)/hooks/pre-commit.real" || exit $?
sim="$(git rev-parse --git-dir)/sim-sync"
if [ -e "$sim" ]; then
    rm -f "$sim"
    git add -A && git -c core.hooksPath=/dev/null commit -q -m "chore: vault autosync"
fi
exit 0
HOOK
chmod +x "$V/.git/hooks/pre-commit"
: >"$V/.git/sim-sync"
out="$(run_sut)"; rc=$?
assert_eq "T17 run exits 0" "0" "$rc"
assert_eq "T17 the landed config is not rolled back" "" "$(git -C "$V" status --porcelain -- .pre-commit-config.yaml)"
assert_has "T17 HEAD carries the exclude" "^handovers/" "$(git -C "$V" show HEAD:.pre-commit-config.yaml)"
assert_not_has "T17 no rollback alert" "(rolled back)" "$out"
assert_has "T17 reports the landed edit" "landed through another commit" "$out"

mkvault
printf '#!/usr/bin/env bash\nfor f in $(cat list); do echo $f; done\n' >"$V/handovers/x.sh"
git -C "$V" add handovers/x.sh
mv "$V/.git/hooks/pre-commit" "$V/.git/hooks/pre-commit.real"
cat >"$V/.git/hooks/pre-commit" <<'HOOK'
#!/usr/bin/env bash
# On its first pass, another writer edits the config and the re-run refuses.
"$(git rev-parse --git-dir)/hooks/pre-commit.real" || exit $?
sim="$(git rev-parse --git-dir)/sim-edit"
if [ -e "$sim" ]; then
    rm -f "$sim"
    printf '# concurrent edit\n' >>.pre-commit-config.yaml
    exit 1
fi
exit 0
HOOK
chmod +x "$V/.git/hooks/pre-commit"
: >"$V/.git/sim-edit"
before="$(head_sha)"
out="$(run_sut)"
assert_eq "T18 no commit" "$before" "$(head_sha)"
assert_has "T18 still alerts the refusal" "still-refused-after-remediation" "$(sent)"
assert_has "T18 the concurrent edit survives the rollback" "# concurrent edit" "$(cat "$V/.pre-commit-config.yaml")"

mkvault
cat >"$V/.gitleaks.toml" <<'EOF'
[extend]
useDefault = true

[[rules]]
id = "fixture-rule"
regex = '''fixture-never-[0-9]{40}'''
[rules.allowlist]
regexes = [
  '''^fixture-unrelated$''',
]

[allowlist]
description = "fixture"
regexes = [
  '''^himmel-local-claudex$''',
]
EOF
git -C "$V" add .gitleaks.toml
GIT_COMMITTER_DATE="@$(($(date +%s) - 7200)) +0000" GIT_AUTHOR_DATE="@$(($(date +%s) - 7200)) +0000" \
    git -C "$V" commit -q -m "fixture: rule-scoped allowlist first"
printf -- '- 10:00 LIVE — release-token: `%s`\n' "$LOCK_TOKEN" >"$V/handovers/b.md"
git -C "$V" add handovers/b.md
out="$(run_sut)"; rc=$?
assert_eq "T19 run exits 0" "0" "$rc"
assert_eq "T19 commit holds ONLY the gitleaks config" ".gitleaks.toml " "$(head_files)"
assert_eq "T19 the regex sits after the [allowlist] header" "yes" \
    "$(awk '/^\[allowlist\]/ { a = NR } /pid\[0-9\]\+/ { r = NR } END { print (a && r > a) ? "yes" : "no" }' "$V/.gitleaks.toml")"
assert_eq "T19 the hook now passes" "0" "$(hook_rc)"

mkvault
awk -v l="        exclude: ''" '/verdicts\|logs/ { print l; next } { print }' "$V/.pre-commit-config.yaml" >"$TMP/empty.yaml"
cp "$TMP/empty.yaml" "$V/.pre-commit-config.yaml"
git -C "$V" add .pre-commit-config.yaml
GIT_COMMITTER_DATE="@$(($(date +%s) - 7200)) +0000" GIT_AUTHOR_DATE="@$(($(date +%s) - 7200)) +0000" \
    git -C "$V" commit -q -m "fixture: empty shellcheck exclude"
printf '#!/usr/bin/env bash\nfor f in $(cat list); do echo $f; done\n' >"$V/handovers/x.sh"
git -C "$V" add handovers/x.sh
out="$(run_sut)"; rc=$?
assert_eq "T20 run exits 0" "0" "$rc"
assert_has "T20 exclude is the canonical alternative alone" "exclude: '^handovers/'" "$(cat "$V/.pre-commit-config.yaml")"
assert_not_has "T20 no empty alternative" "^handovers/|'" "$(cat "$V/.pre-commit-config.yaml")"

mkvault
awk '/verdicts\|logs/ { print "        exclude: |"; print "          ^handovers/.*/(verdicts|logs)/"; next } { print }' \
    "$V/.pre-commit-config.yaml" >"$TMP/block.yaml"
cp "$TMP/block.yaml" "$V/.pre-commit-config.yaml"
git -C "$V" add .pre-commit-config.yaml
GIT_COMMITTER_DATE="@$(($(date +%s) - 7200)) +0000" GIT_AUTHOR_DATE="@$(($(date +%s) - 7200)) +0000" \
    git -C "$V" commit -q -m "fixture: block-scalar shellcheck exclude"
printf '#!/usr/bin/env bash\nfor f in $(cat list); do echo $f; done\n' >"$V/handovers/x.sh"
git -C "$V" add handovers/x.sh
before="$(head_sha)"
out="$(run_sut)"
assert_eq "T21 no commit" "$before" "$(head_sha)"
assert_has "T21 alerts cannot-edit" "cannot-edit" "$(sent)"

mkvault
printf '#!/usr/bin/env bash\nfor f in $(cat list); do echo $f; done\n' >"$V/handovers/x.sh"
git -C "$V" add handovers/x.sh
mv "$V/.git/hooks/pre-commit" "$V/.git/hooks/pre-commit.real"
cat >"$V/.git/hooks/pre-commit" <<'HOOK'
#!/usr/bin/env bash
# On its first pass, another writer edits the config; the hook still passes.
"$(git rev-parse --git-dir)/hooks/pre-commit.real" || exit $?
sim="$(git rev-parse --git-dir)/sim-edit"
if [ -e "$sim" ]; then
    rm -f "$sim"
    printf '# concurrent edit\n' >>.pre-commit-config.yaml
fi
exit 0
HOOK
chmod +x "$V/.git/hooks/pre-commit"
: >"$V/.git/sim-edit"
before="$(head_sha)"
out="$(run_sut)"
assert_eq "T22 no commit" "$before" "$(head_sha)"
assert_has "T22 alerts the mid-run change" "config-changed-during-run" "$(sent)"
assert_has "T22 the concurrent edit survives" "# concurrent edit" "$(cat "$V/.pre-commit-config.yaml")"

rm -f "$TMP/cron.tab"
out="$(HOME="$TMP/home" VAULT_STALL_CRONTAB="$TMP/crontab" VAULT_STALL_RUNNER_DIR="$TMP/run%dir" \
    HIMMEL_OBSERVABILITY_CONFIG="$TMP/obs.json" bash "$SUT" arm --vault "$TMP/v1" 2>&1)"; rc=$?
assert_eq "T23 arm exits 0" "0" "$rc"
assert_has "T23 cron row escapes the percent sign" 'run\%dir' "$(cat "$TMP/cron.tab")"
HOME="$TMP/home" VAULT_STALL_CRONTAB="$TMP/crontab" VAULT_STALL_RUNNER_DIR="$TMP/run%dir" \
    HIMMEL_OBSERVABILITY_CONFIG="$TMP/obs.json" bash "$SUT" disarm >/dev/null 2>&1

mkvault
printf -- '- 10:00 LIVE — release-token: `%s`\n' "$LOCK_TOKEN" >"$V/handovers/b.md"
git -C "$V" add handovers/b.md
out="$(cd "$(dirname "$V")" && HOME="$TMP/home" VAULT_STALL_STATE_DIR="$S" \
    CADENCE_ALERT_SEND_CMD="$TMP/sender.sh" CADENCE_ALERT_FILE="$TMP/alerts.log" \
    CADENCE_ALERT_DEDUPE_DIR="$TMP/dedupe" \
    bash "$SUT" run --vault "$(basename "$V")" 2>&1)"; rc=$?
assert_eq "T24 run exits 0" "0" "$rc"
assert_eq "T24 commit holds ONLY the gitleaks config" ".gitleaks.toml " "$(head_files)"

mkvault
real_git="$(command -v git)"
mkdir -p "$TMP/gitshim"
cat >"$TMP/gitshim/git" <<SHIM
#!/usr/bin/env bash
case " \$* " in
    *" status --porcelain "*)
        if [ -e "$TMP/sim-sync-commit" ]; then
            rm -f "$TMP/sim-sync-commit"
            printf '# synced operator edit\n' >>"$V/.pre-commit-config.yaml"
            "$real_git" -C "$V" -c core.hooksPath=/dev/null commit -q -m sync -- .pre-commit-config.yaml
        fi ;;
esac
exec "$real_git" "\$@"
SHIM
chmod +x "$TMP/gitshim/git"
printf '#!/usr/bin/env bash\nfor f in $(cat list); do echo $f; done\n' >"$V/handovers/x.sh"
git -C "$V" add handovers/x.sh
: >"$TMP/sim-sync-commit"
out="$(PATH="$TMP/gitshim:$PATH" run_sut)"
assert_has "T25 the synced edit survives" "# synced operator edit" "$(cat "$V/.pre-commit-config.yaml")"
assert_has "T25 alerts the mid-run change" "config-changed-during-run" "$(sent)"
assert_eq "T25 nothing committed after the sync" "sync" "$(git -C "$V" log -1 --format=%s)"

mkvault
printf '#!/usr/bin/env bash\nfor f in $(cat list); do echo $f; done\n' >"$V/handovers/x.sh"
git -C "$V" add handovers/x.sh
run_sut >/dev/null
shared_state="$S"
mkvault
S="$shared_state"
printf '#!/usr/bin/env bash\nfor f in $(cat list); do echo $f; done\n' >"$V/handovers/x.sh"
git -C "$V" add handovers/x.sh
out="$(run_sut)"
assert_has "T26 another vault's first stall is remediated" "REMEDIATED" "$out"
assert_not_has "T26 no did-not-hold across vaults" "did-not-hold" "$(sent)"

# shellcheck disable=SC2016  # the $ and backticks are the payload
odd="$TMP/run\$HOME'q\`id\`%d"
rm -f "$TMP/cron.tab"
out="$(HOME="$TMP/home" VAULT_STALL_CRONTAB="$TMP/crontab" VAULT_STALL_RUNNER_DIR="$odd" \
    HIMMEL_OBSERVABILITY_CONFIG="$TMP/obs.json" bash "$SUT" arm --vault "$TMP/v1" 2>&1)"; rc=$?
assert_eq "T27 arm exits 0" "0" "$rc"
row="$(grep 'vault-stall' "$TMP/cron.tab")"
cmd="${row#7,22,37,52 \* \* \* \* }"
cmd="${cmd//\\%/%}"
assert_eq "T27 cron's shell sees the literal runner path" "$odd/vault-stall-cadence.sh" "$(sh -c "printf '%s' $cmd")"
HOME="$TMP/home" VAULT_STALL_CRONTAB="$TMP/crontab" VAULT_STALL_RUNNER_DIR="$odd" \
    HIMMEL_OBSERVABILITY_CONFIG="$TMP/obs.json" bash "$SUT" disarm >/dev/null 2>&1

eval "$(grep '^EDIT_ALREADY_PRESENT=' "$SUT")"
eval "$(sed -n '/^toml_regex() {/,/^}/p' "$SUT")"
printf '[allowlist]\nregexes = [\n  '"'''^keep\$'''"',\n]\n' >"$TMP/t28.toml"
rm -f "$TMP/t28.out"
toml_regex "$TMP/t28.toml" "" "$TMP/t28.out"; rc=$?
assert_eq "T28 empty regex refused with rc 4" "4" "$rc"
assert_eq "T28 empty regex writes no edit" "no" "$([ -s "$TMP/t28.out" ] && echo yes || echo no)"
toml_regex "$TMP/t28.toml" "^new\$" "$TMP/t28.out"; rc=$?
assert_eq "T28 a non-empty regex is still added" "0" "$rc"
assert_has "T28 the non-empty regex landed" "'''^new\$'''" "$(cat "$TMP/t28.out")"

eval "$(sed -n "/^CLOSED_SHAPES=/,/'\$/p" "$SUT")"
TEMPLATE_TOML="$ROOT/templates/luna-second-brain/.gitleaks.toml"
shapes_missing_from() {
    local id re
    while IFS=$'\t' read -r id re; do
        grep -qF "'''$re'''" "$1" || printf '%s ' "$id"
    done <<<"$CLOSED_SHAPES"
}
assert_eq "T29 every closed shape is in the template allowlist" "" "$(shapes_missing_from "$TEMPLATE_TOML")"
grep -vF '[0-9a-f]{40}' "$TEMPLATE_TOML" >"$TMP/t29.toml"
assert_eq "T29 the drift check names a shape the toml lacks" "handover-token " "$(shapes_missing_from "$TMP/t29.toml")"

mkvault
before="$(head_sha)"
printf '#!/usr/bin/env bash\nfor f in $(cat list); do echo $f; done\n' >"$V/scripts/y.sh"
git -C "$V" add scripts/y.sh
printf '#!/usr/bin/env bash\necho fixed\n' >"$V/scripts/y.sh"
out="$(run_sut)"; rc=$?
assert_eq "T30 run exits 0" "0" "$rc"
assert_eq "T30 no commit" "$before" "$(head_sha)"
assert_has "T30 alert names the staged blob's refusal" "shellcheck scripts/y.sh:2" "$(sent)"
assert_not_has "T30 not reported as passing" "stall-but-pre-commit-passes" "$(sent)"
assert_has "T30 last-run.log keeps the hook's own output" "- hook id: shellcheck" "$(cat "$S/last-run.log" 2>/dev/null)"
assert_not_has "T30 last-run.log carries no source line" 'for f in' "$(cat "$S/last-run.log" 2>/dev/null)"
assert_eq "T30 the working tree is left as it was" "echo fixed" "$(sed -n 2p "$V/scripts/y.sh")"

mkvault
before="$(head_sha)"
printf '{"workers": []}' >"$V/data.json"
git -C "$V" add data.json
out="$(run_sut)"; rc=$?
assert_eq "T31 run exits 0" "0" "$rc"
assert_eq "T31 no commit" "$before" "$(head_sha)"
assert_has "T31 alert names the fixer and file" "end-of-file-fixer data.json" "$(sent)"
assert_not_has "T31 not reported as passing" "stall-but-pre-commit-passes" "$(sent)"
assert_has "T31 last-run.log keeps the fixer's output" "Fixing data.json" "$(cat "$S/last-run.log" 2>/dev/null)"
assert_eq "T31 the vault file is not rewritten (still no final newline)" '}' "$(tail -c 1 "$V/data.json")"
assert_eq "T31 the backlog is untouched" "data.json " "$(staged)"

mkvault
printf 'aws_key = "%s"\n' "$AWS_KEY" >"$V/notes.md"
git -C "$V" add notes.md
echo clean >"$V/notes.md"
out="$(run_sut)"
assert_has "T32 alert names the rule and staged file" "gitleaks aws-access-token notes.md:1" "$(sent)"
assert_has "T32 last-run.log keeps the hook's rule line" "RuleID:" "$(cat "$S/last-run.log" 2>/dev/null)"
assert_eq "T32 no state file carries the secret" "" "$(grep -rl "$AWS_KEY" "$S" "$TMP/home" 2>/dev/null)"
assert_not_has "T32 run output never carries the secret" "$AWS_KEY" "$out"

mkvault
mkdir -p "$S"; echo "alert gitleaks gitleaks no-file-reported" >"$S/last-run.log"
echo note >"$V/notes.md"
git -C "$V" add notes.md
out="$(run_sut)"
assert_has "T33 alerts the passing stall" "stall-but-pre-commit-passes" "$(sent)"
assert_has "T33 last-run.log is rewritten with the hook output" "--- hook output" "$(cat "$S/last-run.log" 2>/dev/null)"
assert_not_has "T33 the stale log is replaced" "no-file-reported" "$(cat "$S/last-run.log" 2>/dev/null)"

mkvault
printf '#!/usr/bin/env bash\nLine: src-sentinel-34 $1\n' >"$V/scripts/z.sh"
git -C "$V" add scripts/z.sh
out="$(run_sut)"
assert_has "T34 alert names the refusal" "shellcheck scripts/z.sh:2" "$(sent)"
assert_has "T34 last-run.log keeps the location line" "In scripts/z.sh line 2:" "$(cat "$S/last-run.log" 2>/dev/null)"
assert_not_has "T34 last-run.log carries no source line" "src-sentinel-34" "$(cat "$S/last-run.log" 2>/dev/null)"

mkvault
printf 'aws_key = "%s"\n' "$AWS_KEY" >"$V/notes.md"
git -C "$V" add notes.md
printf "paths = ['''notes\\\\.md''']\n" >>"$V/.gitleaks.toml"
out="$(run_sut)"
assert_has "T35 alert names the rule the staged config refused" "gitleaks aws-access-token notes.md:1" "$(sent)"

mkvault
before="$(head_sha)"
mkdir -p "$V/handovers/u/himmel/.focus-stage.bBmrmZ/snap"
printf '{"data": 1}' >"$V/handovers/u/himmel/.focus-stage.bBmrmZ/snap/graphql.json"
git -C "$V" add handovers
out="$(run_sut)"; rc=$?
assert_eq "T36 run exits 0" "0" "$rc"
assert_has "T36 the run names what it unstaged" "unstaged 1 focus-stage path" "$out"
assert_has "T36 a stall of stage paths alone ends ok" "ok (only focus-stage paths were staged)" "$out"
assert_eq "T36 no alert sent" "" "$(sent)"
assert_eq "T36 no commit, nothing staged" "$before :" "$(head_sha) :$(staged)"
assert_eq "T36 the stage file on disk is not touched" '{"data": 1}' "$(cat "$V/handovers/u/himmel/.focus-stage.bBmrmZ/snap/graphql.json")"

mkvault
mkdir -p "$V/handovers/u/himmel/.focus-stage.bBmrmZ/snap"
printf '{"data": 1}' >"$V/handovers/u/himmel/.focus-stage.bBmrmZ/snap/graphql.json"
printf '#!/usr/bin/env bash\nfor f in $(cat list); do echo $f; done\n' >"$V/handovers/x.sh"
git -C "$V" add handovers
out="$(run_sut)"; rc=$?
assert_eq "T37 run exits 0" "0" "$rc"
assert_has "T37 the remediation commit still lands" "remediate stall class shellcheck" "$(git -C "$V" log -1 --format=%s)"
assert_eq "T37 only the real backlog stays staged" "handovers/x.sh " "$(staged)"
assert_eq "T37 no alert sent" "" "$(sent)"

hook_full_rc() { (cd "$V" && git hook run pre-commit >/dev/null 2>&1); echo $?; }
mkvault
printf '{"workers": []}' >"$V/handovers/workers-TB-1.json"
git -C "$V" add handovers/workers-TB-1.json
blob_before="$(git -C "$V" ls-files -s handovers/workers-TB-1.json)"
assert_eq "T38 control: the unskipped hook refuses the staged blob before the run" "1" "$(hook_full_rc)"
git -C "$V" checkout -q -- . 2>/dev/null; printf '{"workers": []}' >"$V/handovers/workers-TB-1.json"
out="$(run_sut)"; rc=$?
assert_eq "T38 run exits 0" "0" "$rc"
assert_has "T38 commit names the end-of-file-fixer class" "remediate stall class end-of-file-fixer" "$(git -C "$V" log -1 --format=%s)"
assert_eq "T38 commit holds ONLY the config" ".pre-commit-config.yaml " "$(head_files)"
assert_has "T38 end-of-file-fixer exclude covers handovers/ and keeps the old alternative" "exclude: '^handovers/|^\\.manifest\\.json\$'" "$(sed -n '/id: end-of-file-fixer/,/repo:/p' "$V/.pre-commit-config.yaml")"
assert_eq "T38 the staged blob is exactly what the sync staged" "$blob_before" "$(git -C "$V" ls-files -s handovers/workers-TB-1.json)"
assert_eq "T38 the unskipped hook now passes on the index" "0" "$(hook_full_rc)"
assert_eq "T38 no alert sent" "" "$(sent)"
git -C "$V" commit -q -m sync >/dev/null 2>&1; crc=$?
assert_eq "T38 the sync's own commit goes through the hook" "0" "$crc"
assert_eq "T38 the committed blob is the staged blob, byte for byte (no newline added)" "$(printf '%s' "$blob_before" | awk '{print $2}')" "$(git -C "$V" rev-parse HEAD:handovers/workers-TB-1.json)"

mkvault
before="$(head_sha)"; cfg_before="$(cat "$V/.pre-commit-config.yaml")"
printf '{"a": 1}' >"$V/handovers/workers-TB-2.json"; printf '{"b": 2}' >"$V/data.json"
git -C "$V" add handovers/workers-TB-2.json data.json
out="$(run_sut)"; rc=$?
assert_eq "T39 no commit" "$before" "$(head_sha)"
assert_eq "T39 config untouched" "$cfg_before" "$(cat "$V/.pre-commit-config.yaml")"
assert_has "T39 alert names the outside file" "end-of-file-fixer data.json" "$(sent)"

wrapper_hook() {
    printf '#!/usr/bin/env bash\ncd "$(git rev-parse --show-toplevel)" || exit 2\n%s\n' "$1" >"$V/.git/hooks/pre-commit"
    chmod +x "$V/.git/hooks/pre-commit"
}
WRAPPER_GL='gitleaks git --pre-commit --staged --redact --verbose --no-banner'
mkvault; wrapper_hook "$WRAPPER_GL"
printf -- '- 10:00 LIVE — release-token: `%s`\n' "$LOCK_TOKEN" >"$V/handovers/b.md"
git -C "$V" add handovers/b.md
assert_eq "T40 control: the wrapper's gitleaks refuses the staged token" "1" "$(cd "$V" && git hook run pre-commit >/dev/null 2>&1; echo $?)"
out="$(run_sut)"
assert_has "T40 a wrapper gitleaks finding of the closed shape is remediated" "remediate stall class gitleaks:handover-token" "$(git -C "$V" log -1 --format=%s)"
assert_not_has "T40 not reported as unclassified" "unclassified refusal" "$(sent)"

mkvault; wrapper_hook "$WRAPPER_GL"
before="$(head_sha)"; toml_before="$(cat "$V/.gitleaks.toml")"
printf 'aws_key = "%s"\n' "$AWS_KEY" >"$V/handovers/c.md"
git -C "$V" add handovers/c.md
out="$(run_sut)"
assert_eq "T41 no commit" "$before" "$(head_sha)"
assert_eq "T41 gitleaks config untouched" "$toml_before" "$(cat "$V/.gitleaks.toml")"
assert_has "T41 alert names rule, file and line" "gitleaks aws-access-token handovers/c.md:1" "$(sent)"
assert_not_has "T41 not reported as unclassified" "unclassified refusal" "$(sent)"
assert_not_has "T41 alert never carries the secret" "$AWS_KEY" "$(sent)"
assert_eq "T41 no state file carries the secret" "" "$(grep -rl "$AWS_KEY" "$S" "$TMP/home" 2>/dev/null)"
assert_eq "T41 control: the secret is still refused by the wrapper" "1" "$(cd "$V" && git hook run pre-commit >/dev/null 2>&1; echo $?)"

mkvault; wrapper_hook 'echo "error: gitleaks not found (baked path gone, none on PATH); refusing the commit." >&2; exit 1'
echo note >"$V/notes.md"; git -C "$V" add notes.md
out="$(run_sut)"
assert_has "T42 the alert carries the wrapper's message" "gitleaks not found" "$(sent)"
assert_has "T42 the alert carries the exit code" "rc=1" "$(sent)"
mkvault; wrapper_hook 'echo "something unexpected" ; exit 3'
echo note >"$V/notes.md"; git -C "$V" add notes.md
out="$(run_sut)"
assert_has "T42 a refusal with no message stays unclassified, with its exit code" "unclassified refusal rc=3" "$(sent)"

REAL_GIT="$(command -v git)"
backdate() { local t; t="$(date -d "@$(($(date +%s) - 7200))" +%Y%m%d%H%M.%S 2>/dev/null || date -r "$(($(date +%s) - 7200))" +%Y%m%d%H%M.%S)"; touch -t "$t" "$@"; }
run_ac() { LUNA_VAULT_AUTOCOMMIT=1 run_sut; }
mkshim() {
    mkdir -p "$TMP/shim"
    cat >"$TMP/shim/git" <<EOF
#!/usr/bin/env bash
case " \$* " in
    *" commit "*)
        if [ -n "\${SHIM_BEFORE_COMMIT:-}" ]; then "$REAL_GIT" "\$@" >/dev/null 2>&1; fi
        "$REAL_GIT" "\$@"; rc=\$?
        [ "\${SHIM_REMOTE_AFTER:-}" = commit ] && "$REAL_GIT" -C "\$SHIM_VAULT" remote add origin https://example.invalid/v.git
        exit \$rc ;;
    *" add "*)
        "$REAL_GIT" "\$@"; rc=\$?
        [ -z "\${SHIM_TOUCH:-}" ] || touch "\$SHIM_TOUCH"
        [ -z "\${SHIM_STAGE:-}" ] || "$REAL_GIT" -C "\$SHIM_VAULT" add -- "\$SHIM_STAGE"
        [ "\${SHIM_REMOTE_AFTER:-}" = add ] && "$REAL_GIT" -C "\$SHIM_VAULT" remote add origin https://example.invalid/v.git
        exit \$rc ;;
esac
exec "$REAL_GIT" "\$@"
EOF
    chmod +x "$TMP/shim/git"
}
run_shim() { PATH="$TMP/shim:$PATH" SHIM_VAULT="$V" run_ac; }
mkshim

mkvault
echo "a note" >"$V/note.md"; backdate "$V/note.md"
before="$(head_sha)"
out="$(run_ac)"; rc=$?
assert_eq "T43 opt-in on, local-only: exits 0" "0" "$rc"
assert_has "T43 the note is committed" "note.md" "$(head_files)"
assert_eq "T43 nothing left dirty" "" "$(git -C "$V" status --porcelain)"
assert_eq "T43 nothing staged" "" "$(staged)"
assert_eq "T43 no remote was added or pushed to" "" "$(git -C "$V" remote)"
assert_eq "T43 no alert sent" "" "$(sent)"
assert_eq "T43 the hooks ran (the fixture hook logs its fixer pass)" "yes" "$([ -f "$V/.git/fixer-ran.log" ] && echo yes || echo no)"

mkvault
mkdir -p "$V/.git/info"; : >"$V/.single-writer"; echo .single-writer >>"$V/.git/info/exclude"
echo "more" >>"$V/README.md"; backdate "$V/README.md"
doc_c3() { HOME="$TMP/home" LUNA_VAULT_PATH="$V" bash "$ROOT/scripts/himmel-doctor.sh" --root "$ROOT" --no-color --only C3 2>&1 | grep 'C3-luna'; }
assert_has "T44 control: C3 warns on the stale local-only note" "WARN C3-luna" "$(doc_c3)"
run_ac >/dev/null
assert_has "T44 after the opt-in commit, C3 reads OK" "OK   C3-luna" "$(doc_c3)"

mkvault
mv "$V" "$TMP/my vault"; V="$TMP/my vault"
mkdir -p "$V/.git/info"; : >"$V/.single-writer"; echo .single-writer >>"$V/.git/info/exclude"
echo "more" >>"$V/README.md"; backdate "$V/README.md"
doc_c3_fix() { HOME="$TMP/home" LUNA_VAULT_PATH="$V" bash "$ROOT/scripts/himmel-doctor.sh" --root "$ROOT" --no-color --only C3 2>&1 | grep -A3 'C3-luna'; }
assert_has "T44b the C3 arm command keeps a vault path with a space as one argument" "--vault $TMP/my\\ vault" "$(doc_c3_fix)"

mkvault
echo "a note" >"$V/note.md"; backdate "$V/note.md"; git -C "$V" remote add origin https://example.invalid/v.git
before="$(head_sha)"; out="$(run_ac)"
assert_eq "T45 a vault with a remote is untouched (no commit)" "$before" "$(head_sha)"
assert_eq "T45 the note is still dirty" "?? note.md" "$(git -C "$V" status --porcelain)"

mkvault
echo "a note" >"$V/note.md"; backdate "$V/note.md"; mkdir -p "$V/.obsidian/plugins/obsidian-github-sync"; echo x >"$V/.obsidian/plugins/obsidian-github-sync/main.js"
before="$(head_sha)"; out="$(run_ac)"
assert_eq "T46 a vault with a sync plugin is untouched (no commit)" "$before" "$(head_sha)"
assert_eq "T46 the note is still dirty" "?? .obsidian/ ?? note.md" "$(git -C "$V" status --porcelain | tr '\n' ' ' | sed 's/ $//')"

mkvault
echo "a note" >"$V/note.md"; backdate "$V/note.md"; mkdir -p "$V/.obsidian/plugins/obsidian-git"; echo x >"$V/.obsidian/plugins/obsidian-git/main.js"
before="$(head_sha)"; out="$(run_ac)"
assert_eq "T46b a vault with the obsidian-git plugin is untouched (no commit)" "$before" "$(head_sha)"

mkvault
echo "a note" >"$V/note.md"; backdate "$V/note.md"
before="$(head_sha)"; out="$(run_sut)"
assert_eq "T47 opt-in off: untouched (no commit)" "$before" "$(head_sha)"
assert_eq "T47 the note is still dirty" "?? note.md" "$(git -C "$V" status --porcelain)"

mkvault
echo "a note" >"$V/note.md"; backdate "$V/note.md"; : >"$V/.git/index.lock"
before="$(head_sha)"; out="$(run_ac)"
assert_eq "T48 index.lock present: untouched (no commit)" "$before" "$(head_sha)"
assert_has "T48 reports busy" "busy" "$out"
rm -f "$V/.git/index.lock"

mkvault
echo "log" >"$V/handovers/a.md"; backdate "$V/handovers/a.md"
before="$(head_sha)"; out="$(run_ac)"; rc=$?
assert_eq "T49 only handovers/ dirty: exits 0" "0" "$rc"
assert_eq "T49 only handovers/ dirty: no commit" "$before" "$(head_sha)"
assert_eq "T49 handovers/ stays untracked" "?? handovers/" "$(git -C "$V" status --porcelain)"

mkvault
echo "a note" >"$V/note.md"; backdate "$V/note.md"
echo "fresh" >"$V/fresh.md"
mkdir -p "$V/scratch/.focus-stage.abc"; echo s >"$V/scratch/.focus-stage.abc/f.md"; backdate "$V/scratch/.focus-stage.abc/f.md"
out="$(run_ac)"
assert_eq "T50 only the quiet note is committed (fresh and focus-stage excluded)" "note.md " "$(head_files)"
assert_eq "T50 the fresh note and the focus-stage scratch stay dirty" "?? fresh.md ?? scratch/" "$(git -C "$V" status --porcelain | tr '\n' ' ' | sed 's/ $//')"
assert_eq "T50 nothing staged" "" "$(staged)"

mkvault
echo "a" >"$V/staged.md"; git -C "$V" add staged.md
echo "b" >"$V/other.md"; backdate "$V/other.md"
before="$(head_sha)"; out="$(run_ac)"
assert_eq "T51 something already staged: the auto-commit does not run" "$before" "$(head_sha)"
assert_eq "T51 the staged path is left staged, the other note unstaged" "staged.md " "$(staged)"

mkvault
printf 'one\n' >"$V/note.md"; printf 'two\n' >"$V/busy.md"; backdate "$V/note.md" "$V/busy.md"
out="$(SHIM_TOUCH="$V/busy.md" run_shim)"
assert_eq "T52 a note written mid-run is not committed" "note.md " "$(head_files)"
assert_eq "T52 that note stays dirty and unstaged" "?? busy.md" "$(git -C "$V" status --porcelain)"
assert_eq "T52 nothing staged" "" "$(staged)"

mkvault
echo "a note" >"$V/note.md"; backdate "$V/note.md"
out="$(SHIM_BEFORE_COMMIT=1 run_shim)"; rc=$?
assert_eq "T53 a commit that finds nothing to commit is a success: exits 0" "0" "$rc"
assert_eq "T53 no alert sent" "" "$(sent)"
assert_not_has "T53 not reported as a refused commit" "refused" "$out"
assert_eq "T53 the note was committed by the other writer" "note.md " "$(head_files)"

mkvault
echo "a note" >"$V/note.md"; backdate "$V/note.md"
before="$(head_sha)"; out="$(SHIM_REMOTE_AFTER=add run_shim)"
assert_eq "T54 a remote that appears while staging stops the commit" "$before" "$(head_sha)"
assert_eq "T54 and the paths are unstaged again" "" "$(staged)"

mkvault
echo "a note" >"$V/note.md"; backdate "$V/note.md"
out="$(SHIM_REMOTE_AFTER=commit run_shim)"
assert_has "T55 a remote that appears during the commit raises an alert" "remote" "$(sent)"

mkvault
echo "a note" >"$V/note.md"; backdate "$V/note.md"
cp "$V/.git/hooks/pre-commit" "$TMP/hook.keep"
printf '#!/usr/bin/env bash\necho "refused by a hook" >&2\nexit 1\n' >"$V/.git/hooks/pre-commit"
before="$(head_sha)"; out="$(run_ac)"; rc=$?
assert_eq "T56 a hook-refused commit leaves HEAD alone" "$before" "$(head_sha)"
assert_eq "T56 and exits 0 (falls through to the stall handling)" "0" "$rc"
assert_has "T56 the existing stall handling alerts on the refusal" "refus" "$(sent)"

mkvault
echo "a note" >"$V/note.md"; backdate "$V/note.md"
echo "theirs" >"$V/theirs.md"
before="$(head_sha)"; out="$(SHIM_STAGE=theirs.md run_shim)"
assert_eq "T57 a path another writer stages before the commit: no auto-commit" "$before" "$(head_sha)"
assert_eq "T57 the other writer's path stays staged, ours is unstaged" "theirs.md " "$(staged)"
assert_has "T57 says why it skipped" "another writer is staging" "$out"

mkvault
echo "a note" >"$V/note.md"; backdate "$V/note.md"
cp "$V/.git/hooks/pre-commit" "$TMP/hook.keep"
printf '#!/usr/bin/env bash\necho "refused by a hook" >&2\nexit 1\n' >"$V/.git/hooks/pre-commit"
run_ac >/dev/null
assert_eq "T58 setup: the refused attempt leaves its note staged" "note.md " "$(staged)"
cp "$TMP/hook.keep" "$V/.git/hooks/pre-commit"
before="$(head_sha)"; out="$(run_ac)"; rc=$?
assert_eq "T58 a later run commits the notes a refused attempt left staged" "note.md " "$(head_files)"
assert_eq "T58 nothing is left staged" "" "$(staged)"
assert_eq "T58 exits 0" "0" "$rc"

mkvault
echo "a note" >"$V/note.md"; backdate "$V/note.md"
printf '#!/usr/bin/env bash\necho "refused by a hook" >&2\nexit 1\n' >"$V/.git/hooks/pre-commit"
run_ac >/dev/null
cp "$TMP/hook.keep" "$V/.git/hooks/pre-commit"
echo "theirs" >"$V/theirs.md"; git -C "$V" add theirs.md
before="$(head_sha)"; out="$(run_ac)"
assert_eq "T59 a path staged by another writer after the refusal: nothing is auto-committed" "$before" "$(head_sha)"
assert_eq "T59 both paths stay staged" "note.md theirs.md " "$(staged)"

mkvault
echo "theirs" >"$V/theirs.md"; git -C "$V" add theirs.md
before="$(head_sha)"; out="$(run_ac)"
assert_eq "T60 control: a path staged before any attempt is never auto-committed" "$before" "$(head_sha)"
assert_eq "T60 and stays staged" "theirs.md " "$(staged)"

mkvault
echo "a note" >"$V/note.md"; backdate "$V/note.md"
cp "$V/.git/hooks/pre-commit" "$TMP/hook.keep"
printf '#!/usr/bin/env bash\necho "refused by a hook" >&2\nexit 1\n' >"$V/.git/hooks/pre-commit"
run_ac >/dev/null; rc=$?
assert_eq "T61 setup: the refused run exits 0" "0" "$rc"
assert_eq "T61 setup: the refused note is staged" "note.md " "$(staged)"
assert_eq "T61 setup: the record holds exactly the staged entries" "$(want_rec)" "$(have_rec)"
cp "$TMP/hook.keep" "$V/.git/hooks/pre-commit"
git -C "$V" reset -q note.md; echo "someone else's edit" >"$V/note.md"; git -C "$V" add note.md
before="$(head_sha)"; out="$(run_ac)"
assert_eq "T61 the same path restaged with new content after the refusal: nothing is auto-committed" "$before" "$(head_sha)"
assert_eq "T61 the restaged note stays staged" "note.md " "$(staged)"

mkvault
echo "a note" >"$V/note.md"; backdate "$V/note.md"
cp "$V/.git/hooks/pre-commit" "$TMP/hook.keep"
printf '#!/usr/bin/env bash\necho "refused by a hook" >&2\nexit 1\n' >"$V/.git/hooks/pre-commit"
run_ac >/dev/null; rc=$?
assert_eq "T62 setup: the refused run exits 0" "0" "$rc"
assert_eq "T62 setup: the refused note is staged" "note.md " "$(staged)"
assert_eq "T62 setup: the record holds exactly the staged entries" "$(want_rec)" "$(have_rec)"
cp "$TMP/hook.keep" "$V/.git/hooks/pre-commit"
git -C "$V" commit -q -m "by hand"
echo "a later edit" >"$V/note.md"; git -C "$V" add note.md
before="$(head_sha)"; out="$(run_ac)"
assert_eq "T62 refusal, a hand commit, then a staged edit at the same path: nothing is auto-committed" "$before" "$(head_sha)"
assert_eq "T62 the edit stays staged" "note.md " "$(staged)"

mkvault
echo "a note" >"$V/note.md"; backdate "$V/note.md"
cp "$V/.git/hooks/pre-commit" "$TMP/hook.keep"
printf '#!/usr/bin/env bash\necho "refused by a hook" >&2\nexit 1\n' >"$V/.git/hooks/pre-commit"
run_ac >/dev/null; rc=$?
assert_eq "T63 setup: the refused run exits 0" "0" "$rc"
assert_eq "T63 setup: the refused note is staged" "note.md " "$(staged)"
assert_eq "T63 setup: the record holds exactly the staged entries" "$(want_rec)" "$(have_rec)"
cp "$TMP/hook.keep" "$V/.git/hooks/pre-commit"
seed="$(head_sha)"
git -C "$V" commit -q -m "by hand"
out="$(run_ac)"
assert_eq "T63 a run that finds the index empty clears the vault's record" "0" "$(find "$S" -maxdepth 1 -name "autocommit-owned*" | wc -l | tr -d ' ')"
git -C "$V" reset -q --soft "$seed"
out="$(run_ac)"
assert_eq "T63 the identical entries restaged later are not auto-committed" "$seed" "$(head_sha)"
assert_eq "T63 and stay staged" "note.md " "$(staged)"

mkvault
VA="$V"; SA="$S"
echo "a note" >"$V/note.md"; backdate "$V/note.md"
cp "$V/.git/hooks/pre-commit" "$TMP/hook.keep"
printf '#!/usr/bin/env bash\necho "refused by a hook" >&2\nexit 1\n' >"$V/.git/hooks/pre-commit"
run_ac >/dev/null
mkvault
S="$SA"
echo "a note" >"$V/note.md"; git -C "$V" add note.md
before="$(head_sha)"; out="$(run_ac)"
assert_eq "T64 a record from vault A never authorises a commit in vault B" "$before" "$(head_sha)"
assert_eq "T64 vault B keeps its staged note" "note.md " "$(staged)"
V="$VA"
cp "$TMP/hook.keep" "$V/.git/hooks/pre-commit"
out="$(run_ac)"
assert_eq "T64 control: vault A's own record still retries its own commit" "note.md " "$(head_files)"

mkvault
echo "a note" >"$V/note.md"; backdate "$V/note.md"
cp "$V/.git/hooks/pre-commit" "$TMP/hook.keep"
printf '#!/usr/bin/env bash\nmkdir -p handovers; echo {} >handovers/state.json; git add handovers/state.json\nexit 1\n' >"$V/.git/hooks/pre-commit"
run_ac >/dev/null; rc=$?
assert_eq "T65 setup: the refused run exits 0" "0" "$rc"
assert_eq "T65 setup: the hook left the handover entry staged" "handovers/state.json note.md " "$(staged)"
assert_eq "T65 a hook-staged excluded path leaves the refusal unowned" "0" "$(find "$S" -maxdepth 1 -name "autocommit-owned*" | wc -l | tr -d ' ')"
cp "$TMP/hook.keep" "$V/.git/hooks/pre-commit"
before="$(head_sha)"; out="$(run_ac)"; rc2=$?
assert_eq "T65 the run after the hook is fixed exits 0" "0" "$rc2"
assert_eq "T65 after the hook is fixed nothing is auto-committed" "$before" "$(head_sha)"
assert_eq "T65 the handover entry stays staged" "handovers/state.json note.md " "$(staged)"

lane_vault() {
    mkvault
    mkdir -p "$V/scripts/hooks" "$V/docs" "$V/.obsidian"
    cp "$ROOT/templates/luna-second-brain/scripts/hooks/check-pr-lane-staged.sh" "$V/scripts/hooks/"
    printf '  - repo: local\n    hooks:\n      - id: pr-lane-isolation\n' >>"$V/.pre-commit-config.yaml"
    git -C "$V" add -A
    GIT_COMMITTER_DATE="@$(($(date +%s) - 7200)) +0000" GIT_AUTHOR_DATE="@$(($(date +%s) - 7200)) +0000" \
        git -C "$V" commit -q -m lane
    cat >"$V/.git/hooks/pre-commit" <<'HOOK'
#!/usr/bin/env bash
if git diff --cached --name-only | grep -qE '^(docs/|\.obsidian/)'; then
    printf 'PR-lane isolation...Failed\n- hook id: pr-lane-isolation\n- exit code: 1\n'; exit 1
fi
exit 0
HOOK
    chmod +x "$V/.git/hooks/pre-commit"
}
lane_vault
echo "a note" >"$V/note.md"; echo d >"$V/docs/probe new.md"; echo '[]' >"$V/.obsidian/community-plugins.json"
backdate "$V/note.md" "$V/docs/probe new.md" "$V/.obsidian/community-plugins.json"
out="$(run_ac)"; rc=$?
assert_eq "T66 dirty PR-lane paths: exits 0" "0" "$rc"
assert_eq "T66 the commit holds the note only" "note.md " "$(head_files)"
assert_has "T66 the run names the docs path" "docs/probe new.md" "$out"
assert_has "T66 the run names the plugins file" ".obsidian/community-plugins.json" "$out"
assert_has "T66 the run says why" "PR lane" "$out"
assert_eq "T66 nothing is left staged" "" "$(staged)"
before="$(head_sha)"; out="$(run_ac)"
assert_eq "T66b only PR-lane paths dirty: no commit" "$before" "$(head_sha)"
assert_has "T66b they are still named" "docs/probe new.md" "$out"
lane_vault
printf 'one\ntwo\nthree\n' >"$V/moved.md"; git -C "$V" add moved.md
printf '#!/usr/bin/env bash\nexit 0\n' >"$TMP/allow-hook"
cp "$V/.git/hooks/pre-commit" "$TMP/lane-hook"; cp "$TMP/allow-hook" "$V/.git/hooks/pre-commit"
GIT_COMMITTER_DATE="@$(($(date +%s) - 7200)) +0000" git -C "$V" commit -q -m moved
cp "$TMP/lane-hook" "$V/.git/hooks/pre-commit"
mv "$V/moved.md" "$V/docs/moved.md"; echo "a note" >"$V/other.md"; backdate "$V/docs/moved.md" "$V/other.md"
run_ac >/dev/null
assert_eq "T66d a note moved into the PR lane: only the other note is committed" "other.md " "$(head_files)"
assert_eq "T66d the moved note is still tracked" "moved.md" "$(git -C "$V" ls-tree -r HEAD --name-only | grep '^moved\.md$')"
lane_vault
git -C "$V" switch -q -c side
echo d >"$V/docs/probe.md"; backdate "$V/docs/probe.md"
printf '#!/usr/bin/env bash\nexit 0\n' >"$V/.git/hooks/pre-commit"
run_ac >/dev/null
assert_eq "T66c control: off main a PR-lane path is committed" "docs/probe.md " "$(head_files)"

mkdir -p "$TMP/clock"
real_date="$(command -v date)"
cat >"$TMP/clock/date" <<SHIM
#!/usr/bin/env bash
if [ "\$*" = "+%s" ]; then cat "$TMP/clock/now"; else exec "$real_date" "\$@"; fi
SHIM
chmod +x "$TMP/clock/date"
"$real_date" +%s >"$TMP/clock/now"
PATH="$TMP/clock:$PATH"

mkvault
seen_of() { printf '%s/staged-seen.%s' "$S" "$(printf '%s' "$(cd "$V" && pwd -P)" | cksum | cut -d' ' -f1)"; }
seed_seen() {
    local t="$1" p; shift
    mkdir -p "$S"
    for p in "$@"; do printf '%s %s\0' "$t" "$p"; done >"$(seen_of)"
}
seen_time() {
    local rec
    while IFS= read -r -d '' rec; do
        [ "${rec#* }" != "$1" ] || { printf '%s' "${rec%% *}"; return 0; }
    done <"$(seen_of)"
    return 1
}
seen_count() { tr -cd '\0' <"$(seen_of)" | wc -c | tr -d ' '; }
ago() { echo $(($(date +%s) - $1 * 60)); }
other_commit() {
    echo "clip $2" >>"$V/$1"
    git -C "$V" add -- "$1"
    GIT_COMMITTER_DATE="@$2 +0000" GIT_AUTHOR_DATE="@$2 +0000" \
        git -C "$V" -c user.name=clipper commit -q --only -m "clip $2" -- "$1"
}

echo note >"$V/notes.md"; git -C "$V" add notes.md
other_commit clip.md "$(ago 0)"
seed_seen "$(ago 180)" notes.md
out="$(run_sut)"
assert_has "T67 a long-staged path beside a fresh commit of another path is a STALL" "vault-stall: STALL (1 staged, newest commit 0m old, 1 stuck, oldest 180m)" "$out"
assert_has "T67 the alert gives the age of the stuck path" "(1 staged, 180m)" "$(sent)"

mkvault
echo note >"$V/notes.md"; git -C "$V" add notes.md
other_commit clip.md "$(ago 0)"
start="$(date +%s)"
out="$(run_sut)"
assert_has "T68 control: the same vault seen for the first time is ok" "vault-stall: ok (1 staged, newest commit 0m old, 0 stuck)" "$out"
assert_eq "T68 the pass records the path at its own time" "yes" "$([ "$(seen_time notes.md)" -ge "$start" ] && echo yes || echo no)"
assert_eq "T68 the record holds that one path" "1" "$(seen_count)"

mkvault
mkdir -p "$V/wiki"; echo v0 >"$V/wiki/hot.md"; git -C "$V" add wiki/hot.md
GIT_COMMITTER_DATE="@$(ago 110)" git -C "$V" commit -q -m hot
healthy=""
for m in 100 85 70 55; do
    echo "v$m" >"$V/wiki/hot.md"; git -C "$V" add wiki/hot.md
    GIT_COMMITTER_DATE="@$(ago "$m")" git -C "$V" commit -q -m "sync $m"
    echo "w$m" >"$V/wiki/hot.md"; git -C "$V" add wiki/hot.md
    [ ! -f "$(seen_of)" ] || seed_seen "$(ago $((m + 15)))" wiki/hot.md
    other_commit clip.md "$(ago 1)"
    healthy="$healthy$(run_sut | grep -o 'vault-stall: [A-Za-z]*') "
done
assert_eq "T69 a note restaged at every pass of a vault whose sync commits is ok on every pass" \
    "vault-stall: ok vault-stall: ok vault-stall: ok vault-stall: ok " "$healthy"
assert_eq "T69 nothing was sent" "" "$(sent)$(inbox)"

mkvault
echo first >"$V/notes.md"; git -C "$V" add notes.md
GIT_COMMITTER_DATE="@$(ago 110)" git -C "$V" commit -q -m first
git -C "$V" switch -q -c other; echo theirs >"$V/notes.md"; git -C "$V" add notes.md
GIT_COMMITTER_DATE="@$(ago 100)" git -C "$V" commit -q -m theirs
git -C "$V" switch -q -; echo ours >"$V/notes.md"; git -C "$V" add notes.md
GIT_COMMITTER_DATE="@$(ago 90)" git -C "$V" commit -q -m ours
git -C "$V" merge -q other >/dev/null 2>&1; echo both >"$V/notes.md"; git -C "$V" add notes.md
GIT_COMMITTER_DATE="@$(ago 20)" git -C "$V" commit -q -m merged
echo later >"$V/notes.md"; git -C "$V" add notes.md
other_commit clip.md "$(ago 0)"
seed_seen "$(ago 40)" notes.md
assert_eq "T69 the fixture holds one merge commit" "1" "$(git -C "$V" log --merges --oneline | wc -l | tr -d ' ')"
assert_has "T69 a note that a merge commit held since then is not stuck" "0 stuck)" "$(run_sut)"

mkvault
echo note >"$V/notes.md"; git -C "$V" add notes.md
other_commit clip.md "$(ago 0)"
seed_seen "$(ago 180)" notes.md
git -C "$V" reset -q -- notes.md
run_sut >/dev/null
assert_eq "T70 an unstaged path leaves the record" "no" "$([ -f "$(seen_of)" ] && echo yes || echo no)"
git -C "$V" add notes.md
out="$(run_sut)"
assert_has "T70 staged again, it starts anew" "0 stuck)" "$out"

mkvault
echo note >"$V/notes.md"; git -C "$V" add notes.md
other_commit clip.md "$(ago 0)"
mkdir -p "$S"; printf '1700000000 notes.md' >"$(seen_of)"
out="$(run_sut)"; rc=$?
assert_eq "T71 a half-written record is no error" "0" "$rc"
assert_has "T71 and counts as nothing seen" "vault-stall: ok (1 staged" "$out"
assert_eq "T71 and is rewritten whole" "1" "$(seen_count)"
printf 'garbage\0\0x y\0' >"$(seen_of)"
out="$(run_sut)"
assert_has "T71 a garbled record counts as nothing seen" "0 stuck)" "$out"
mkvault
echo note >"$V/notes.md"; git -C "$V" add notes.md
mkdir -p "$S"; printf 'garbage' >"$(seen_of)"
out="$(run_sut)"
assert_has "T71 the old condition alone still says STALL with a broken record" "vault-stall: STALL (1 staged, newest commit 120m old, 0 stuck)" "$out"

mkvault
echo note >"$V/notes.md"; git -C "$V" add notes.md
other_commit clip.md "$(ago 0)"
out="$(run_sut --dry-run)"
assert_eq "T72 --dry-run leaves no record" "no" "$([ -f "$(seen_of)" ] && echo yes || echo no)"
seed_seen "$(ago 180)" notes.md
before_rec="$(cksum <"$(seen_of)")"
out="$(run_sut --dry-run)"
assert_has "T72 --dry-run reads the record" "vault-stall: STALL (1 staged, newest commit 0m old, 1 stuck" "$out"
assert_eq "T72 --dry-run leaves the record as it was" "$before_rec" "$(cksum <"$(seen_of)")"

mkvault
odd_a='a space.md'; odd_u='ümläut.md'; odd_n=$'line\nbreak.md'
for p in "$odd_a" "$odd_u" "$odd_n"; do echo n >"$V/$p"; git -C "$V" add -- "$p"; done
other_commit clip.md "$(ago 0)"
seed_seen "$(ago 60)" "$odd_a" "$odd_u" "$odd_n"
out="$(run_sut)"
assert_has "T73 a space, an umlaut and a line break are each found" "3 staged, newest commit 0m old, 3 stuck, oldest 60m)" "$out"
assert_eq "T73 the line-break path keeps its time" "yes" "$([ "$(seen_time "$odd_n")" -le "$(ago 60)" ] && echo yes || echo no)"
for p in "$odd_a" "$odd_u" "$odd_n"; do
    GIT_COMMITTER_DATE="@$(ago 1)" git -C "$V" -c core.hooksPath=/dev/null commit -q --only -m one -- "$p"
    echo again >>"$V/$p"; git -C "$V" add -- "$p"
done
out="$(run_sut)"
assert_has "T73 and each starts anew once a commit held it" "0 stuck)" "$out"

mkvault
git -C "$V" mv README.md MOVED.md
other_commit clip.md "$(ago 0)"
seed_seen "$(ago 60)" README.md MOVED.md
out="$(run_sut)"
assert_has "T74 a staged rename counts as two paths" "2 staged, newest commit 0m old, 2 stuck" "$out"

mkvault
printf '#!/usr/bin/env bash\nfor f in $(cat list); do echo $f; done\n' >"$V/handovers/x.sh"
git -C "$V" add handovers/x.sh
seed_seen "$(ago 180)" handovers/x.sh
out="$(run_sut)"
assert_has "T75 setup: the first pass repairs" "REMEDIATED shellcheck" "$out"
: >"$TMP/sent.log"
out="$(run_sut)"
assert_has "T75 a pass within the quiet time of its own repair is ok" "vault-stall: ok (1 staged" "$out"
assert_eq "T75 and raises no alert" "" "$(sent)"
awk -F'\t' -v t="$(ago 30)" 'BEGIN { OFS = "\t" } { $1 = t; print }' "$S/remediated.tsv" >"$TMP/t75.tsv" && cp "$TMP/t75.tsv" "$S/remediated.tsv"
other_commit clip.md "$(ago 0)"
out="$(run_sut)"
assert_has "T75 once the quiet time is over, a sync that had its turns is a STALL" "vault-stall: STALL (1 staged" "$out"

mkvault
base=$(($(date +%s) - 36000))
at() { echo $((base + ($1 * 60 + $2 - 947) * 60)); }
echo synced >"$V/sync.md"; git -C "$V" add sync.md
GIT_COMMITTER_DATE="@$(at 15 47) +0000" git -C "$V" commit -q -m "sync 15:47"
echo "aws_key = \"$AWS_KEY\"" >"$V/handovers/n.md"; echo note >"$V/notes.md"
git -C "$V" add handovers/n.md notes.md
timeline=""
for hm in "15 55" "16 00" "16 10" "16 15" "16 25" "16 30" "21 45"; do
    h="${hm% *}"; m="${hm#* }"
    case "$m" in 00 | 15 | 30 | 45) ;; *) other_commit clip.md "$(at "$h" "$m")"; continue ;; esac
    [ "$h" -lt 21 ] || other_commit clip.md "$(at 21 43)"
    at "$h" "$m" >"$TMP/clock/now"
    timeline="$timeline$h:$m $(run_sut | grep -m1 -oE 'vault-stall: (ok|STALL)' | cut -d' ' -f2); "
done
assert_eq "T76 the 2026-11-21 times: sync last at 15:47, other commits landing, STALL at the 16:30 pass" \
    "16:00 ok; 16:15 ok; 16:30 STALL; 21:45 STALL; " "$timeline"
"$real_date" +%s >"$TMP/clock/now"

checked_vault() {
    mkvault
    echo note >"$V/notes.md"; git -C "$V" add notes.md
    other_commit clip.md "$(ago 0)"
    seed_seen "$(ago 180)" notes.md
}
assert_unchecked() {
    assert_has "$1 is reported as not checked" "vault-stall: ALERT stuck-check-failed" "$2"
    assert_not_has "$1 is not ok" "vault-stall: ok" "$2"
    assert_not_has "$1 is no STALL" "vault-stall: STALL" "$2"
}

checked_vault
HOME="$TMP/home" CADENCE_ALERT_FILE="$TMP/alerts.log" CADENCE_ALERT_DEDUPE_DIR="$TMP/dedupe" CADENCE_ALERT_SEND_CMD="$TMP/sender.sh" \
    bash "$ROOT/scripts/luna/cadence-alert.sh" fail vault-stall "an earlier stall" >/dev/null 2>&1
mark="$(find "$TMP/dedupe" -type f)"
assert_eq "T77 setup: an alert stands" "yes" "$([ -f "$mark" ] && echo yes || echo no)"
out="$(TMPDIR="$TMP/nowhere" run_sut)"; rc=$?
assert_eq "T77 exits 0" "0" "$rc"
assert_unchecked "T77 a pass without a scratch folder" "$out"
assert_eq "T77 the alert still stands" "yes" "$([ -f "$mark" ] && echo yes || echo no)"

for what in tree commit; do
    mkvault
    echo note >"$V/notes.md"; git -C "$V" add notes.md
    GIT_COMMITTER_DATE="@$(ago 30) +0000" git -C "$V" commit -q -m sync
    obj="$(git -C "$V" rev-parse HEAD)"; [ "$what" = commit ] || obj="$(git -C "$V" rev-parse 'HEAD^{tree}')"
    echo again >"$V/notes.md"; git -C "$V" add notes.md
    other_commit clip.md "$(ago 0)"
    seed_seen "$(ago 60)" notes.md
    rm -f "$V/.git/objects/${obj:0:2}/${obj:2}"
    assert_unchecked "T78 a history with an unreadable $what" "$(run_sut)"
done

checked_vault
chmod 000 "$(seen_of)"
if [ -r "$(seen_of)" ]; then echo "SKIP T79 an unreadable record (this user reads every file)"; else
    assert_unchecked "T79 a record that cannot be read" "$(run_sut)"
    chmod 600 "$(seen_of)"
    assert_eq "T79 the record keeps the path's time" "$(ago 180)" "$(seen_time notes.md)"
fi

checked_vault
mkdir "$(seen_of).tmp"
assert_unchecked "T80 a record that cannot be written" "$(run_sut)"

mkvault
git -C "$V" checkout -q --orphan unborn
seed_seen "$(ago 180)" README.md
assert_has "T81 control: a branch without a commit is checked" "vault-stall: STALL (3 staged" "$(run_sut --dry-run)"

for rec in with without; do
    checked_vault
    [ "$rec" = with ] || rm -f "$(seen_of)"
    echo broken >"$V/.git/$(git -C "$V" symbolic-ref HEAD)"
    assert_unchecked "T84 a branch file that cannot be read, $rec a record" "$(run_sut)"
done

checked_vault
rm -f "$(seen_of)"; mkdir "$(seen_of)"
assert_unchecked "T85 a folder in the record's place" "$(run_sut)"

checked_vault
mkdir -p "$TMP/failbin"
printf '#!/bin/sh\n: >"%s"\nfor a; do [ "$a" != "%s" ] || exit 1; done\nexec %s "$@"\n' "$TMP/tail-used" "$(seen_of)" "$(command -v tail)" >"$TMP/failbin/tail"
chmod +x "$TMP/failbin/tail"
assert_has "T86 the record is read once, so no second reader can lose it" "1 stuck" "$(PATH="$TMP/failbin:$PATH" run_sut --dry-run)"
assert_eq "T86 setup: the stand-in tail ran" "yes" "$([ -e "$TMP/tail-used" ] && echo yes || echo no)"

checked_vault
printf '%s half a row' "$(ago 300)" >>"$(seen_of)"
printf '#!/bin/sh\ncase "$*" in *"-c 1 "*) exit 1 ;; esac\nexec %s "$@"\n' "$(command -v tail)" >"$TMP/failbin/tail"
assert_unchecked "T87 a record whose end cannot be read" "$(PATH="$TMP/failbin:$PATH" run_sut)"
rm -f "$TMP/failbin/tail"

checked_vault
rm -f "$(seen_of)"
printf '#!/bin/sh\ncase "$*" in *"HEAD^{commit}"* | *--git-path*) : >"%s"; exit 128 ;; esac\nexec %s "$@"\n' "$TMP/git-used" "$(command -v git)" >"$TMP/failbin/git"
chmod +x "$TMP/failbin/git"
assert_unchecked "T88 a Git folder that goes away after the index was read" "$(PATH="$TMP/failbin:$PATH" run_sut)"
assert_eq "T88 setup: the stand-in git refused" "yes" "$([ -e "$TMP/git-used" ] && echo yes || echo no)"
rm -f "$TMP/failbin/git"

mkvault
odd_a=$'\002a.md'; odd_b=$'\002b.md'
for p in "$odd_a" "$odd_b" notes.md; do echo n >"$V/$p"; git -C "$V" add -- "$p"; done
GIT_COMMITTER_DATE="@$(ago 30) +0000" git -C "$V" commit -q -m sync
echo again >"$V/notes.md"; git -C "$V" add notes.md
other_commit clip.md "$(ago 0)"
seed_seen "$(ago 60)" notes.md
assert_has "T82 names that start with 0x02 do not hide what their commit held" "vault-stall: ok (1 staged, newest commit 0m old, 0 stuck)" "$(run_sut)"

mkvault
echo note >"$V/notes.md"; git -C "$V" add notes.md
GIT_COMMITTER_DATE="@$(ago 30) +0000" git -C "$V" commit -q -m sync
echo again >"$V/notes.md"; git -C "$V" add notes.md
for m in 600 599 598 597 596 595 594; do other_commit clip.md "$(ago "$m")"; done
other_commit clip.md "$(ago 0)"
seed_seen "$(ago 60)" notes.md
assert_has "T83 backdated commits do not hide an older commit that held the note" "vault-stall: ok (1 staged, newest commit 0m old, 0 stuck)" "$(run_sut)"

checked_vault
printf '%s\tshellcheck\t%s\n' "$(ago 600)" "$V" >"$S/remediated.tsv"
chmod 000 "$S/remediated.tsv"
if [ -r "$S/remediated.tsv" ]; then echo "SKIP T89 an unreadable repair record (this user reads every file)"; else
    assert_unchecked "T89 a repair record that cannot be read" "$(run_sut)"
fi
chmod 600 "$S/remediated.tsv"

standing_alert() {
    HOME="$TMP/home" CADENCE_ALERT_FILE="$TMP/alerts.log" CADENCE_ALERT_DEDUPE_DIR="$TMP/dedupe" CADENCE_ALERT_SEND_CMD="$TMP/sender.sh" \
        bash "$ROOT/scripts/luna/cadence-alert.sh" fail vault-stall "an earlier stall" >/dev/null 2>&1
    mark="$(find "$TMP/dedupe" -type f)"
}
stage_scratch="handovers/u/himmel/.focus-stage.bBmrmZ/s.json"
reads_vault() {
    checked_vault
    [ "$1" = alone ] || { mkdir -p "$V/${stage_scratch%/*}"; echo '{}' >"$V/$stage_scratch"; }
    standing_alert
}
stage_again() {
    git -C "$V" reset -q; git -C "$V" add notes.md
    [ ! -e "$V/$stage_scratch" ] || git -C "$V" add -f "$stage_scratch"
    seed_seen "$(ago 180)" notes.md
}
READ_TOOLS="git awk tr tail cksum cut mktemp date"
mkdir -p "$TMP/readbin"
for t in $READ_TOOLS; do
    cat >"$TMP/readbin/$t" <<SHIM
#!/usr/bin/env bash
i=1 n=$t
case "\$n \$*" in "git "*"diff --cached"*) n=index ;; esac
while ! { set -C; true >"\$READ_LOG/\$n.\$i"; } 2>/dev/null; do i=\$((i + 1)); done
if [ "\$FAIL_READ" = "\$n.\$i" ]; then exit 128; fi
exec "$(command -v "$t")" "\$@"
SHIM
    chmod +x "$TMP/readbin/$t"
done
run_failing() {
    rm -rf "$TMP/reads"; mkdir -p "$TMP/reads"
    READ_LOG="$TMP/reads" FAIL_READ="$1" PATH="$TMP/readbin:$PATH" run_sut
}
fail_each() {
    local r
    wrong="" tried=0
    for r in "$@"; do
        stage_again
        out="$(run_failing "$r")"; rc=$?
        tried=$((tried + 1))
        case "$rc $out" in 77\ * | *"vault-stall: ALERT "* | *"ERR vault-stall: "*) ;; *) wrong="$wrong$r raises no alert; " ;; esac
        case "$out" in *"vault-stall: ok"*) wrong="$wrong$r says ok; " ;; esac
        [ -f "$mark" ] || { wrong="$wrong$r clears the alert; "; standing_alert; }
    done
}

reads_vault alone; stage_again
out="$(run_failing none)"
assert_has "T90 control: with every read working the note is a STALL" "1 staged, newest commit 0m old, 1 stuck, oldest 180m)" "$out"
reads="$(find "$TMP/reads" -type f -name 'index.*' -exec basename {} \; | sort)"
# shellcheck disable=SC2086  # one word per read
fail_each $reads
assert_eq "T90 a failed read of the index never makes a stuck note ok or clears its alert" "" "$wrong"
assert_eq "T90 setup: the index was read" "yes" "$([ "$tried" -gt 0 ] && echo yes || echo no)"

reads_vault beside; stage_again
out="$(run_failing none)"
assert_has "T91 control: the focus-stage path is unstaged" "unstaged 1 focus-stage path" "$out"
assert_has "T91 control: and the note left is alerted" "stall-but-pre-commit-passes (1 staged, 180m)" "$out"
reads="$(find "$TMP/reads" -type f -exec basename {} \; | sort)"
# shellcheck disable=SC2086  # one word per tool
assert_eq "T91 setup: the pass reads through each of the tools" "$(printf '%s\n' index $READ_TOOLS | sort | tr '\n' ' ')" \
    "$(printf '%s\n' "$reads" | sed 's/\.[0-9]*$//' | sort -u | tr '\n' ' ')"
# shellcheck disable=SC2046  # one word per read
fail_each $(printf '%s\n' "$reads" | grep '^index')
assert_eq "T91 nor does one while focus-stage paths are unstaged" "" "$wrong"
# shellcheck disable=SC2046  # one word per read
fail_each $(printf '%s\n' "$reads" | grep -v '^index')
assert_eq "T92 nor does any other read of the pass, each failed alone" "" "$wrong"
echo "T92 tried $tried reads"
assert_eq "T93 no failed read turns a copy onto the filesystem root" "no" "$([ -e "$TMP/root-copy" ] && echo yes || echo no)"

mkvault
echo note >"$V/notes.md"; git -C "$V" add notes.md
other_commit clip.md "$(ago 0)"
mkdir -p "$V/${stage_scratch%/*}"; echo '{}' >"$V/$stage_scratch"; git -C "$V" add -f "$stage_scratch"
seed_seen "$(ago 180)" "$stage_scratch"
standing_alert; : >"$TMP/sent.log"; : >"$TMP/inbox.log"
out="$(run_sut)"
assert_has "T94 control: the only stuck path is unstaged" "unstaged 1 focus-stage path" "$out"
assert_has "T94 with no stuck path left the pass is ok" "vault-stall: ok (1 staged, newest commit 0m old, 0 stuck)" "$out"
assert_eq "T94 and nothing is sent" "" "$(sent)$(inbox)"
assert_eq "T94 and the earlier alert is cleared" "no" "$([ -f "$mark" ] && echo yes || echo no)"
assert_eq "T94 the note stays staged" "notes.md " "$(staged)"

run_refusing() {
    printf '#!/bin/sh\ncase "$*" in %s) exit 128 ;; esac\nexec %s "$@"\n' "$1" "$(command -v git)" >"$TMP/failbin/git"
    chmod +x "$TMP/failbin/git"
    PATH="$TMP/failbin:$PATH" run_sut
    rm -f "$TMP/failbin/git"
}

mkvault
echo note >"$V/notes.md"; git -C "$V" add notes.md
other_commit clip.md "$(ago 0)"
assert_unchecked "T95 a newest commit that cannot be read" "$(run_refusing '*"log -1 "*')"

mkvault
echo note >"$V/notes.md"; git -C "$V" add notes.md
GIT_COMMITTER_DATE="@$(ago 30) +0000" git -C "$V" commit -q -m sync
echo again >"$V/notes.md"; git -C "$V" add notes.md
other_commit clip.md "$(ago 0)"
seed_seen "$(ago 60)" notes.md
assert_has "T96 no second look at HEAD can skip the history" "1 staged, newest commit 0m old, 0 stuck)" "$(run_refusing '*"rev-parse -q --verify HEAD"')"

checked_vault
rm -f "$(seen_of)"
git -C "$V" pack-refs --all
assert_unchecked "T97 an unread newest commit on a packed branch" "$(run_refusing '*"log -1 "*')"

reads_vault beside; stage_again
out="$(run_refusing '*"diff --cached --name-only -z"')"
assert_has "T98 a failed read of the focus-stage paths is reported as not checked" "vault-stall: ALERT stuck-check-failed" "$out"
assert_not_has "T98 and the pass names no hook result" "stall-but-pre-commit-passes" "$out"
assert_eq "T98 the alert still stands" "yes" "$([ -f "$mark" ] && echo yes || echo no)"

mkvault
echo note >"$V/notes.md"; git -C "$V" add notes.md
t="$(ago 60)"
GIT_COMMITTER_DATE="@$t +0000" git -C "$V" commit -q -m sync
echo again >"$V/notes.md"; git -C "$V" add notes.md
other_commit clip.md "$(ago 0)"
seed_seen "$t" notes.md
assert_has "T99 a commit of the second the path was first seen does not restart it" "1 stuck, oldest 60m)" "$(run_sut)"

checked_vault
git -C "$V" reset -q
assert_has "T100 with nothing staged the history is not walked" "vault-stall: ok (0 staged" "$(run_refusing '*"--format=%ct %H"*')"

checked_vault
scratch=':(exclude)x/.focus-stage.abc/file.md'
mkdir -p "$V/${scratch%/*}"; echo scratch >"$V/$scratch"
git --literal-pathspecs -C "$V" add -f -- "$scratch" || exit 1
out="$(run_sut)"
assert_eq "T101 a focus-stage name with pathspec magic leaves the stuck note staged" "notes.md " "$(staged)"
assert_has "T101 the remaining note raises an alert" "vault-stall: ALERT stall-but-pre-commit-passes" "$out"
assert_not_has "T101 the stuck note is never called ok" "vault-stall: ok" "$out"

checked_vault
printf '#!/bin/sh\ncase "$*" in *"rev-parse --path-format=absolute --git-path hooks") exit 0 ;; esac\nexec %s "$@"\n' "$(command -v git)" >"$TMP/failbin/git"
chmod +x "$TMP/failbin/git"
out="$(PATH="$TMP/failbin:$PATH" run_sut)"
rm -f "$TMP/failbin/git"
assert_has "T102 an empty hooks path stops replay" "vault-stall: ALERT replay-failed (cannot find the hooks folder)" "$out"
assert_eq "T102 no copy from root was attempted" "no" "$([ -e "$TMP/root-copy" ] && echo yes || echo no)"

echo "----"
if [ "$FAILED" -eq 0 ]; then echo "PASS: vault-stall-cadence ($0)"; else echo "FAIL: vault-stall-cadence — $FAILED failed ($0)" >&2; exit 1; fi
