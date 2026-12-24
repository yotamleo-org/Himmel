#!/usr/bin/env bash
# evidence: A Claude Code transcript user row is the operator's only when it carries origin.kind human: a delegated-task wake, a leading slash relay, a leading dollar-word relay and a plain SDK message with no origin are each an unreadable sender, neither eligible nor a delivery, while a human-origin message (even one that only contains those words) stays operator and a chief's cross-session row keeps its class; the hand-over brief still holds an unmarked message, listed as sender unknown and never as the operator's, and an unmarked newest row does not stop it being written.
# verify: fix
# mutate: scripts/eval/chief-load-inventory.py::return isinstance(origin, dict) and origin.get("kind") == "human"
set -u
# not-shown: a live Claude Code or T3 session, so which origin a real build records for a message typed at the terminal, queued behind a running turn or typed in a T3 thread (https://docs.anthropic.com/en/docs/claude-code/overview); the pack after a compaction, verify and verify --fresh, and the cuts at the budget and the cap, which scripts/handover/test-hop-brief.sh covers

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

[ -f scripts/lib/transcript_deliveries.py ] || fail "no transcript_deliveries.py at this ref"
. scripts/lib/prim.sh || fail "no prim.sh"
: "${TMPDIR:?}"
W="$(tmpdir)" || fail "no scratch dir"
trap 'rm -rf "$W"' EXIT

echo "1. Only a message marked as typed by a person counts as the operator's: four unmarked rows, two marked ones."
out="$(python3 -I - "$PWD/scripts/lib" "$W" <<'PY'
import json, os, sys
lib, work = sys.argv[1], sys.argv[2]
sys.path.insert(0, lib)
import transcript_deliveries as td

CHIEF = "T-chief"
SDK = {"userType": "external", "entrypoint": "t3-code", "promptSource": "sdk", "turnOrigin": "sdk"}
HUMAN = {"userType": "external", "entrypoint": "cli", "promptSource": "typed", "turnOrigin": "human", "origin": {"kind": "human"}}
CHIEF_ROW = {"type": "user", "isMeta": True, "origin": {"kind": "peer"}, "message": {"role": "user", "content":
             '<cross-session-message from="uds:/run/x.sock" from-name="T-chief" from-mode="prompting">\nRULING-OP the chief ruling\n</cross-session-message>'}}
SHAPES = [
    ("delegated-wake", SDK, "Delegated task node:delegated-task:fixture-1 (Fixture task) in child thread thread:fixture-b [completed]:\nWAKE-D done", False),
    ("leading-slash", SDK, "/review SLASH-S a relay that starts with a slash", False),
    ("leading-dollar", SDK, "$deploy DOLLAR-S a relay that starts with a dollar word", False),
    ("plain-sdk", SDK, "PLAIN-P a message with no prefix and no origin", False),
    ("operator", HUMAN, "OPER-O keep the scope to one file", True),
    ("operator-contains", HUMAN, "OPER-K read the Delegated task wake in child thread t, then docs/notes and $HOME/notes", True),
]
bad = []
for name, meta, text, want_operator in SHAPES:
    path = os.path.join(work, name + ".jsonl")
    row = dict({"type": "user", "message": {"role": "user", "content": text}}, **meta)
    with open(path, "w") as f:
        for r in (CHIEF_ROW, row):
            f.write(json.dumps(r) + "\n")
    items = {it.id: (it, el, dl) for it, el, dl in td.classify(td.read_rows(path), [CHIEF])}
    it, el, dl = items["L2"]
    ctl = items["L1"]
    print("   %-18s (kind %s, eligible %s, delivery %s)" % (name, it.kind, el, dl))
    if want_operator and not (it.kind == "operator" and el and dl):
        bad.append(name)
    if not want_operator and (it.kind != "unreadable-sender" or el or dl):
        bad.append(name)
    if not (ctl[0].kind == "cross-session" and ctl[0].sender == CHIEF and ctl[1] and ctl[2]):
        bad.append(name + "-chief-control")
print("BAD=" + ", ".join(bad))
PY
)" || fail "the classifier did not run"
printf '%s\n' "$out" | grep -v '^BAD='
bad="$(printf '%s\n' "$out" | sed -n 's/^BAD=//p')"
[ -z "$bad" ] || fail "misclassified: $bad"

echo "2. the eval reader gives the same answer for a row with no origin and a row with origin.kind human"
ev="$(python3 -I - "$PWD/scripts/eval" <<'PY'
import importlib.util, os, sys
spec = importlib.util.spec_from_file_location("cli", os.path.join(sys.argv[1], "chief-load-inventory.py"))
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)
text = "Delegated task node:t:1 (Fixture) in child thread th [completed]:\nWAKE-D done"
sdk = m.classify_trigger(text, m.row_sender_known({"type": "user", "promptSource": "sdk"}))
human = m.classify_trigger(text, m.row_sender_known({"type": "user", "origin": {"kind": "human"}}))
print("   no origin: %s; origin.kind human: %s" % (sdk, human))
print("OK" if (sdk, human) == ("unreadable-sender", "operator") else "NO")
PY
)" || fail "the eval reader did not run"
printf '%s\n' "$ev" | grep -v '^OK$\|^NO$'
[ "$(printf '%s\n' "$ev" | tail -1)" = OK ] || fail "the eval reader still calls a row with no origin an operator"

echo "3. a message with no sender is still in the hand-over brief, under its own heading"
unset HIMMEL_CONSOLE_NAME HIMMEL_CONSOLE_LEG CLAUDE_CONFIG_DIR GIT_CONFIG_GLOBAL GIT_TEMPLATE_DIR XDG_CONFIG_HOME
export HOME="$W/home"
export HANDOVER_DIR="$W/handovers"
export GIT_CONFIG_NOSYSTEM=1
mkdir -p "$HOME" "$HANDOVER_DIR"
git init -q -b fix/fixture "$W/wt" || fail "git init failed"
git -C "$W/wt" -c commit.gpgsign=false -c user.name=fixture -c user.email=fixture commit -q --allow-empty -m base || fail "git commit failed"
DOC="$HANDOVER_DIR/doc.md"
python3 -I - "$W/brief.jsonl" "$DOC" <<'PY' || fail "no fixture transcript"
import json, sys
open(sys.argv[2], "w").write("# PROJ-1\n\n> **Token:** your chief is **`T-chief`**.\n> **Prior art:** none.\n\n## Results (newest at the bottom)\n")
def chief(text):
    return {"type": "user", "isMeta": True, "origin": {"kind": "peer"}, "message": {"role": "user", "content":
            '<cross-session-message from="uds:/run/x.sock" from-name="T-chief" from-mode="prompting">\n%s\n</cross-session-message>' % text}}
def plain(text):
    return {"type": "user", "promptSource": "sdk", "message": {"role": "user", "content": text}}
rows = [chief("RULING-1 first"), plain("TYPED-T keep the scope to one file"), chief("RULING-2 later"),
        plain("Delegated task node:t:1 (Fixture) in child thread th [completed]:\nWAKE-D done")]
open(sys.argv[1], "w").write("".join(json.dumps(r) + "\n" for r in rows))
PY
python3 -I scripts/handover/hop-brief.py write --transcript "$W/brief.jsonl" --doc "$DOC" --worktree "$W/wt" --out "$W/brief.md" >/dev/null 2>&1
rc=$?
echo "   write exit: $rc"
[ "$rc" = 0 ] || fail "the hand-over brief was not written"
grep -E '^Sender unknown:|^item |TYPED-T|WAKE-D' "$W/brief.md" | sed 's/^/   /'
{ grep -qx 'Sender unknown:' "$W/brief.md" && grep -qx 'item L2 (sender-unknown)' "$W/brief.md" \
    && grep -qx '> | TYPED-T keep the scope to one file' "$W/brief.md" && grep -qx 'item L4 (sender-unknown)' "$W/brief.md"; } \
    || fail "the brief does not hold the unmarked messages as sender unknown"
grep -q '^item L[24] (operator' "$W/brief.md" && fail "an unmarked message is named as the operator's"

echo "EVIDENCE-CLAIM holds"
