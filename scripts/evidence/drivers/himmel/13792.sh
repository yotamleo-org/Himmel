#!/usr/bin/env bash
# evidence: statusline.sh checks on/off without forking tr, statusline-rollup.sh counts done/total in one awk pass, worker-burn.sh splits summary via one read and searches newest transcripts first with a non-python3 fallback, and breadcrumb.sh skips git/Jira lookups on FRESH.
# verify: fix
# not-shown: 300-file live transcript corpus benchmark and macOS bash 3.2 run (covered on Mac)
# mutate: scripts/where-are-we/statusline.sh::0|[Ff][Aa][Ll][Ss][Ee]|[Oo][Ff][Ff]|[Nn][Oo]) return 1 ;;
set -u

SL="$PWD/scripts/where-are-we/statusline.sh"
RO="$PWD/scripts/where-are-we/statusline-rollup.sh"
WB="$PWD/scripts/lanes/worker-burn.sh"
BC="$PWD/scripts/handover/breadcrumb.sh"
for f in "$SL" "$RO" "$WB" "$BC"; do [ -f "$f" ] || { echo "setup: missing $f"; exit 2; }; done

w="$(mktemp -d "${TMPDIR:?}/ev-13792.XXXXXX")" || { echo "setup: mktemp failed"; exit 2; } # prim-ok: standalone evidence driver
trap 'rm -rf "$w"' EXIT
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY
export HOME="$w/home" GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t
mkdir -p "$HOME" "$w/spy"

bad=""
check() { echo "   $1: $3"; [ "$2" = "$3" ] || bad="$bad $1"; }

REAL_TR="$(command -v tr)"
REAL_CUT="$(command -v cut)"
printf '#!/usr/bin/env bash\necho tr >> "%s/tr.hits"\nexec "%s" "$@"\n' "$w" "$REAL_TR" > "$w/spy/tr"
printf '#!/usr/bin/env bash\necho cut >> "%s/cut.hits"\nexec "%s" "$@"\n' "$w" "$REAL_CUT" > "$w/spy/cut"
chmod +x "$w/spy/tr" "$w/spy/cut"

echo "== 1. statusline.sh on/off check forks no tr"
printf '#!/usr/bin/env bash\necho BASE\n' > "$w/base.sh"
printf '#!/usr/bin/env bash\necho SEG\n' > "$w/seg.sh"
chmod +x "$w/base.sh" "$w/seg.sh"
rm -f "$w/tr.hits"
sl_off="$(PATH="$w/spy:$PATH" HIMMEL_STATUSLINE_BASE="$w/base.sh" HIMMEL_STATUSLINE_SEGMENT="$w/seg.sh" HIMMEL_WHERE_ARE_WE="  Off " bash "$SL" </dev/null 2>/dev/null)"
sl_on="$(PATH="$w/spy:$PATH" HIMMEL_STATUSLINE_BASE="$w/base.sh" HIMMEL_STATUSLINE_SEGMENT="$w/seg.sh" HIMMEL_WHERE_ARE_WE="1" bash "$SL" </dev/null 2>/dev/null)"
check statusline-off BASE "$sl_off"
check statusline-on "$(printf 'BASE\nSEG')" "$sl_on"
if [ -s "$w/tr.hits" ]; then sl_tr=yes; else sl_tr=no; fi
check statusline-tr-hits no "$sl_tr"

echo "== 2. statusline-rollup.sh counts done/total in one awk without forking tr"
cat > "$w/jira.sh" <<'EOF'
#!/usr/bin/env bash
if [ "$1" = "get" ]; then printf '{"fields":{"parent":{"key":"ACME-10"}}}\n'
else printf 'ACME-11\tTask\tDONE\ta\nACME-12\tTask\tIn Progress\tb\n'; fi
EOF
chmod +x "$w/jira.sh"
rm -f "$w/tr.hits"
PATH="$w/spy:$PATH" bash "$RO" --key ACME-11 --out "$w/roll.json" --jira-cmd "bash $w/jira.sh" >/dev/null 2>&1
check rollup-done 1 "$(jq -r '.done' "$w/roll.json" 2>/dev/null)"
check rollup-total 2 "$(jq -r '.total' "$w/roll.json" 2>/dev/null)"
if [ -s "$w/tr.hits" ]; then ro_tr=yes; else ro_tr=no; fi
check rollup-tr-hits no "$ro_tr"

echo "== 3. worker-burn.sh splits without cut and picks newest-mtime transcript"
mkdir -p "$w/proj/a"
printf '{"type":"custom-title","customTitle":"ev-burn","sessionId":"s1"}\n{"type":"assistant","message":{"id":"m1","content":[{"type":"text","text":"x"}],"usage":{}}}\n' > "$w/proj/a/older-name.jsonl"
printf '{"type":"custom-title","customTitle":"ev-burn","sessionId":"s2"}\n{"type":"assistant","message":{"id":"m2","content":[{"type":"text","text":"x"}],"usage":{"input_tokens":5}}}\n' > "$w/proj/a/zzz-name.jsonl"
touch -t 202601010000 "$w/proj/a/zzz-name.jsonl"
touch -t 202606010000 "$w/proj/a/older-name.jsonl"
rm -f "$w/cut.hits"
wb_out="$(PATH="$w/spy:$PATH" WORKER_SESSION_BURN_PROJECTS_DIR="$w/proj" bash "$WB" ev-burn 2>/dev/null)"; wb_rc=$?
check burn-rc 0 "$wb_rc"
burn_newest=no
case "$wb_out" in *older-name.jsonl*calls=1*) burn_newest=yes ;; esac
check burn-newest yes "$burn_newest"
if [ -s "$w/cut.hits" ]; then wb_cut=yes; else wb_cut=no; fi
check burn-cut-hits no "$wb_cut"

echo "== 4. breadcrumb.sh skips Jira lookup on FRESH and runs it on DEGRADED"
r="$w/repo"
mkdir -p "$r"
if ! (git init -q "$r" && git -C "$r" checkout -qb feat/acme-42-test && printf 'a\n' > "$r/a" && git -C "$r" add a && git -C "$r" commit -qm init); then
    echo "setup: git failed"
    exit 2
fi
printf '#!/usr/bin/env bash\ntouch "%s/jira.called"\necho "ACME-42\tTask\tIn Progress\tt"\n' "$w" > "$w/jira-bc.sh"
chmod +x "$w/jira-bc.sh"
HANDOVER_DIR="$w/ho" bash "$BC" write --ticket ACME-42 --cwd "$r" --next-step "go" --out "$w/bc.json" >/dev/null 2>&1
rm -f "$w/jira.called"
HANDOVER_DIR="$w/ho" bash "$BC" resolve --ticket ACME-42 --cwd "$r" --breadcrumb "$w/bc.json" --jira-cmd "bash $w/jira-bc.sh" >/dev/null 2>&1; bc_fresh_rc=$?
check bc-fresh-rc 0 "$bc_fresh_rc"
check bc-fresh-jira-skipped yes "$([ ! -e "$w/jira.called" ] && echo yes || echo no)"
printf '{"branch":"feat/acme-42-test","head_sha":"0000000000000000000000000000000000000000","next_step":"old"}\n' > "$w/bc.json"
rm -f "$w/jira.called"
HANDOVER_DIR="$w/ho" bash "$BC" resolve --ticket ACME-42 --cwd "$r" --breadcrumb "$w/bc.json" --jira-cmd "bash $w/jira-bc.sh" >/dev/null 2>&1; bc_deg_rc=$?
check bc-degraded-rc 3 "$bc_deg_rc"
check bc-degraded-jira-called yes "$([ -e "$w/jira.called" ] && echo yes || echo no)"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
