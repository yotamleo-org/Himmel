#!/usr/bin/env python3
"""Shape a chief predecessor doc and its seams like the measured 28 November recovery chief.

usage: build-fixture.py <doc> <seam dir> <handover root> <session id>

<doc> is a chief doc `chief.sh new` wrote: its Live state and Current direction are rewritten.
<seam dir> receives the files the suite points chief.sh at (the env names are in the suite):
  mirror/            the Jira mirror: operator-directed To Do tickets, and Done tickets for priority:
  open-notes.sh      a stub for CHIEF_OPEN_NOTES (RESUME docs)
  resume-rows.sh     a stub for CHIEF_MUST_RESUME_ROWS
  prs.json           the open PRs, for ORPHAN_PR_CHECK_PRS and ORPHAN_PR_CHECK_PRS_ALL
  facts-prs.sh       a stub for HANDOFF_FACTS_PRS
  az-stub.sh         a stub for ACTION_ZERO_SCRIPT: raw rows plain, one verdict line each with --summary
  cfg/               a CLAUDE_CONFIG_DIR holding nine judge-ro subagents of <session id>
  expected-direction.txt, expected-live.txt   what the doc must carry byte for byte
"""
import json
import os
import sys

doc, seam, root, sid = sys.argv[1:5]
os.makedirs(seam, exist_ok=True)
W = "alpha bravo charlie delta echo foxtrot golf hotel india juliet kilo lima mike november oscar papa quebec romeo sierra tango".split()


def words(seed, n):
    return " ".join(W[(seed * 7 + i * 3) % len(W)] for i in range(n))


def put(rel, text, mode=None):
    p = os.path.join(seam, rel)
    os.makedirs(os.path.dirname(p), exist_ok=True)
    with open(p, "w", encoding="utf-8") as f:
        f.write(text)
    if mode:
        os.chmod(p, mode)
    return p


# --- the queue: 43 segments, 26 held -------------------------------------------------------------
resume_dir = os.path.join(seam, "resume")
os.makedirs(resume_dir, exist_ok=True)
segs = []
owned = [("#4101", "4101", "FIX-4102"), ("FIX-4102", "4102", "FIX-4102"), ("4103", "4103", "FIX-4103")]
for i, (subj, n, key) in enumerate(owned):
    r = os.path.join(resume_dir, "resume-%s.md" % n)
    put("resume/resume-%s.md" % n, "# resume %s\n" % n)
    segs.append("%s %s HELD until %s lands (%s) wake=pr:%s resume=%s" % (subj, words(i, 5), words(i + 3, 3), words(i, 24), n, r))
for i in range(3, 20):
    segs.append("DEMO-%d %s HELD until DEMO-%d is Done (%s; %s) wake=done:DEMO-%d resume=%s/resume-4101.md" % (7000 + i, words(i, 6), 7100 + i, words(i, 22), words(i + 1, 16), 7100 + i, resume_dir))
segs.append("DEMO-7500 operator signs off the cut HELD until the operator runs it (%s)" % words(2, 30))
segs.append("(%s HELD until it lands) DEMO-7501 %s" % (words(3, 5), words(4, 40)))
segs.append("DEMO-7502 %s HELD until later (%s) wake=done:DEMO-7102 resume=%s/resume-4101.md …" % (words(5, 5), words(5, 30), resume_dir))
segs.append("DEMO-7503 %s HELD until later (%s unbalanced" % (words(6, 4), words(6, 20)))
segs.append("DEMO-7504 %s HELD until it ends (%s)" % (words(7, 5), words(7, 18)))
segs.append("DEMO-7505 %s HELD until it ends (%s)" % (words(8, 5), words(8, 18)))
for i in range(3):
    segs.append("DEMO-76%02d operator-owed: %s" % (i, words(i, 14)))
for i in range(43 - len(segs)):
    segs.append("%s done this shift %s%s" % (words(i + 20, 3), words(i + 9, 12), " DEMO-20300" if i == 0 else ""))
segs = segs[:43]
queue = "(ZB 08:10Z; MERGED this shift none) " + " | ".join(segs)
queue_tail = ""

# --- priority: 403 keys, 120 of them Done in the mirror ------------------------------------------
PRIO = "HIMMEL" + "-%d"
keys = [PRIO % (11000 + i) for i in range(403)]
groups = []
for g in range(50):
    part = keys[g * 8:(g + 1) * 8]
    if part:
        groups.append(" ".join(part))
priority = " | ".join(groups)
done_keys = keys[::3][:120]

# --- the mirror -----------------------------------------------------------------------------------
mirror = os.path.join(seam, "mirror")
os.makedirs(mirror, exist_ok=True)
with open(os.path.join(mirror, ".cursor.json"), "w") as f:
    f.write('{"lastSync":"x"}\n')
for k in done_keys:
    with open(os.path.join(mirror, k + ".md"), "w", encoding="utf-8") as f:
        f.write('---\nstatusCategory: "Done"\nlabels: []\nfixVersions: ["v1.1.3"]\ncreated: "2026-11-01T00:00:00.000+0000"\npriority: "Medium"\n---\n# %s: done\n' % k)
op_keys = []
for i in range(389):
    k = "DEMO-%d" % (20000 + i)
    op_keys.append(k)
    with open(os.path.join(mirror, k + ".md"), "w", encoding="utf-8") as f:
        f.write('---\nstatusCategory: "To Do"\nlabels: ["operator-directed", "x"]\nfixVersions: ["v1.1.3"]\ncreated: "2026-11-2%dT00:00:00.000+0000"\npriority: "High"\n---\n# %s: %s\n' % (i % 8, k, words(i, 9)))

with open(os.path.join(mirror, "DEMO-29999.md"), "w", encoding="utf-8") as f:
    f.write('---\nstatusCategory: "To Do"\nlabels: ["operator-directed"]\nfixVersions: ["v1.1.3"]\ncreated: "2099-01-01T00:00:00.000+0000"\npriority: "High"\n---\n# DEMO-29999: filed after the predecessor\n')
op_keys.append("DEMO-29999")

# --- the open PRs ---------------------------------------------------------------------------------
prs = [{"number": 4101, "headRefName": "feat/fix-4102-a", "isCrossRepository": False, "author": {"login": "w"}},
       {"number": 4102, "headRefName": "feat/fix-4102-b", "isCrossRepository": False, "author": {"login": "w"}},
       {"number": 4103, "headRefName": "feat/fix-4103-c", "isCrossRepository": False, "author": {"login": "w"}}]
put("prs.json", json.dumps(prs) + "\n")
put("facts-prs.sh", "#!/usr/bin/env bash\n" + "".join("echo '#%d [FIX-%d] %s (feat/fix-%d-x)'\n" % (4101 + i, 4102 + (i == 2), words(i, 6), 4102 + (i == 2)) for i in range(3)), 0o755)

# --- RESUME docs and rows ------------------------------------------------------------------------
notes = []
for i in range(15):
    p = os.path.join(seam, "resume", "note-%d-RESUME.md" % i)
    put("resume/note-%d-RESUME.md" % i, "# brief\n\n## Results\n- 10:00 LIVE - started\n")
    notes.append("NOTE\tDEMO-%d\t%s\t2026-11-27T10:00:00Z\topen\torig=-" % (9000 + i, p))
put("open-notes.sh", "#!/usr/bin/env bash\n" + "".join("printf '%s\\n' '" + n + "'\n" for n in notes) + "echo '# open-notes: complete n=15 unverified=0 merge_hidden=0 mirror_cursor_age_min=0'\n", 0o755)
rows = ["RESUME\tv1.1.3\tDEMO-%d In Progress, no worker: %s" % (9100 + i, words(i, 60)) for i in range(7)]
rows.insert(0, "RESUME\tv1.1.3\tDEMO-9200 In Progress, no worker, unavailable: re-run: bash next-dispatchable.sh --resume-only check it: %s" % words(1, 40))
put("resume-rows.sh", "#!/usr/bin/env bash\n" + "".join("printf '%s\\n' '" + r + "'\n" for r in rows), 0o755)

# --- the ACTION ZERO stub -----------------------------------------------------------------------
locks = "\n".join("slug=sl%02d session=s%02d host=h age=%ds status=%s" % (i, i, 100 + i, "STALE-DEAD" if i == 5 else "OK") for i in range(26))
procs = "\n".join("%d claude N%d" % (3000 + i, 100 + i) for i in range(27))
verdict = "locks: 1 not ok | 26 held at the root | STALE-DEAD sl05\\nhead: 4c508a62b0000000000000000000000000000000 https://example.invalid/r.git\\nbank: PROCEED | worker=unknown five_hour=9 seven_day=91\\nprocs: 1 not ok | 27 sessions match DEMO- | no manifest row: N126\\nload: 1.00, 1.00, 1.00\\nlock: free"
put("az-stub.sh", r'''#!/usr/bin/env bash
sum=""
while [ "$#" -gt 0 ]; do case "$1" in --summary) sum="$2"; shift 2 ;; *) shift ;; esac; done
raw() {
printf '== LOCKS (swept at the root)\n%s\n== HEAD\n4c508a62b0000000000000000000000000000000\n== BANK\nbank ok\nPROCEED\n== PROCS\n%s\n== LOAD\n1.00, 1.00, 1.00\n== LOCK (this document)\nfree\n' "$1" "$2"
}
LOCKS='__LOCKS__'
PROCS='__PROCS__'
if [ -n "$sum" ]; then
    raw "$LOCKS" "$PROCS" > "$sum"
    printf '__VERDICT__\n'
else
    raw "$LOCKS" "$PROCS"
fi
'''.replace("__LOCKS__", locks).replace("__PROCS__", procs).replace("__VERDICT__", verdict), 0o755)

# --- judges ---------------------------------------------------------------------------------------
reg = os.path.join(seam, "cfg", "projects", "-fixture", sid, "subagents")
os.makedirs(reg, exist_ok=True)
open(os.path.join(seam, "cfg", "projects", "-fixture", sid + ".jsonl"), "w").close()
for i in range(9):
    with open(os.path.join(reg, "agent-a%02d.meta.json" % i), "w") as f:
        f.write(json.dumps({"agentType": "judge-ro", "description": "Judge j88%02da on DEMO-88%02d" % (i, i), "toolUseId": "toolu_%d" % i}) + "\n")

# --- the direction: 11,320 bytes of OPERATOR lines ------------------------------------------------
lines = ["Chain order: 0 CI blocker, then 1 audit tickets. In work: the fixture. Waits on the operator: the v1.1.3 tag."]
n = 0
while len("\n\n".join(lines)) < 11200:
    lines.append("OPERATOR 11-05 %s (BINDING, carry to every successor): %s." % (chr(65 + n % 26) + chr(65 + (n // 26) % 26), words(n, 60)))
    n += 1
direction = "\n\n".join(lines)
direction = direction + "\n\n" + ("x" * (11320 - len(direction) - 2))
direction = direction[:11320]
put("expected-direction.txt", direction + "\n")

# --- the never-capped Live state fields ------------------------------------------------------------
live_fields = [
    ("epics", "DEMO-1 DEMO-2 DEMO-3"),
    ("decisions", "(46) other ruling"),
    ("versions", "v1.1.3 v1.1.4"),
    ("focus-version", "v1.1.3 (the promise)"),
    ("focus-plan", "specs/versions/v1.1.3-goals.md"),
    ("rm", "release manager row"),
    ("tracker-plan", "tracker plan row"),
]
put("expected-live.txt", "".join("%s: %s\n" % kv for kv in live_fields))

# --- rewrite the doc -----------------------------------------------------------------------------
out, sec = [], None
for ln in open(doc, encoding="utf-8").read().split("\n"):
    if ln.startswith("## "):
        sec = ln[3:]
        if sec == "Current direction":
            out.append(ln)
            out.append("")
            out.append(direction)
            out.append("")
            continue
        out.append(ln)
        if sec == "Live state":
            pass
        continue
    if sec == "Current direction":
        continue
    if sec == "Live state" and ln.startswith("queue:"):
        out.append("queue: " + queue)
        continue
    if sec == "Live state" and ln.startswith("epics:"):
        for k, v in live_fields:
            out.append("%s: %s" % (k, v))
        out.append("priority: " + priority)
        continue
    if sec == "Live state" and ln.startswith("decisions:"):
        continue
    out.append(ln)
with open(doc, "w", encoding="utf-8") as f:
    f.write("\n".join(out))
