#!/usr/bin/env bash
# evidence: An update check with only a backup cleanup owed reads env_migration up-to-date on one line, and a key still to move reads pending with the plan (https://github.com/yotamleo-org/Himmel).
# verify: fix
# mutate: scripts/himmel-update.sh::DETAIL_env_migration="nothing to move; backup cleanup owed"
# not-shown: the real migrator and a real secret store (the check runs a stand-in for the migrator)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
repo="$PWD"
. scripts/lib/prim.sh || fail "no prim.sh"
TMP="$(tmpdir)" || fail "no scratch dir"
trap 'rm -rf "$TMP"' EXIT
export HOME="$TMP/home" USERPROFILE='' CLAUDE_CONFIG_DIR="$TMP/claude" HERMES_HOME="$TMP/hermes"
none="$TMP/none"
export HIMMELCTL_CACHE_DIR="$TMP/cache"
export CODEX_BIN="$none" CLAUDE_BIN="$none"
export HIMMEL_UPDATE_CLAUDE_BIN="$none"
unset "${!HIMMEL_UPDATE_CH@}" "${!HIMMEL_UPDATE_L@}" "${!HIMMEL_UPDATE_V@}"
mkdir -p "$HOME" "$CLAUDE_CONFIG_DIR" "$HIMMELCTL_CACHE_DIR"

export SCRIPT="$repo/scripts/himmel-update.sh"
. scripts/lib/himmel-update-fixtures.sh || fail "no fixtures at this ref"
make_repo_channel
co="$CHECKOUT_DIR"
mkdir -p "$co/scripts/setup"
cat > "$co/scripts/setup/migrate-env.sh" <<'STUB'
if [ "$ENV_STUB_MODE" = owed ]; then
    echo "scrub only: 2 backup file(s) hold secret lines whose value matches the stored item; the scrub drops only those."
    echo "dry run: nothing written."
    echo "migrate-env: WARN config backup X keeps a line for STUB_NAME"
else
    echo "  STUB_OWNED_KEY  behaviour  -> himmel.conf"
    echo "dry run: nothing written."
fi
STUB

step() {
    ENV_STUB_MODE="$1" bash "$co/scripts/himmel-update.sh" --check --no-color 2>&1 \
        | grep -E 'backup cleanup owed:|WARN config backup|STUB_OWNED_KEY|^ +env_migration '
}

echo "1. only a cleanup is owed"
out="$(step owed)"
printf '%s\n' "${out//"$co"/<checkout>}"
case "$out" in *"env_migration  up-to-date"*) ;; *) fail "an owed cleanup did not read up-to-date" ;; esac
case "$out" in *"backup cleanup owed: 2 file(s)"*) ;; *) fail "the cleanup line is missing" ;; esac
case "$out" in *"bash $co/scripts/setup/migrate-env.sh -y"*) ;; *) fail "the command does not name the checkout in full" ;; esac
case "$out" in *"WARN config backup"*) fail "the warning list was printed" ;; esac

echo "2. an owned key still has to move"
out="$(step move)"
printf '%s\n' "$out"
case "$out" in *STUB_OWNED_KEY*"env_migration  pending"*) ;; *) fail "a key to move did not read pending with its plan" ;; esac
echo "EVIDENCE-CLAIM holds"
