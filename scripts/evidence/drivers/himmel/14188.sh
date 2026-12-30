#!/usr/bin/env bash
# evidence: when the secret scan refuses a file, the vault autosync leaves exactly that file unstaged, commits and pushes the rest and alarms on every run; a scan that cannot run or whose report cannot be read commits nothing; a bare Himmel ticket number passes the scan and the same number with a tail does not.
# verify: fix
# not-shown: a real vault with the pre-commit framework, its cron run and its alarm sink; a plain git hook runs the scan here
# mutate: templates/luna-second-brain/scripts/vault-autosync.sh::_send_alert "vault-autosync STALL: the secret scan refused
set -u
umask 077

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
tpl="$(pwd -P)/templates/luna-second-brain"
[ -f "$tpl/scripts/vault-autosync.sh" ] || fail "no autosync script at this ref"
command -v gitleaks >/dev/null 2>&1 || fail "no gitleaks"

w="$(mktemp -d "${TMPDIR:?}/ev-14188.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
export HOME="$w" GIT_CONFIG_GLOBAL="$w/gitconfig"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t
export LUNA_VAULT_QUARANTINE_DIR="$w/quarantine"
: >"$GIT_CONFIG_GLOBAL"
v="$w/vault" bare="$w/bare.git" alerts="$w/alerts"
git init -q -b main "$v" || fail "no fixture vault"
git init -q --bare -b main "$bare" || fail "no fixture remote"
git -C "$v" remote add origin "$bare"
cp "$tpl/.gitleaks.toml" "$v/" || fail "no scan config at this ref"
printf '#!/bin/sh\nexec gitleaks git --pre-commit --staged --redact --no-banner\n' >"$v/.git/hooks/pre-commit"
# shellcheck disable=SC2016  # $1 expands when the sink runs
printf '#!/bin/sh\nprintf "%%s\\n" "$1" >>"%s"\n' "$alerts" >"$w/sink"
chmod +x "$v/.git/hooks/pre-commit" "$w/sink" || fail "no fixture hook"
printf 'seed\n' >"$v/seed.md"
git -C "$v" add -A || fail "no fixture seed"
git -C "$v" commit -q -m seed --no-verify || fail "no fixture seed"
git -C "$v" push -q origin main || fail "no fixture seed"

sync() { (cd "$v" && LUNA_VAULT_AUTOSYNC=1 LUNA_VAULT_ALERT_CMD="$w/sink" bash "$tpl/scripts/vault-autosync.sh") >"$w/run.log" 2>&1; }
alarms() { if [ -f "$alerts" ]; then wc -l <"$alerts" | tr -d ' '; else echo 0; fi; }
head_of() { git -C "$v" rev-parse HEAD; }
ever() { git -C "$v" log --all --format= --name-only -- "$1"; }
pushed() { [ "$(head_of)" = "$(git -C "$bare" rev-parse main)" ]; }

tok="ghp_HIMMELFIXTURE$(printf 'a1b2c3d4e5%.0s' 1 2 3 | cut -c1-23)"
printf 'note\n' >"$v/note.md"
printf 'x %s\n' "$tok" >"$v/leak.md"
rc=0; sync || rc=$?
[ "$(git -C "$v" ls-tree --name-only HEAD note.md)" = note.md ] || fail "the note beside the refused file was not committed"
pushed || fail "the commit was not pushed"
[ -z "$(ever leak.md)" ] || fail "the refused file is in a commit"
[ "$(git -C "$v" status --porcelain -- leak.md)" = "?? leak.md" ] || fail "the refused file is not left unstaged"
[ "$rc" = 1 ] || fail "a run that leaves a file out did not end with 1"
[ "$(alarms)" = 1 ] || fail "no alarm for the refused file"
echo "1. the refused file stays out, the rest is committed and pushed, one alarm"

sync
[ "$(alarms)" = 2 ] || fail "the next run did not alarm again"
echo "2. the next run alarms again"

mkdir "$w/stub" || fail "no scratch directory"
before="$(head_of)"
printf 'later\n' >"$v/later.md"
# shellcheck disable=SC2016  # the stubs expand their own arguments
for stub in 'exit 2' 'while [ $# -gt 0 ]; do [ "$1" != --report-path ] || : >"$2"; shift; done; exit 77'; do
    printf '#!/bin/sh\n%s\n' "$stub" >"$w/stub/gitleaks"
    chmod +x "$w/stub/gitleaks"
    PATH="$w/stub:$PATH" sync && fail "a run with a broken scan ended with 0"
    [ "$(head_of)" = "$before" ] || fail "a broken scan committed something"
done
echo "3. a scan that cannot run, or with an unreadable report, commits nothing"

rm -f "$v/leak.md"
tk="$(printf 'HIMMEL-%s' 130579)"
gen="$(printf 'a1b2c3d4e5f6%.0s' 1 2)"
printf 'api_key = %s\n' "$tk" >"$v/ticket.md"
printf 'api_key = %s-%s\n' "$tk" "$gen" >"$v/tail.md"
sync
[ "$(git -C "$v" ls-tree --name-only HEAD ticket.md)" = ticket.md ] || fail "a bare ticket number is refused"
[ -z "$(ever tail.md)" ] || fail "a ticket number with a tail passed the scan"
echo "4. a bare ticket number passes, the same with a tail is refused"
echo "EVIDENCE-CLAIM holds"
