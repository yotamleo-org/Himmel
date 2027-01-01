#!/usr/bin/env bash
# over-install-guest.sh -- GUEST side of the VM e2e over-install stage.
# Exit: 0 every assertion passed; 1 an assertion failed; 2 bad/missing inputs.
settings_hook_commands() {
  jq -r '[.hooks // {} | .[]? | .[]? | .hooks[]? | .command // empty] | .[]' "$1"
}

settings_dup_hooks() {
  settings_hook_commands "$1" | sort | uniq -c | awk '$1 > 1 { c = $1; $1 = ""; sub(/^ /, ""); print c, $0 }'
}

settings_hook_set_diff() {
  diff <(settings_hook_registrations "$1" | sort) <(settings_hook_registrations "$2" | sort) | grep -E '^[<>]' || true
}

settings_hook_registrations() {
  jq -r '.hooks // {} | to_entries[] | .key as $e | .value[]? | (.matcher // "") as $m | .hooks[]? | [$e, $m, (.command // "")] | @tsv' "$1"
}

status_red_count() {
  sed -n 's/.*[^0-9]\([0-9][0-9]*\) red, .*/\1/p;s/^\([0-9][0-9]*\) red, .*/\1/p' <<<"$1" | head -1
}

status_red_rows() {
  grep -E '^(red|RED)\b|\bred\b.*:' <<<"$1" | grep -Ev '[0-9]+ red,' || true
}

file_mode() { stat -c '%a' "$1"; }  # gnu-ok: the guest is Linux

sorted_keys_sha256() {
  # read-sink-ok: called only on the stage's own settings paths
  { jq -S . "$1" 2>/dev/null || cat "$1"; } | sha256sum | cut -d' ' -f1
}

[ "${BASH_SOURCE[0]}" = "$0" ] || return 0

set -uo pipefail

case "${1:-}" in
  -h|--help)
    cat <<'EOF'
over-install-guest.sh — guest-side VM e2e over-install verification stage.

WARNING: Meant only for a throwaway Linux VM guest (nothing checks that).
Deletes <work-dir>, ~/.himmel, ~/.claude/himmel, ~/.local/bin/himmelctl, and
~/.local/bin/himmelctl.js before extracting and installing.

Usage:
  bash scripts/vm/over-install-guest.sh [work-dir]

Arguments:
  work-dir  Working directory to reset and use (default: $HOME/over-install).
  -h, --help  Show this help and exit 0.

Environment:
  OVERINSTALL_BASE_TGZ      Required: path to base release git-archive tarball.
  OVERINSTALL_CAND_TGZ      Required: path to candidate tree git-archive tarball.
  OVERINSTALL_RED=dup-hook  Optional RED control: duplicates one hook entry after
                            over-install so the uniqueness assertion must fail.
  OVERINSTALL_DUMP_SETTINGS=1  Optional: dump generated project settings.json.

Behaviour:
  Installs the base tree with `--scope project`, configures a test secret and
  TICKET_ID_PATTERN, overlays the candidate tree (removing dropped files),
  re-installs, and asserts clean status, kept secret/mode 0600/rule/scope,
  non-duplicated hooks matching a fresh install, and idempotent re-install.
  Sourced (`BASH_SOURCE != $0`), defines only the pure helper functions.
  Final output line on exit 0/1 (and missing tarballs): `RESULT: N failure(s)`.

Exit codes:
  0  every assertion passed
  1  an assertion failed
  2  bad or missing inputs (tarballs, OVERINSTALL_RED, jq, or tar extract)
EOF
    exit 0 ;;
esac

fails=0
pass() { echo "PASS $1"; }
fail() { echo "FAIL $1"; fails=$((fails + 1)); }
note() { echo "NOTE $1"; }
verdict() { echo "RESULT: $fails failure(s)"; [ "$fails" -eq 0 ]; exit $?; }

WORK="${1:-$HOME/over-install}"
BASE_TGZ="${OVERINSTALL_BASE_TGZ:-}"
CAND_TGZ="${OVERINSTALL_CAND_TGZ:-}"
RED="${OVERINSTALL_RED:-}"
for f in "$BASE_TGZ" "$CAND_TGZ"; do
  if [ -z "$f" ] || [ ! -s "$f" ]; then
    echo "over-install-guest: OVERINSTALL_BASE_TGZ / OVERINSTALL_CAND_TGZ must name tarballs (got '$f')" >&2
    echo "RESULT: 1 failure(s)"; exit 2
  fi
done
case "$RED" in ''|dup-hook) ;; *) echo "over-install-guest: unknown OVERINSTALL_RED '$RED'" >&2; exit 2 ;; esac
command -v jq >/dev/null 2>&1 || { echo "over-install-guest: jq is required" >&2; exit 2; }

TREE="$WORK/hm"
PROJ="$WORK/proj"
CACHE="$HOME/.claude/himmel"
SECRET="over-install-throwaway-secret"
RULE='OVR-[0-9]+'

rm -rf "$WORK" "$HOME/.himmel" "$CACHE" "$HOME/.local/bin/himmelctl" "$HOME/.local/bin/himmelctl.js"
mkdir -p "$TREE" "$PROJ"
tar -xzf "$BASE_TGZ" -C "$TREE" || { echo "over-install-guest: cannot extract the base tree" >&2; exit 2; }
git -C "$PROJ" init -q -b main
git -C "$PROJ" -c user.email=ovr@example.invalid -c user.name=ovr commit -q --allow-empty -m init

ctl() {
  ( cd "$PROJ" && env -i HOME="$HOME" PATH="$HOME/.local/bin:/usr/local/bin:/usr/bin:/bin" \
      HIMMELCTL_CACHE_DIR="$CACHE" node "$TREE/scripts/himmelctl/bin.js" "$@" )
}

echo "==> 1. base install (the previous release's own installer)"
ctl install --scope project > "$WORK/install-base.log" 2>&1; rc=$?
if [ "$rc" -eq 0 ]; then pass "base install exits 0"; else fail "base install exits 0 (rc=$rc)"; tail -20 "$WORK/install-base.log"; verdict; fi

ENVF="$TREE/.env"
: > "$ENVF"
setv() { bash "$TREE/scripts/lib/set-env-var.sh" "$1" "$2" --env-file "$ENVF" >/dev/null; }
setv JIRA_API_TOKEN "$SECRET"
setv JIRA_BASE_URL https://over-install.invalid
setv JIRA_EMAIL ovr@example.invalid
setv JIRA_PROJECT_KEY OVR
setv TICKET_ID_PATTERN "$RULE"
note "base writer left $ENVF at mode $(file_mode "$ENVF") (installed fresh, no chmod)"
chmod 600 "$ENVF"

scope_before="$(ctl scope get 2>&1 | head -1)"
status_before="$(ctl status 2>&1)"
red_before="$(status_red_count "$status_before")"
note "base status: red=${red_before:-?} ; scope=$scope_before"

echo "==> 2. over-install (candidate tree over the base tree)"
tar -tzf "$BASE_TGZ" | sort > "$WORK/base.lst"
tar -tzf "$CAND_TGZ" | sort > "$WORK/cand.lst"
comm -23 "$WORK/base.lst" "$WORK/cand.lst" | grep -v '/$' | while IFS= read -r f; do rm -f "$TREE/$f"; done
tar -xzf "$CAND_TGZ" -C "$TREE" || { echo "over-install-guest: cannot extract the candidate tree" >&2; exit 2; }
ctl install --scope project --without-search > "$WORK/install-over.log" 2>&1; rc=$?
if [ "$rc" -eq 0 ]; then pass "over-install exits 0"; else fail "over-install exits 0 (rc=$rc)"; tail -20 "$WORK/install-over.log"; fi

SETTINGS="$PROJ/.claude/settings.json"

if [ "$RED" = "dup-hook" ]; then
  jq '(.hooks | to_entries[0]) as $e | .hooks[$e.key] += [$e.value[0]]' "$SETTINGS" > "$WORK/settings.dup" \
    && cp "$WORK/settings.dup" "$SETTINGS"
  note "RED control: duplicated one hook entry in $SETTINGS"
fi

if [ "${OVERINSTALL_DUMP_SETTINGS:-0}" = 1 ] && [ -s "$SETTINGS" ]; then
  echo "--- settings.json (project) ---"; jq . "$SETTINGS"; echo "--- end settings.json ---"
fi

echo "==> 3. assertions"
status_after="$(ctl status 2>&1)"
red_after="$(status_red_count "$status_after")"
if [ -z "$red_after" ]; then
  fail "status printed no summary line (cannot show 'no errors')"
elif [ "$red_after" -eq 0 ]; then
  pass "status has no red row (red=0)"
else
  fail "status has no red row (red=$red_after)"; status_red_rows "$status_after" | head -10
fi

if [ "$(grep -c "^JIRA_API_TOKEN=$SECRET\$" "$ENVF")" = 1 ]; then pass "secret still set"; else fail "secret still set"; fi
if [ "$(file_mode "$ENVF")" = 600 ]; then pass "secret file is mode 0600"; else fail "secret file is mode 0600 (is $(file_mode "$ENVF"))"; fi

# shellcheck disable=SC2016  # the bash -c body is single-quoted on purpose
rule_now="$( ( cd "$TREE" && env -i HOME="$HOME" PATH="$PATH" bash -c '. scripts/lib/load-dotenv.sh; load_dotenv TICKET_ID_PATTERN 2>/dev/null; printf %s "${TICKET_ID_PATTERN:-}"' ) )"
if [ "$rule_now" = "$RULE" ]; then pass "commit rule kept (TICKET_ID_PATTERN=$rule_now)"; else fail "commit rule kept (got '$rule_now', want '$RULE')"; fi

scope_after="$(ctl scope get 2>&1 | head -1)"
case "$scope_after" in *project*) scope_is_project=1 ;; *) scope_is_project=0 ;; esac
if [ "$scope_is_project" = 1 ] && [ "$scope_after" = "$scope_before" ]; then pass "project scope kept ($scope_after)"; else fail "project scope kept (before '$scope_before', after '$scope_after')"; fi

if [ ! -s "$SETTINGS" ]; then
  fail "settings hooks appear once each (no $SETTINGS)"
else
  n_hooks="$(settings_hook_commands "$SETTINGS" | wc -l)"
  dups="$(settings_dup_hooks "$SETTINGS")"
  if [ "$n_hooks" -gt 0 ] && [ -z "$dups" ]; then pass "settings hooks appear once each ($n_hooks hook commands)"
  else fail "settings hooks appear once each ($n_hooks hook commands; duplicated: ${dups:-none, but no hooks found})"; fi
  cp "$SETTINGS" "$WORK/settings.over"
fi

snap() { ( cd "$WORK" && find proj/.claude proj/scripts hm/.env "$HOME/.claude.json" "$HOME/.claude/settings.json" "$HOME/.himmel/himmel.conf" \
    -type f ! \( -path 'proj/.claude/settings*.json' ! -path 'proj/.claude/*/*' \) ! -path "$HOME/.claude/settings.json" -print0 2>/dev/null | sort -z | xargs -0 -r sha256sum
    for f in proj/.claude/settings*.json "$HOME/.claude/settings.json"; do
      [ ! -f "$f" ] || printf '%s  %s\n' "$(sorted_keys_sha256 "$f")" "$f"
    done
    # symlinks: path and target  # gnu-ok: the guest is Linux
    find proj/.claude proj/scripts "$HOME/.claude" -type l -printf '%p -> %l\n' 2>/dev/null | sort ); }
snap > "$WORK/snap-a.txt"
ctl install --scope project --without-search > "$WORK/install-again.log" 2>&1; rc=$?
snap > "$WORK/snap-b.txt"
if [ "$rc" -ne 0 ]; then fail "second install exits 0 (rc=$rc)"
elif diff "$WORK/snap-a.txt" "$WORK/snap-b.txt" > "$WORK/snap.diff"; then pass "second install is a no-op ($(wc -l < "$WORK/snap-a.txt") files unchanged)"
else fail "second install is a no-op"; head -10 "$WORK/snap.diff"; fi

PROJ2="$WORK/proj-fresh"
mkdir -p "$PROJ2" "$HOME/.t3"
{ command -v gitleaks && command -v shfmt; } >/dev/null 2>&1 || { sudo apt-get update && sudo apt-get install -y gitleaks shfmt; } >"$WORK/programs.log" 2>&1
git -C "$PROJ2" init -q -b main
git -C "$PROJ2" -c user.email=ovr@example.invalid -c user.name=ovr commit -q --allow-empty -m init
( cd "$PROJ2" && env -i HOME="$HOME" PATH="$HOME/.local/bin:/usr/local/bin:/usr/bin:/bin" \
    HIMMELCTL_CACHE_DIR="$CACHE" node "$TREE/scripts/himmelctl/bin.js" install --scope project --without-search ) > "$WORK/install-fresh.log" 2>&1; rc=$?
if [ "$rc" -eq 0 ]; then pass "fresh candidate install exits 0"; else fail "fresh candidate install exits 0 (rc=$rc)"; tail -20 "$WORK/install-fresh.log"; fi
FRESH_SETTINGS="$PROJ2/.claude/settings.json"
if [ -s "$FRESH_SETTINGS" ] && [ -s "$WORK/settings.over" ]; then
  hook_diff="$(settings_hook_set_diff "$FRESH_SETTINGS" "$WORK/settings.over")"
  if [ -z "$hook_diff" ]; then pass "settings hooks match a fresh candidate install"
  else fail "settings hooks match a fresh candidate install (diff vs fresh: $hook_diff)"; fi
else
  fail "settings hooks match a fresh candidate install (no fresh or over-install settings)"
fi

verdict
