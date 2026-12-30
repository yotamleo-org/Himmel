#!/usr/bin/env bash
# Promise: a save another program makes while install-plugins.sh computes a settings patch is kept, at every write site.
# A jq shim saves the file right after the installer computed its patch, so the race is deterministic.
set -uo pipefail

repo_root=$(git rev-parse --show-toplevel)
script="$repo_root/scripts/machine-setup/install-plugins.sh"
[ -f "$script" ] || { echo "FAIL: $script not found" >&2; exit 1; }
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not on PATH"; echo "$(basename "$0"): SKIPPED — 0 cases ran (jq not on PATH)"; exit 0; }
REAL_JQ=$(command -v jq)
REAL_MKDIR=$(command -v mkdir)
export REAL_JQ REAL_MKDIR

# shellcheck source=../lib/prim.sh
. "$repo_root/scripts/lib/prim.sh" || exit 1
TMP=$(tmpdir) || exit 1
trap 'rm -rf "$TMP"' EXIT
unset CLAUDE_CONFIG_DIR HIMMEL_RECONCILE_PLUGINS HIMMEL_PROVENANCE_IID

check() {
    if [ "$2" = "$3" ]; then echo "ok: $1"; else
        echo "FAIL: $1 — want '$2', got '$3'"
        [ ! -s "$CASE/out" ] || tail -15 "$CASE/out" | sed 's/^/    | /'
    fi
}

mkdir -p "$TMP/bin"
cat > "$TMP/bin/claude" <<'STUB'
#!/usr/bin/env bash
scope="" prev=""
for a in "$@"; do [ "$prev" != --scope ] || scope="$a"; prev="$a"; done
case "$scope" in
  user) f="$HOME/.claude/settings.json" ;;
  project) f="$PWD/.claude/settings.json" ;;
  local) f="$PWD/.claude/settings.local.json" ;;
esac
edit() { "$REAL_JQ" "$@" "$f" > "$f.cli" && cat "$f.cli" > "$f"; rm -f "$f.cli"; }
case "${1:-} ${2:-} ${3:-}" in
  "plugin list "*) printf '  %s\n' on@m1 od@m1 ;;
  "plugin marketplace add") edit --arg r "$4" '.extraKnownMarketplaces.m1 //= {source: {source: "github", repo: $r}}' ;;
  "plugin install "*) [ "$scope" != user ] || edit --arg k "$3" '.enabledPlugins[$k] = true' ;;
esac
exit 0
STUB
cat > "$TMP/bin/jq" <<'STUB'
#!/usr/bin/env bash
"$REAL_JQ" "$@"
rc=$?
[ -n "${RACE_MATCH:-}" ] || exit "$rc"
case "$*" in *"$RACE_MATCH"*) ;; *) exit "$rc" ;; esac
n=$(($(cat "$RACE_COUNT") + 1))
cat "$RACE_FILE.lock" > "$RACE_COUNT.lock-seen" 2>/dev/null
if [ -n "${RACE_STEAL:-}" ] && [ ! -e "$RACE_COUNT.stolen" ]; then echo "$RACE_STEAL" | tee "$RACE_COUNT.stolen" > "$RACE_FILE.lock"; fi
[ "$n" -le "$RACE_TIMES" ] || exit "$rc"
echo "$n" > "$RACE_COUNT"
"$REAL_JQ" --arg n "$n" "$RACE_EDIT" "$RACE_FILE" > "$RACE_FILE.other" && mv "$RACE_FILE.other" "$RACE_FILE"
exit "$rc"
STUB
cat > "$TMP/bin/mkdir" <<'STUB'
#!/usr/bin/env bash
"$REAL_MKDIR" "$@" || exit
if [ -n "${RACE_CREATE:-}" ] && [ ! -e "$RACE_CREATE" ]; then
  case "$*" in *"${RACE_CREATE%/*}") echo '{"theme":"created"}' > "$RACE_CREATE" ;; esac
fi
STUB
chmod +x "$TMP/bin/claude" "$TMP/bin/jq" "$TMP/bin/mkdir"

TEMPLATE="$TMP/template.json"
cat > "$TEMPLATE" <<'JSON'
{
  "enabledPlugins": { "on@m1": true, "od@m1": false },
  "onDemandPlugins": { "od@m1": { "neededBy": "a test" } },
  "extraKnownMarketplaces": { "m1": { "source": { "source": "github", "repo": "a/m1" }, "autoUpdate": true } }
}
JSON

pick_write_site() {
    ARGS="--scope project"; FILE="$CASE/proj/.claude/settings.json"
    case "$1" in
        autoupdate) ARGS="--scope local"; FILE="$CASE/proj/.claude/settings.local.json"
            MATCH=".extraKnownMarketplaces[\$n].autoUpdate"; LANDED='.extraKnownMarketplaces.m1.autoUpdate == true' ;;
        strip) ARGS="--scope project --strip-user-enable"; FILE="$CASE/home/.claude/settings.json"
            MATCH="reduce \$specs[]"; LANDED='has("enabledPlugins") | not' ;;
        ondemand) MATCH="\$nonoverride | map"; LANDED='.enabledPlugins["od@m1"] == false' ;;
        enable) MATCH="\$trueSpecs | map"; LANDED='.enabledPlugins["on@m1"] == true' ;;
    esac
}

new_case() {
    CASE="$TMP/$1"
    mkdir -p "$CASE/home/.claude" "$CASE/proj/.claude" || exit 1
    echo '{"theme":"start"}' > "$CASE/home/.claude/settings.json"
    echo '{"theme":"start"}' > "$CASE/proj/.claude/settings.json"
    echo '{"theme":"start"}' > "$CASE/proj/.claude/settings.local.json"
    echo 0 > "$CASE/count"
    RACE_CREATE="" STEAL="" TIMES=0 EDIT=".theme = \"other-\" + \$n"
}

install() {
    # shellcheck disable=SC2086
    (cd "$CASE/proj" && HOME="$CASE/home" HIMMEL_PROVENANCE_DIR="$CASE/provenance" PATH="$TMP/bin:$PATH" RACE_MATCH="$MATCH" RACE_FILE="$FILE" RACE_TIMES="$TIMES" \
        RACE_COUNT="$CASE/count" RACE_EDIT="$EDIT" RACE_CREATE="$RACE_CREATE" RACE_STEAL="$STEAL" \
        "$BASH" "$script" $ARGS --template "$TEMPLATE") > "$CASE/out" 2>&1
    rc=$?
}
value() { "$REAL_JQ" -r "$1" "$FILE"; }
litter() { find "$CASE/home/.claude" "$CASE/proj/.claude" -type f ! -name settings.json ! -name settings.local.json | wc -l | tr -d ' '; }

group_site() {
    local s="$1" want
    new_case "$s-quiet"; pick_write_site "$s"
    chmod 640 "$FILE"
    install
    check "$s, no other writer: exit" 0 "$rc"
    check "$s, no other writer: the patch landed" true "$(value "$LANDED")"
    check "$s, no other writer: the file mode is kept" 640 "$(stat -c %a "$FILE" 2>/dev/null || stat -f %Lp "$FILE")"
    check "$s, no other writer: the shared settings lock is held for the patch" yes \
        "$(grep -qx '[1-9][0-9]*' "$CASE/count.lock-seen" && echo yes || echo no)"

    new_case "$s-once"; pick_write_site "$s"; TIMES=1
    install
    check "$s, one save during the patch: the save happened" 1 "$(cat "$CASE/count")"
    check "$s, one save during the patch: exit" 0 "$rc"
    check "$s, one save during the patch: the other save is kept" other-1 "$(value .theme)"
    check "$s, one save during the patch: the patch landed too" true "$(value "$LANDED")"
    check "$s, one save during the patch: no temp or lock file is left" 0 "$(litter)"

    new_case "$s-storm"; pick_write_site "$s"; TIMES=99
    install
    check "$s, a save during every try: it gives up after 5" 5 "$(cat "$CASE/count")"
    check "$s, a save during every try: the last save is kept" other-5 "$(value .theme)"
    check "$s, a save during every try: nothing was patched" false "$(value "$LANDED")"
    check "$s, a save during every try: it says so" 1 "$(grep -c "kept changing while it was patched ($s, 5 attempts) — left unchanged" "$CASE/out")"
    want=1; [ "$s" != autoupdate ] || want=0
    check "$s, a save during every try: exit" "$want" "$rc"
    check "$s, a save during every try: no temp or lock file is left" 0 "$(litter)"
}

group_edits() {
    new_case key-set; pick_write_site autoupdate; TIMES=1 EDIT='.extraKnownMarketplaces.m1.autoUpdate = false'
    install
    check "autoUpdate turned off during the patch: exit" 0 "$rc"
    check "autoUpdate turned off during the patch: the other value is kept" false "$(value .extraKnownMarketplaces.m1.autoUpdate)"

    new_case key-gone; pick_write_site autoupdate; TIMES=1 EDIT='del(.extraKnownMarketplaces.m1)'
    install
    check "marketplace removed during the patch: exit" 0 "$rc"
    check "marketplace removed during the patch: it is not re-created" false "$(value '.extraKnownMarketplaces | has("m1")')"

    new_case strip-set; pick_write_site strip; TIMES=1 EDIT='.enabledPlugins["on@m1"] = false'
    install
    check "a plugin turned off during the strip: exit" 0 "$rc"
    check "a plugin turned off during the strip: the other value is kept" false "$(value '.enabledPlugins["on@m1"]')"
    check "a plugin turned off during the strip: the rest is stripped" false "$(value '.enabledPlugins | has("od@m1")')"

    new_case torn; pick_write_site enable; TIMES=1 EDIT='"not an object"'
    install
    check "the file stops being an object during the patch: exit" 1 "$rc"
    check "the file stops being an object during the patch: it is left as it is" '"not an object"' "$("$REAL_JQ" -c . "$FILE")"
}

group_create() {
    new_case create; pick_write_site strip
    rm -f "$CASE/proj/.claude/settings.json"
    RACE_CREATE="$CASE/proj/.claude/settings.json" MATCH=""
    install
    check "the shared file appears while it is being created: exit" 0 "$rc"
    FILE="$CASE/proj/.claude/settings.json"
    check "the shared file appears while it is being created: its content is kept" created "$(value .theme)"
    check "the shared file appears while it is being created: the patch landed too" true "$(value '.enabledPlugins["on@m1"]')"
}

group_locks() {
    new_case dead-lock; pick_write_site enable
    bash -c 'echo $$' > "$FILE.lock"
    install
    check "a lock left by a dead process: exit" 0 "$rc"
    check "a lock left by a dead process: the patch landed" true "$(value "$LANDED")"
    check "a lock left by a dead process: the lock is gone" 0 "$(litter)"

    new_case stolen-lock; pick_write_site enable
    STEAL=$(bash -c 'echo $$')
    install
    check "the lock is taken over during the patch: exit" 0 "$rc"
    check "the lock is taken over during the patch: it says so" 1 "$(grep -c "was taken over while" "$CASE/out")"
    check "the lock is taken over during the patch: the patch landed" true "$(value "$LANDED")"
    check "the lock is taken over during the patch: the lock is gone" 0 "$(litter)"
}

group_live_lock() {
    new_case live-lock; pick_write_site strip
    sleep 120 > /dev/null 2>&1 &
    holder=$!
    echo "$holder" > "$FILE.lock"
    install
    check "a lock held by a live process: exit" 1 "$rc"
    check "a lock held by a live process: nothing was patched" false "$(value "$LANDED")"
    check "a lock held by a live process: the holder keeps its lock" "$holder" "$(cat "$FILE.lock")"
    check "a lock held by a live process: it names the holder" 1 "$(grep -c "cannot take the settings lock $FILE.lock (held by pid $holder)" "$CASE/out")"
    kill "$holder" 2>/dev/null
}

groups="site:autoupdate site:strip site:ondemand site:enable edits create locks live-lock"
for g in $groups; do
    case "$g" in
        site:*) group_site "${g#site:}" ;;
        edits) group_edits ;;
        create) group_create ;;
        locks) group_locks ;;
        live-lock) group_live_lock ;;
    esac > "$TMP/$g.log" 2>&1 &
done
wait
for g in $groups; do cat "$TMP/$g.log"; done > "$TMP/all.log"
cat "$TMP/all.log"
ran=$(grep -cE '^(ok|FAIL): ' "$TMP/all.log")
failed=$(grep -c '^FAIL: ' "$TMP/all.log")

echo
if [ "$failed" -eq 0 ] && [ "$ran" -eq 83 ]; then echo "ALL PASS ($ran checks)"; exit 0; fi
echo "$failed FAILURE(S), $ran of 83 checks ran"
exit 1
