#!/usr/bin/env bash
# shellcheck disable=SC2015,SC2154,SC2034
# scripts/handover/chief/test-chief-c.sh — RED/GREEN suite for chief.sh
#
# Every case runs against a TEMP handover root AND a throwaway fixture
# "repo" (a fresh `git init` holding REAL copies of scripts/handover,
# scripts/lib and docs/handover, the rest of scripts/ and docs/ symlinked
# back to this checkout's real ones): chief.sh resolves its own "repo"
# from its OWN location (`git -C $HERE rev-parse --git-common-dir`),
# never the cwd, and git resolves a symlinked dir
# physically -- so a symlinked scripts/ would resolve to this checkout's
# PRIMARY, whose path lives under this operator's real home directory, embed
# it into every doc chief.sh writes and trip the private-string-leak check
# (case 8). The suite runs chief.sh from the fixture's copy, so the
# resolved repo path is a clean temp path.
#
# Platform guard: POSIX bash 3.2+; exercises chief.sh, whose --arm
# launches through konsole (Linux/KDE) or the konsole-macos.sh shim on
# macOS (see chief.sh's own header) — same platform scope.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=testlib-chief.sh
. "$HERE/testlib-chief.sh"

hours_ago95() { date -d "$1 hours ago" '+%Y%m%d%H%M' 2>/dev/null || date -v-"$1"H '+%Y%m%d%H%M'; }  # gnu-ok: GNU date -d is paired with BSD date -v on this line
item95() {
    local f="$root/tester/$1/specs/$2"
    mkdir -p "$(dirname "$f")"
    printf '# MARKER95 heading\n\nMARKER95 body\n' > "$f"
    [ -z "${3:-}" ] || touch -t "$(hours_ago95 "$3")" "$f"
}
next95() { chief next --bucket "${1}dst" --doc "$root/tester/$1/DEMO-nextleg-${today}A-chief.md" >/dev/null 2>&1; }
handoff95() { printf '%s' "$root/tester/$1/DEMO-nextleg-${today}A-chief-HANDOFF.md"; }
heading95='^## Start, plan and design in flight$'
stamp95='changed [0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}$'

chief new --bucket inf95a >/dev/null
item95 inf95a designs/DEMO-951-alpha-design.md 3
item95 inf95a plan/2026-01-01-beta-plan.md
next95 inf95a
h95="$(handoff95 inf95a)"
check "95a one section heading" "$(grep -c "$heading95" "$h95")" "1"
check "95a two pointer lines" "$(grep -c '^- specs/' "$h95")" "2"
check "95a a design line carries its path, kind and key" "$(grep -cE "^- specs/designs/DEMO-951-alpha-design\.md — design, DEMO-951, $stamp95" "$h95")" "1"
check "95a a name with no key says so" "$(grep -cE "^- specs/plan/2026-01-01-beta-plan\.md — plan, no ticket key, $stamp95" "$h95")" "1"
check "95a the newest item comes first" "$(grep -m 1 '^- specs/' "$h95" | grep -c 'beta-plan')" "1"
check "95a no count line under the cap" "$(grep -c '^+[0-9]* more$' "$h95")" "0"
check "95a the note tells the successor to open an item only when it acts" "$(grep -c 'open an item only when you act on it' "$h95")" "1"

chief new --bucket inf95b >/dev/null
item95 inf95b proposals/DEMO-952-oldest-grill.md 5
item95 inf95b designs/DEMO-953-middle-design.md 3
item95 inf95b plans/DEMO-954-newest-plan.md
CHIEF_INFLIGHT_CAP=2 next95 inf95b
h95="$(handoff95 inf95b)"
check "95b two pointer lines at a cap of two" "$(grep -c '^- specs/' "$h95")" "2"
check "95b the third item is one count line" "$(grep -c '^+1 more$' "$h95")" "1"
check "95b the third item has no line of its own" "$(grep -c 'DEMO-952-oldest-grill' "$h95")" "0"

chief new --bucket inf95c >/dev/null
next95 inf95c
check "95c no specs directory writes no heading" "$(grep -c "$heading95" "$(handoff95 inf95c)")" "0"
chief new --bucket inf95d >/dev/null
item95 inf95d designs/DEMO-955-side.md.critic-plan-r1.md
item95 inf95d designs/DEMO-955-side.estimate.json
item95 inf95d plan/DEMO-956/nested.md
item95 inf95d specs-other/DEMO-957-elsewhere.md
item95 inf95d decisions/DEMO-958-ruling.md
item95 inf95d designs/DEMO-959-stale.md
touch -t 202001010000 "$root/tester/inf95d/specs/designs/DEMO-959-stale.md"
next95 inf95d
h95="$(handoff95 inf95d)"
check "95c sidecars, nested files, other directories and stale items write no heading" "$(grep -c "$heading95" "$h95")" "0"
check "95c and no pointer line" "$(grep -c '^- specs/' "$h95")" "0"
check "95c and no count line" "$(grep -c '^+[0-9]* more$' "$h95")" "0"

h95="$(handoff95 inf95a)"
check "95d the item is listed" "$(grep -c 'DEMO-951-alpha-design' "$h95")" "1"
check "95d no item body or heading in the HANDOFF" "$(grep -c 'MARKER95' "$h95")" "0"
check "95d no item body or heading in the successor doc" "$(grep -c 'MARKER95' "$root/tester/inf95adst/DEMO-nextleg-${today}B-chief.md")" "0"

chief new --bucket inf95e >/dev/null
printf 'not a directory\n' > "$root/tester/inf95e/specs"
rc95=0; next95 inf95e || rc95=$?
check "95e a source that cannot be read: next exits 0" "$rc95" "0"
check "95e and writes no heading" "$(grep -c "$heading95" "$(handoff95 inf95e)")" "0"
chief new --bucket inf95f >/dev/null
item95 inf95f plans/DEMO-960-readable.md
mkdir -p "$root/tester/inf95f/specs/designs"
chmod 000 "$root/tester/inf95f/specs/designs"
rc95=0; next95 inf95f || rc95=$?
chmod 755 "$root/tester/inf95f/specs/designs"
check "95e one unreadable directory: next exits 0" "$rc95" "0"
check "95e and the readable directories are still listed" "$(grep -c 'DEMO-960-readable' "$(handoff95 inf95f)")" "1"

chief new --bucket inf95x >/dev/null
chief new --bucket inf95y >/dev/null
item95 inf95y designs/DEMO-961-budget.md
next95 inf95x
HANDOFF_BUDGET_BYTES="$(wc -c < "$(handoff95 inf95x)")" next95 inf95y
h95="$(handoff95 inf95y)"
check "95f the pointer bytes tip the note into the pointer pass" "$(grep -c 'over the HANDOFF size budget — read the tail of' "$h95")" "1"
check "95f the pointer is still listed" "$(grep -c 'DEMO-961-budget' "$h95")" "1"
check "95f the over-budget note names the pointer bytes" "$(grep -cE '^> HANDOFF over budget: .*in-flight pointers [0-9]+ bytes' "$h95")" "1"

missing_script_paths() {
    local f t
    for f in "$@"; do
        [ -r "$f" ] || { printf 'unreadable: %s\n' "$f"; continue; }
        # shellcheck disable=SC2016  # a literal ERE: the $ { } are characters to match, not expansions
        grep -oE '[A-Za-z0-9_./${}<>-]+\.(sh|mjs)' "$f" 2>/dev/null | sort -u | while IFS= read -r t; do
            t=${t#*>/}
            case "$t" in *[\$\{\<]*|/*|.*|*..*|*/X.sh) continue ;; esac
            case "$t" in */*) ;; *) continue ;; esac
            [ -e "$REPO_REAL/$t" ] || [ -e "$REPO_REAL/scripts/$t" ] || [ -e "$REPO_REAL/scripts/handover/$t" ] || printf '%s\n' "$t"
        done
    done
}
fix96="$tmp/fix96"; mkdir -p "$fix96"
# shellcheck disable=SC2016  # the backticks are literal HANDOFF text
{ cat "$REPO_REAL/docs/handover/chief-handoff-template.md"
  printf '\n**Fork PR merge:** `bash <anchor>/scripts/handover/chief-kit/merge-fork-pr.sh acme-org/qmd 52 <head>`\n'; } > "$fix96/handoff-wrong.md"
# shellcheck disable=SC2016  # the backticks are literal HANDOFF text
{ cat "$REPO_REAL/docs/handover/chief-handoff-template.md"
  printf '\n**Fork PR merge:** `bash <anchor>/scripts/handover/merge-fork-pr.sh acme-org/qmd 52 <head>`\n'; } > "$fix96/handoff-right.md"
check "96a a HANDOFF that names chief-kit/merge-fork-pr.sh is caught" "$(missing_script_paths "$fix96/handoff-wrong.md")" "scripts/handover/chief-kit/merge-fork-pr.sh"
check "96b the same HANDOFF naming scripts/handover/merge-fork-pr.sh is clean" "$(missing_script_paths "$fix96/handoff-right.md")" ""
check "96b2 an unreadable document fails the scan instead of passing it empty" "$(missing_script_paths "$fix96/no-such.md")" "unreadable: $fix96/no-such.md"
chief new --bucket p96 >/dev/null
next95 p96
check "96c the HANDOFF the writer renders names no missing script path" "$(missing_script_paths "$(handoff95 p96)")" ""
check "96c the chief docs name no missing script path" "$(missing_script_paths "$REPO_REAL/docs/handover/chief-handoff-template.md" "$REPO_REAL/docs/handover/chief-template.md" "$REPO_REAL/docs/handover/running-a-chief.md" "$REPO_REAL/docs/handover/worker-preface.md" "$REPO_REAL/docs/handover/worker-brief-template.md" "$REPO_REAL"/docs/handover/chief-sections/*.md "$HERE/chief.sh")" ""

cfg97="$tmp/cfg97"; sid97="0a1b2c3d-4e5f-4a6b-8c7d-9e0f1a2b3c4d"
reg97="$cfg97/projects/-fixture/$sid97/subagents"
mkdir -p "$reg97"
: > "$cfg97/projects/-fixture/$sid97.jsonl"
printf '{"agentType":"judge-ro","description":"Judge j9844a on DEMO-9844","toolUseId":"toolu_a"}\n' > "$reg97/agent-a97a.meta.json"
printf '{"agentType":"judge-ro","description":"Judge j9844b on DEMO-9844","toolUseId":"toolu_b"}\n' > "$reg97/agent-a97b.meta.json"
printf '{"agentType":"judge-ro","description":"Delta judge PR 3579","toolUseId":"toolu_c"}\n' > "$reg97/agent-a97c.meta.json"
printf '{"agentType":"Explore","description":"Judge j9844d on DEMO-9844","toolUseId":"toolu_d"}\n' > "$reg97/agent-a97d.meta.json"
printf '{"agentType":"judge-ro","description":"Judge j9844e on DEMO-9844","toolUseId":"toolu_e"}\n' > "$reg97/agent-a97e.meta.json"
mkdir -p "$root/tester/repo/verdicts/j9844b" "$root/tester/repo/verdicts/j9844e"
printf '# VERDICT j9844b - judge\n' > "$root/tester/repo/verdicts/j9844b/judge.md"
printf '# VERDICT j9844e - judge\n' > "$root/tester/repo/verdicts/j9844e/judge.md"
touch -t 202001010000 "$root/tester/repo/verdicts/j9844e/judge.md"
out97="$(chief new --bucket p97)"
CLAUDE_CONFIG_DIR="$cfg97" CLAUDE_CODE_SESSION_ID="$sid97" chief next --bucket p97 >/dev/null 2>&1
doc97B="$root/tester/p97/DEMO-nextleg-${today}B-chief.md"
full97="${doc97B%.md}.action-zero.txt"
check "97 a judge qid dispatched with no verdict file is listed JUDGE-OWED, with its brief, in the full output file" "$(grep -c '^JUDGE-OWED j9844a — Judge j9844a on DEMO-9844 — brief: ' "$full97")" "1"
check "97 the doc names the owed judges by qid and key" "$(grep -c '^judges owed: 3 | j9844a DEMO-9844, unknown, j9844e DEMO-9844$' "$doc97B")" "1"
check "97 control: a judge qid with a verdict file is not listed" "$(cat "$doc97B" "$full97" | grep -c 'j9844b')" "0"
check "97 a reused qid whose only verdict predates the dispatch is still owed" "$(grep -c '^JUDGE-OWED j9844e — ' "$full97")" "1"
check "97 a judge-ro child with no qid is listed unknown" "$(grep -c '^JUDGE-OWED unknown (a97c: Delta judge PR 3579)' "$full97")" "1"
check "97 a child that is not judge-ro is not listed" "$(cat "$doc97B" "$full97" | grep -c 'j9844d')" "0"
check "97 the owed list sits inside the pre-computed ACTION ZERO block" \
    "$(awk '/^### Pre-computed by chief.sh next/ {b = NR} /^judges owed: 3 \|/ {o = NR} $0 == "## Live state" {c = NR} END {print (b && b < o && o < c) ? "yes" : "no"}' "$doc97B")" "yes"
HANDOVER_DIR="$root" bash "$QL" release "$root/tester/p97/DEMO-nextleg-${today}A-chief.md" "$(token_of "$out97")" >/dev/null 2>&1
out97n="$(chief new --bucket p97none)"
mkdir -p "$cfg97/projects/-fixture/0a1b2c3d-4e5f-4a6b-8c7d-000000000000"
: > "$cfg97/projects/-fixture/0a1b2c3d-4e5f-4a6b-8c7d-000000000000.jsonl"
CLAUDE_CONFIG_DIR="$cfg97" CLAUDE_CODE_SESSION_ID="0a1b2c3d-4e5f-4a6b-8c7d-000000000000" chief next --bucket p97none >/dev/null 2>&1
check "97 a session with no judge child says none owed" "$(grep -c '^JUDGE-OWED: none$' "$root/tester/p97none/DEMO-nextleg-${today}B-chief.md")" "1"
HANDOVER_DIR="$root" bash "$QL" release "$root/tester/p97none/DEMO-nextleg-${today}A-chief.md" "$(token_of "$out97n")" >/dev/null 2>&1

owe="$fixture_repo/scripts/handover/chief-kit/owe.sh"
export OWED_SHIFT_SECS=21600
ow_add() { local meta='{}'; [ "$3" != proof ] || meta='{"due":"2099-01-01"}'; OWE_NOW_EPOCH="$(( $(date +%s) - $2 ))" bash "$owe" add --bucket "$root/tester/$1" --chief ZZ --kind "$3" --text "$4" --metadata "$meta" >/dev/null; }
ow_handoff() { printf '%s' "$root/tester/$1/DEMO-nextleg-${today}B-chief-HANDOFF.md"; }
ow_plain1=' || (XA 02:1xZ; MERGED 5001) 5051 echo foxtrot'
ow_owed=' || (XB 03:1xZ; MERGED 5002) 5052 the lost proof ticket is owed'
ow_hold=' || (XC 04:1xZ; MERGED 5003) 5053 charlie HOLD until 9001'
ow_plain2=' || (XD 05:1xZ; MERGED 5004) 5054 golf hotel'
ow_file=' || prior XE queue: (XE 06:5xZ; READY 5005) 5055 delta to file after the merge'
mkq own10006a "$q_new$ow_plain1$ow_owed$ow_hold$ow_plain2$ow_file"; run91 own10006a
check "10006 a queue with owed, HOLD and to-file segments: next exits 0" "$rc91" "0"
check "10006 the owed, HOLD and to-file segments stay on the live queue: line, the plain ones move" \
    "$(sed -n 's/^queue: //p' "$root/tester/own10006a/DEMO-nextleg-${today}C-chief.md")" "$q_new$ow_owed$ow_hold$ow_file || chief.sh next queue overflow: older 2, shortened 0, moved 0; list: chief.sh overflow --doc $root/tester/own10006a/DEMO-nextleg-${today}C-chief.md"
printf '## queue: older segments, trimmed by chief.sh next from DEMO-nextleg-%sB-chief\n\n%s\n\n' "$today" "$ow_plain1$ow_plain2" > "$tmp/own10006a.want-hist"
check "10006 the history file holds the plain segments, byte for byte, and no owed one" "$(cmp -s "$tmp/own10006a.want-hist" "$root/tester/own10006a/specs/decisions/chief-history-$today.md" && echo same || echo differs)" "same"
mkq own10006b "$q_new$ow_owed$ow_hold"; run91 own10006b
check "10006 a queue whose older segments are all owed is seeded whole" "$(sed -n 's/^queue: //p' "$root/tester/own10006b/DEMO-nextleg-${today}C-chief.md")" "$q_new$ow_owed$ow_hold"
check "10006 and no history file is written for it" "$([ -f "$root/tester/own10006b/specs/decisions/chief-history-$today.md" ] && echo yes || echo no)" "no"

mkq own10006c "$q_new"
ow_add own10006c 25200 ticket 'file the fold bug'
ow_add own10006c 3600 ticket 'file the young bug'
ow_add own10006c 36000 proof 'run the live succession'
run91 own10006c
check "10006 a ticket row with no key past one shift refuses next (exit 9)" "$rc91" "9"
check "10006 the refusal names the stale row and its text" "$(printf '%s\n' "$out91" | grep -c 'o1 (chief ZZ, 7 h): file the fold bug')" "1"
check "10006 the refusal does not name the young ticket row or the old proof row" "$(printf '%s\n' "$out91" | grep -cE 'young bug|live succession')" "0"
check "10006 the refusal names the close command" "$(printf '%s\n' "$out91" | grep -c 'owe.sh close --bucket .* --id <id> --key <KEY>')" "1"
check "10006 the refusal writes no HANDOFF" "$([ -f "$(ow_handoff own10006c)" ] && echo yes || echo no)" "no"
bash "$owe" close --bucket "$root/tester/own10006c" --id o1 --key DEMO-77 >/dev/null
run91 own10006c
check "10006 closing the stale ticket row with a key lets next through" "$rc91" "0"
check "10006 the HANDOFF has one Owed section" "$(grep -c '^## Owed$' "$(ow_handoff own10006c)")" "1"
check "10006 the HANDOFF lists the open ticket row" "$(grep -c '^- o2 ticket, owed since .* by ZZ: file the young bug$' "$(ow_handoff own10006c)")" "1"
check "10006 the HANDOFF lists the open proof row" "$(grep -c '^- o3 proof, owed since .* by ZZ: run the live succession$' "$(ow_handoff own10006c)")" "1"
check "10006 the HANDOFF does not list the closed row" "$(grep -c 'file the fold bug' "$(ow_handoff own10006c)")" "0"
mkq own10006d "$q_new"
ow_add own10006d 3600 ticket 'file the young bug'
OWED_SHIFT_SECS=60 run91 own10006d
check "10006 OWED_SHIFT_SECS sets the shift: a one-hour row is past a one-minute shift (exit 9)" "$rc91" "9"
OWED_SHIFT_SECS=0090 run91 own10006d
check "10006 a zero-padded OWED_SHIFT_SECS reads as decimal, not octal (exit 9, not an arithmetic error)" "$rc91/$(printf '%s\n' "$out91" | grep -c 'no key after 0 h:')" "9/1"
mkq own10006e "$q_new"; run91 own10006e
check "10006 a bucket with no ledger hands over and has no Owed section" "$rc91/$(grep -c '^## Owed' "$(ow_handoff own10006e)")" "0/0"
mkq own10006f "$q_new"
printf '%s\n' 'not json' > "$root/tester/own10006f/owed.jsonl"; run91 own10006f
check "10006 an unreadable ledger does not refuse next" "$rc91" "0"
check "10006 an unreadable ledger is said on stderr" "$(printf '%s\n' "$out91" | grep -c 'owed ledger .* is unreadable')" "1"
check "10006 an unreadable ledger is said in the HANDOFF" "$(grep -c 'owed.jsonl could not be read' "$(ow_handoff own10006f)")" "1"

sx_live='- 10:10 SILENT-ACT N1 live-silent (pid 4, never ended) owed=o3 last="the hook table is stale; run bash fix.sh" silent=95m signal=capped-waker'
sx_doc() { printf '%s' "$root/tester/$1/DEMO-nextleg-${today}B-chief.md"; }
mkq own11528a "$q_new"; printf '%s\n' "$sx_live" >> "$(sx_doc own11528a)"; run91 own11528a
check "11528 a live-silent worker with no act recorded refuses next (exit 12)" "$rc91" "12"
check "11528 the refusal names the worker and its last words" "$(printf '%s\n' "$out91" | grep -c 'silent-owed N1 .*the hook table is stale; run bash fix.sh')" "1"
check "11528 the refusal names the bullet that records the act" "$(printf '%s\n' "$out91" | grep -cF 'SILENT-ACTED N1 unblocked|relaunched|closed')" "1"
check "11528 the refusal writes no HANDOFF" "$([ -f "$(ow_handoff own11528a)" ] && echo yes || echo no)" "no"
printf '%s\n' '- 10:30 SILENT-ACTED N1 unblocked: ran fix.sh from the chief session' >> "$(sx_doc own11528a)"; run91 own11528a
check "11528 a SILENT-ACTED bullet for the worker lets next through" "$rc91" "0"
mkq own11528b "$q_new"
printf '%s\n' '- 10:10 SILENT-ACT N1 nudged silent=50m signal=capped-waker' '- 10:11 SILENT-ACT N1 relaunched silent=95m signal=capped-waker' >> "$(sx_doc own11528b)"; run91 own11528b
check "11528 a nudge or a relaunch is not a live-silent worker: next is not refused" "$rc91" "0"
mkq own11528c "$q_new"; printf '%s\n' "$sx_live" '- 10:30 SILENT-ACTED N2 unblocked: another worker' >> "$(sx_doc own11528c)"; run91 own11528c
check "11528 another worker's act leaves the refusal in place (exit 12)" "$rc91" "12"

ru_notes="$tmp/open-notes-11794.sh"
printf '#!/usr/bin/env bash\nprintf "NOTE\\tDEMO-9301\\t/x/DEMO-9301-N9-thing-RESUME.md\\t2026-11-20T08:00:00Z\\tstatus=To Do\\torig=-\\n# open-notes: complete n=1 unverified=0 merge_hidden=0 mirror_cursor_age_min=0\\n"\n' > "$ru_notes"
mkq own11794a "$q_new"; printf '{"workers":[]}\n' > "$root/tester/own11794a/DEMO-nextleg-${today}B-chief.fleet.json"
CHIEF_OPEN_NOTES="$ru_notes" run91 own11794a
check "11794 an open RESUME doc with no wake refuses next (exit 13)" "$rc91" "13"
check "11794 the refusal names the key and the resume doc" "$(printf '%s\n' "$out91" | grep -c 'resume-unowned DEMO-9301 /x/DEMO-9301-N9-thing-RESUME.md ')" "1"
check "11794 the refusal writes no HANDOFF" "$([ -f "$(ow_handoff own11794a)" ] && echo yes || echo no)" "no"
printf '%s\n' '- 10:40 pool-disposition: DEMO-9301 hold waits on PR 555 wake=pr:555' >> "$(sx_doc own11794a)"
CHIEF_OPEN_NOTES="$ru_notes" run91 own11794a
check "11794 a pool-disposition line outside the Live state leaves the refusal in place (exit 13)" "$rc91" "13"
awk '{ print } $0 == "decisions: (46) other ruling" { print "pool-disposition: DEMO-9301 hold waits on PR 555 wake=pr:555" }' "$(sx_doc own11794a)" > "$tmp/own11794a.doc" && mv "$tmp/own11794a.doc" "$(sx_doc own11794a)"
CHIEF_OPEN_NOTES="$ru_notes" run91 own11794a
check "11794 a Live state pool-disposition wake for the key lets next through" "$rc91" "0"

sr_template="$fixture_repo/docs/handover/standing-rules-template.md"
sr_file="$root/tester/seedrules/specs/standing-rules.md"
sr_docA="$root/tester/seedrules/DEMO-nextleg-${today}A-chief.md"
sr_out="$(chief new --bucket seedrules 2>&1)"
HANDOVER_DIR="$root" bash "$QL" release "$sr_docA" "$(token_of "$sr_out")" >/dev/null 2>&1
check "standing rules: a first chief start on an empty bucket seeds the file from the template" \
    "$([ -f "$sr_template" ] && cmp -s "$sr_template" "$sr_file" && echo seeded)" "seeded"
check "standing rules: the new chief doc names the station's standing-rules file" \
    "$(grep -cF "$sr_file" "$sr_docA" 2>/dev/null | awk '{ print ($1 > 0) ? "named" : "absent" }')" "named"
printf '%s\n' '# Standing rules' '1. A rule the chief wrote by hand.' > "$sr_file" 2>/dev/null
sr_before="$(cksum < "$sr_file" 2>/dev/null)"
sr_out="$(chief new --bucket seedrules 2>&1)"
HANDOVER_DIR="$root" bash "$QL" release "$root/tester/seedrules/DEMO-nextleg-${today}B-chief.md" "$(token_of "$sr_out")" >/dev/null 2>&1
check "standing rules: a second chief start leaves a hand-edited file byte-identical" \
    "$(cksum < "$sr_file" 2>/dev/null)" "$sr_before"
sr_fail_file="$root/tester/seedfail/specs/standing-rules.md"
chmod 000 "$sr_template"
sr_out="$(chief new --bucket seedfail 2>&1)"
HANDOVER_DIR="$root" bash "$QL" release "$root/tester/seedfail/DEMO-nextleg-${today}A-chief.md" "$(token_of "$sr_out")" >/dev/null 2>&1
chmod 644 "$sr_template"
check "standing rules: a failed seed leaves no partial file behind" \
    "$([ -e "$sr_fail_file" ] && echo partial || echo absent)" "absent"
sr_out="$(chief new --bucket seedfail 2>&1)"
HANDOVER_DIR="$root" bash "$QL" release "$root/tester/seedfail/DEMO-nextleg-${today}B-chief.md" "$(token_of "$sr_out")" >/dev/null 2>&1
check "standing rules: the next chief start after a failed seed seeds the full file" \
    "$(cmp -s "$sr_template" "$sr_fail_file" && echo seeded)" "seeded"
station_private_hits() {
    [ -f "$1" ] || { echo missing; return; }
    { grep -iE '/home/|/Users/|\baccounts? [A-D]\b|\b[A-Z][A-Z0-9]+-[0-9]+\b' "$1"; leak_scan "$1"; } | grep -c .
}
check "standing rules: the shipped template carries no station path, account letter or ticket id" \
    "$(station_private_hits "$REPO_REAL/docs/handover/standing-rules-template.md")" "0"
sr_planted="$tmp/standing-rules-planted.md"
cp "$REPO_REAL/docs/handover/standing-rules-template.md" "$sr_planted" 2>/dev/null || : > "$sr_planted"
printf '%s\n' 'Read /home/fixture/notes.md first.' 'Route paid calls to account A.' >> "$sr_planted"
check "standing rules: control: a planted home path and account letter make the same check fail" \
    "$(station_private_hits "$sr_planted")" "2"

out10906="$(chief new --bucket ren10906 --name recovery-chief)"
tok10906="$(token_of "$out10906")"
pred10906="$root/tester/ren10906/DEMO-nextleg-${today}A-recovery-chief.md"
succ10906="$root/tester/ren10906/DEMO-nextleg-${today}B-v113-chief.md"
printf '{"schema":1,"workers":["/x/worker10906.md"]}\n' > "${pred10906%.md}.fleet.json"
rc10906=0
chief next --bucket ren10906 --name v113-chief --doc "$pred10906" >"$tmp/ren10906.out" 2>&1 || rc10906=$?
check "10906 next --name <new>-chief with an old-name --doc exits 0" "$rc10906" "0"
check "10906 the successor doc takes the new name" "$([ -f "$succ10906" ] && echo yes || echo no)" "yes"
check "10906 the manifest is carried from the predecessor's real path" "$(jq -c 'del(.carried_from, .carried_at)' "${succ10906%.md}.fleet.json" 2>/dev/null)" '{"schema":1,"workers":["/x/worker10906.md"]}'
check "10906 the HANDOFF is written beside the predecessor's real stem" "$([ -f "$root/tester/ren10906/DEMO-nextleg-${today}A-recovery-chief-HANDOFF.md" ] && echo yes || echo no)" "yes"
check "10906 the successor doc names the predecessor's real doc" "$(grep -cF 'DEMO-nextleg-'"${today}"'A-recovery-chief.md' "$succ10906" 2>/dev/null | awk '{print ($1>0)?"yes":"no"}')" "yes"
HANDOVER_DIR="$root" bash "$QL" release "$pred10906" "$tok10906" >/dev/null 2>&1
out10906b="$(chief new --bucket same10906)"
tok10906b="$(token_of "$out10906b")"
chief next --bucket same10906 >/dev/null 2>&1
check "10906 a same-name next still writes the B doc under the same name" "$([ -f "$root/tester/same10906/DEMO-nextleg-${today}B-chief.md" ] && echo yes || echo no)" "yes"
HANDOVER_DIR="$root" bash "$QL" release "$root/tester/same10906/DEMO-nextleg-${today}A-chief.md" "$tok10906b" >/dev/null 2>&1
out10906c="$(chief new --bucket pfx10906 --name night-chief)"
tok10906c="$(token_of "$out10906c")"
chief next --bucket pfx10906 --prefix OTH69 --doc "$root/tester/pfx10906/DEMO-nextleg-${today}A-night-chief.md" >/dev/null 2>&1
check "10906 no --name and a --doc under another prefix keeps the doc's chain name" "$([ -f "$root/tester/pfx10906/OTH69-nextleg-${today}B-night-chief.md" ] && echo yes || echo no)" "yes"
check "10906 no --name and a --doc under another prefix never mints a bare chief successor" "$([ -f "$root/tester/pfx10906/OTH69-nextleg-${today}B-chief.md" ] && echo yes || echo no)" "no"
HANDOVER_DIR="$root" bash "$QL" release "$root/tester/pfx10906/DEMO-nextleg-${today}A-night-chief.md" "$tok10906c" >/dev/null 2>&1

mk10906lean() {
    local b="$1" nm="$2" d
    tok10906lean="$(token_of "$(chief new --bucket "$b" --name "$nm")")"
    d="$root/tester/$b/DEMO-nextleg-${today}A-$nm.md"
    L_dir='In work: the kept ruling.



Second kept ruling.

OPERATOR 2026-11-22 03:20Z (not marked binding): "scale in waves". Wave 1 is about 13 live workers.

RECOVERY ADMINISTRATION ONLY, WITH NAMED EXISTING-WORKER SUPERVISION. The old recovery rule.' \
    L_go='5856:aaaaaaa (CB ordinary, earlier 2 workers approved, earlier 13:00 UTC); earlier 5764:bbbbbbb (BJ trust-reviewed)' \
    awk '
        $0 == "## Current direction" { print; print ""; print ENVIRON["L_dir"]; print ""; skip = 1; next }
        skip && /^## / { skip = 0 }
        skip { next }
        /^last GO: / { print "last GO: " ENVIRON["L_go"]; next }
        { print }' "$d" > "$d.lean" && mv "$d.lean" "$d"
    lean10906doc="$d"
}
mk10906lean lean10906 recovery-chief
lean10906rc=0
chief next --bucket lean10906 --name v113-chief --doc "$lean10906doc" >"$tmp/lean10906.out" 2>&1 || lean10906rc=$?
check "10906 renamed: next exits 0" "$lean10906rc" "0"
lean10906succ="$root/tester/lean10906/DEMO-nextleg-${today}B-v113-chief.md"
lean10906dir="$(awk '$0 == "## Current direction" { f = 1; next } f && /^## / { exit } f' "$lean10906succ" 2>/dev/null)"
check "10906 renamed: the kept ruling stays in the Current direction" "$(printf '%s\n' "$lean10906dir" | grep -cF 'In work: the kept ruling.')" "1"
check "10906 renamed: the blank lines between two kept paragraphs are kept" "$(printf '%s\n' "$lean10906dir" | awk '/^In work: the kept ruling/ { a = NR } /^Second kept ruling/ { b = NR } END { print b - a }')" "4"
check "10906 renamed: the RECOVERY ADMINISTRATION ONLY paragraph is left out of the Current direction" "$(printf '%s\n' "$lean10906dir" | grep -cF 'RECOVERY ADMINISTRATION ONLY')" "0"
check "10906 renamed: the 11-22 wave-scaling paragraph is left out of the Current direction" "$(printf '%s\n' "$lean10906dir" | grep -cF 'OPERATOR 2026-11-22 03:20Z')" "0"
check "10906 renamed: the left-out paragraphs are kept in the history file" "$(cat "$root"/tester/lean10906/specs/decisions/chief-history-*.md 2>/dev/null | grep -cF -e 'RECOVERY ADMINISTRATION ONLY' -e 'OPERATOR 2026-11-22 03:20Z')" "2"
check "10906 renamed: last GO carries only the newest entry" "$(grep -m1 '^last GO: ' "$lean10906succ" 2>/dev/null)" "last GO: 5856:aaaaaaa (CB ordinary, earlier 2 workers approved, earlier 13:00 UTC)"
HANDOVER_DIR="$root" bash "$QL" release "$lean10906doc" "$tok10906lean" >/dev/null 2>&1
mk10906lean same10906lean chief
same10906rc=0
chief next --bucket same10906lean --doc "$lean10906doc" >"$tmp/same10906lean.out" 2>&1 || same10906rc=$?
check "10906 same-name: next exits 0" "$same10906rc" "0"
same10906succ="$root/tester/same10906lean/DEMO-nextleg-${today}B-chief.md"
same10906dir="$(awk '$0 == "## Current direction" { f = 1; next } f && /^## / { exit } f' "$same10906succ" 2>/dev/null)"
check "10906 same-name: both superseded paragraphs are still carried" "$(printf '%s\n' "$same10906dir" | grep -cF -e 'RECOVERY ADMINISTRATION ONLY' -e 'OPERATOR 2026-11-22 03:20Z')" "2"
check "10906 same-name: last GO is carried as written" "$(grep -m1 '^last GO: ' "$same10906succ" 2>/dev/null)" "last GO: 5856:aaaaaaa (CB ordinary, earlier 2 workers approved, earlier 13:00 UTC); earlier 5764:bbbbbbb (BJ trust-reviewed)"
HANDOVER_DIR="$root" bash "$QL" release "$lean10906doc" "$tok10906lean" >/dev/null 2>&1


mk10877() {
    local b="$1" i w rows="" t
    T10877=""
    A10877="$root/tester/$b/DEMO-nextleg-${today}A-chief.md"
    W10877="$root/tester/$b"
    TA10877="$(token_of "$(chief new --bucket "$b")")"
    for i in 1 2 3 4 5 6 7; do
        w="$W10877/DEMO-$i-N$i-worker.md"
        printf '%s\n' '# worker' '## Results' '- 10:00 LIVE — fixture' > "$w"
        t="$(token_of "$(HANDOVER_DIR="$root" bash "$QL" acquire "$w" 2>/dev/null)")"
        T10877="$T10877 $w=$t"
        [ "$i" -gt 5 ] || rows="$rows{\"label\":\"N$i\",\"doc\":\"$w\"},"
    done
    printf '%s\n' '# worker' '## Results' '- 09:00 LIVE — fixture' '- 09:30 WRAPPED — PR 77 merged later' > "$W10877/DEMO-9-N9-worker.md"
    printf '%s\n' '# resume brief' > "$W10877/DEMO-9-N9-worker-RESUME.md"
    rows="$rows{\"label\":\"N9\",\"doc\":\"$W10877/DEMO-9-N9-worker.md\"}"
    printf '{"schema":1,"workers":[%s]}\n' "$rows" > "${A10877%.md}.fleet.json"
    awk '/^workers:/ { print "workers: `N1:nonce-1:lock-1:11` `N2:nonce-2:lock-2:22`"; next } { print }' "$A10877" > "$A10877.new" && mv "$A10877.new" "$A10877"
}
rel10877() {
    local pair
    for pair in $T10877; do HANDOVER_DIR="$root" bash "$QL" release "${pair%%=*}" "${pair#*=}" >/dev/null 2>&1; done
    HANDOVER_DIR="$root" bash "$QL" release "$A10877" "$TA10877" >/dev/null 2>&1
}
printf '#!/usr/bin/env bash\necho "#77 [DEMO-9] the wrapped worker pr (fix/demo-9-thing)"\necho "#78 [DEMO-1] the live worker pr (fix/demo-1-thing)"\n' > "$tmp/prs10877.sh"
mk10877 m10877
B10877="$root/tester/m10877dst/DEMO-nextleg-${today}B-chief.md"
rc10877=0
printf '#!/usr/bin/%s\nprintf "NOTE\\tDEMO-9\\t%s\\t2026-11-26T00:00:00Z\\tstatus=To Do\\torig=-\\n"\necho "# open-notes: complete n=1 unverified=0 merge_hidden=0 mirror_cursor_age_min=0"\n' env "$W10877/DEMO-9-N9-worker-RESUME.md" > "$tmp/notes10877.sh"
printf '[{"number":77,"headRefName":"fix/demo-9-thing","headRefOid":"%040d","isDraft":false,"isCrossRepository":false,"baseRefName":"main"},{"number":78,"headRefName":"fix/demo-1-thing","headRefOid":"%040d","isDraft":false,"isCrossRepository":false,"baseRefName":"main"}]\n' 7 8 > "$tmp/prs10877.json"
CHIEF_DUTY_SWEEP_PRS="$tmp/prs10877.json" CHIEF_OPEN_NOTES="$tmp/notes10877.sh" HANDOFF_FACTS_PRS="$tmp/prs10877.sh" chief next --bucket m10877dst --doc "$A10877" >"$tmp/m10877.out" 2>"$tmp/m10877.err" || rc10877=$?
check "10877 next with 2 of 7 workers on the line exits 0" "$rc10877" "0"
live10877="$(awk '$0 == "## Live state" { f = 1; next } f && /^## / { exit } f' "$B10877" 2>/dev/null)"
for i in 1 2 3 4 5 6 7; do
    check "10877 the successor workers: line lists N$i" "$(printf '%s\n' "$live10877" | grep -c "^workers:.*\`N$i:")" "1"
done
# shellcheck disable=SC2016  # the backticks are literal span delimiters
check "10877 the predecessor's own spans are kept as written" "$(printf '%s\n' "$live10877" | grep -c '`N1:nonce-1:lock-1:11` `N2:nonce-2:lock-2:22`')" "1"
check "10877 a worker the line lacked is listed with no nonce, never an invented one" "$(printf '%s\n' "$live10877" | grep -c '`N3:NONCE-UNKNOWN:')" "1"
must10877="$(awk '$0 == "## Must disposition" { f = 1; next } f && /^## / { exit } f' "$B10877" 2>/dev/null)"
check "10877 the successor doc has a Must disposition section" "$(grep -c '^## Must disposition$' "$B10877" 2>/dev/null)" "1"
check "10877 Must disposition lists the RESUME doc of the wrapped worker" "$(printf '%s\n' "$must10877" | grep -c 'DEMO-9-N9-worker-RESUME.md')" "1"
check "10877 Must disposition lists the open PR of the wrapped worker" "$(printf '%s\n' "$must10877" | grep -c 'PR #77')" "1"
check "10877 Must disposition leaves out the open PR of a live worker" "$(printf '%s\n' "$must10877" | grep -c 'PR #78')" "0"
check "10877 next retires the dead manifest row from the successor manifest" "$(jq -r '[.workers[].label] | join(",")' "${B10877%.md}.fleet.json" 2>/dev/null)" "N1,N2,N3,N4,N5"
check "10877 next leaves no carried row in the predecessor manifest" "$(jq -er '[.workers[].label] | "labels=" + join(",")' "${A10877%.md}.fleet.json" 2>/dev/null)" "labels="
check "10877 next retires the dead manifest row from the predecessor's moved rows" "$(jq -r '[.workers[].label] | join(",")' "${A10877%.md}.fleet.moved.json" 2>/dev/null)" "N1,N2,N3,N4,N5"
h10877="$root/tester/m10877/DEMO-nextleg-${today}A-chief-HANDOFF.md"
check "10877 the HANDOFF lists the two workers that hold a lock off the manifest" "$(grep -cE '^- N[67]: .*lock only' "$h10877")" "2"
rel10877
mk10877 d10877
rcd10877=0
CHIEF_SEED_TEST_DROP=N4 HANDOFF_FACTS_PRS="$tmp/prs10877.sh" chief next --bucket d10877dst --doc "$A10877" >"$tmp/d10877.out" 2>"$tmp/d10877.err" || rcd10877=$?
check "10877 a forced drop of a live worker exits non-zero" "$([ "$rcd10877" -ne 0 ] && echo refused || echo "rc=$rcd10877")" "refused"
check "10877 the forced-drop refusal names the worker" "$(grep -cxF '  N4 DEMO-4-N4-worker.md' "$tmp/d10877.err")" "1"
check "10877 a forced drop leaves no successor doc" "$([ -e "$root/tester/d10877dst/DEMO-nextleg-${today}B-chief.md" ] && echo yes || echo no)" "no"
check "10877 a forced drop retires no manifest row" "$(jq -r '[.workers[].label] | join(",")' "${A10877%.md}.fleet.json" 2>/dev/null)" "N1,N2,N3,N4,N5,N9"
rel10877
mk10877 o10877
HANDOFF_BUDGET_BYTES=1000 HANDOFF_FACTS_PRS="$tmp/prs10877.sh" chief next --bucket o10877dst --doc "$A10877" >/dev/null 2>&1
ho10877="$root/tester/o10877/DEMO-nextleg-${today}A-chief-HANDOFF.md"
check "10877 an over-budget HANDOFF still prints every worker row" "$(grep -cE '^- N[1-5]: ' "$ho10877")" "5"
check "10877 an over-budget HANDOFF still prints every open-PR row" "$(grep -cE '^#7[78] ' "$ho10877")" "2"
check "10877 an over-budget HANDOFF no longer points the worker rows at a command" "$(grep -c 'over the HANDOFF size budget — run: bash .*handoff-facts.sh workers' "$ho10877")" "0"
rel10877

mir10877="$tmp/mirror10877"; mkdir -p "$mir10877"
printf '{"lastSync":"2026-11-24T00:00:00.000Z"}\n' > "$mir10877/.cursor.json"
mk_mirror10877() {
    printf '%s\n' '---' "key: \"$1\"" 'type: "Task"' 'status: "To Do"' 'statusCategory: "To Do"' 'priority: "High"' "labels: $3" 'fixVersions: ["v1.1.3"]' "created: \"$2T10:00:00.000+0100\"" '---' '' "# $1: the $1 ticket" > "$mir10877/$1.md"
}
mk_mirror10877 DEMO-31 "$today" '["operator-directed","standalone"]'
mk_mirror10877 DEMO-32 2020-01-01 '["operator-directed"]'
mk_mirror10877 DEMO-33 "$today" '["standalone"]'
printf '#!/usr/bin/env bash\nprintf "RESUME\\tDEMO-40\\tIn Progress, no worker\\n"\n' > "$tmp/resume-rows10877.sh"
tokq10877="$(token_of "$(chief new --bucket q10877)")"
Aq10877="$root/tester/q10877/DEMO-nextleg-${today}A-chief.md"
awk '/^priority:/ { next } /^board:/ { print "priority: DEMO-5"; print "focus-version: v1.1.3" } { print }' "$Aq10877" > "$Aq10877.new" && mv "$Aq10877.new" "$Aq10877"
NEXT_DISPATCH_MIRROR="$mir10877" CHIEF_MUST_RESUME_ROWS="$tmp/resume-rows10877.sh" chief next --bucket q10877dst --doc "$Aq10877" >/dev/null 2>&1
Bq10877="$root/tester/q10877dst/DEMO-nextleg-${today}B-chief.md"
mustq10877="$(awk '$0 == "## Must disposition" { f = 1; next } f && /^## / { exit } f' "$Bq10877" 2>/dev/null)"
check "10877 the priority: line starts with the operator-directed tickets filed this shift or printed as a Must row" "$(grep -c '^priority: DEMO-31 DEMO-32 | DEMO-5$' "$Bq10877")" "1"
check "10877 an operator-directed ticket not printed as a Must row and filed long ago is not put on the priority: line" "$(grep '^priority:' "$Bq10877" | grep -c 'DEMO-33')" "0"
check "10877 Must disposition lists the operator-directed To Do ticket with no worker" "$(printf '%s\n' "$mustq10877" | grep -c 'operator-directed DEMO-31 ')" "1"
check "10877 Must disposition lists every operator-directed To Do ticket of the focus version" "$(printf '%s\n' "$mustq10877" | grep -c 'operator-directed DEMO-32 ')" "1"
check "10877 Must disposition leaves out a ticket without the operator-directed label" "$(printf '%s\n' "$mustq10877" | grep -c 'DEMO-33')" "0"
check "10877 Must disposition lists the RESUME row of a ticket with no worker" "$(printf '%s\n' "$mustq10877" | grep -c 'RESUME row DEMO-40 In Progress, no worker')" "1"
HANDOVER_DIR="$root" bash "$QL" release "$Aq10877" "$tokq10877" >/dev/null 2>&1
tokk10877="$(token_of "$(chief new --bucket k10877)")"
Ak10877="$root/tester/k10877/DEMO-nextleg-${today}A-chief.md"
printf '%s\n' '# worker' '## Results' '- 10:00 LIVE — fixture' '- 10:30 BLOCKED — waits on the chief' > "$root/tester/k10877/DEMO-51-N51-worker.md"
printf '{"schema":1,"workers":[{"label":"N51","doc":"%s"}]}\n' "$root/tester/k10877/DEMO-51-N51-worker.md" > "${Ak10877%.md}.fleet.json"
chief next --bucket k10877dst --doc "$Ak10877" >/dev/null 2>&1
check "10877 a worker with a BLOCKED bullet and no lock keeps its manifest row" "$(jq -r '[.workers[].label] | join(",")' "$root/tester/k10877dst/DEMO-nextleg-${today}B-chief.fleet.json" 2>/dev/null)" "N51"
HANDOVER_DIR="$root" bash "$QL" release "$Ak10877" "$tokk10877" >/dev/null 2>&1

check "10877 Must disposition no longer promises a tick listing" "$(grep -c 'The tick lists a row' "$B10877")" "0"
check "10877 Must disposition says the Jira mirror is unavailable when it holds no file" "$(printf '%s\n' "$must10877" | grep -c 'operator-directed tickets unavailable')" "1"
tokc10877="$(token_of "$(chief new --bucket c10877)")"
Ac10877="$root/tester/c10877/DEMO-nextleg-${today}A-chief.md"
Wc10877="$root/tester/c10877"
for i in 1 2; do
    printf '%s\n' '# worker' '## Results' '- 10:00 LIVE — fixture' > "$Wc10877/DEMO-$i-N$i-worker.md"
    tokw10877[i]="$(token_of "$(HANDOVER_DIR="$root" bash "$QL" acquire "$Wc10877/DEMO-$i-N$i-worker.md" 2>/dev/null)")"
done
awk '/^workers:/ { print "workers: `N1:nonce-1:lock-1:11`"; next } { print }' "$Ac10877" > "$Ac10877.new" && mv "$Ac10877.new" "$Ac10877"
printf '#!/usr/bin/env bash\nexit 3\n' > "$tmp/resume-fail10877.sh"
mkdir -p "$root/.locks/queue/zz-bad10877.lock"
printf '{not json\n' > "$root/.locks/queue/zz-bad10877.lock/owner.json"
printf '%s\n' '# resume brief' > "$Wc10877/DEMO-7-N7-worker-RESUME.md"
printf '#!/usr/bin/env bash\nprintf "NOTE\\tDEMO-7\\t%s\\t2026-11-26T00:00:00Z\\tstatus=To Do\\torig=-\\n"\necho "# open-notes: incomplete locks-unknown n=1 unverified=0 merge_hidden=0 mirror_cursor_age_min=0"\n' "$Wc10877/DEMO-7-N7-worker-RESUME.md" > "$tmp/notes-locks10877.sh"
CHIEF_OPEN_NOTES="$tmp/notes-locks10877.sh" CHIEF_MUST_RESUME_ROWS="$tmp/resume-fail10877.sh" chief next --bucket c10877dst --doc "$root/tester/c10877/../c10877/DEMO-nextleg-${today}A-chief.md" >/dev/null 2>&1
rm -rf "$root/.locks/queue/zz-bad10877.lock"
Bc10877="$root/tester/c10877dst/DEMO-nextleg-${today}B-chief.md"
livec10877="$(awk '$0 == "## Live state" { f = 1; next } f && /^## / { exit } f' "$Bc10877" 2>/dev/null)"
mustc10877="$(awk '$0 == "## Must disposition" { f = 1; next } f && /^## / { exit } f' "$Bc10877" 2>/dev/null)"
check "10877 a doc named by a path with a dot-dot segment still sweeps the bucket's locks" "$(printf '%s\n' "$livec10877" | grep -c '`N2:NONCE-UNKNOWN:')" "1"
check "10877 a failed RESUME-row read puts a row naming the failure in Must disposition" "$(printf '%s\n' "$mustc10877" | grep -c 'RESUME rows unavailable.*exited 3')" "1"
check "10877 the unavailable RESUME rows row names the command to re-run" "$(printf '%s\n' "$mustc10877" | grep -c 'next-dispatchable.sh --resume-only')" "1"
check "10877 an unreadable lock owner file puts a row in Must disposition" "$(printf '%s\n' "$mustc10877" | grep -c 'zz-bad10877 has no readable owner file')" "1"
check "10877 an unknown lock state is said as an incomplete read, never as a doc with no worker" "$(printf '%s\n' "$mustc10877" | grep -c 'RESUME docs incomplete (locks-unknown)')" "1"
check "10877 an unknown lock state tells the chief not to relaunch until a complete read" "$(printf '%s\n' "$mustc10877" | grep -c 'do not relaunch until a complete read')" "1"
for i in 1 2; do HANDOVER_DIR="$root" bash "$QL" release "$Wc10877/DEMO-$i-N$i-worker.md" "${tokw10877[i]}" >/dev/null 2>&1; done
HANDOVER_DIR="$root" bash "$QL" release "$Ac10877" "$tokc10877" >/dev/null 2>&1

tab11333="$(printf '\t')"
iso_ago11333() { date -u -d "$1 hours ago" '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null || date -u -v-"$1"H '+%Y-%m-%dT%H:%M:%SZ'; }  # gnu-ok: GNU date -d is paired with BSD date -v on this line
seam11333() { { printf '#!/usr/bin/env bash\ncat <<'"'"'SEAM_EOF'"'"'\n'; printf '%b\n' "$2"; printf 'SEAM_EOF\n'; } > "$1"; }
must11333() {
    local tag="$1" seam="$2" tok A B
    mkdir -p "$root/tester/$tag"
    tok="$(token_of "$(chief new --bucket "$tag")")"
    A="$root/tester/$tag/DEMO-nextleg-${today}A-chief.md"
    CHIEF_MUST_CUT=0 CHIEF_OPEN_NOTES="$seam" chief next --bucket "${tag}dst" --doc "$A" >/dev/null 2>&1
    B="$root/tester/${tag}dst/DEMO-nextleg-${today}B-chief.md"
    check "11333 $tag chief next wrote the successor doc" "$([ -f "$B" ] && echo yes || echo no)" "yes"
    MUST11333="$(awk '$0 == "## Must disposition" { f = 1; next } f && /^## / { exit } f' "$B" 2>/dev/null)"
    HANDOVER_DIR="$root" bash "$QL" release "$A" "$tok" >/dev/null 2>&1
}
trailer11333() { printf '# open-notes: complete n=%s unverified=%s merge_hidden=0 mirror_cursor_age_min=0' "$1" "$2"; }
t3h11333="$(iso_ago11333 3)"; t1h11333="$(iso_ago11333 1)"; t5h11333="$(iso_ago11333 5)"

bk11333="$root/tester/r1-11333"; mkdir -p "$bk11333"; printf '%s\n' '# resume brief' > "$bk11333/DEMO-41-N41-w-RESUME.md"
seam11333 "$tmp/n1-11333.sh" "NOTE\tDEMO-41\t$bk11333/DEMO-41-N41-w-RESUME.md\t$t3h11333\tstatus=In Progress\torig=-\n$(trailer11333 1 0)"
must11333 r1-11333 "$tmp/n1-11333.sh"
check "11333 an open note prints a RESUME doc row with its age from note_at" "$(printf '%s\n' "$MUST11333" | grep -c 'RESUME doc .*DEMO-41-N41-w-RESUME.md.*open 3 h')" "1"

bk11333="$root/tester/r2-11333"; mkdir -p "$bk11333"
seam11333 "$tmp/n2-11333.sh" "NOTE\tDEMO-42a\t$bk11333/DEMO-42a-N1-w-RESUME.md\t$t1h11333\tstatus=To Do\torig=-\nNOTE\tDEMO-42b\t$bk11333/DEMO-42b-N1-w-RESUME.md\t$t5h11333\tstatus=To Do\torig=-\n$(trailer11333 2 0)"
must11333 r2-11333 "$tmp/n2-11333.sh"
# shellcheck disable=SC2016  # the backticks are literal characters of the markdown code span
check "11333 two open notes print newest first" "$(printf '%s\n' "$MUST11333" | sed -n 's/^- RESUME doc `[^`]*\/\(DEMO-42[ab]\)-.*/\1/p' | tr '\n' ' ')" "DEMO-42a DEMO-42b "

bk11333="$root/tester/r3-11333"; mkdir -p "$bk11333"; printf '%s\n' '# resume brief' > "$bk11333/DEMO-43-N43-w-RESUME.md"
must11333 r3-11333 "$tmp/open-notes-none.sh"
check "11333 a bucket RESUME note the owner does not list prints no row" "$(printf '%s\n' "$MUST11333" | grep -c 'DEMO-43')" "0"

bk11333="$root/tester/r4-11333"; mkdir -p "$bk11333"
seam11333 "$tmp/n4-11333.sh" "NOTE\tDEMO-45a\t$bk11333/DEMO-45a-N1-w-RESUME.md\t$t1h11333\tstatus=To Do\torig=-\nNOTE\tDEMO-45b\t$bk11333/DEMO-45b-N1-w-RESUME.md\t$t3h11333\tstatus=To Do\torig=-\nNOTE\tDEMO-45c\t$bk11333/DEMO-45c-N1-w-RESUME.md\t$t5h11333\tstatus=To Do\torig=-\n# open-notes: incomplete locks-unknown n=3 unverified=0 merge_hidden=2 mirror_cursor_age_min=0"
CHIEF_MUST_CAP=1 must11333 r4-11333 "$tmp/n4-11333.sh"
rows4_11333="$(printf '%s\n' "$MUST11333" | grep '^- ')"
check "11333 the incomplete row is the first Must row" "$(printf '%s\n' "$rows4_11333" | sed -n 1p | grep -c 'RESUME docs incomplete (locks-unknown)')" "1"
check "11333 the incomplete row says not to relaunch until a complete read" "$(printf '%s\n' "$rows4_11333" | sed -n 1p | grep -c 'do not relaunch until a complete read')" "1"
check "11333 the incomplete row carries merge_hidden" "$(printf '%s\n' "$rows4_11333" | sed -n 1p | grep -c 'merge_hidden=2')" "1"
check "11333 one NOTE row follows under the cap" "$(printf '%s\n' "$rows4_11333" | sed -n 2p | grep -c 'RESUME doc .*DEMO-45a-N1-w-RESUME.md')" "1"
check "11333 the +N more row is one line naming .must.txt" "$(printf '%s\n' "$rows4_11333" | sed -n 3p | grep -c '^- +2 more open RESUME doc rows (.must.txt)$')" "1"
check "11333 the incomplete row names the owner command with --mirror" "$(printf '%s\n' "$rows4_11333" | sed -n 1p | grep -c 're-run: bash .*open-resume-notes.sh --bucket .* --mirror ')" "1"
check "11333 the rows past the cap are in .must.txt" "$(grep -c 'DEMO-45[bc]-N1-w-RESUME.md' "$root/tester/r4-11333dst/DEMO-nextleg-${today}B-chief.must.txt")" "2"

bk11333="$root/tester/r5-11333"; mkdir -p "$bk11333"
seam11333 "$tmp/n5-11333.sh" "NOTE\tDEMO-46a\t$bk11333/DEMO-46a-N1-w-RESUME.md\t$t1h11333\tstatus=To Do\torig=-\nNOTE\tDEMO-46b\t$bk11333/DEMO-46b-N1-w-RESUME.md\t$t3h11333\tstatus=To Do\torig=-\nUNVERIFIED\tDEMO-44\t$bk11333/DEMO-44-N1-w-RESUME.md\t$t5h11333\treason=no-mirror-file\n$(trailer11333 2 1)"
CHIEF_MUST_CAP=1 must11333 r5-11333 "$tmp/n5-11333.sh"
check "11333 an UNVERIFIED row is printed outside the cap" "$(printf '%s\n' "$MUST11333" | grep -c 'ticket DEMO-44 not checked (no-mirror-file), check before relaunch')" "1"
check "11333 the cap still holds the NOTE rows to one" "$(printf '%s\n' "$MUST11333" | grep -c 'RESUME doc .*DEMO-46[ab]-N1-w-RESUME.md.*open')" "1"

vi11333=0
while IFS="$tab11333" read -r vname vexp vout; do
    [ -n "$vname" ] || continue
    vi11333=$((vi11333 + 1))
    bk11333="$root/tester/v$vi11333-11333"; mkdir -p "$bk11333"
    { printf '#!/usr/bin/env bash\ncat <<'"'"'SEAM_EOF'"'"'\n'; printf '%s\n' "${vout//\\n/$'\n'}"; printf 'SEAM_EOF\n'; } > "$tmp/v$vi11333-11333.sh"
    must11333 "v$vi11333-11333" "$tmp/v$vi11333-11333.sh"
    case "$vexp" in
        complete) check "11333 vector $vname reads as complete" "$(printf '%s\n' "$MUST11333" | grep -c 'RESUME docs incomplete')" "0" ;;
        incomplete:*) check "11333 vector $vname reads as incomplete (${vexp#incomplete:})" "$(printf '%s\n' "$MUST11333" | grep -c "RESUME docs incomplete (${vexp#incomplete:})")" "1" ;;
    esac
done < "$REPO_REAL/scripts/handover/chief-kit/fixtures/open-notes-trailers.tsv"
check "11333 the shared vector file holds eight vectors" "$vi11333" "8"

bk11333="$root/tester/r7-11333"; mkdir -p "$bk11333"
seam11333 "$tmp/n7-11333.sh" "NOTE\tDEMO-47\t$bk11333/DEMO-47-N1-w-RESUME.md\t$t1h11333\tstatus=To Do\torig=SEAMMARKER11333\n$(trailer11333 1 0)"
HIMMEL_TEST_FIXTURE='' must11333 r7-11333 "$tmp/n7-11333.sh"
check "11333 the CHIEF_OPEN_NOTES seam is ignored without HIMMEL_TEST_FIXTURE" "$(printf '%s\n' "$MUST11333" | grep -c 'DEMO-47')" "0"
check "11333 the real owner ran instead and said its read is incomplete" "$(printf '%s\n' "$MUST11333" | grep -c 'RESUME docs incomplete (mirror-unreadable)')" "1"

bk11333="$root/tester/r8-11333"; mkdir -p "$bk11333"
seam11333 "$tmp/n8-11333.sh" "NOTE\tDEMO-48\t$bk11333/DEMO-48-N1-w-RESUME.md\t$t1h11333\tstatus=To Do\torig=-\n# open-notes: incomplete mirror-stale n=1 unverified=0 merge_hidden=0 mirror_cursor_age_min=2000"
must11333 r8-11333 "$tmp/n8-11333.sh"
check "11333 a stale mirror tells the chief not to relaunch until a complete read" "$(printf '%s\n' "$MUST11333" | grep -c 'RESUME docs incomplete (mirror-stale).*do not relaunch until a complete read')" "1"

mirstale10877="$tmp/mirror-stale10877"; mkdir -p "$mirstale10877"
cp "$mir10877/DEMO-31.md" "$mirstale10877/DEMO-31.md"
printf '{"lastSync":"2026-11-20T00:00:00.000Z"}\n' > "$mirstale10877/.cursor.json"
touch -t "$(hours_ago95 72)" "$mirstale10877/.cursor.json"
tokm10877="$(token_of "$(chief new --bucket m2-10877)")"
Am210877="$root/tester/m2-10877/DEMO-nextleg-${today}A-chief.md"
NEXT_DISPATCH_MIRROR="$mirstale10877" chief next --bucket m2-10877dst --doc "$Am210877" >/dev/null 2>&1
mustm210877="$(awk '$0 == "## Must disposition" { f = 1; next } f && /^## / { exit } f' "$root/tester/m2-10877dst/DEMO-nextleg-${today}B-chief.md" 2>/dev/null)"
check "10877 a mirror whose sync stamp is old reads as unavailable although a ticket file is fresh" "$(printf '%s\n' "$mustm210877" | grep -c 'operator-directed tickets unavailable')" "1"
check "10877 a stale mirror lists no operator-directed ticket" "$(printf '%s\n' "$mustm210877" | grep -c 'operator-directed DEMO-31')" "0"
HANDOVER_DIR="$root" bash "$QL" release "$Am210877" "$tokm10877" >/dev/null 2>&1

tokr10877="$(token_of "$(chief new --bucket r10877)")"
Ar10877="$root/tester/r10877/DEMO-nextleg-${today}A-chief.md"
printf '{"schema":1,"workers":[]}\n' > "${Ar10877%.md}.fleet.json"
printf '{"schema":1,"workers":[{"label":"N22","doc":"%s/tester/r10877/DEMO-22-N22-worker.md","attempt":{"attempt_id":"a22","phase":"pending"}}]}\n' "$root" > "${Ar10877%.md}.fleet.json"
rcp10877=0
CHIEF_NEXT_LAUNCH_WAIT=1 chief next --bucket r10877dst --doc "$Ar10877" >/dev/null 2>"$tmp/p10877.err" || rcp10877=$?
check "10877 a manifest row with a pending launch attempt refuses next with exit 10" "$rcp10877" "10"
check "10877 the refusal names the pending row" "$(grep -c 'attempt pending: N22' "$tmp/p10877.err")" "1"
check "10877 the refusal points a dead launcher at the fleet-manifest.sh header" "$(grep -c "a dead launcher's attempt is settled by hand, see the fleet-manifest.sh header" "$tmp/p10877.err")" "1"
printf 'not json\n' > "${Ar10877%.md}.fleet.json"
rcu10877=0
CHIEF_NEXT_LAUNCH_WAIT=30 chief next --bucket r10877dst --doc "$Ar10877" >/dev/null 2>"$tmp/u10877.err" || rcu10877=$?
check "10877 an unreadable predecessor manifest refuses next with exit 10" "$rcu10877" "10"
check "10877 the refusal names the unreadable manifest" "$(grep -c "cannot read the fleet manifest ${Ar10877%.md}.fleet.json" "$tmp/u10877.err")" "1"
check "10877 an unreadable manifest refuses without waiting" "$(grep -c 'waiting up to' "$tmp/u10877.err")" "0"
HANDOVER_DIR="$root" bash "$QL" release "$Ar10877" "$tokr10877" >/dev/null 2>&1

tok11266="$(token_of "$(chief new --bucket load11266)")"
A11266="$root/tester/load11266/DEMO-nextleg-${today}A-chief.md"
sid11266=11266aaa-0000-4000-8000-000000000001
cfg11266="$tmp/cfg11266"; mkdir -p "$cfg11266/projects/p"
{
    printf '{"type":"custom-title","customTitle":"DEMO-nextleg-%sA-chief","sessionId":"%s"}\n' "$today" "$sid11266"
    printf '{"type":"user","timestamp":"2026-01-01T00:00:00Z","message":{"role":"user","content":"load the doc and continue"}}\n'
    printf '{"type":"assistant","timestamp":"2026-01-01T00:00:30Z","message":{"id":"m1","usage":{"input_tokens":10,"cache_read_input_tokens":90000,"cache_creation_input_tokens":9990},"content":[{"type":"tool_use","id":"t1","name":"Bash","input":{"command":"bash scripts/handover/chief-kit/chief-wait.sh x"}}]}}\n'
    printf '{"type":"user","timestamp":"2026-01-01T00:01:00Z","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t1","content":"PreToolUse:Bash hook timed out after 30s"}]}}\n'
    printf '{"type":"user","timestamp":"2026-01-01T00:10:00Z","message":{"role":"user","content":"<task-notification>waiter woke</task-notification>"}}\n'
    printf '{"type":"assistant","timestamp":"2026-01-01T00:10:30Z","message":{"id":"m2","usage":{"input_tokens":10,"cache_read_input_tokens":149990,"cache_creation_input_tokens":0},"content":[{"type":"text","text":"ok"}]}}\n'
    printf '{"type":"user","timestamp":"2026-01-01T00:20:00Z","message":{"role":"user","content":"<cross-session-message from=\\"N1\\" from-mode=\\"worker\\">JUDGE-REQUEST 4242 abc</cross-session-message>"}}\n'
    printf '{"type":"assistant","timestamp":"2026-01-01T00:26:00Z","message":{"id":"m3","usage":{"input_tokens":10,"cache_read_input_tokens":199990,"cache_creation_input_tokens":0},"content":[{"type":"tool_use","id":"t3","name":"Agent","input":{"subagent_type":"judge-ro","description":"Judge q1 on ACME-1"}}]}}\n'
    printf '{"type":"user","timestamp":"2026-01-01T00:30:00Z","message":{"role":"user","content":"status?"}}\n'
    printf '{"type":"assistant","timestamp":"2026-01-01T00:31:00Z","message":{"id":"m4","usage":{"input_tokens":10,"cache_read_input_tokens":249990,"cache_creation_input_tokens":0},"content":[{"type":"text","text":"ok"}]}}\n'
    printf '{"type":"assistant","timestamp":"2026-01-01T02:00:00Z","message":{"id":"m5","usage":{"input_tokens":10,"cache_read_input_tokens":299990,"cache_creation_input_tokens":0},"content":[{"type":"text","text":"handing over"}]}}\n'
} > "$cfg11266/projects/p/$sid11266.jsonl"
mkdir -p "$HIMMELCTL_CACHE_DIR/launch-logs"
printf 'headed-arm: role=chief session=DEMO-nextleg-%sA-chief context=standard source=explicit autocompact=200000 launched=x lane=native\n' "$today" > "$HIMMELCTL_CACHE_DIR/launch-logs/DEMO-nextleg-${today}A-chief.log"
rc11266=0
CLAUDE_CONFIG_DIR="$cfg11266" CLAUDE_CODE_SESSION_ID="$sid11266" chief next --bucket load11266 --doc "$A11266" --reason operator-asked >/dev/null 2>"$tmp/11266.err" || rc11266=$?
check "11266 next with a fixture transcript exits 0" "$rc11266" "0"
L11266="$root/tester/load11266/chief-load.jsonl"
check "11266 the handover appends exactly one load row to the bucket" "$(wc -l < "$L11266" 2>/dev/null | tr -d ' ')" "1"
check "11266 the row carries every field of the record" \
    "$(jq -r '[has("shift","next_shift","started_at","ended_at","hours","workers_start","workers_end","workers_mean","workers_peak","ctx_window","ctx_start","ctx_end","wakes_waiter","wakes_worker","wakes_subagent","wakes_other","operator_lines","operator_turns","judge_requests","judge_dispatches","judge_wait_min","rulings","spans_unknown","hook_timeouts","host_load","reason")] | all' "$L11266" 2>/dev/null)" "true"
check "11266 the row names the outgoing and the next shift" "$(jq -r '.shift + " " + .next_shift' "$L11266" 2>/dev/null)" "DEMO-nextleg-${today}A-chief DEMO-nextleg-${today}B-chief"
check "11266 the row reads context at the first waiter arm and at the end" "$(jq -r '"\(.ctx_start) \(.ctx_end)"' "$L11266" 2>/dev/null)" "100000 300000"
check "11266 the row reads the shift's hours" "$(jq -r '.hours == 2' "$L11266" 2>/dev/null)" "true"
check "11266 the row counts wakes by kind and operator lines" "$(jq -r '"\(.wakes_waiter) \(.wakes_worker) \(.operator_lines)"' "$L11266" 2>/dev/null)" "1 1 1"
check "11266 the row counts the model calls an operator line triggers" "$(jq -r '.operator_turns' "$L11266" 2>/dev/null)" "2"
check "11266 the row counts judge requests, dispatches and the wait" "$(jq -r '"\(.judge_requests) \(.judge_dispatches) \(.judge_wait_min == 6)"' "$L11266" 2>/dev/null)" "1 1 true"
check "11266 the row counts hook-timeout refusals" "$(jq -r '.hook_timeouts' "$L11266" 2>/dev/null)" "1"
check "11266 the row carries the handover reason given to next" "$(jq -r '.reason' "$L11266" 2>/dev/null)" "operator-asked"
check "11266 the row carries a host load" "$(jq -r '.host_load | type' "$L11266" 2>/dev/null)" "number"
check "11266 the row's context window is the outgoing chief's launch mode" "$(jq -r '.ctx_window' "$L11266" 2>/dev/null)" "200000"
rc11266b=0
CLAUDE_CONFIG_DIR="$cfg11266" CLAUDE_CODE_SESSION_ID="$sid11266" chief next --bucket load11266 --doc "$A11266" >/dev/null 2>&1 || rc11266b=$?
check "11266 a second next for the same shift is refused" "$rc11266b" "1"
check "11266 a refused second next for the same shift appends no second row" "$(wc -l < "$L11266" 2>/dev/null | tr -d ' ')" "1"
HANDOVER_DIR="$root" bash "$QL" release "$A11266" "$tok11266" >/dev/null 2>&1

toka11266="$(token_of "$(chief new --bucket loadauto11266)")"
Aa11266="$root/tester/loadauto11266/DEMO-nextleg-${today}A-chief.md"
printf 'headed-arm: role=chief session=DEMO-nextleg-%sA-chief context=standard source=explicit autocompact=auto launched=x lane=native\n' "$today" >> "$HIMMELCTL_CACHE_DIR/launch-logs/DEMO-nextleg-${today}A-chief.log"
chief next --bucket loadauto11266 --doc "$Aa11266" >/dev/null 2>&1
check "11266 a standard launch at the provider's point records its window" "$(jq -r '.ctx_window' "$root/tester/loadauto11266/chief-load.jsonl" 2>/dev/null)" "400000"
HANDOVER_DIR="$root" bash "$QL" release "$Aa11266" "$toka11266" >/dev/null 2>&1

tokf11266="$(token_of "$(chief new --bucket loadfail11266)")"
Af11266="$root/tester/loadfail11266/DEMO-nextleg-${today}A-chief.md"
check "11266 the fixture puts a FIFO in the record's place" "$(mkfifo "$root/tester/loadfail11266/chief-load.jsonl" && echo made)" "made"
logf11266="$HIMMELCTL_CACHE_DIR/launch-logs/DEMO-nextleg-${today}A-chief.log"
chmod 000 "$logf11266"
rcf11266=0
outf11266="$(chief next --bucket loadfail11266 --doc "$Af11266" 2>"$tmp/f11266.err")" || rcf11266=$?
check "11266 next warns that the load row was not appended" "$(grep -c 'could not append the shift' "$tmp/f11266.err")" "1"
check "11266 next exits 0 when the load row cannot be written" "$rcf11266" "0"
check "11266 next still prints the launch line when the load row cannot be written" "$(printf '%s\n' "$outf11266" | grep -c '^launch: ')" "1"
if [ -r "$logf11266" ]; then
    echo "SKIP - 11266 an unreadable launch log: chmod 000 did not deny reads (root or filesystem permissions)"
fi
chmod 644 "$logf11266"
HANDOVER_DIR="$root" bash "$QL" release "$Af11266" "$tokf11266" >/dev/null 2>&1

fm10728="$fixture_repo/scripts/handover/fleet-manifest.sh"
cp "$fm10728" "$fm10728.real"
cat > "$fm10728" <<'STUB'
#!/usr/bin/env bash
state() {
    local s=no both=0
    if [ -f "$FM10728_S" ]; then
        s=yes
        both="$(jq -s '[.[0].workers[].doc] as $p | [.[1].workers[].doc | select(. as $d | any($p[]; . == $d))] | length' "$FM10728_P" "$FM10728_S")"
    fi
    echo "$1 $2 $3 succ=$s both=$both" >> "$FM10728_LOG"
}
[ -z "${FM10728_LOG:-}" ] || state before "$1" "$2"
if [ -n "${FM10728_PAUSE:-}" ] && [ "$1" = remove ] && [ "$2" = "$FM10728_PAUSE_ON" ] && [ ! -e "$FM10728_PAUSE.ran" ]; then
    pause="$FM10728_PAUSE"
    : > "$pause.ran"
    unset FM10728_PAUSE
    # hold this removal until the second next either waits on the hand-over lock or has finished
    python3 -I -c 'import subprocess, sys; subprocess.Popen(["bash", sys.argv[1]], close_fds=True)' "$pause" >/dev/null 2>&1 || exit 1
    tries=0
    while [ ! -e "$pause.waiting" ] && [ ! -e "$pause.done" ] && [ "$tries" -lt 600 ]; do sleep 0.2; tries=$((tries + 1)); done
fi
bash "$0.real" "$@"; rc=$?
[ -z "${FM10728_LOG:-}" ] || state after "$1" "$2"
if [ -n "${FM10728_NEWER:-}" ] && [ "$1" = remove ]; then bash "$0.real" add "$2" "$FM10728_NEWER" --lane native --notice failed >/dev/null 2>&1; fi
exit "$rc"
STUB
mk10877 mv10728
B10728="$root/tester/mv10728dst/DEMO-nextleg-${today}B-chief.md"
late10728="$W10877/DEMO-30-N30-late.md"
printf '%s\n' '# worker' '## Results' > "$late10728"
printf '#!/usr/bin/env bash\nbash "%s" add "%s" "%s" --lane native --pending >/dev/null 2>&1\nbash "%s" add "%s" "%s" --lane unknown --notice sent >/dev/null 2>&1\necho "== STUB action-zero"\n' \
    "$REPO_REAL/scripts/handover/fleet-manifest.sh" "${A10877%.md}.fleet.json" "$late10728" \
    "$REPO_REAL/scripts/handover/fleet-manifest.sh" "${A10877%.md}.fleet.json" "$W10877/DEMO-1-N1-worker.md" > "$tmp/az10728.sh"
rc10728=0
FM10728_P="${A10877%.md}.fleet.json" FM10728_S="${B10728%.md}.fleet.json" FM10728_LOG="$tmp/fm10728.log" \
    ACTION_ZERO_SCRIPT="$tmp/az10728.sh" chief next --bucket mv10728dst --doc "$A10877" >/dev/null 2>"$tmp/10728.err" || rc10728=$?
check "10728 next with live workers exits 0" "$rc10728" "0"
check "10728 the successor's manifest lists every carried live worker" "$(jq -r '[.workers[].label] | join(",")' "${B10728%.md}.fleet.json" 2>/dev/null)" "N1,N2,N3,N4,N5"
check "10728 the outgoing manifest lists no carried worker, and keeps the row the successor does not carry" "$(jq -r '[.workers[].label] | join(",")' "${A10877%.md}.fleet.json" 2>/dev/null)" "N30"
check "10728 the outgoing rows are removed while the successor's manifest does not exist yet" \
    "$(grep -m 1 "^before remove ${A10877%.md}.fleet.json " "$tmp/fm10728.log" 2>/dev/null | grep -c ' succ=no ')" "1"
check "10728 no recorded instant holds a worker in both manifests" "$(grep -vc ' both=0$' "$tmp/fm10728.log" 2>/dev/null)" "0"
check "10728 a row updated while next runs is published as updated" "$(jq -r '.workers[] | select(.label == "N1") | .t3_notice' "${B10728%.md}.fleet.json" 2>/dev/null)" "sent"
rel10877
mk10877 again10728
G10728="$root/tester/again10728dst/DEMO-nextleg-${today}B-chief.md"
mkdir -p "$(dirname "$G10728")"
printf '{"schema":1,"carried_from":"%s","workers":[{"doc":"/x/DEMO-60-N60.md","label":"N60"}]}\n' "${A10877%.md}.fleet.json" > "${G10728%.md}.fleet.json"
printf '{"schema":1,"workers":[{"doc":"/x/DEMO-60-N60.md","label":"N60"}]}\n' > "${A10877%.md}.fleet.moved.json"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N1"}]}\n' "$W10877/DEMO-1-N1-worker.md" > "${A10877%.md}.fleet.json"
CHIEF_SEED_TEST_DROP='' chief next --bucket again10728dst --doc "$A10877" >/dev/null 2>"$tmp/again10728.err"
check "10728 a second hand-over into the same successor keeps the rows of both, from a legs manifest too" "$(jq -r '[.workers[].label] | sort | join(",")' "${G10728%.md}.fleet.json" 2>/dev/null)" "N1,N60"
check "10728 a second hand-over keeps the earlier moved rows" "$(jq -r '[.workers[].label] | sort | join(",")' "${A10877%.md}.fleet.moved.json" 2>/dev/null)" "N1,N60"
rel10877
mk10877 killed10728
printf '{"schema":1,"workers":[]}\n' > "${A10877%.md}.fleet.json"
printf '{"schema":1,"workers":[{"doc":"/x/DEMO-61-N61.md","label":"N61"}]}\n' > "${A10877%.md}.fleet.moved.json.pending"
chief next --bucket killed10728dst --doc "$A10877" >/dev/null 2>"$tmp/killed10728.err"
check "10728 a next killed between the removal and the publish: the retry publishes the pending rows" "$(jq -r '[.workers[].label] | join(",")' "$root/tester/killed10728dst/DEMO-nextleg-${today}B-chief.fleet.json" 2>/dev/null)" "N61"
check "10728 a published hand-over leaves no pending rows" "$([ -e "${A10877%.md}.fleet.moved.json.pending" ] && echo yes || echo no)" "no"
rel10877
mk10877 fail10728
mkdir -p "$root/tester/fail10728dst/DEMO-nextleg-${today}B-chief.fleet.json"
before10728="$(jq -cS '.workers' "${A10877%.md}.fleet.json")"
rcf10728=0
chief next --bucket fail10728dst --doc "$A10877" >/dev/null 2>"$tmp/f10728.err" || rcf10728=$?
check "10728 a failed successor-manifest write exits non-zero" "$([ "$rcf10728" -ne 0 ] && echo refused || echo "rc=$rcf10728")" "refused"
check "10728 a failed successor-manifest write leaves every row in the outgoing manifest" "$(jq -cS '.workers' "${A10877%.md}.fleet.json")" "$before10728"
check "10728 a restored row leaves the moved rows" "$(jq -r '.workers | length' "${A10877%.md}.fleet.moved.json" 2>/dev/null)" "0"
rel10877
mk10877 noremove10728
printf '{"workers":[{"doc":"%s","label":"N1"}]}\n' "$W10877/DEMO-1-N1-worker.md" > "${A10877%.md}.fleet.json"
rcn10728=0
chief next --bucket noremove10728dst --doc "$A10877" >/dev/null 2>"$tmp/n10728.err" || rcn10728=$?
check "10728 a refused removal refuses the hand-over" "$([ "$rcn10728" -ne 0 ] && echo refused || echo "rc=$rcn10728")" "refused"
check "10728 a refused removal leaves no row pending that the outgoing manifest still lists" "$([ -e "${A10877%.md}.fleet.moved.json.pending" ] && echo yes || echo no)" "no"
check "10728 a refused removal leaves no saved copy of a row the outgoing manifest still lists" "$(jq -r '.workers | length' "${A10877%.md}.fleet.moved.json" 2>/dev/null)" "0"
rel10877
mk10877 newer10728
mkdir -p "$root/tester/newer10728dst/DEMO-nextleg-${today}B-chief.fleet.json"
FM10728_NEWER="$W10877/DEMO-1-N1-worker.md" chief next --bucket newer10728dst --doc "$A10877" >/dev/null 2>"$tmp/newer10728.err"
check "10728 a restore keeps a row written since the removal" "$(jq -r '[.workers[] | select(.label == "N1") | .t3_notice // "-"] | join(",")' "${A10877%.md}.fleet.json")" "failed"
check "10728 a restore still puts the other rows back" "$(jq -r '[.workers[].label] | sort | join(",")' "${A10877%.md}.fleet.json")" "N1,N2,N3,N4,N5,N9"
rel10877
mk10877 twice10728
printf '#!/usr/bin/env bash\nbash "%s" remove "%s" N2 >/dev/null 2>&1\necho "== STUB action-zero"\n' \
    "$REPO_REAL/scripts/handover/fleet-manifest.sh" "${A10877%.md}.fleet.json" > "$tmp/az-twice10728.sh"
ACTION_ZERO_SCRIPT="$tmp/az-twice10728.sh" chief next --bucket twice10728dst --doc "$A10877" >/dev/null 2>"$tmp/twice10728.err"
check "10728 a row that left the outgoing manifest after it was staged is not published" "$(jq -r '[.workers[].label] | join(",")' "$root/tester/twice10728dst/DEMO-nextleg-${today}B-chief.fleet.json" 2>/dev/null)" "N1,N3,N4,N5"
rel10877
mk10877 latedead10728
printf '%s\n' '# worker' '## Results' '- 09:00 LIVE — fixture' '- 09:30 WRAPPED — done' > "$W10877/DEMO-8-N8-late-dead.md"
ql10728="$fixture_repo/scripts/handover/queue-lock.sh"
cp "$ql10728" "$ql10728.real"
cat > "$ql10728" <<'STUB'
#!/usr/bin/env bash
if [ -n "${QL10728_ADD:-}" ] && [ ! -e "$QL10728_FLAG" ]; then
    : > "$QL10728_FLAG"
    bash "$QL10728_FM" add "$QL10728_ADD" "$QL10728_DOC" --lane native >/dev/null 2>&1
fi
exec bash "$0.real" "$@"
STUB
QL10728_ADD="${A10877%.md}.fleet.json" QL10728_DOC="$W10877/DEMO-8-N8-late-dead.md" QL10728_FLAG="$tmp/ql10728.flag" \
    QL10728_FM="$REPO_REAL/scripts/handover/fleet-manifest.sh" \
    chief next --bucket latedead10728dst --doc "$A10877" >/dev/null 2>"$tmp/latedead10728.err"
mv "$ql10728.real" "$ql10728"
check "10728 the late dead row was added while next ran (control)" "$([ -e "$tmp/ql10728.flag" ] && echo yes || echo no)" "yes"
check "10728 a dead row added after the staging is still retired from the outgoing manifest" "$(jq -r '[.workers[] | select(.label == "N8")] | length' "${A10877%.md}.fleet.json")" "0"
rel10877
mk10877 two10728
res10728="$W10877/DEMO-70-N70-worker-RESUME.md"
sib10728="${res10728%-RESUME.md}.md"
printf '# RESUME brief\n' > "$res10728"
printf '%s\n' '# worker' '## Results' '- 10:00 LIVE — fixture' > "$sib10728"
touch -t "$(hours_ago95 1)" "$res10728"
bash "$REPO_REAL/scripts/handover/fleet-manifest.sh" add "${A10877%.md}.fleet.json" "$res10728" --lane native --pending >/dev/null 2>&1
fk10728="$tmp/flock10728"; mkdir -p "$fk10728"
path10728="$PATH:$REPO_REAL/scripts/lib/flock-fallback"
printf '#!/bin/sh\n[ "$*" != "-x 9" ] || : > "%s"\nexec "%s" "$@"\n' "$tmp/second10728.sh.waiting" "$(PATH="$path10728" type -P flock)" > "$fk10728/flock"
chmod +x "$fk10728/flock"
{
    printf '#!/usr/bin/env bash\ncd %q || exit 1\n' "$fixture_repo"
    # shellcheck disable=SC2016 # $PATH expands in the generated script
    printf 'PATH=%q:"$PATH" HANDOVER_DIR=%q USER_SLUG=tester JIRA_PROJECT_KEY=DEMO CHIEF_WORK_DIR=%q bash %q next --bucket two10728dstb --doc %q > %q 2>&1\n' \
        "$fk10728" "$root" "$tmp/defaultwork" "$C" "$A10877" "$tmp/second10728.out"
    printf 'echo "$?" > %q\n' "$tmp/second10728.sh.done"
} > "$tmp/second10728.sh"
rct10728=0
PATH="$path10728" FM10728_PAUSE="$tmp/second10728.sh" FM10728_PAUSE_ON="${A10877%.md}.fleet.json" \
    chief next --bucket two10728dsta --doc "$A10877" >/dev/null 2>"$tmp/two10728.err" || rct10728=$?
tries10728=0
while [ ! -e "$tmp/second10728.sh.done" ] && [ "$tries10728" -lt 600 ]; do sleep 0.2; tries10728=$((tries10728 + 1)); done
both10728="$(cat "$root/tester/two10728dsta/DEMO-nextleg-${today}B-chief.fleet.json" "$root/tester/two10728dstb/DEMO-nextleg-${today}B-chief.fleet.json" 2>/dev/null)"
check "10728 two nexts: the second one ran while the first held its removal (control)" "$([ -e "$tmp/second10728.sh.ran" ] && echo yes || echo no)" "yes"
check "10728 two nexts: both finish with exit 0 (control)" "$rct10728 $(cat "$tmp/second10728.sh.done" 2>/dev/null)" "0 0"
check "10728 two nexts: no worker is listed in both successor manifests" "$(printf '%s\n' "$both10728" | jq -rs '[.[].workers[].label] | sort | join(",")')" "N1,N2,N3,N4,N5,N70"
rel10877
mv "$fm10728.real" "$fm10728"

tok11277=CJ-N9-0a1b2c3d
mk11277() {
    local w="$root/tester/$1" rows
    D11277="$w"; T11277=()
    A11277="$w/DEMO-nextleg-${today}A-chief.md"
    TA11277="$(token_of "$(chief new --bucket "$1")")"
    N9doc11277="$w/DEMO-9-N9-worker.md"
    printf '%s\n' '# worker' '## Results' '- 10:00 LIVE — fixture' > "$w/DEMO-1-N1-worker.md"
    {
        printf '%s\n' '# worker'
        # shellcheck disable=SC2016  # the backticks are the RETASK line's literal markers
        [ -z "$3" ] || printf '> **RETASK:** your nonce is `%s`.\n' "$3"
        printf '%s\n' '## Results' '- 10:00 LIVE — fixture'
        [ -z "${5:-}" ] || printf '%s\n' "$5"
    } > "$N9doc11277"
    lock11277 "$w/DEMO-1-N1-worker.md"; lock11277 "$N9doc11277"
    rows="{\"label\":\"N1\",\"doc\":\"$w/DEMO-1-N1-worker.md\"}"
    [ "$2" = off ] || rows="$rows,{\"label\":\"N9\",\"doc\":\"$N9doc11277\"}"
    printf '{"schema":1,"workers":[%s]}\n' "$rows" > "${A11277%.md}.fleet.json"
    # shellcheck disable=SC2016  # the backticks are literal span delimiters
    W11277='workers: `N1:nonce-1:lock-1:11`'"${4:+ $4}" awk '/^workers:/ { print ENVIRON["W11277"]; next } { print }' "$A11277" > "$A11277.new" && mv "$A11277.new" "$A11277"
}
lock11277() {
    T11277+=("$1=$(token_of "$(HANDOVER_DIR="$root" bash "$QL" acquire "$1" 2>/dev/null)")")
}
add11277() {
    # shellcheck disable=SC2016  # the backticks are the RETASK line's literal markers
    printf '%s\n' '# worker' "> **RETASK:** your nonce is \`$3\`." '## Results' '- 10:00 LIVE — fixture' > "$D11277/$1"
    lock11277 "$D11277/$1"
    jq --arg d "$D11277/$1" --arg l "$2" '.workers += [{label: $l, doc: $d}]' "${A11277%.md}.fleet.json" > "$tmp/add.fleet11277" \
        && cp "$tmp/add.fleet11277" "${A11277%.md}.fleet.json"
}
nx11277() {
    OUT11277="$tmp/$1.out"; ERR11277="$tmp/$1.err"; RC11277=0
    chief next --bucket "$3" --doc "$2" >"$OUT11277" 2>"$ERR11277" || RC11277=$?
    S11277="$root/tester/$3/DEMO-nextleg-${today}${4:-B}-chief.md"
}
live11277() { awk '$0 == "## Live state" { f = 1; next } f && /^## / { exit } f' "$1" 2>/dev/null; }
# shellcheck disable=SC2016  # the backticks are literal span delimiters
spans11277() { live11277 "$1" | grep -oE '`'"$2"':[^`]*`' | tr '\n' ' ' | sed 's/ $//'; }
# shellcheck disable=SC2016  # the backticks are literal span delimiters
shape11277() { spans11277 "$1" "$2" | sed -E 's/`([^:`]*:[^:`]*):[^`]*`/\1/g'; }
rel11277() {
    local pair
    for pair in "${T11277[@]}"; do HANDOVER_DIR="$root" bash "$QL" release "${pair%%=*}" "${pair#*=}" >/dev/null 2>&1; done
    HANDOVER_DIR="$root" bash "$QL" release "$A11277" "$TA11277" >/dev/null 2>&1
}
tokgrep11277() {
    local tok="$1" dirs=() f
    shift
    while [ "$1" != -- ]; do dirs+=("$1"); shift; done
    shift
    { find "${dirs[@]}" -type f ! -name 'DEMO-*-N*-worker*.md' 2>/dev/null; printf '%s\n' "$@"; } | while IFS= read -r f; do
        awk -v f="$f" '
            /^workers:/ { b = 1; next }
            b && (/^[[:space:]]*$/ || /^[A-Za-z][A-Za-z ]*:/ || /^[[:space:]]*([-*+]|[0-9]+[.)])[[:space:]]/ || /^[[:space:]]*[>#]/) { b = 0 }
            !b { print f ": " $0 }
        ' "$f" | grep -F -- "$tok"
    done
}
clean11277() { check "11277 $1 no token outside a workers: block" "$(tokgrep11277 "${2:-$tok11277}" "$D11277" "$(dirname "$S11277")" -- "$OUT11277" "$ERR11277")" ""; }
warn11277='next: warning: go-deliver.sh failed; workers without a usable span are carried as NONCE-UNKNOWN'
seeded11277="next: seeded N9 from its brief's RETASK line"
relayed11277='next: N9 kept NONCE-UNKNOWN: its doc records a SUCCESSION accepted'

mkdir -p "$tmp/self11277"
printf 'a note naming %s\n' "$tok11277" > "$tmp/self11277/note.md"
# shellcheck disable=SC2016  # the backticks are literal span delimiters
printf 'workers: `N9:%s:a:1`\n  `N8:x-%s:a:1`\n\nafter\n' "$tok11277" "$tok11277" > "$tmp/self11277/doc.md"
check "11277 the token grep prints a planted note and skips a whole workers: block" "$(tokgrep11277 "$tok11277" "$tmp/self11277" -- /dev/null)" "$tmp/self11277/note.md: a note naming $tok11277"

mk11277 cn1-11277 on "$tok11277" ""
nx11277 cn1-11277 "$A11277" cn1dst-11277
check "11277 CN1 next exits 0" "$RC11277" "0"
check "11277 CN1 a never-relayed worker with no span is seeded with its brief token" "$(shape11277 "$S11277" N9)" "N9:$tok11277"
check "11277 CN1 the seed note names the worker" "$(grep -cxF "$seeded11277" "$ERR11277")" "1"
clean11277 CN1
first11277="$(spans11277 "$S11277" N9)"
nx11277 cn1b-11277 "$S11277" cn1bdst-11277 C
check "11277 CN1b the next hand-over keeps the seeded span byte for byte" "$RC11277 $(shape11277 "$S11277" N9) $([ "$(spans11277 "$S11277" N9)" = "$first11277" ] && echo same)" "0 N9:$tok11277 same"
clean11277 CN1b
rel11277

mk11277 cn1c-11277 on "" ""
nx11277 cn1c-11277 "$A11277" cn1cdst-11277
check "11277 CN1c no RETASK line: NONCE-UNKNOWN" "$RC11277 $(shape11277 "$S11277" N9)" "0 N9:NONCE-UNKNOWN"
rel11277
mk11277 cn1d-11277 on '<nonce>' ""
nx11277 cn1d-11277 "$A11277" cn1ddst-11277
check "11277 CN1d a placeholder RETASK value: NONCE-UNKNOWN" "$RC11277 $(shape11277 "$S11277" N9)" "0 N9:NONCE-UNKNOWN"
rel11277

# shellcheck disable=SC2016  # the backticks are literal span delimiters
mk11277 cn2-11277 off "$tok11277" '`N9:NONCE-UNKNOWN:sessA:77`'
nx11277 cn2-11277 "$A11277" cn2dst-11277
check "11277 CN2 a predecessor-only NONCE-UNKNOWN span has only its token replaced" "$(spans11277 "$S11277" N9)" "\`N9:$tok11277:sessA:77\`"
clean11277 CN2
rel11277

for p11277 in off on; do
    # shellcheck disable=SC2016  # the backticks are literal span delimiters
    mk11277 "cn2c$p11277-11277" "$p11277" "$tok11277" '`N9:CJ-N9-feedbeef:sessA:77`'
    nx11277 "cn2c$p11277" "$A11277" "cn2c${p11277}dst-11277"
    # shellcheck disable=SC2016  # the backticks are literal span delimiters
    check "11277 CN2c a usable span is kept byte for byte (N9 $p11277 the manifest)" "$(spans11277 "$S11277" N9)" '`N9:CJ-N9-feedbeef:sessA:77`'
    clean11277 "CN2c $p11277"
    rel11277
done

# shellcheck disable=SC2016  # the backticks are literal span delimiters
mk11277 cn3-11277 on "$tok11277" '`N9:NONCE-UNKNOWN:lock-9:99`'
nx11277 cn3-11277 "$A11277" cn3dst-11277
check "11277 CN3 a seeded-block NONCE-UNKNOWN span changes only its token field" "$(live11277 "$S11277" | grep '^workers:')" "workers: \`N1:nonce-1:lock-1:11\` \`N9:$tok11277:lock-9:99\`"
clean11277 CN3
rel11277

# shellcheck disable=SC2016  # the backticks are literal span delimiters
for c11277 in 'three|on|`N9:NONCE-UNKNOWN:lock-9`|`N9:NONCE-UNKNOWN:lock-9`' \
    'placeholder|on|`N9:<nonce>:lock-9:99`|`N9:<nonce>:lock-9:99`' \
    'longer|on|`N9:NONCE-UNKNOWNX:lock-9:99`|`N9:NONCE-UNKNOWNX:lock-9:99`' \
    'two|on|`N9:NONCE-UNKNOWN:lock-9:99` `N9:CJ-N9-feedbeef:lock-8:88`|`N9:NONCE-UNKNOWN:lock-9:99` `N9:CJ-N9-feedbeef:lock-8:88`' \
    'usablefirst|off|`N9:CJ-N9-feedbeef:lock-9:99` `N9:NONCE-UNKNOWN:lock-8:88`|`N9:CJ-N9-feedbeef:lock-9:99`' \
    'unknownfirst|off|`N9:NONCE-UNKNOWN:lock-9:99` `N9:CJ-N9-feedbeef:lock-8:88`|`N9:NONCE-UNKNOWN:lock-9:99`'; do
    IFS='|' read -r n11277 p11277 s11277 e11277 <<< "$c11277"
    mk11277 "cn3c$n11277-11277" "$p11277" "$tok11277" "$s11277"
    nx11277 "cn3c$n11277" "$A11277" "cn3c${n11277}dst-11277"
    check "11277 CN3c nothing is seeded over this: $n11277" "$RC11277 $(spans11277 "$S11277" N9)" "0 $e11277"
    clean11277 "CN3c $n11277"
    rel11277
done

mk11277 cn4-11277 on "$tok11277" "" '- 10:05 SUCCESSION accepted: X-chief replaces W-chief'
nx11277 cn4-11277 "$A11277" cn4dst-11277
check "11277 CN4c a relayed worker keeps NONCE-UNKNOWN" "$RC11277 $(shape11277 "$S11277" N9)" "0 N9:NONCE-UNKNOWN"
check "11277 CN4 the note says why the relayed worker kept NONCE-UNKNOWN" "$(grep -cxF "$relayed11277" "$ERR11277")" "1"
clean11277 CN4
rel11277

mk11277 cn5-11277 on "$tok11277" ""
awk '$0 == "## Results" { print "> The worker writes SUCCESSION accepted: X replaces W." } { print }' "$N9doc11277" > "$tmp/cn5.doc11277" && cp "$tmp/cn5.doc11277" "$N9doc11277"
nx11277 cn5-11277 "$A11277" cn5dst-11277
check "11277 CN5 a quote of the bullet above ## Results is not a relay" "$(shape11277 "$S11277" N9)" "N9:$tok11277"
clean11277 CN5
rel11277
i11277=0
for l11277 in '- 10:05 SUCCESSION accepted — relay from W-chief, new console X-chief' '- 10:05 LIVE — SUCCESSION accepted: X-chief replaces W-chief'; do
    i11277=$((i11277 + 1))
    mk11277 "cn5c$i11277-11277" on "$tok11277" "" "$l11277"
    nx11277 "cn5c$i11277" "$A11277" "cn5c${i11277}dst-11277"
    check "11277 CN5c every acceptance form counts as a relay ($i11277)" "$RC11277 $(shape11277 "$S11277" N9)" "0 N9:NONCE-UNKNOWN"
    rel11277
done

d11277="$tmp/relayed11277"; mkdir -p "$d11277"
printf '%s\n' '# worker' '## Results' '- 10:05 SUCCESSION accepted: X-chief replaces W-chief' > "$d11277/cn4.md"
printf '%s\n' '# worker' '> SUCCESSION accepted: X replaces W.' '## Results' '- 10:00 LIVE — fixture' > "$d11277/cn5.md"
cp "$d11277/cn5.md" "$d11277/locked.md"; chmod 000 "$d11277/locked.md"
relayed_rc11277() (
    eval "$(sed -n '/^worker_ever_relayed() {/,/^}/p' "$C")"
    rc=0; worker_ever_relayed "$1" || rc=$?; echo "$rc"
)
check "11277 CN5d worker_ever_relayed on a relayed doc" "$(relayed_rc11277 "$d11277/cn4.md")" "0"
check "11277 CN5d worker_ever_relayed on a quote above ## Results" "$(relayed_rc11277 "$d11277/cn5.md")" "1"
if [ -r "$d11277/locked.md" ]; then
    echo "SKIP - 11277 CN5d unreadable doc: chmod 000 does not deny reads here"
else
    check "11277 CN5d an unreadable doc counts as relayed" "$(relayed_rc11277 "$d11277/locked.md")" "0"
fi
chmod 600 "$d11277/locked.md"

gdl11277="$fixture_repo/scripts/handover/chief-kit/go-deliver.sh"
cp "$gdl11277" "$tmp/go-deliver.saved11277"
unset UNSET_11277
for v11277 in unsetvar exit3 removed exit0; do
    mk11277 "cn6$v11277-11277" on "$tok11277" ""
    # shellcheck disable=SC2016  # the unset variable is expanded by the library copy
    case "$v11277" in
        unsetvar) { printf ': "$UNSET_11277"\n'; cat "$tmp/go-deliver.saved11277"; } > "$gdl11277" ;;
        exit3) printf 'gd_brief_token() { exit 3; }\n' >> "$gdl11277" ;;
        removed) rm -f "$gdl11277" ;;
        exit0) { printf 'exit 0\n'; cat "$tmp/go-deliver.saved11277"; } > "$gdl11277" ;;
    esac
    nx11277 "cn6$v11277" "$A11277" "cn6${v11277}dst-11277"
    check "11277 CN6 library $v11277: next exits 0 with NONCE-UNKNOWN and one warning" "$RC11277 $(shape11277 "$S11277" N9) $(grep -cxF "$warn11277" "$ERR11277")" "0 N9:NONCE-UNKNOWN 1"
    clean11277 "CN6 $v11277"
    cp "$tmp/go-deliver.saved11277" "$gdl11277"
    rel11277
done

mk11277 cn8-11277 on "$tok11277" ""
add11277 DEMO-8-N8-worker.md N8 CJ-N8-1a2b3c4d
cat >> "$gdl11277" <<'LIB11277'
gd_brief_token() { case "$1" in *-N9-*) echo SN-N9-5e5e5e5e ;; *-N8-*) echo CJ-N8-1a2b3c4d ;; *) return 1 ;; esac; }
gd_token_usable() { [ "$1" != CJ-N8-1a2b3c4d ]; }
LIB11277
nx11277 cn8 "$A11277" cn8dst-11277
check "11277 CN8 the seeded token and its usability come from the library" "$(shape11277 "$S11277" N9) $(shape11277 "$S11277" N8)" "N9:SN-N9-5e5e5e5e N8:NONCE-UNKNOWN"
clean11277 CN8 SN-N9-5e5e5e5e
cp "$tmp/go-deliver.saved11277" "$gdl11277"
rel11277

mk11277 cn9-11277 on B-N9-0a1b2c3d ""
nx11277 cn9 "$A11277" cn9dst-11277
check "11277 CN9 a token carrying the successor's letter is not seeded" "$RC11277 $(shape11277 "$S11277" N9)" "0 N9:NONCE-UNKNOWN"
clean11277 CN9 B-N9-0a1b2c3d
rel11277

mk11277 cn10-11277 off "$tok11277" ""
printf '%s\n' '- 10:30 WRAPPED — done' >> "$N9doc11277"
for pair11277 in "${T11277[@]}"; do
    [ "${pair11277%%=*}" != "$N9doc11277" ] || HANDOVER_DIR="$root" bash "$QL" release "$N9doc11277" "${pair11277#*=}" >/dev/null 2>&1
done
nx11277 cn10 "$A11277" cn10dst-11277
check "11277 CN10 a worker that holds no lock gets no span" "$RC11277 [$(spans11277 "$S11277" N9)]" "0 []"
rel11277

mk11277 cn11-11277 on "" ""
add11277 DEMO-8-N8-worker.md N8 CJ-N8-1a2b3c4d
nx11277 cn11 "$A11277" cn11dst-11277
check "11277 CN11 a worker with no token costs another no seed and is no failure" "$(shape11277 "$S11277" N8) $(shape11277 "$S11277" N9) $(grep -cF 'next: warning: go-deliver.sh' "$ERR11277")" "N8:CJ-N8-1a2b3c4d N9:NONCE-UNKNOWN 0"
rel11277

mk11277 cn12-11277 on "$tok11277" ""
CHIEF_LOCK_STATE_TEST_UNKNOWN="$N9doc11277" nx11277 cn12 "$A11277" cn12dst-11277
check "11277 CN12 an unknown lock state is not seeded" "$RC11277 $(shape11277 "$S11277" N9) $(grep -cF 'next: seeded' "$ERR11277")" "0 N9:NONCE-UNKNOWN 0"
rel11277

mk11277 cn13-11277 on "$tok11277" ""
add11277 DEMO-10-N9-worker.md N9 CJ-N9-0f0f0f0f
nx11277 cn13 "$A11277" cn13dst-11277
check "11277 CN13 two docs with one label each carry their own token" "$(spans11277 "$S11277" N9 | grep -oE 'N9:[^:]*' | LC_ALL=C sort | tr '\n' ' ')" "N9:$tok11277 N9:CJ-N9-0f0f0f0f "
clean11277 CN13
clean11277 "CN13 second" CJ-N9-0f0f0f0f
rel11277

for p11277 in on off; do
    # shellcheck disable=SC2016  # the backticks are literal span delimiters
    mk11277 "cn14$p11277-11277" "$p11277" "$tok11277" '`N9:NONCE-UNKNOWN:lock-9:99`'
    if [ "$p11277" = on ]; then
        add11277 DEMO-10-N9-worker.md N9 CJ-N9-0f0f0f0f
    else
        # shellcheck disable=SC2016  # the backticks are the RETASK line's literal markers
        printf '%s\n' '# worker' '> **RETASK:** your nonce is `CJ-N9-0f0f0f0f`.' '## Results' '- 10:00 LIVE — fixture' > "$D11277/DEMO-10-N9-worker.md"
        lock11277 "$D11277/DEMO-10-N9-worker.md"
    fi
    nx11277 "cn14$p11277" "$A11277" "cn14${p11277}dst-11277"
    check "11277 CN14 one span and two live docs under its label: kept as written, once (N9 $p11277 the manifest)" "$RC11277 $(live11277 "$S11277" | grep '^workers:')" "0 workers: \`N1:nonce-1:lock-1:11\` \`N9:NONCE-UNKNOWN:lock-9:99\`"
    clean11277 "CN14 $p11277"
    clean11277 "CN14 $p11277 second" CJ-N9-0f0f0f0f
    rel11277
done

WT11407="$REPO_REAL/scripts/handover/chief-kit/worker-token.sh"
wt11407() { HANDOVER_DIR="$root" bash "$WT11407" "$@" 2>/dev/null; }
relayed11407='- 10:05 SUCCESSION accepted: X-chief replaces W-chief'
mk11407() {
    local w="$root/tester/$1" i n d rows="" spans=""
    D11277="$w"; T11277=()
    A11277="$w/DEMO-nextleg-${today}A-chief.md"
    TA11277="$(token_of "$(chief new --bucket "$1")")"
    for i in $(seq 1 "$2"); do
        n=$((100 + i)); d="$w/DEMO-$n-N$n-worker.md"
        R11407[n]="$(wt11407 mint "$d" "CJ-N$n")"
        printf '%s\n' '# worker' "> **RETASK:** your nonce is \`CJ-N$n-stale\`." '## Results' '- 10:00 LIVE — fixture' "$relayed11407" > "$d"
        lock11277 "$d"
        rows="$rows${rows:+,}{\"label\":\"N$n\",\"doc\":\"$d\"}"
        spans="$spans \`N$n:NONCE-UNKNOWN:lock-$n:$n\`"
    done
    printf '%s\n' '# worker' '## Results' '- 10:00 LIVE — fixture' "$relayed11407" > "$w/DEMO-118-N118-worker.md"
    lock11277 "$w/DEMO-118-N118-worker.md"
    printf '%s\n' '# worker' '## Results' '- 10:00 LIVE — fixture' > "$w/DEMO-119-N119-worker.md"
    wt11407 mint "$w/DEMO-119-N119-worker.md" CJ-N119 >/dev/null
    lock11277 "$w/DEMO-119-N119-worker.md"
    rows="$rows,{\"label\":\"N118\",\"doc\":\"$w/DEMO-118-N118-worker.md\"},{\"label\":\"N119\",\"doc\":\"$w/DEMO-119-N119-worker.md\"}"
    printf '{"schema":1,"workers":[%s]}\n' "$rows" > "${A11277%.md}.fleet.json"
    # shellcheck disable=SC2016  # the backticks are literal span delimiters
    W11277="workers:$spans"' `N118:NONCE-UNKNOWN:lock-118:118` `N119:CJ-N119-feedbeef:lock-119:119`' awk '/^workers:/ { print ENVIRON["W11277"]; next } { print }' "$A11277" > "$A11277.new" && mv "$A11277.new" "$A11277"
}
R11407=()
mk11407 tr1-11407 17
nx11277 tr1-11407 "$A11277" tr1dst-11407
check "11407 TR1 next exits 0" "$RC11277" "0"
check "11407 TR1 17 carried relayed workers each with a dispatch row: 17 @record, zero NONCE-UNKNOWN among them" \
    "$(for n in $(seq 101 117); do shape11277 "$S11277" "N$n"; echo; done | sort -u)" "$(for n in $(seq 101 117); do echo "N$n:@record"; done | sort -u)"
check "11407 TR1 no record token is written into the successor doc" "$(for n in $(seq 101 117); do grep -cF -- "${R11407[n]}" "$S11277"; done | sort -u)" "0"
check "11407 TR1c a worker with no row stays NONCE-UNKNOWN" "$(shape11277 "$S11277" N118)" "N118:NONCE-UNKNOWN"
# shellcheck disable=SC2016  # the backticks are literal span delimiters
check "11407 TR1c a usable span with a record is kept byte for byte" "$(spans11277 "$S11277" N119)" '`N119:CJ-N119-feedbeef:lock-119:119`'
check "11407 TR1 the span keeps its session fields" "$(spans11277 "$S11277" N101)" "\`N101:@record:lock-101:101\`"
ROT11407="$(wt11407 rotate "$D11277/DEMO-101-N101-worker.md" --to Y-chief)"
wt11407 sent "$D11277/DEMO-101-N101-worker.md" --to Y-chief
printf '%s\n' '- 11:00 SUCCESSION accepted: Y-chief replaces X-chief' >> "$D11277/DEMO-101-N101-worker.md"
gd11407() ( HANDOVER_DIR="$root"; export HANDOVER_DIR; . "$fixture_repo/scripts/handover/chief-kit/go-deliver.sh" || exit 9; gd_worker_token "$S11277" "$1" "$D11277/DEMO-${1#N}-$1-worker.md" )
check "11407 TR2 a rotated and confirmed worker: the successor's GO reader quotes its gen-2 token" "$(gd11407 N101)|$([ -n "$ROT11407" ] && [ "$ROT11407" != "${R11407[101]}" ] && echo fresh)" "$ROT11407|fresh"
check "11407 TR2c an unrotated worker: its gen-1 token" "$(gd11407 N102)|$([ -n "${R11407[102]}" ] && echo minted)" "${R11407[102]}|minted"
rel11277

mk11277 tr3km-11407 on "$tok11277" "" "$relayed11407"
mkdir -p "$tmp/home2-11407"
HOME="$tmp/home2-11407" wt11407 mint "$N9doc11277" CJ-N9 >/dev/null
check "11407 TR3 fixture: the other-key record reads keymismatch" "$(wt11407 gen "$N9doc11277")" "current=1 pending=-:- state=keymismatch"
nx11277 tr3km-11407 "$A11277" tr3kmdst-11407
check "11407 TR3 state=keymismatch: NONCE-UNKNOWN as today" "$RC11277 $(shape11277 "$S11277" N9)" "0 N9:NONCE-UNKNOWN"
rel11277
mk11277 tr3bad-11407 on "$tok11277" "" "$relayed11407"
wt11407 mint "$N9doc11277" CJ-N9 >/dev/null
for BAD11407 in "$D11277"/*.jsonl; do rm -f "$BAD11407"; mkdir "$BAD11407"; done
check "11407 TR3 fixture: the replaced record reads bad" "$(wt11407 gen "$N9doc11277")" "current=- pending=-:- state=bad"
nx11277 tr3bad-11407 "$A11277" tr3baddst-11407
check "11407 TR3 state=bad: NONCE-UNKNOWN as today" "$RC11277 $(shape11277 "$S11277" N9)" "0 N9:NONCE-UNKNOWN"
rel11277
os_stub="$tmp/orphan-scan-stub.sh"
# shellcheck disable=SC2016  # the stub's own $vars expand when it runs, not here
printf '%s\n' '#!/usr/bin/env bash' 'echo "$*" >> "$OS_ARGS"' '[ -z "$OS_OUT" ] || printf "%s\n" "$OS_OUT"' 'exit "${OS_RC:-0}"' > "$os_stub"
chmod +x "$os_stub"
export OS_ARGS="$tmp/orphan-scan.args"
os_a='# orphan session DEMO-2-N2-beta-2026-01-01 not in the fleet list'
os_b='# orphan pr 12 no listed worker holds DEMO-3'
os_run() {
    mkq "$1" "$q_new"
    [ "${2:-}" = nomanifest ] || printf '{"schema":1,"workers":[]}\n' > "$root/tester/$1/DEMO-nextleg-${today}B-chief.fleet.json"
    : > "$OS_ARGS"
    CHIEF_ORPHAN_SCAN="$os_stub" run91 "$1"
}
OS_OUT="$os_a
$os_b" OS_RC=0 os_run os11087a
check "11087 a scan with two orphan lines: next exits 0" "$rc91" "0"
check "11087 the HANDOFF has one Untracked section" "$(grep -c '^## Untracked sessions and PRs$' "$(ow_handoff os11087a)")" "1"
check "11087 the HANDOFF carries both orphan lines of that run" "$(grep -cxF -e "- $os_a" -e "- $os_b" "$(ow_handoff os11087a)")" "2"
check "11087 the scan got the manifest beside the doc and the predecessor session as --self" "$(cat "$OS_ARGS")" "--fleet $root/tester/os11087a/DEMO-nextleg-${today}B-chief.fleet.json --self DEMO-nextleg-${today}B-chief --repo $fixture_repo"
check "11087 a complete scan writes no incomplete note" "$(grep -c 'did not complete' "$(ow_handoff os11087a)")" "0"
OS_OUT="$os_a" OS_RC=3 os_run os11087b
check "11087 a partial scan (exit 3) still hands over" "$rc91" "0"
check "11087 a partial scan keeps its lines in the HANDOFF" "$(grep -cxF -e "- $os_a" "$(ow_handoff os11087b)")" "1"
check "11087 and says the scan did not complete" "$(grep -c 'The scan did not complete (exit 3)' "$(ow_handoff os11087b)")" "1"
OS_OUT="" OS_RC=3 os_run os11087c
check "11087 a partial scan with no line says it found nothing" "$(grep -c 'orphan scan did not complete (exit 3) and found nothing' "$(ow_handoff os11087c)")" "1"
OS_OUT="" OS_RC=0 os_run os11087d
check "11087 a clean scan writes no Untracked section" "$(grep -c '^## Untracked' "$(ow_handoff os11087d)")" "0"
OS_OUT="$os_a" OS_RC=0 os_run os11087e nomanifest
check "11087 no manifest beside the doc: the scan is not run" "$(wc -c < "$OS_ARGS" | tr -d ' ')/$(grep -c '^## Untracked' "$(ow_handoff os11087e)")" "0/0"

h14606="$fixture_repo/scripts/handover"
log14606="$tmp/calls14606.log"
mkdir -p "$tmp/kit14606"
for f14606 in orphan-pr-check.sh branch-owners.py fleet-manifest.sh chief-load-row.sh; do
    mv "$h14606/chief-kit/$f14606" "$tmp/kit14606/$f14606"
done
for f14606 in orphan-pr-check fleet-manifest chief-load-row; do
    mv "$h14606/$f14606.sh" "$h14606/$f14606-real14606.sh"
    # shellcheck disable=SC2016  # $1 and $@ belong to the wrapper
    printf '#!/usr/bin/env bash\necho "%s $1" >> "%s"\nexec bash "%s" "$@"\n' "$f14606.sh" "$log14606" "$h14606/$f14606-real14606.sh" > "$h14606/$f14606.sh"
done
mv "$h14606/branch-owners.py" "$h14606/branch-owners-real14606.py"
printf 'import os, runpy, sys\nwith open(%s, "a") as f:\n    f.write("branch-owners.py " + sys.argv[1] + "\\n")\nif os.environ.get("FAIL_BO14606"):\n    sys.exit(1)\nsys.argv[0] = %s\nrunpy.run_path(%s, run_name="__main__")\n' \
    "'$log14606'" "'$h14606/branch-owners-real14606.py'" "'$h14606/branch-owners-real14606.py'" > "$h14606/branch-owners.py"
: > "$log14606"
mk10877 s14606
awk '{ print } /^acked: / { print "pool-disposition: DEMO-12 hold waits on its blocker wake=done:DEMO-11" }' "$A10877" > "$A10877.new" && mv "$A10877.new" "$A10877"
B14606="$root/tester/s14606dst/DEMO-nextleg-${today}B-chief.md"
rc14606=0
CHIEF_DUTY_SWEEP_PRS="$tmp/prs10877.json" CHIEF_OPEN_NOTES="$tmp/notes10877.sh" HANDOFF_FACTS_PRS="$tmp/prs10877.sh" \
    chief next --bucket s14606dst --doc "$A10877" > "$tmp/s14606.out" 2> "$tmp/s14606.err" || rc14606=$?
check "14606 next exits 0 with the four chief-kit forwarders gone" "$rc14606" "0"
for want14606 in 'orphan-pr-check.sh --doc' 'orphan-pr-check.sh --stale-report' 'orphan-pr-check.sh --gone-held' \
    'branch-owners.py report' 'fleet-manifest.sh remove' 'chief-load-row.sh --bucket'; do
    check "14606 next runs scripts/handover/$want14606" "$(grep -cxF "$want14606" "$log14606" | awk '{ print ($1 > 0) ? "ran" : "not run" }')" "ran"
done
check "14606 next calls fleet-manifest.sh remove for both dead retirement and carried rows" \
    "$(grep -cxF 'fleet-manifest.sh remove' "$log14606" | awk '{ print ($1 >= 2) ? "both" : $1 }')" "both"
check "14606 no helper of the four is named unavailable or failed" \
    "$(grep -cE 'orphan-pr check unavailable|Done keys could not be read|list of local branches could not be made|could not retire the dead row|could not remove the carried rows|could not append the shift' "$tmp/s14606.err")" "0"
check "14606 the successor manifest holds the carried rows, the dead one retired" "$(jq -r '[.workers[].label] | join(",")' "${B14606%.md}.fleet.json" 2>/dev/null)" "N1,N2,N3,N4,N5"
check "14606 the predecessor manifest is emptied of retired and carried rows" "$(jq -r '.workers | length' "${A10877%.md}.fleet.json" 2>/dev/null)" "0"
check "14606 the load row is appended to the bucket's load record" "$(grep -c . "$root/tester/s14606dst/chief-load.jsonl" 2>/dev/null)" "1"
rel10877
mk10877 s14606bo
rc14606bo=0
FAIL_BO14606=1 CHIEF_DUTY_SWEEP_PRS="$tmp/prs10877.json" CHIEF_OPEN_NOTES="$tmp/notes10877.sh" HANDOFF_FACTS_PRS="$tmp/prs10877.sh" \
    chief next --bucket s14606bodst --doc "$A10877" > "$tmp/s14606bo.out" 2> "$tmp/s14606bo.err" || rc14606bo=$?
check "14606 branch-owners failure still hands over" "$rc14606bo" "0"
check "14606 branch-owners failure retry hint points to scripts/handover/branch-owners.py" \
    "$(grep -cE 'list of local branches could not be made: python3 .*/scripts/handover/(chief/\.\./)?branch-owners\.py report' "$tmp/s14606bo.err")" "1"
check "14606 branch-owners failure retry hint does not name chief-kit" \
    "$(grep -c 'chief-kit/branch-owners\.py' "$tmp/s14606bo.err")" "0"
rel10877

[ "$fails" -eq 0 ] && echo "ALL PASS" || { echo "$fails FAILED"; exit 1; }
