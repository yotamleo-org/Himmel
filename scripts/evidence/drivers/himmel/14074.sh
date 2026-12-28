#!/usr/bin/env bash
# billed-exempt: every grader binary is /bin/false and the query tool is never reached; no model is called
# evidence: Six script tools now refuse, skip or stop in cases they did not before: the fleet reaper, the judge folder helper, the calibration runner, the route tool, the repository scan and the rtk upgrader (https://github.com/yotamleo-org/Himmel).
# verify: fix
# mutate: scripts/codex/reap-mcp-fleet.sh::[ "$_rd_start" -ge "$_rd_started" ] 2>/dev/null || continue
# not-shown: the tweet enricher, which needs an installed package, the process listing of a real Mac, and a real package install (https://man7.org)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
repo="$(pwd -P)"
. scripts/lib/prim.sh || fail "no scripts/lib/prim.sh"
w="$(tmpdir)" || fail "no scratch folder"
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/bin" "$w/noproc" "$w/sessions" "$w/home" "$w/run" "$w/inst" || fail "cannot build the fixture"

bad=""
row() {
    echo "$1: $2"
    [ "$2" = yes ] || bad="$bad $1;"
}

got="$(bash -c '. scripts/codex/reap-mcp-fleet.sh; _reap_descendants "510 1 100
511 510 -" 510 200')" || fail "the reaper cannot be sourced"
r=no; [ -n "$got" ] || r=yes
row "a process of unknown age is not listed for the reaper" "$r"

REAL_CAT="$(command -v cat)" || fail "no cat"
export REAL_CAT
cat > "$w/noproc/cat" <<'STUB'
#!/bin/sh
case "$1" in /proc/*) exit 1 ;; esac
exec "$REAL_CAT" "$@"
STUB
cat > "$w/judges.sh" <<'STUB'
: > "$TMP_REAP_SESSIONS_DIR/$$.json"
bash "$1" 9830 >/dev/null 2>&1 || exit 9
bash -c ': > "$TMP_REAP_SESSIONS_DIR/$$.json"; bash "$1" 9830 >/dev/null 2>&1; echo $?; :' _ "$1"
:
STUB
chmod +x "$w/noproc/cat" || fail "cannot write the cat stub"
got="$(PATH="$w/noproc:$PATH" TMP_REAP_SESSIONS_DIR="$w/sessions" TMP_REAP_TMP_ROOT="$w/scratch" bash "$w/judges.sh" "$repo/scripts/judge-dir.sh")"
r=no; [ "$got" != 4 ] || r=yes
row "a second live judge is refused the same folder where /proc cannot be read" "$r"

printf '{"run_id":"fx","lane":"native","model":"claude-x","effort":"high","task":"t1","rep":1,"accept_ok":true}\n' > "$w/run/runs.jsonl"
off="/bin/false"
got="$(env -u HIMMEL_BILLED_OK LQ_CLAUDE_BIN="$off" LQ_OPENAI_API_BIN="$off" LQ_GEMINI_API_BIN="$off" LQ_PREFLIGHT="$off" \
    bash scripts/eval/lane-quality/run.sh calibration "$w/run" --auto-graders --subject claude --no-ledger 2>&1)"
case "$got" in *HIMMEL_BILLED_OK*) r=yes ;; *) r=no ;; esac
row "automatic graders ask for the billing confirmation" "$r"

r=yes
for missing in HIMMEL_OPENROUTER_OK HIMMEL_BILLED_OK; do
    case "$missing" in HIMMEL_OPENROUTER_OK) given=HIMMEL_BILLED_OK ;; *) given=HIMMEL_OPENROUTER_OK ;; esac
    got="$(printf '%s\n' '{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"route","arguments":{"query":"lock"}}}' \
        | env -u RETRIEVAL_EVAL_QMD_CMD -u "$missing" "$given=1" HOME="$w/home" QMD_URL=http://127.0.0.1:9 \
            python3 -I scripts/eval/retrieval-eval/answer-ab.py route-server --kind vec-rerank --repo "$repo" --retrieval-timeout 5 2>&1)"
    case "$got" in *"$missing"*) ;; *) r=no ;; esac
done
row "the route tool asks for both confirmations before a paid query" "$r"

ln -s "$repo/marketplace/plugins/obsidian-triage/tools/repo-security-scan.mjs" "$w/scan.mjs" || fail "cannot link the scan"
rc=0; got=$(node "$w/scan.mjs" 2>&1) || rc=$?
r=no; [ "$rc" -ne 1 ] || [ "$got" != "Usage: repo-security-scan.mjs <owner>/<repo>" ] || r=yes
row "the repository scan run through a link reads its arguments" "$r"

cat > "$w/bin/rtk" <<'STUB'
#!/bin/sh
case "$1" in --version) echo "rtk 0.43.0" ;; ls) exit 0 ;; *) exit 1 ;; esac
STUB
cat > "$w/bin/curl" <<'STUB'
#!/bin/sh
out="" url=""
while [ $# -gt 0 ]; do
    case "$1" in -o) out="$2"; shift ;; http*) url="$1" ;; esac
    shift
done
case "$url" in */checksums.txt) printf '%064d  rtk_amd64.deb\n' 0 > "$out" ;; *) echo "not the published file" > "$out" ;; esac
STUB
cat > "$w/bin/sudo" <<'STUB'
#!/bin/sh
: > "$(dirname "$0")/../sudo-ran"
STUB
chmod +x "$w/bin/rtk" "$w/bin/curl" "$w/bin/sudo" || fail "cannot write the stubs"
env -u RTK_DOWNLOAD_CMD HOME="$w/home" PATH="$w/bin:$PATH" RTK_UPGRADE_PLATFORM="linux" RTK_BIN_OWNER="dpkg" RTK_INSTALL_DIR="$w/inst" RTK_LATEST_TAG="v0.44.0" \
    bash scripts/machine-setup/upgrade-rtk.sh >"$w/rtk.out" 2>&1
rc=$?
r=no; [ -e "$w/sudo-ran" ] || [ "$rc" -ne 4 ] || ! grep -q 'does not match checksums.txt' "$w/rtk.out" || r=yes
row "a package that does not match its checksum is not installed" "$r"

[ -z "$bad" ] || fail "${bad# }"
echo "EVIDENCE-CLAIM holds"
