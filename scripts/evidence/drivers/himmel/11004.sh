#!/usr/bin/env bash
# verify: feature
# evidence: on a scratch state database a question is stored as one row: asked twice it is the same row, a second claim is refused naming the holder, the answer is kept with who gave it, and a secret is refused and not stored
# mutate: scripts/state/db.mjs::if (same) { out = { id: same.id, existing: true }; return; }
# not-shown: a live station database, delivery, the switched migration, export and rebuild; the secret refusal needs gitleaks on the machine (https://github.com/gitleaks/gitleaks)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

command -v node >/dev/null 2>&1 || { echo "setup: no node"; exit 2; }
command -v gitleaks >/dev/null 2>&1 || { echo "setup: no gitleaks"; exit 2; }
. scripts/lib/prim.sh || { echo "setup: no prim.sh"; exit 2; }
w="$(tmpdir)" || { echo "setup: no scratch directory"; exit 2; }
trap 'rm -rf "$w"' EXIT
w="$(cd "$w" && pwd -P)" || { echo "setup: no scratch directory"; exit 2; }
mkdir "$w/home" || { echo "setup: no scratch home"; exit 2; }

state() { HOME="$w/home" HIMMEL_TMP_ROOT="$w" HIMMEL_STATE_DB_DIR="$w/state" node scripts/state/himmel-state.mjs "$@"; }
step() {
    local label="$1"; shift
    out="$(state "$@" 2>&1)"; rc=$?
    printf '  %s: rc=%s %s\n' "$label" "$rc" "$(printf '%s' "$out" | sed -E "s|$w/||g; s/[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:.]+Z/TIME/g")"
}

echo "ask, claim and answer one question on a scratch database"
step "enable" enable
ask='{"type":"question","actor":"asker-thread","role":"worker","level":1,"data":{"text":"which port?"}}'
step "ask" row open "$ask"
first="$out"
[ "$rc" = 0 ] || fail "there is no row to hold a question"
step "ask again" row open "$ask"
id="${first#*\"id\":\"}"; id="${id%%\"*}"
[ "$out" = "{\"id\":\"$id\",\"existing\":true}" ] || fail "the same question asked twice made a second row"
step "claim" row claim "{\"id\":\"$id\",\"actor\":\"first-thread\",\"role\":\"worker\"}"
[ "$rc" = 0 ] || fail "the first claim was refused"
step "second claim" row claim "{\"id\":\"$id\",\"actor\":\"second-thread\",\"role\":\"worker\"}"
[ "$rc" = 4 ] || fail "a second claim was not refused"
case "$out" in *"held by first-thread"*) ;; *) fail "the refusal does not name the holder" ;; esac
step "answer" row answer "{\"id\":\"$id\",\"actor\":\"first-thread\",\"role\":\"worker\",\"data\":{\"answer\":\"keep it\"}}"
[ "$rc" = 0 ] || fail "the answer was not stored"
token="ghp_$(printf 'a1B2c3D4e5F6%.0s' 1 2 3)"
step "secret" row open "{\"type\":\"question\",\"actor\":\"asker-thread\",\"role\":\"worker\",\"level\":1,\"data\":{\"text\":\"token $token\"}}"
[ "$rc" = 1 ] || fail "a secret was accepted"
case "$out" in *"looks like it holds a secret"*) ;; *) fail "the token was not refused as a secret" ;; esac
rows="$(state row list '{"type":"question"}' 2>&1)"
printf '%s' "$rows" | node -e 'for (const r of JSON.parse(require("fs").readFileSync(0, "utf8"))) console.log("  row", r.id, r.state, "asker", r.body.asker, "answer", JSON.stringify(r.body.answer), "by", r.body.answered_by)'|| fail "the rows could not be listed"
case "$rows" in *"$token"*) fail "the refused secret is in a row" ;; esac
case "$rows" in *'"answer":"keep it","answered_by":"first-thread"'*) ;; *) fail "the row does not keep the answer and who gave it" ;; esac
echo "EVIDENCE-CLAIM holds"
exit 0
