# shellcheck shell=bash
# shellcheck disable=SC2015,SC2154,SC2034 # sourced: the part sets repo_root and reads the BACKUP_SM, S3_BACKUP and BLK_* values the helpers set
# testlib-uninstall-provenance.sh -- the shared fixture of the test-uninstall-provenance*.sh family:
# scratch HOME + provenance dir per case, the fake claude, run_uninstall and the
# seed_* helpers, then the real-ledger tripwire in uninstall_prov_finish. Sourced, never run;
# the caller sets here, repo_root and lib first.
command -v jq >/dev/null 2>&1 || { echo "test-uninstall-provenance: jq required" >&2; exit 2; }
# shellcheck source=scripts/lib/provenance.sh
. "$lib/provenance.sh"
# shellcheck source=scripts/lib/provenance-identity.sh
. "$lib/provenance-identity.sh"

REAL_HOME="$HOME"
REAL_LEDGER="$REAL_HOME/.himmel/provenance.jsonl"
real_ledger_state() {
  if [ -f "$REAL_LEDGER" ]; then prov_sha_file "$REAL_LEDGER" 2>/dev/null || echo "ERROR-UNREADABLE"
  else echo "ABSENT"; fi
}
REAL_LEDGER_BEFORE=$(real_ledger_state)

TMPDIR="$(cd -P -- "${TMPDIR:-/tmp}" && pwd)" || exit 1; export TMPDIR
GIT_LEAK_PRE=""; for _p in /tmp/.git "${TMPDIR:-/tmp}/.git"; do [ -e "$_p" ] && GIT_LEAK_PRE="$GIT_LEAK_PRE $_p"; done
SUITE_TMP="$(mktemp -d "${TMPDIR:-/tmp}/uninstall-prov.XXXXXX")" || { echo "FAIL: mktemp" >&2; exit 1; } # prim-ok: moved verbatim from test-uninstall-provenance.sh; the suite never sources prim.sh
trap 'rm -rf "$SUITE_TMP"' EXIT

fails=0
failed_labels=""
check(){ [ "$2" = "$3" ] && echo "ok - $1" || { echo "FAIL - $1: [$2]!=[$3]"; failed_labels="$failed_labels
  $1"; fails=$((fails+1)); }; }

mkdir -p "$SUITE_TMP/bin"
FAKE_CLAUDE="$SUITE_TMP/bin/claude"
cat > "$FAKE_CLAUDE" <<'STUB_EOF'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >> "$CLAUDE_CALL_LOG"
json_list() {
    if [ ! -s "$1" ]; then echo '[]'
    else cat "$1"
    fi
}
case "$*" in
    'plugin list --json') [ "${STUB_LIST_FAIL:-}" != 1 ] || exit 1
        json_list "$STUB_PLUGINS_JSON" ;;
    'plugin marketplace list --json') json_list "$STUB_MARKETPLACES_JSON" ;;
    'plugin uninstall '* )
        [ "$#" -eq 5 ] && [ "$4" = '--scope' ] || exit 2
        jq --arg id "$3" --arg scope "$5" '[.[] | select(.id != $id or .scope != $scope)]' \
            "$STUB_PLUGINS_JSON" > "$STUB_PLUGINS_JSON.next"
        mv "$STUB_PLUGINS_JSON.next" "$STUB_PLUGINS_JSON"
        ;;
    'plugin marketplace remove '* )
        [ "$#" -eq 6 ] && [ "$5" = '--scope' ] || exit 2
        jq --arg name "$4" '[.[] | select(.name != $name)]' \
            "$STUB_MARKETPLACES_JSON" > "$STUB_MARKETPLACES_JSON.next"
        mv "$STUB_MARKETPLACES_JSON.next" "$STUB_MARKETPLACES_JSON"
        if [ -n "${STUB_SETTINGS_JSON:-}" ]; then
            jq --arg name "$4" 'del(.extraKnownMarketplaces[$name])
                | if env.STUB_SURVIVOR_EDIT == "1" then .extraKnownMarketplaces.himmel.source.path = "edited" else . end' \
                "$STUB_SETTINGS_JSON" > "$STUB_SETTINGS_JSON.next"
            mv "$STUB_SETTINGS_JSON.next" "$STUB_SETTINGS_JSON"
        fi
        ;;
    'plugin marketplace add '* )
        [ "$#" -eq 6 ] && [ "$5" = '--scope' ] || exit 2
        jq --arg name "himmel" '. + [{name: $name}]' \
            "$STUB_MARKETPLACES_JSON" > "$STUB_MARKETPLACES_JSON.next"
        mv "$STUB_MARKETPLACES_JSON.next" "$STUB_MARKETPLACES_JSON"
        ;;
    *) exit 2 ;;
esac
STUB_EOF
chmod 755 "$FAKE_CLAUDE"

FAKE_QMD="$SUITE_TMP/bin/qmd"
cat > "$FAKE_QMD" <<'QMD_STUB_EOF'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >> "${QMD_CALL_LOG:-/dev/null}"
case "$*" in
    'collection show '*)
        if [ -z "${QMD_STUB_SHOW_PATH:-}" ]; then
            echo "Collection not found: $3" >&2
            exit 1
        fi
        printf 'Collection: %s\n  Path:     %s\n  Pattern:  **/*.md\n' "$3" "$QMD_STUB_SHOW_PATH"
        exit 0 ;;
    'collection remove '*) exit 0 ;;
    *) exit 2 ;;
esac
QMD_STUB_EOF
chmod 755 "$FAKE_QMD"

FAKE_CRONTAB="$SUITE_TMP/bin/crontab"
cat > "$FAKE_CRONTAB" <<'CRONTAB_STUB_EOF'
#!/usr/bin/env bash
set -u
case "${1:-}" in
    -l)
        if [ -z "${CRONTAB_STATE_FILE:-}" ] || [ ! -f "$CRONTAB_STATE_FILE" ]; then
            echo "no crontab for tester" >&2
            exit 1
        fi
        cat "$CRONTAB_STATE_FILE" ;;
    -)
        [ -n "${CRONTAB_STATE_FILE:-}" ] || exit 1
        cat > "$CRONTAB_STATE_FILE" ;;
    *) exit 2 ;;
esac
CRONTAB_STUB_EOF
chmod 755 "$FAKE_CRONTAB"
printf '#!/usr/bin/env bash\nexit 0\n' > "$SUITE_TMP/bin/atq"
chmod 755 "$SUITE_TMP/bin/atq"

REAL_JQ="$(command -v jq)"
FAKE_JQ="$SUITE_TMP/bin/jq"
cat > "$FAKE_JQ" <<JQ_STUB_EOF
#!/usr/bin/env bash
set -u
if [ "\${RED53_FORCE_JQ_FAIL:-}" = "1" ]; then
    prev=""
    for a in "\$@"; do
        [ "\$prev" = "--argjson" ] && [ "\$a" = "havepath" ] && exit 1
        prev="\$a"
    done
fi
if [ "\${RED54_FORCE_JQ_FAIL:-}" = "1" ]; then
    for a in "\$@"; do
        case "\$a" in *ACME-3637-pu-json*) exit 5 ;; esac
    done
fi
exec "$REAL_JQ" "\$@"
JQ_STUB_EOF
chmod 755 "$FAKE_JQ"

new_case() {
  CASE_DIR="$(mktemp -d "$SUITE_TMP/case.XXXXXX")" || { echo "FAIL: mktemp CASE_DIR ($1)" >&2; exit 1; } # prim-ok: moved verbatim from test-uninstall-provenance.sh
  mkdir -p "$CASE_DIR/.claude" "$CASE_DIR/cwd" "$CASE_DIR/.himmel"
  export HOME="$CASE_DIR"
  export HIMMEL_PROVENANCE_DIR="$CASE_DIR/.himmel"
  unset CLAUDE_CONFIG_DIR
  CASE_SETTINGS="$HOME/.claude/settings.json"
  printf '{}\n' > "$CASE_SETTINGS"
  CASE_CLAUDE_LOG="$CASE_DIR/claude.log"; : > "$CASE_CLAUDE_LOG"
  CASE_PLUGINS_JSON="$CASE_DIR/plugins.json"; printf '[]\n' > "$CASE_PLUGINS_JSON"
  CASE_MARKETPLACES_JSON="$CASE_DIR/marketplaces.json"; printf '[]\n' > "$CASE_MARKETPLACES_JSON"
  unset CASE_QMD_FORK_DIR CASE_BUN_INSTALL
  unset CASE_QMD_COLLECTION_PATH
  unset CASE_CRONTAB_FILE STUB_SETTINGS_JSON STUB_SURVIVOR_EDIT STUB_LIST_FAIL
}

run_uninstall() {
  ( cd "$CASE_DIR/cwd" && \
    HIMMEL_USER_SETTINGS="$CASE_SETTINGS" \
    TELEGRAM_CHANNEL_DIR="${CASE_TG_DIR:-$HOME/.claude/channels/telegram}" BRIDGE_ROOT="${CASE_BRIDGE_DIR:-$HOME/.claude/handover/bridge}" \
    HIMMELCTL_CACHE_DIR="${CASE_CACHE_DIR:-$HOME/.claude/himmel}" \
    QMD_FORK_DIR="${CASE_QMD_FORK_DIR:-$CASE_DIR/no-qmd-fork}" \
    BUN_INSTALL="${CASE_BUN_INSTALL:-$CASE_DIR/no-bun}" \
    QMD_CALL_LOG="$CASE_DIR/qmd.log" \
    QMD_STUB_SHOW_PATH="${CASE_QMD_COLLECTION_PATH:-}" \
    CRONTAB_STATE_FILE="${CASE_CRONTAB_FILE:-$CASE_DIR/no-crontab}" \
    HIMMEL_PROVENANCE_DIR="$HIMMEL_PROVENANCE_DIR" \
    CLAUDE_CALL_LOG="$CASE_CLAUDE_LOG" STUB_PLUGINS_JSON="$CASE_PLUGINS_JSON" \
    STUB_MARKETPLACES_JSON="$CASE_MARKETPLACES_JSON" \
    PATH="$SUITE_TMP/bin:$PATH" \
    _run_uninstall_inner "$@" )
}

_run_uninstall_inner() {
  if [ -n "${RUN_TTY_ANSWER:-}" ]; then
    if script --version >/dev/null 2>&1; then
      printf '%s\n' "$RUN_TTY_ANSWER" \
        | script -qec "$(printf '%q ' bash "$repo_root/scripts/uninstall.sh" "$@")" /dev/null 2>&1
    else
      { sleep 3
        printf '%s\n' "$RUN_TTY_ANSWER" | while IFS= read -r _k || [ -n "$_k" ]; do printf '%s\n' "$_k"; sleep 1; done
        sleep 2
      } | script -q /dev/null bash "$repo_root/scripts/uninstall.sh" "$@" 2>&1
    fi
  else
    bash "$repo_root/scripts/uninstall.sh" "$@" </dev/null 2>&1
  fi
}

run_uninstall_fx() { export HIMMEL_UNINSTALL_REAL_HOME=1; run_uninstall "$@"; local rc=$?; unset HIMMEL_UNINSTALL_REAL_HOME; return "$rc"; }

run_uninstall_ask() {
  local RUN_TTY_ANSWER="y"$'\n'"$1"
  shift
  run_uninstall "$@"
}
KEPT_INDEX='kept: qmd-vault (your search index is never changed)'

_red_seed_git_fork() {
  local dir="$1" bare
  mkdir -p "$dir"
  git -C "$dir" init -q
  git -C "$dir" config user.email test@example.invalid
  git -C "$dir" config user.name "Test"
  printf 'node_modules/\ndist/\nnotes/\n' > "$dir/.gitignore"
  printf 'fork file\n' > "$dir/tracked.txt"
  git -C "$dir" add -A
  git -C "$dir" commit -q -m seed
  printf 'ok\n' > "$dir/.himmel-build-ok"
  bare="$dir.git-origin"
  git init -q --bare "$bare"
  git -C "$dir" remote add origin "$bare"
  git -C "$dir" push -q origin HEAD:refs/heads/main
}

_red38_seed() {
  new_case "$1"
  CASE_QMD_FORK_DIR="$CASE_DIR/.himmel/qmd-fork"
  _red_seed_git_fork "$CASE_QMD_FORK_DIR"
  ( prov_begin --writer install.sh -- "seed-$1" >/dev/null
    prov_record create file "$CASE_QMD_FORK_DIR/.himmel-build-ok" --pre-absent --post-file "$CASE_QMD_FORK_DIR/.himmel-build-ok" \
      --scope machine --class code --row qmd-fork --writer qmd-bin.sh --field preexisted=false >/dev/null
    prov_end ok >/dev/null )
}
_red38_there() { [ -e "$CASE_QMD_FORK_DIR" ] && echo yes || echo no; }
_red38_asked() { printf '%s\n' "$1" | grep -c 'Remove the qmd search tool himmel installed at'; }

seed_modified_unit() {
  local dest="$1" snap
  mkdir -p "$(dirname "$dest")"
  printf '#!/bin/sh\necho original-user-script\n' > "$dest"
  snap=$(mktemp "$SUITE_TMP/SNAPSM.XXXXXX") || exit 1; cp -p "$dest" "$snap"
  printf '#!/bin/sh\necho himmel-installed-script\n' > "$dest"
  ( prov_begin --writer adopt.sh -- seed-sm >/dev/null
    prov_record replace file "$dest" --scope project --class code --row adopter-scripts \
      --writer adopt.sh --pre-file "$snap" --backup --post-file "$dest" >/dev/null
    prov_end ok >/dev/null )
  rm -f "$snap"
  printf '#!/bin/sh\necho operator-edited-after-install\n' > "$dest"
  BACKUP_SM=$(find "$(prov_dir)/provenance-backups" -type f | head -n1)
}

seed_created_unit() {
  local dest="$1"
  mkdir -p "$(dirname "$dest")"
  printf '#!/bin/sh\necho himmel-created-script\n' > "$dest"
  ( prov_begin --writer adopt.sh -- seed-created >/dev/null
    prov_record create file "$dest" --scope project --class code --row adopter-scripts \
      --writer adopt.sh --pre-absent --post-file "$dest" >/dev/null
    prov_end ok >/dev/null )
  printf '#!/bin/sh\necho operator-edited-created-file\n' > "$dest"
}

BLK_TEMPLATE="$repo_root/docs/setup/user-scope-claude-md-template.md"
BLK_BEGIN='<!-- BEGIN HIMMEL:working-principles -->'
BLK_END='<!-- END HIMMEL:working-principles -->'
seed_block() {
  local target="$1"
  mkdir -p "$(dirname "$target")"
  [ $# -ge 2 ] && printf '%s' "$2" > "$target"
  ( . "$lib/user-claude-md.sh"
    prov_begin --writer adopt.sh -- seed-block >/dev/null
    wire_user_claude_md "$BLK_TEMPLATE" "$target" >/dev/null
    prov_end ok >/dev/null )
}
block_text() { sed -n "/$BLK_BEGIN/,/$BLK_END/p" "$BLK_TEMPLATE"; }
block_outcomes() {
  jq -r 'select(.kind=="block" and (.op=="removed" or .op=="kept" or .op=="failed")) | .op + ":" + .reason' \
    "$HIMMEL_PROVENANCE_DIR/provenance.jsonl" 2>/dev/null | tr '\n' ' ' | sed 's/ $//'
}
BLK_UNINSTALL_ARGS=(--yes --keep-telegram-state --skip-tasks --skip-plugins --skip-hooks)

seed_block_unrecorded() {
  local target="$1"
  mkdir -p "$(dirname "$target")"
  [ $# -ge 2 ] && printf '%s' "$2" > "$target"
  ( . "$lib/user-claude-md.sh"
    unset -f prov_record
    wire_user_claude_md "$BLK_TEMPLATE" "$target" >/dev/null )
}

seed_kept_file() {
  mkdir -p "$CASE_DIR/cwd/scripts"
  S3_DEST="$CASE_DIR/cwd/scripts/$1.sh"
  printf '#!/bin/sh\necho original-user-script\n' > "$S3_DEST"
  local snap; snap=$(mktemp "$SUITE_TMP/SNAP-$1.XXXXXX") || exit 1
  cp -p "$S3_DEST" "$snap"
  printf '#!/bin/sh\necho himmel-installed-script\n' > "$S3_DEST"
  ( prov_begin --writer adopt.sh -- "seed-$1" >/dev/null
    prov_record replace file "$S3_DEST" --scope project --class code --row adopter-scripts \
      --writer adopt.sh --pre-file "$snap" --backup --post-file "$S3_DEST" >/dev/null
    prov_end ok >/dev/null )
  rm -f "$snap"
  printf '#!/bin/sh\necho operator-edited-after-install\n' > "$S3_DEST"
  S3_BACKUP=$(find "$(prov_dir)/provenance-backups" -type f ! -name '*.ours' 2>/dev/null | head -n1)
}


uninstall_prov_finish() {
  echo "==== REAL-LEDGER TRIPWIRE ===="
  REAL_LEDGER_AFTER=$(real_ledger_state)
  check "tripwire: operator's real ~/.himmel/provenance.jsonl untouched by this suite" \
    "$REAL_LEDGER_AFTER" "$REAL_LEDGER_BEFORE"

  for _p in /tmp/.git "${TMPDIR:-/tmp}/.git"; do
    case " $GIT_LEAK_PRE " in *" $_p "*) continue ;; esac
    [ -e "$_p" ] && check "suite created $_p" present absent
  done

  [ "$fails" -eq 0 ] && echo "UNINSTALL-PROVENANCE ALL PASS" || { echo "failed checks:$failed_labels"; echo "$fails UNINSTALL-PROVENANCE FAILED"; exit 1; }
}
