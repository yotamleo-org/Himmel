# shellcheck shell=bash
# shellcheck disable=SC2034,SC2153,SC2154  # state and helpers are shared through the sourced lib
export HIMMEL_BILLED_OK=1

HERE="$(cd "$(dirname "$0")" && pwd)"
SCORE="$HERE/score.py"
RUN="$HERE/run.sh"
FIX="$HERE/fixtures"
KEY="$HERE/key/seeds.json"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/review-panel-test.XXXXXX")" || { echo "test-review-panel: mktemp -d failed" >&2; exit 1; }  # prim-ok: the suite scratch dir, removed by its EXIT trap
trap 'rm -rf "$TMP"' EXIT
export HOME="$TMP" HIMMEL_POLICY_FOLLOWS_HOME=1
export HIMMEL_EVAL_RUNS_LEDGER="$TMP/never.jsonl"

PASS=0; FAIL=0
FIX_ALL="$FIX"; KEY_ALL="$KEY"
pass() { PASS=$((PASS + 1)); echo "PASS $1"; }
fail() { FAIL=$((FAIL + 1)); echo "FAIL $1"; }
eq() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1: expected '$3', got '$2'"; fi; }
has() { case "$2" in *"$3"*) pass "$1";; *) fail "$1: '$3' not in '$2'";; esac; }

command -v python3 >/dev/null 2>&1 || { echo "SKIP test-review-panel: python3 not on PATH"; exit 0; }
mkdir -p "$TMP/syn/fixtures"
python3 -c 'import json,shutil,sys; k=json.load(open(sys.argv[1])); k["cases"]={c: v for c, v in k["cases"].items() if c.startswith("case-") and not v.get("base")}; json.dump(k, open(sys.argv[2], "w")); [shutil.copy("%s/%s.patch" % (sys.argv[3], c), sys.argv[4]) for c in k["cases"]]' "$KEY_ALL" "$TMP/syn/seeds.json" "$FIX_ALL" "$TMP/syn/fixtures"
FIX="$TMP/syn/fixtures"; KEY="$TMP/syn/seeds.json"

metric() { python3 -c 'import json,sys; v=json.load(open(sys.argv[1]))["metrics"].get(sys.argv[2]); print("null" if v is None else (round(v,4) if isinstance(v,float) else v))' "$1" "$2"; }
jget() { python3 -c 'import json,sys
v=json.load(open(sys.argv[1]))
for k in sys.argv[2].split("/"): v=v.get(k) if isinstance(v,dict) else None
print(json.dumps(v) if isinstance(v,(dict,list,bool)) or v is None else v)' "$1" "$2"; }
case_of() { python3 -c 'import json,sys; k=json.load(open(sys.argv[1]))["cases"]; print([c for c,v in sorted(k.items()) if v["pair"]==sys.argv[2] and v["kind"]==sys.argv[3]][0])' "$KEY" "$1" "$2"; }
seed_line() { python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["cases"][sys.argv[2]]["defects"][0]["line"])' "$KEY" "$1"; }
seed_file() { python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["cases"][sys.argv[2]]["defects"][0]["file"])' "$KEY" "$1"; }

review() {
  local out="$1" critic="$2"; shift 2
  python3 - "$out" "$critic" "$@" <<'PY'
import sys
out, critic, items = sys.argv[1], sys.argv[2], sys.argv[3:]
secs = {"crit": [], "imp": [], "sug": []}
for n, it in enumerate(items, 1):
    sev, f, line, text = it.split(":", 3)
    secs[sev].append("- [%s-%d]: %s [%s:%s]" % (critic, n, text, f, line))
with open(out, "w") as fh:
    fh.write("# Critic Panel Review (1/1 critics responded)\n\n")
    for head, k in (("Critical Issues", "crit"), ("Important Issues", "imp"), ("Suggestions", "sug")):
        fh.write("## %s (%d found)\n" % (head, len(secs[k])))
        fh.write("".join(l + "\n" for l in secs[k]))
        fh.write("\n")
PY
}

stub_launcher() {
  cat > "$1/critic-first-pass.sh" <<'EOF'
#!/usr/bin/env bash
slug=""
while [ $# -gt 0 ]; do
  case "$1" in
    --slug) slug="$2"; shift 2 ;;
    --model|--provider) shift 2 ;;
    *) shift ;;
  esac
done
python3 -c 'import json,sys
row=[r for r in json.load(open(sys.argv[1]))["panel"] if r["slug"]==sys.argv[2]][0]
print(json.dumps({"path": "hermes", "provider": row.get("route_provider") or row.get("provider"),
                  "profile": "default", "effort": row.get("effort")}))' "$CRITICS_JSON" "$slug"
EOF
}
mget() { python3 -c 'import json,sys
v=json.load(open(sys.argv[1]))
for k in sys.argv[2].split("/"): v=v.get(k) if isinstance(v,dict) else None
print(json.dumps(v, sort_keys=True) if isinstance(v,(dict,list,bool)) or v is None else v)' "$1/run-manifest.json" "$2" 2>&1; }
waitfile() { local i=0; while [ ! -s "$1" ] && [ "$i" -lt "${2:-300}" ]; do sleep 0.1; i=$((i + 1)); done; [ -s "$1" ]; }
gone() { local i=0 p alive; for p in "$@"; do [ -n "$p" ] || return 1; done; while [ "$i" -lt 150 ]; do alive=0; for p in "$@"; do kill -0 "$p" 2>/dev/null && alive=1; done; [ "$alive" = 0 ] && return 0; sleep 0.1; i=$((i + 1)); done; return 1; }
stop_run() {
  local try
  for try in 1 2; do
    kill -"$1" "$(cat "$2")"
    waitfile "$2.rc" "$3" && return 0
    echo "  $1 number $try: $(basename "$2") has not ended after $(($3 / 10)) s"
  done
  return 1
}
spawner() {
  cat > "$1" <<'EOF'
import signal, subprocess, sys
p = subprocess.Popen(sys.argv[2:], preexec_fn=lambda: signal.signal(signal.SIGINT, signal.SIG_DFL))
open(sys.argv[1], "w").write(str(p.pid))
open(sys.argv[1] + ".rc", "w").write(str(p.wait()))
EOF
}
