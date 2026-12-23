#!/usr/bin/env bash
# Promise: deps.py is on the CI trust list, and `event` writes one exclusive file per (kind, pr, head, key, blocker), keeps the first on a repeat, and never fails its caller except for kind `override`; `week` prints the two weekly lines from them, the mirror and the chain read, exits 0 whatever the counts and changes no file.
set -u

HERE="$(cd "$(dirname "$0")" && pwd)"
DEPS="$HERE/deps.py"
REPO="$(cd "$HERE/../../.." && pwd)"
. "$REPO/scripts/lib/himmel-tmp.sh" || { echo "test-deps: cannot load himmel-tmp.sh" >&2; exit 1; }
TMP="$(himmel_tmp_mkdir deps-test)" || { echo "test-deps: no scratch folder" >&2; exit 1; }
trap 'rm -rf "$TMP"' EXIT

PASS=0; FAIL=0
pass() { PASS=$((PASS + 1)); echo "PASS $1"; }
fail() { FAIL=$((FAIL + 1)); echo "FAIL $1"; }
eq() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1: expected '$3', got '$2'"; fi; }
has() { case "$2" in *"$3"*) pass "$1" ;; *) fail "$1: no '$3' in: $2" ;; esac; }

command -v python3 >/dev/null 2>&1 || { echo "SKIP test-deps: python3 not on PATH"; exit 0; }

cat > "$TMP/trusted.py" <<'PY'
import re, sys
path = "scripts/eval/deps/deps.py"
for line in open(sys.argv[1]):
    line = line.strip()
    if line and not line.startswith("#") and re.search(line, path):
        sys.exit(0)
sys.exit(1)
PY
if python3 -I "$TMP/trusted.py" "$REPO/scripts/ci/ci-trust-paths.txt"; then
    pass "ci-trust-paths.txt holds a pattern matching deps.py"
else
    fail "ci-trust-paths.txt holds no pattern matching deps.py"
fi

cat > "$TMP/fields.py" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
print(d["v"], d["kind"], d["pr"], d["head"], d["key"], d["on"], d["why"], bool(d["recorded_at"]))
PY

L="$TMP/ledger"
H=0123456789abcdef0123456789abcdef01234567
ev() { python3 -I "$DEPS" event "$@" 2>&1; }

ev --kind go-refused --pr 77 --head "$H" --key ACME-1 --on ACME-2 --why open --ledger-dir "$L" >/dev/null; rc=$?
eq "go-refused: exit 0" "$rc" 0
F="$L/deps/go-refused-77-0123456789ab-ACME-1-ACME-2.json"
if [ -f "$F" ]; then pass "go-refused: the file is named kind-pr-head12-key-on"; else fail "go-refused: no $F (have: $(ls "$L/deps" 2>&1))"; fi
eq "go-refused: the row holds its fields" "$(python3 -I "$TMP/fields.py" "$F" 2>&1)" "1 go-refused 77 $H ACME-1 ACME-2 open True"

ev --kind override --pr 77 --head "$H" --key ACME-1 --on ACME-2 --why "wrong link" --ledger-dir "$L" >/dev/null; rc=$?
eq "override: exit 0 on a written row" "$rc" 0
if [ -f "$L/deps/override-77-0123456789ab-ACME-1-ACME-2.json" ]; then pass "override: its own file beside the go-refused one"; else fail "override: no file"; fi

ev --kind found-late --key ACME-3 --on ACME-4 --why "needs unmerged work" --ledger-dir "$L" >/dev/null; rc=$?
eq "found-late: exit 0" "$rc" 0
if [ -f "$L/deps/found-late-ACME-3---ACME-3-ACME-4.json" ]; then pass "found-late: the key stands for the pr, - for the head"; else fail "found-late: no file (have: $(ls "$L/deps" 2>&1))"; fi

ev --kind go-refused --pr 77 --head "$H" --key ACME-9 --on - --why unreadable --ledger-dir "$L" >/dev/null
if [ -f "$L/deps/go-refused-77-0123456789ab-ACME-9--.json" ]; then pass "on '-': a key whose links cannot be read has its own file"; else fail "on '-': no file (have: $(ls "$L/deps" 2>&1))"; fi

before="$(cat "$F")"
ev --kind go-refused --pr 77 --head "$H" --key ACME-1 --on ACME-2 --why different --ledger-dir "$L" >/dev/null; rc=$?
eq "a second run: exit 0" "$rc" 0
eq "a second run: the first row is kept" "$(cat "$F")" "$before"
files() { find "$L/deps" -type f -name "${1:-*}" | wc -l | tr -d ' '; }
eq "a second run: no temp file is left" "$(files '*tmp*')" 0
eq "four events, four files" "$(files)" 4

: > "$TMP/blocked"
out="$(ev --kind go-refused --pr 78 --head "$H" --key ACME-1 --on ACME-2 --why open --ledger-dir "$TMP/blocked")"; rc=$?
eq "go-refused, unwritable ledger: exit 0" "$rc" 0
has "go-refused, unwritable ledger: one line on stderr" "$out" "deps:"
ev --kind found-late --key ACME-3 --on ACME-4 --why x --ledger-dir "$TMP/blocked" >/dev/null; rc=$?
eq "found-late, unwritable ledger: exit 0" "$rc" 0
ev --kind override --pr 78 --head "$H" --key ACME-1 --on ACME-2 --why x --ledger-dir "$TMP/blocked" >/dev/null; rc=$?
eq "override, unwritable ledger: exit 1" "$rc" 1
ev --kind override --pr 78 --head "$H" --key 'bad key' --on ACME-2 --why x --ledger-dir "$L" >/dev/null; rc=$?
eq "override, a malformed key: exit 1 and no file" "$rc:$(files)" "1:4"
ev --kind go-refused --pr 78 --head "$H" --key '../x' --on ACME-2 --why open --ledger-dir "$L" >/dev/null; rc=$?
eq "go-refused, a path-shaped key: exit 0 and no file" "$rc:$(files)" "0:4"

mkdir -p "$L/deps/override-79-0123456789ab-ACME-1-ACME-2.json"
ev --kind override --pr 79 --head "$H" --key ACME-1 --on ACME-2 --why x --ledger-dir "$L" >/dev/null; rc=$?
eq "override, a directory sits at the row's path: exit 1" "$rc" 1
printf 'not json\n' > "$L/deps/override-80-0123456789ab-ACME-1-ACME-2.json"
ev --kind override --pr 80 --head "$H" --key ACME-1 --on ACME-2 --why x --ledger-dir "$L" >/dev/null; rc=$?
eq "override, a corrupt file sits at the row's path: exit 1" "$rc" 1
ev --kind override --pr 77 --head "$H" --key ACME-1 --on ACME-2 --why again --ledger-dir "$L" >/dev/null; rc=$?
eq "override, the same event already recorded: exit 0" "$rc" 0
planted() {
    printf '{"v":1,"kind":"override","pr":%s,"head":"%s","key":"ACME-1","on":"ACME-2","why":"%s"}\n' "$2" "$H" "$3" > "$1"
}
planted "$L/deps/override-81-0123456789ab-ACME-1-ACME-2.json" 81 ""
ev --kind override --pr 81 --head "$H" --key ACME-1 --on ACME-2 --why x --ledger-dir "$L" >/dev/null; rc=$?
eq "override, the row at the path has an empty reason: exit 1" "$rc" 1
planted "$L/deps/override-82-0123456789ab-ACME-1-ACME-2.json" 99 x
ev --kind override --pr 82 --head "$H" --key ACME-1 --on ACME-2 --why x --ledger-dir "$L" >/dev/null; rc=$?
eq "override, the row at the path is another event: exit 1" "$rc" 1
planted "$TMP/elsewhere.json" 83 x
ln -s "$TMP/elsewhere.json" "$L/deps/override-83-0123456789ab-ACME-1-ACME-2.json"
ev --kind override --pr 83 --head "$H" --key ACME-1 --on ACME-2 --why x --ledger-dir "$L" >/dev/null; rc=$?
eq "override, a symlink sits at the row's path: exit 1" "$rc" 1
ev --kind override --pr 84 --head "$H" --key ACME-1 --on ACME-2 --why '   ' --ledger-dir "$L" >/dev/null; rc=$?
eq "override, a blank reason: exit 1" "$rc" 1
planted "$L/deps/override-85-0123456789ab-ACME-1-ACME-2.json" 85 "   "
ev --kind override --pr 85 --head "$H" --key ACME-1 --on ACME-2 --why x --ledger-dir "$L" >/dev/null; rc=$?
eq "override, the row at the path has a blank reason: exit 1" "$rc" 1
printf '{"v":1,"kind":"override","pr":86,"head":"%s","key":"ACME-1","on":"ACME-2","why":5}\n' "$H" > "$L/deps/override-86-0123456789ab-ACME-1-ACME-2.json"
ev --kind override --pr 86 --head "$H" --key ACME-1 --on ACME-2 --why x --ledger-dir "$L" >/dev/null; rc=$?
eq "override, the row at the path has a non-string reason: exit 1" "$rc" 1

cat > "$TMP/fixture.py" <<'PY'
import json, os, sys
root = sys.argv[1]
for d in ("mirror", "ledger/deps", "ledger/bug-origin", "state"):
    os.makedirs(os.path.join(root, d), exist_ok=True)
def write(path, text):
    with open(os.path.join(root, path), "w") as fh:
        fh.write(text)
def ticket(n, done=None, blocked=(), seen=None, holder=None, resolution="Done"):
    fm = ["key: " + json.dumps("ACME-%d" % n), 'status: "%s"' % ("Done" if done else "To Do"),
          'statusCategory: "%s"' % ("Done" if done else "To Do"), "fixVersions: []", "labels: []",
          "resolution: " + json.dumps(resolution if done else None), "resolved: " + json.dumps(done)]
    if holder:
        fm.append("holder: " + json.dumps(holder))
    fm += ["links:", "  blocked_by: " + json.dumps(["ACME-%d" % b for b in blocked]),
           "  link_seen: " + json.dumps({"ACME-%d" % k: v for k, v in (seen or {}).items()})]
    write("mirror/ACME-%d.md" % n, "---\n%s\n---\n# ACME-%d: t\n" % ("\n".join(fm), n))
def event(name, **row):
    write("ledger/deps/%s.json" % name, json.dumps(dict(row, recorded_at="2026-03-09T00:00:00Z")))
write("registry.json", json.dumps({"schema": "himmel.chain-registry/1", "chains": []}))
if sys.argv[2] == "clean":
    sys.exit(0)
# a wait of 0 h on another holder: the link was first seen after its blocker closed
ticket(6, done="2026-03-07T00:00:00Z", holder="other")
ticket(5, blocked=[6], seen={6: "2026-03-08T00:00:00Z"})
ticket(4)
ticket(3, blocked=[4], seen={4: "2026-03-08T00:00:00Z"})
# merged before its blocker closed unbuilt, 12 h after the link was seen
ticket(8, done="2026-03-09T06:00:00Z", resolution="Won't Do")
ticket(7, done="2026-03-09T01:00:00Z", blocked=[8], seen={8: "2026-03-08T18:00:00Z"})
# no link time: merged before its blocker (age unknown), and after it (order held)
ticket(10, done="2026-03-09T06:00:00Z")
ticket(9, done="2026-03-09T01:00:00Z", blocked=[10])
ticket(12, done="2026-03-01T00:00:00Z")
ticket(11, done="2026-03-09T01:00:00Z", blocked=[12])
write("state/status-events.jsonl", "".join(json.dumps(
    {"ts": "2026-03-09T01:00:00Z", "event": "merge", "key": k, "contract": "yes", "result": "moved", "pr": n}) + "\n"
    for n, k in ((70, "ACME-7"), (90, "ACME-9"), (110, "ACME-11"))))
event("go-refused-1", kind="go-refused", key="ACME-1", on="ACME-2", why="open")
event("override-1", kind="override", key="ACME-20", on="ACME-21", why="wrong link")
event("found-late-1", kind="found-late", key="ACME-30", on="ACME-31", why="needs unmerged work")
for pr, origin in ((501, "#400"), (502, "#401")):
    write("ledger/bug-origin/%d.md" % pr, '---\npr: %d\norigin: "%s"\nclass: "trigger:missing-prerequisite"\nreason: "x"\n---\n' % (pr, origin))
PY

export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
R="$TMP/repo"
git init -q -b main "$R"
commit() { GIT_AUTHOR_DATE="$1" GIT_COMMITTER_DATE="$1" git -C "$R" -c user.email=t@example.com -c user.name=t -c commit.gpgsign=false commit -q --allow-empty -m "$2"; }
commit 2026-02-01T00:00:00Z "old fix (#502)"
commit 2026-03-09T00:00:00Z "fix (#501)"

NOW=2026-03-10T00:00:00Z
python3 -I "$TMP/fixture.py" "$TMP/week" full
python3 -I "$TMP/fixture.py" "$TMP/clean" clean
wk() {
    local d="$1"; shift
    (cd "$R" && TICKET_STATUS_STATE_DIR="$d/state" python3 -I "$DEPS" week --days 7 --now "$NOW" \
        --mirror "$d/mirror" --registry "$d/registry.json" --ledger-dir "$d/ledger" "$@" 2>&1)
}
out="$(wk "$TMP/week")"; rc=$?
eq "week: exit 0" "$rc" 0
eq "week: the count line" "$(printf '%s\n' "$out" | sed -n 1p)" "deps 7d: waits ended 2 (median 6 h; on the fleet 1, on others 1); still waiting 1 (oldest ACME-3 on ACME-4, 2 d); GO refused 1 (unreadable 0); overrides 1; merged out of order 1 of 2 (link age unknown 1); found late 2; false blocks 2; unreadable rows 0; blocker not in mirror 0"
eq "week: the fail line" "$(printf '%s\n' "$out" | sed -n 2p)" 'fail: ACME-7 out-of-order after ACME-8; ACME-30 found-late on ACME-31 ("needs unmerged work"); #501 found-late (origin #400); ACME-20 false-block on ACME-21 (wrong link); ACME-7 false-block on ACME-8 (Won'"'"'t Do)'
out="$(wk "$TMP/clean")"; rc=$?
eq "week, clean: exit 0" "$rc" 0
eq "week, clean: the count line" "$(printf '%s\n' "$out" | sed -n 1p)" "deps 7d: waits ended 0 (median - h; on the fleet 0, on others 0); still waiting 0; GO refused 0 (unreadable 0); overrides 0; merged out of order 0 of 0 (link age unknown 0); found late 0; false blocks 0; unreadable rows 0; blocker not in mirror 0"
eq "week, clean: fail none" "$(printf '%s\n' "$out" | sed -n 2p)" "fail: none"

cat > "$TMP/table.py" <<'PY'
import json, os, subprocess, sys
deps, root = sys.argv[1], sys.argv[2]
NOW, GOOD = "2026-03-10T00:00:00Z", "2026-03-09T01:00:00Z"
GONE = object()
BAD_DATE = (("missing", GONE), ("wrong type", 1773018000000), ("unreadable", "Mon, 09 Mar 2026 01:00:00 GMT"))
BAD_KEY = (("missing", GONE), ("wrong type", ["ACME-1"]), ("unreadable", "no key"))

def row(base, **change):
    return {k: v for k, v in dict(base, **change).items() if v is not GONE}

def ticket(name, **fm):
    lines = ["%s: %s" % (k, json.dumps(v)) for k, v in row({"key": name, "status": fm.get("statusCategory", "To Do"), "statusCategory": "To Do", "fixVersions": []}, **fm).items()]
    return "---\n%s\n---\n# t\n" % "\n".join(lines)

def done(name, **fm):
    return ticket(name, **dict({"statusCategory": "Done", "resolution": "Done", "resolved": "2026-03-09T06:00:00Z"}, **fm))

# ACME-7 merged before its blocker ACME-8 closed, after the link was seen
MIRROR = {"mirror/ACME-8.md": done("ACME-8"),
          "mirror/ACME-7.md": done("ACME-7", resolved=GOOD, blocked_by=["ACME-8"], link_seen={"ACME-8": "2026-03-08T18:00:00Z"})}
MERGE = {"event": "merge", "key": "ACME-7", "contract": "yes", "result": "moved", "pr": 70, "ts": GOOD}
HOLD = {"change": "hold", "key": "ACME-7", "on": "ACME-8", "kind": "ticket", "ts": "2026-03-08T00:00:00Z"}
BUG = '---\npr: 501\norigin: "#400"\nclass: "trigger:missing-prerequisite"\nreason: "x"\n---\n'

cases = []
def case(name, files, *want):
    cases.append((name, files, want))

for kind, shown in (("go-refused", "GO refused 1 "), ("override", "overrides 1;"), ("found-late", "found late 1;")):
    base = {"kind": kind, "key": "ACME-1", "on": "ACME-2", "why": "w", "recorded_at": "2026-03-09T00:00:00Z"}
    for label, value in BAD_DATE[:2] + (("unreadable", "garbage"),):
        case("%s, date %s" % (kind, label), {"ledger/deps/a.json": json.dumps(row(base, recorded_at=value))}, "unreadable rows 1;")
    for field in ("key", "on"):
        for label, value in BAD_KEY:
            want = [shown] + (["false blocks 1;"] if kind == "override" else [])
            case("%s, %s %s" % (kind, field, label), {"ledger/deps/a.json": json.dumps(row(base, **{field: value}))}, *want)
bare = json.dumps({"kind": "override", "recorded_at": "2026-03-09T00:00:00Z"})
case("two override rows that name no pair", {"ledger/deps/a.json": bare, "ledger/deps/b.json": bare},
     "overrides 2;", "false blocks 2;", "None false-block on None (None); None false-block on None (None)")
for label, text in (("not JSON", "not json\n"), ("not an object", "[1]\n"),
                    ("of no known kind", json.dumps({"recorded_at": "2026-03-09T00:00:00Z"}))):
    case("event file " + label, {"ledger/deps/a.json": text}, "unreadable rows 1;")

def log(name, *rows):
    return {name: "".join(json.dumps(r) + "\n" for r in rows)}

for label, value in BAD_DATE + (("unreadable text", "garbage"), ("null", None)):
    case("merge row, date " + label, dict(MIRROR, **log("state/status-events.jsonl", row(MERGE, ts=value))), "unreadable rows 1;")
for label, value in BAD_KEY:
    case("merge row, key " + label, dict(MIRROR, **log("state/status-events.jsonl", row(MERGE, key=value))), "unreadable rows 1;")
case("status-events line not JSON", {"state/status-events.jsonl": "{oops\n"}, "unreadable rows 1;")
for name, field, base in (("state/status-events.jsonl", "hold row in status-events", {"event": "hold", "result": "moved", "key": "ACME-7", "ts": GOOD}),
                          ("state/chain-log.jsonl", "hold row in chain-log", HOLD),
                          ("state/chain-log.jsonl", "release row in chain-log", dict(HOLD, change="release"))):
    for what, key, values in (("date", "ts", BAD_DATE), ("key", "key", BAD_KEY)):
        for label, value in values:
            case("%s, %s %s" % (field, what, label), log(name, row(base, **{key: value})), "unreadable rows 1;")
for label, value in (("missing", GONE), ("wrong type", 5), ("unreadable", "no key")):
    files = dict(MIRROR, **log("state/chain-log.jsonl", row(HOLD, on=value, kind="operator" if value is GONE else 7)))
    files.update(log("state/status-events.jsonl", MERGE))
    case("hold row, blocker %s, on an out-of-order merge" % label, files, "merged out of order 1 of 1", "fail: ACME-7 out-of-order after ")
two = done("ACME-7", resolved=GOOD, blocked_by=["ACME-8", "ACME-9"],
           link_seen={"ACME-8": "2026-03-08T18:00:00Z", "ACME-9": "+020000-01-01T00:00:00Z"})
case("a link time past year 9999 beside a good one", dict(
    {"mirror/ACME-8.md": done("ACME-8"), "mirror/ACME-9.md": done("ACME-9"), "mirror/ACME-7.md": two},
    **log("state/status-events.jsonl", MERGE)), "merged out of order 1 of 1", "unreadable rows 1;")

def waits(seen, blocker=ticket("ACME-2")):
    return {"mirror/ACME-1.md": ticket("ACME-1", link_seen=seen), "mirror/ACME-2.md": blocker}

for label, value in (("missing", None), ("wrong type", 5), ("unreadable", "soon")):
    case("link time " + label, waits({"ACME-2": value}), "unreadable rows 1;")
for label, value in (("wrong type", ["ACME-2"]), ("unreadable", "x")):
    case("link list " + label, waits(value), "unreadable rows 1;")
case("link blocker unreadable", waits({"no key": GOOD}), "unreadable rows 1;")
case("link blocker not in the mirror", waits({"OTHER-9": GOOD}), "blocker not in mirror 1")
for label, value in (("missing", GONE), ("wrong type", 5), ("unreadable", "soon")):
    case("closed blocker, resolved " + label, waits({"ACME-2": GOOD}, done("ACME-2", resolved=value)), "unreadable rows 1;")
for label, value in BAD_KEY:
    case("ticket file, key " + label, {"mirror/ACME-1.md": ticket("ACME-1", key=value)}, "unreadable rows 1;")
case("ticket file with no front matter", {"mirror/ACME-1.md": "text\n"}, "unreadable rows 1;")
case("ticket file of another key, as a blocker", waits({"ACME-2": GOOD}, done("ACME-3")),
     "waits ended 0 ", "unreadable rows 1;", "blocker not in mirror 1")

for label, text in (("pr missing", BUG.replace("pr: 501\n", "")), ("pr wrong type", BUG.replace("501", '"x"')),
                    ("pr unreadable", BUG.replace("501", "502")), ("origin missing", BUG.replace('origin: "#400"\n', "")),
                    ("not a row", "text\n")):
    case("bug-origin row, " + label, {"ledger/bug-origin/501.md": text}, "unreadable rows 1;")

failed = 0
for i, (name, files, want) in enumerate(cases):
    d = os.path.join(root, str(i))
    for sub in ("mirror", "ledger/deps", "ledger/bug-origin", "state"):
        os.makedirs(os.path.join(d, sub))
    files = dict(files, **{"registry.json": json.dumps({"schema": "himmel.chain-registry/1", "chains": []})})
    for path, text in files.items():
        with open(os.path.join(d, path), "w") as fh:
            fh.write(text)
    p = subprocess.run([sys.executable, "-I", deps, "week", "--now", NOW, "--mirror", d + "/mirror", "--registry", d + "/registry.json",
                        "--ledger-dir", d + "/ledger"], capture_output=True, text=True, env=dict(os.environ, TICKET_STATUS_STATE_DIR=d + "/state"))
    missing = [w for w in want if w not in p.stdout]
    if p.returncode != 0 or missing:
        failed += 1
        print("  %s: rc=%d, no %s in: %s" % (name, p.returncode, missing, (p.stdout + p.stderr).strip()[-300:]))
print("%d of %d cases wrong" % (failed, len(cases)))
PY
mkdir "$TMP/table"
out="$(cd "$R" && python3 -I "$TMP/table.py" "$DEPS" "$TMP/table" 2>&1)"
last="$(printf '%s\n' "$out" | sed -n '$p')"
eq "week, a malformed row of any type: no crash and no silent loss" "${last%% of *}" 0
printf '%s\n' "$out"

for d in deps bug-origin; do
    mkdir -p "$TMP/filed-$d"
    : > "$TMP/filed-$d/$d"
    wk "$TMP/clean" --ledger-dir "$TMP/filed-$d" >/dev/null; rc=$?
    eq "week, a file where the $d ledger should be: exit 2" "$rc" 2
done

cat > "$TMP/bulk.py" <<'PY'
import json, sys
root = sys.argv[1]
for i in range(100, 500):
    with open("%s/mirror/ACME-%d.md" % (root, i), "w") as fh:
        fh.write('---\nkey: "ACME-%d"\nstatus: "To Do"\nstatusCategory: "To Do"\nfixVersions: []\nlinks:\n  blocked_by: ["ACME-4"]\n  link_seen: {"ACME-4":"2026-03-08T00:00:00Z"}\n---\n' % i)
    for kind in ("go-refused", "override"):
        with open("%s/ledger/deps/%s-%d.json" % (root, kind, i), "w") as fh:
            json.dump({"kind": kind, "key": "ACME-%d" % i, "on": "ACME-4", "why": "open", "recorded_at": "2026-03-09T00:00:00Z"}, fh)
PY
python3 -I "$TMP/bulk.py" "$TMP/week"
sums() { find "$TMP/week" -type f -exec cksum {} + | sort; }
before="$(sums)"
out="$(wk "$TMP/week")"; rc=$?
eq "week, extreme counts: exit 0" "$rc" 0
has "week, extreme counts: all are counted" "$out" "overrides 401;"
eq "week, extreme counts: no file of the ledger, mirror, registry or state changes" "$(sums)" "$before"

callers="$(grep -rIlE "deps\.py[\"']?[[:space:]]+week" "$REPO/scripts" "$REPO/.github" 2>/dev/null | grep -v '/eval/deps/test-deps\.sh$')"
eq "one caller: nothing but this suite runs the weekly read" "$callers" ""

if [ "$FAIL" -eq 0 ]; then echo "PASS: deps ($PASS)";else echo "FAIL: deps ($FAIL failed, $PASS passed)"; exit 1; fi
