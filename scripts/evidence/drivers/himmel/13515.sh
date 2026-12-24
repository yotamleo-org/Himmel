#!/usr/bin/env bash
# evidence: a review bundle from another station leaves that station's author entry out, so after the import the branch is still ready for the review gate here.
# verify: fix
# mutate: scripts/cr/claude-floor.mjs::if (EXCLUDED.has(o.kind)) return;
# not-shown: a second physical station, a whole critic round and the review gate itself; the driver asks model-family.cjs, which the gate reads, and the bundle signature is ed25519 (https://www.rfc-editor.org/rfc/rfc8032).
set -u

ROOT="${EVIDENCE_REPO:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../.." && pwd)}"
setup() { echo "EVIDENCE-SETUP $1"; exit 2; }
claim_fails() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
cd "$ROOT" || setup "checkout"

tmp="$(mktemp -d "${TMPDIR:?}/ev.XXXXXX")" || setup "scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$tmp"' EXIT
export HIMMEL_POLICY_FOLLOWS_HOME=1
branch="fix/demo-1-thing"
head="$(printf 'a%.0s' $(seq 40))"
floor="$PWD/scripts/cr/claude-floor.mjs"
ledger="$PWD/scripts/cr/ledger-append.sh"
family="$PWD/scripts/lib/model-family.cjs"
policy_dir() { HOME=$1 bash -c ". \"\$0\" && _himmel_policy_dir" "$PWD/scripts/lib/load-dotenv.sh"; }
git init -q "$tmp/repo" || setup "scratch repository"

station() {
    local dir
    mkdir -p "$tmp/$1/.config/himmel" || return 1
    dir="$(policy_dir "$tmp/$1")"
    [ -n "$dir" ] || return 1
    mkdir -p "$dir" || return 1
    printf '{"station":{"id":"%s"}}\n' "$1" > "$dir/config.json"
    node -e 'console.log(require("node:crypto").randomBytes(32).toString("hex"))' > "$tmp/$1/.config/himmel/go-hmac.key" || return 1
    at "$1" node "$floor" init-key >/dev/null
}
at() {
    local s="$1"; shift
    (cd "$tmp/repo" && HOME="$tmp/$s" CR_FLOOR_KEY_DIR="$tmp/$s/keys" CR_LEDGER="$tmp/$s/ledger.jsonl" "$@")
}
review_row() { at "$1" bash "$ledger" avail --branch "$branch" --head "$head" --model "$2" --status ok >/dev/null; }
author_row() {
    at "$1" bash "$ledger" lineage --branch "$branch" --kind-of model --family anthropic \
        --model claude-sonnet-5-6 --source t3:demo --actor launcher >/dev/null
}
authors() { at station-a node "$family" authors "$branch"; }

station station-a || setup "first station"
station station-b || setup "second station"
mkdir -p "$tmp/station-a/keys/trusted" || setup "trust folder"
cp "$tmp/station-b/keys/signing.pub" "$tmp/station-a/keys/trusted/station-b.pub" || setup "trusted key"
author_row station-a || setup "author entry here"
author_row station-b || setup "author entry there"
review_row station-b codex || setup "review row there"
[ "$(grep -c '"kind":"lineage"' "$tmp/station-b/ledger.jsonl")" = 1 ] || setup "the other station has no author entry"
case "$(authors)" in *'"ready":true'*) ;; *) setup "the branch is not ready before the import" ;; esac

at station-b node "$floor" bundle-export "$head" "$branch" "$tmp/station-b/ledger.jsonl" "$tmp/bundle" 2>/dev/null || claim_fails "the export refused"
at station-a node "$floor" bundle-import "$tmp/bundle" >/dev/null 2>"$tmp/err" || claim_fails "the import refused: $(cat "$tmp/err")"
grep -q '"model":"codex".*"station_id":"station-b"' "$tmp/station-a/ledger.jsonl" || claim_fails "the review row did not arrive"
after="$(authors)"
echo "authors after the import: $after"
case "$after" in *'"ready":true'*) ;; *) claim_fails "the other station's author entry holds the branch" ;; esac
echo "EVIDENCE-CLAIM holds"
