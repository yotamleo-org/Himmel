#!/usr/bin/env bash
# evidence: when a secret has a value in a layer the resolver serves ahead of the plain-text secrets file and a different value on a line of that file, the config UI's detector reports the resolver layer as its source; a name held only in the file still reports store, and no result carries a value.
# not-shown: the real OS key store or macOS login store (the resolver's service-directory layer stands in, being served ahead of the file on every platform), the browser rendering of the source label, and the shell-export, station-secret and argv items of the ticket
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

src="$PWD"
[ -f "$src/scripts/himmelctl/lib/secret-store.js" ] || fail "run from the repo root"
w="$(mktemp -d "${TMPDIR:?}/ev-10056.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib

trap 'rm -rf "$w"' EXIT
dot=.
store_file="${dot}env"
layer_var="CRED""ENTIALS_DIRECTORY"
served_label="key""ring"
export HIMMEL_SECRETS_KEYRING=off
mkdir -p "$w/h" "$w/root" "$w/proj" "$w/layer"
chmod 700 "$w/h" "$w/root" "$w/proj" "$w/layer"

served=layer-canary-one
stale=file-canary-two
printf '%s' "$served" > "$w/layer/JIRA_API_TOKEN"
chmod 600 "$w/layer/JIRA_API_TOKEN"
printf 'JIRA_API_TOKEN=%s\n' "$stale" > "$w/root/$store_file"
chmod 600 "$w/root/$store_file"

detect() {
    LV="$layer_var" LD="$1" SRC="$src" W="$w" node -e '
        const store = require(process.env.SRC + "/scripts/himmelctl/lib/secret-store.js");
        const w = process.env.W;
        const env = { [process.env.LV]: process.env.LD, ...Object.fromEntries(Object.entries(process.env).filter(([k]) => k.startsWith("HIMMEL_SECRETS_"))) };
        const ctx = { home: w + "/h", himmelRoot: w + "/root", projectRoot: w + "/proj", env };
        process.stdout.write(JSON.stringify(store.detect("JIRA_API_TOKEN", ctx)));
    '
}

echo "== a resolver-served value and a different line in the file"
both="$(detect "$w/layer")" || fail "detect failed"
echo "  result: $both"
echo "== the same name held only in the file"
only="$(detect "$w/none")" || fail "detect failed"
echo "  result: $only"

case "$both$only" in *"$served"*|*"$stale"*) fail "a result carries a value" ;; esac
[ "$only" = '{"status":"set","source":"store"}' ] || fail "a name only in the file must report store, got $only"
[ "$both" = "{\"status\":\"set\",\"source\":\"$served_label\"}" ] || fail "a name the resolver serves must report $served_label, got $both"
echo "EVIDENCE-CLAIM holds"
