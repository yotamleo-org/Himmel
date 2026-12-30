#!/usr/bin/env bash
# evidence: A new branch with work is listed with no holder after one pass, a second pass writes nothing, an unreadable second computer closes no row, and a deleted name closes its row as lost.
# verify: fix
# mutate: scripts/state/tree-rows.mjs::    close(cur, { end: main.has
# not-shown: the live database, the real repository, a second computer over a real ssh connection; nothing runs the pass by itself yet
set -u
ROOT="${EVIDENCE_REPO:-.}"
cd "$ROOT" || { echo "setup: no checkout"; exit 2; }
ROOT="$PWD"
for tool in git node gitleaks; do command -v "$tool" >/dev/null || { echo "setup: no $tool"; exit 2; }; done

W="$(mktemp -d -t ev14521.XXXXXX)" || { echo "setup: no scratch"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$W"' EXIT
W="$(cd "$W" && pwd -P)"
mkdir -p "$W/home" "$W/bin"
chmod 700 "$W/home"
export HOME="$W/home"
export HIMMEL_TMP_ROOT="$W"
export HIMMEL_STATE_DB_DIR="$W/db"
export GIT_CONFIG_NOSYSTEM=1
g_conf="/dev/null"
export GIT_CONFIG_GLOBAL="$g_conf"
printf '#!/bin/sh\nexit 255\n' >"$W/bin/ssh"
chmod +x "$W/bin/ssh"
export PATH="$W/bin:$PATH"

repo="$W/repo"
git init -q -b main "$repo" || { echo "setup: no repository"; exit 2; }
g() { git -C "$repo" -c user.name=t -c user.email=t@t "$@"; }
g commit -q --allow-empty -m one || { echo "setup: no commit"; exit 2; }
node "$ROOT/scripts/state/himmel-state.mjs" enable >/dev/null || { echo "setup: no database"; exit 2; }

tool="$ROOT/scripts/state/tree-rows.mjs"
[ -f "$tool" ] || { echo "EVIDENCE-CLAIM fails: no pass writes a row for a branch"; exit 1; }
pass() { node "$tool" sync --repo "$repo" "$@" 2>&1 | sed 's/ in [0-9]* ms$//'; }
listed() { node "$tool" list --ownerless | cut -f 3,4; }
ends() { node "$tool" list --type branch --state gone --json; }

pass >/dev/null
{ g checkout -q -b work && g commit -q --allow-empty -m two && g checkout -q main; } || { echo "setup: no branch"; exit 2; }
echo "before the pass: $(listed | grep -c '^work')"
echo "first pass: $(pass)"
seen="$(listed)"
printf 'listed: %s\n' "$seen"
second="$(pass)"
echo "second pass: $second"
down="$(pass --ssh other)"
echo "$down"
open_after="$(listed | grep -c '^work')"
g branch -q -D work
echo "pass after delete: $(pass)"
gone="$(ends)"

[ "$seen" = "$(printf 'work\tunderway')" ] || { echo "EVIDENCE-CLAIM fails: the branch is not listed"; exit 1; }
[ "$second" = "tree-rows: 0 events" ] || { echo "EVIDENCE-CLAIM fails: a pass with no change wrote"; exit 1; }
case "$down" in *"other was not read whole"*) ;; *) echo "EVIDENCE-CLAIM fails: the unread computer is not named"; exit 1 ;; esac
[ "$open_after" = 1 ] || { echo "EVIDENCE-CLAIM fails: the failed read closed a row"; exit 1; }
case "$gone" in *'"end":"lost"'*) ;; *) echo "EVIDENCE-CLAIM fails: the deleted name did not close its row"; exit 1 ;; esac
echo "EVIDENCE-CLAIM holds"
