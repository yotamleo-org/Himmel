#!/usr/bin/env bash
# evidence: A new branch with work is listed with no holder after one pass, a second pass writes nothing, an unreadable second computer closes no row, and a deleted name closes its row as lost.
# verify: fix
# mutate: scripts/state/tree-rows.mjs::    close(cur, { end: main.has
# not-shown: the live database, the real repository, a second computer over a real ssh connection; nothing runs the pass by itself yet
set -u -o pipefail
ROOT="${EVIDENCE_REPO:-.}"
cd "$ROOT" || { echo "setup: no checkout"; exit 2; }
ROOT="$PWD"
. "$ROOT/scripts/lib/git-clean.sh" || { echo "setup: no git-clean.sh"; exit 2; }
git_env_scrub
for tool in git node gitleaks; do command -v "$tool" >/dev/null || { echo "setup: no $tool"; exit 2; }; done

W="$(mktemp -d -t ev14521.XXXXXX)" || { echo "setup: no scratch"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$W"' EXIT
W="$(cd "$W" && pwd -P)"
mkdir -p "$W/home" "$W/bin" "$W/far"
chmod 700 "$W/home"
export HOME="$W/home"
export HIMMEL_TMP_ROOT="$W"
export HIMMEL_STATE_DB_DIR="$W/db"
export GIT_CONFIG_NOSYSTEM=1
g_conf="/dev/null"
export GIT_CONFIG_GLOBAL="$g_conf"
cat >"$W/bin/ssh" <<'STUB'
#!/usr/bin/env bash
[ ! -e "$HIMMEL_TMP_ROOT/ssh-down" ] || exit 255
cd "$HOME" && PATH="$HIMMEL_TMP_ROOT/far:$PATH" && export PATH && eval "${@: -1}"
STUB
cat >"$W/far/uname" <<'STUB'
#!/usr/bin/env bash
echo far-host
STUB
chmod +x "$W/far/uname"
chmod +x "$W/bin/ssh"
export PATH="$W/bin:$PATH"

repo="$W/repo"
git init -q -b main "$repo" || { echo "setup: no repository"; exit 2; }
g() { git -C "$repo" -c user.name=t -c user.email=t@t "$@"; }
g commit -q --allow-empty -m one || { echo "setup: no commit"; exit 2; }
node "$ROOT/scripts/state/himmel-state.mjs" enable >/dev/null || { echo "setup: no database"; exit 2; }

tool="$ROOT/scripts/state/tree-rows.mjs"
[ -f "$tool" ] || { echo "EVIDENCE-CLAIM fails: no pass writes a row for a branch"; exit 1; }
pass() { out="$(node "$tool" sync --repo "$repo" "$@" 2>&1)"; rc=$?; printf '%s\n' "$out" | sed 's/ in [0-9]* ms$//'; return "$rc"; }
listed() { node "$tool" list --ownerless --host "$(node -p 'require("os").hostname()')" | cut -f 3,4; }
remote() { node "$tool" list --type branch --host other | cut -f 3; }
ends() { node "$tool" list --type branch --state gone --json; }

pass >/dev/null
{ g checkout -q -b work && g commit -q --allow-empty -m two && g checkout -q main; } || { echo "setup: no branch"; exit 2; }
echo "before the pass: $(listed | grep -c '^work')"
echo "first pass: $(pass)"
seen="$(listed)"
printf 'listed: %s\n' "$seen"
second="$(pass)"
echo "second pass: $second"
pass --ssh other >/dev/null || { echo "EVIDENCE-CLAIM fails: the second computer was not read"; exit 1; }
[ "$(remote | grep -c '^work$')" = 1 ] || { echo "EVIDENCE-CLAIM fails: the second computer has no row"; exit 1; }
g branch -q -D work
: >"$W/ssh-down"
down="$(pass --ssh other)"
down_rc=$?
echo "$down"
open_after="$(remote | grep -c '^work$')"
rm -f "$W/ssh-down"
echo "pass after delete: $(pass)"
gone="$(ends)"

[ "$seen" = "$(printf 'work\tunderway')" ] || { echo "EVIDENCE-CLAIM fails: the branch is not listed"; exit 1; }
[ "$second" = "tree-rows: 0 events" ] || { echo "EVIDENCE-CLAIM fails: a pass with no change wrote"; exit 1; }
case "$down" in *"other was not read whole"*) ;; *) echo "EVIDENCE-CLAIM fails: the unread computer is not named"; exit 1 ;; esac
[ "$down_rc" = 1 ] || { echo "EVIDENCE-CLAIM fails: a failed read ends with 0"; exit 1; }
[ "$open_after" = 1 ] || { echo "EVIDENCE-CLAIM fails: the failed read closed a row"; exit 1; }
after="$(listed)" || { echo "EVIDENCE-CLAIM fails: the list could not be read"; exit 1; }
[ "$(grep -c '^work' <<<"$after")" = 0 ] || { echo "EVIDENCE-CLAIM fails: the deleted name is still listed"; exit 1; }
case "$gone" in *'"name":"work"'*'"end":"lost"'* | *'"end":"lost"'*'"name":"work"'*) ;; *) echo "EVIDENCE-CLAIM fails: the deleted name did not close its row"; exit 1 ;; esac
echo "EVIDENCE-CLAIM holds"
