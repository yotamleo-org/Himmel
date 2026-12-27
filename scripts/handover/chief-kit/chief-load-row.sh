#!/usr/bin/env bash
# chief-load-row.sh - the one writer of <bucket>/chief-load.jsonl and <bucket>/chief-load-backfill.jsonl,
# one effective row per shift. A resumed generation supersedes its provisional pulse row.
#
#   chief-load-row.sh --bucket <dir> --shift <session> --next-shift <session>
#                     --workers-end <n> --rulings <n> --spans-unknown <n>
#                     [--reason <text>] [--fill-percent <p>] [--window <tokens>]
#   chief-load-row.sh --bucket <dir> --backfill --transcript <path>
#   chief-load-row.sh --bucket <dir> --live-checkpoint [--t3-db <path>] [--active-minutes <n>] [--thread <id> --gen <g> --gen-start <epoch> --role chief|subchief --slots <k> --workers <n> [--close]]
# The files are append-only JSON lines, one flat object per shift with a fixed key order, so they
# import as a table. The row is at schema 2; a schema 1 row (the keys up to transcript below, none of
# the schema 2 keys) is still valid, and a reader takes a missing schema 2 key as null.
#
# Read from the outgoing chief's main-loop transcript, found by CLAUDE_CODE_SESSION_ID under
# ${CLAUDE_CONFIG_DIR:-$HOME/.claude}/projects and used only when its custom title is --shift.
# Only counts, timestamps, token usage and tool names are kept, never text. A call is one assistant
# message id of the main loop (the unit the cost audit counts); a sidechain call is never counted.
#   hours            first to last timestamp of the transcript
#   ctx_start        context (input + cache read + cache creation) at the first Bash call running chief-wait.sh
#   ctx_end          the largest context of the shift
#   wakes_*          user turns that are not tool results: waiter (task-notification), worker
#                    (cross-session message), subagent (hand-back), other (session load, local
#                    command); an operator turn is counted in operator_lines, and the model calls
#                    it triggers in operator_turns
#   judge_requests   worker wakes carrying JUDGE-REQUEST; judge_dispatches the Agent calls of a
#                    judge or judge-ro subagent; judge_wait_min the median minutes from a request
#                    to the dispatch that follows it (first in, first out)
#   hook_timeouts    tool results that report a hook timing out
# Schema 2 adds, from the same read:
#   wakes_by_kind    count per `WAKE <kind>` line, an object in first-seen order. A waiter wake
#                    reaches the transcript as a task-notification that names no kind; the kind is
#                    in the waiter's output file, so a `WAKE` line counts only where the transcript
#                    holds it: in the result of a call that reads a `/tasks/<id>.output` file, or
#                    in the <event> of a Monitor event turn. A line seen again from the same output
#                    file counts once, however many turns later, and a line of a call that reads
#                    several files counts once when any of them already gave it. Null exactly when
#                    wakes_waiter is above 0 and wakes_read is 0 (unknown, not zero)
#   wakes_read       the waiter-notification turns after which a WAKE or DUTY line was read before
#                    the next turn: the coverage of wakes_by_kind and go_owed_lines, at most
#                    wakes_waiter (which also counts other background tasks)
#   boot_calls       calls from the session start to the first chief-wait.sh arm, the arm included;
#                    null with no arm
#   prev_tail_calls  calls in the predecessor's transcript after its own `chief.sh next` call. The
#                    predecessor is the row whose next_shift is this shift (the key workers_start
#                    uses), its transcript the one titled for that row's shift. Null with no such
#                    row, transcript or call; never estimated.
#   ready_to_go_min  median minutes from a PR's first READY to the chief's first GO for it: a
#                    `go.sh ... <pr> <sha>` call, or a SendMessage starting `[<label> ]GO [PR ]<pr> [at ]<sha>`;
#                    READY is a worker message starting `READY <pr>` or a `WAKE ready <pr>` /
#                    `WAKE worker-ready <label> pr=<pr>` line seen as above
#   go_to_merge_min  median minutes from that GO to a worker message starting `MERGED #<pr>` or a
#                    `merged=<n> (#<pr>)` line of a waiter block seen as above; a PR with only one
#                    end seen is left out; both are null when none pairs
#   go_owed_lines    `DUTY go-owed` lines seen as the WAKE lines are, a repeat in a wake counting once;
#                    null as wakes_by_kind is
#   milestone_msgs   worker messages whose text starts with LIVE, FINDING, RESOLVED, READY, BLOCKED,
#                    HALTED, WRAPPED, PARKED-USAGE, RESUMED, CHECKPOINT, MAIN-RED, ORPHAN or CONSULT. refused_milestone_msgs, the last key, counts READY, MERGED, WRAPPED, LIVE, RESOLVED, CHECKPOINT only; a row lacking it is null
#   judge_prep_calls median calls between a worker JUDGE-REQUEST and the judge dispatch that
#                    follows it (first in, first out), null with no dispatch
# From the arguments: workers_end (the live workers carried to the successor), rulings (operator
# rulings quoted verbatim in the outgoing Results), spans_unknown (NONCE-UNKNOWN spans carried).
# workers_start is the workers_end of the row whose next_shift is this shift; workers_mean is the
# mean of the two, workers_peak the larger. host_load is the one-minute load average at handover.
# reason is --reason, else `fill` when ctx_end reached --fill-percent of --window, else `unstated`.
# A field that cannot be read is null; the row is still written.
#
# --backfill reads the transcript at --transcript (read-only) and appends to chief-load-backfill.jsonl,
# never to chief-load.jsonl, so the live one-row-per-shift dedupe is untouched. The shift is the
# transcript's custom title. The row carries backfill: true and null for what a transcript cannot give:
# next_shift, workers_*, ctx_window, rulings, spans_unknown, host_load, reason, prev_tail_calls. A shift
# already in the backfill file appends nothing. A reader keys both files by shift; for a shift in both
# it takes the live row and fills only its null fields from the backfill row (chief-load-report.py).
#
# Exit: 0 row appended, or the shift already has its row (nothing appended; --live-checkpoint: the live file written, every close row in; --thread: its live file written, with --close its row in); 1 the row was not written whole (--live-checkpoint: a T3 close row failed, a refusal 3 included, and its session stays listed, or the live file could not be written); 2 usage; 3 the record is not a regular
# file (a symlink, FIFO or other), refused.
set -uo pipefail

usage() { sed -n '2,9p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 2; }

bucket="" shift_name="" next_shift="" workers_end="" rulings="" spans_unknown="" reason="" fill_percent=45 window=1000000
backfill=0 backfill_transcript="" live=0 t3_db="${HOME:-/nonexistent}/.t3/userdata/statev2.sqlite" active_minutes=360
thread="" gen="" gen_start="" role="" slots="" workers="" close=0
while [ "$#" -gt 0 ]; do
    if [ "$1" = "--backfill" ]; then backfill=1; shift; continue; fi
    if [ "$1" = "--live-checkpoint" ]; then live=1; shift; continue; fi
    if [ "$1" = "--close" ]; then close=1; shift; continue; fi
    [ "$#" -ge 2 ] || usage
    case "$1" in
        --bucket) bucket="$2" ;;
        --shift) shift_name="$2" ;;
        --next-shift) next_shift="$2" ;;
        --workers-end) workers_end="$2" ;;
        --rulings) rulings="$2" ;;
        --spans-unknown) spans_unknown="$2" ;;
        --reason) reason="$2" ;;
        --fill-percent) fill_percent="$2" ;;
        --window) window="$2" ;;
        --transcript) backfill_transcript="$2" ;;
        --t3-db) t3_db="$2" ;;
        --active-minutes) active_minutes="$2" ;;
        --thread) thread="$2" ;;
        --gen) gen="$2" ;;
        --gen-start) gen_start="$2" ;;
        --role) role="$2" ;;
        --slots) slots="$2" ;;
        --workers) workers="$2" ;;
        *) usage ;;
    esac
    shift 2
done
[ -n "$bucket" ] || usage
if [ -n "$thread$gen$gen_start$role$slots$workers" ] || [ "$close" -eq 1 ]; then
    [ "$live" -eq 1 ] && [ -n "$thread" ] && [ -n "$gen" ] && [ -n "$gen_start" ] && [ -n "$slots" ] && [ -n "$workers" ] || usage
    [[ "$thread" =~ ^[A-Za-z0-9][A-Za-z0-9:._-]{0,127}$ ]] || usage
    case "$role" in chief|subchief) ;; *) usage ;; esac
    for n in "$gen" "$gen_start" "$slots" "$workers"; do
        case "$n" in *[!0-9]*) usage ;; esac
    done
fi
if [ "$live" -eq 1 ]; then
    [ "$backfill" -eq 0 ] && [ -z "$backfill_transcript$shift_name$next_shift$workers_end$rulings$spans_unknown$reason" ] || usage
    workers_end=0 rulings=0 spans_unknown=0
elif [ "$backfill" -eq 1 ]; then
    [ -n "$backfill_transcript" ] || usage
    [ -z "$shift_name$next_shift$workers_end$rulings$spans_unknown$reason" ] || usage
    [ -f "$backfill_transcript" ] || { echo "chief-load-row: no transcript at $backfill_transcript" >&2; exit 2; }
    workers_end=0 rulings=0 spans_unknown=0
else
    [ -z "$backfill_transcript" ] || usage
    [ -n "$shift_name" ] && [ -n "$next_shift" ] || usage
fi
for n in "$workers_end" "$rulings" "$spans_unknown" "$fill_percent" "$window" "$active_minutes"; do
    case "$n" in ''|*[!0-9]*) usage ;; esac
done
[ -d "$bucket" ] || { echo "chief-load-row: no bucket directory $bucket" >&2; exit 2; }

transcript=""
if [ "$live" -eq 1 ]; then
    record="$bucket/chief-load.jsonl"
elif [ "$backfill" -eq 1 ]; then
    transcript="$backfill_transcript"
    record="$bucket/chief-load-backfill.jsonl"
else
    record="$bucket/chief-load.jsonl"
    sid="${CLAUDE_CODE_SESSION_ID:-}"
    if [[ "$sid" =~ ^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$ ]]; then
        for f in "${CLAUDE_CONFIG_DIR:-$HOME/.claude}"/projects/*/"$sid".jsonl; do
            [ -f "$f" ] && grep -q -F "\"customTitle\":\"$shift_name\"" "$f" && { transcript="$f"; break; }
        done
    fi
fi

exec python3 -I - "$record" "$transcript" "$shift_name" "$next_shift" \
    "$workers_end" "$rulings" "$spans_unknown" "$reason" "$fill_percent" "$window" "$backfill" \
    "${CLAUDE_CONFIG_DIR:-$HOME/.claude}" "$live" "$t3_db" "$active_minutes" "$bucket" \
    "$thread" "${gen:-0}" "${gen_start:-0}" "$role" "${slots:-0}" "${workers:-0}" "$close" \
    "$(cd "$(dirname "$0")/../../t3" && pwd)/thread-context-table.sh" <<'PY'
from contextlib import contextmanager
import collections, datetime, errno, fcntl, glob, json, os, re, shlex, sqlite3, stat, statistics, subprocess, sys, time, urllib.parse

path, transcript, shift, next_shift = sys.argv[1:5]
workers_end, rulings, spans_unknown = (int(x) for x in sys.argv[5:8])
reason, fill_percent, window = sys.argv[8], int(sys.argv[9]), int(sys.argv[10])
backfill, config_dir = sys.argv[11] == "1", sys.argv[12]
live, t3_db, active_minutes, bucket = sys.argv[13] == "1", sys.argv[14], int(sys.argv[15]), sys.argv[16]
thread, role = sys.argv[17], sys.argv[20]
gen, gen_start, slots, workers = (int(x) for x in (sys.argv[18], sys.argv[19], sys.argv[21], sys.argv[22]))
close, context_reader = sys.argv[23] == "1", sys.argv[24]
STALE_LIVE_SECONDS = 2 * 3600
SEPARATOR_CHARS = ";&|(){}"
MILESTONES = ("LIVE", "FINDING", "RESOLVED", "READY", "BLOCKED", "HALTED", "WRAPPED", "PARKED-USAGE",
              "RESUMED", "CHECKPOINT", "MAIN-RED", "ORPHAN", "CONSULT")
CHIEF_TITLE = re.compile(r"(?:^|-)chief(?:-|$)")
CHIEF_TITLE_BYTES = re.compile(rb'"customTitle":"(?:[^"]*-)?chief(?:-|")')
T3_DOC_TITLE = re.compile(r"^chief-|-chief$")
T3_CHIEF_WORD = re.compile(r"(?<![\w-])(?:(?:sub|lane)-?)?chief(?![\w-])", re.I)
REFUSED = re.compile(r"^[\s\-\u2014:]*(?:\d\d:\d\d[\s\-\u2014:]+)?(?:READY|MERGED|WRAPPED|LIVE|RESOLVED|CHECKPOINT)(?![A-Za-z0-9_-])")
MILESTONE = re.compile(r"^[\s\-\u2014:]*(?:\d\d:\d\d[\s\-\u2014:]+)?(?:%s)\b" % "|".join(MILESTONES))
PREFIX = r"^(?:[ \t]*\d+[:\t])?[ \t]*"
WAKE_LINE = re.compile(PREFIX + r"(WAKE ([A-Za-z][\w-]*)\b(.*))$", re.M)
DUTY_GO_OWED = re.compile(PREFIX + r"(DUTY go-owed\b.*)$", re.M)
READY_MSG = re.compile(r"^\W*READY (\d+)\b")
MERGED_MSG = re.compile(r"^\W*MERGED #(\d+)\b")
GO_MSG = re.compile(r"^\s*(?:\S+\s+)?GO (?:PR )?(\d+)(?: at)? [0-9a-f]{7,40}\b")
GO_SH = re.compile(r"(?<![\w.-])go\.sh\b[^;&|\n]*?\s(\d+)\s+[0-9a-f]{7,40}\b")
WAITER_OUTPUT = re.compile(r"[^\s\"'\\]*/tasks/[\w-]+\.output(?![\w.-])")
MERGED_LINE = re.compile(r"\bmerged=\d+ \(([^)]*)\)")
PEER_BODY = re.compile(r"<(?:cross-session-message|teammate-message)[^>]*>\s*(.*?)\s*(?:</(?:cross-session-message|teammate-message)>|$)", re.S)


def is_separator(tok):
    return tok != "" and set(tok) <= set(SEPARATOR_CHARS)


def runs_script(cmd, name, sub=None):
    try:
        lexer = shlex.shlex(cmd, posix=False, punctuation_chars=SEPARATOR_CHARS)
        lexer.whitespace_split = True
        lexer.commenters = ""
        toks = list(lexer)
    except ValueError:
        return False
    for i, t in enumerate(toks):
        if t != "bash" or not (i == 0 or is_separator(toks[i - 1])) or i + 1 >= len(toks):
            continue
        script = toks[i + 1].strip("\"'")
        if script != name and not script.endswith("/" + name):
            continue
        if sub is None or (i + 2 < len(toks) and toks[i + 2] == sub):
            return True
    return False


HOOK_TIMEOUT = re.compile(r"hook[^\n]{0,80}timed out|timed out[^\n]{0,40}\bhook", re.I)


def ts(s):
    return datetime.datetime.fromisoformat(s.replace("Z", "+00:00"))


def iso(t):
    return t.isoformat().replace("+00:00", "Z")


def user_text(content):
    if isinstance(content, str):
        return content
    if all(isinstance(b, dict) and b.get("type") == "tool_result" for b in content):
        return None
    return " ".join(b.get("text", "") for b in content if isinstance(b, dict) and b.get("type") == "text")


def wake_kind(txt):
    if "<task-notification>" in txt:
        return "waiter"
    if "cross-session-message" in txt or "<teammate-message" in txt:
        return "worker"
    if "[Subagent hand-back]" in txt or "<agent-message" in txt:
        return "subagent"
    if txt.startswith(("<local-command", "<bash-", "<command-name>")) or (txt.startswith("load ") and "continue" in txt):
        return "other"
    return "operator"


def block_texts(block):
    c = block.get("content")
    if isinstance(c, str):
        yield c
    elif isinstance(c, list):
        for x in c:
            if isinstance(x, dict) and isinstance(x.get("text"), str):
                yield x["text"]


def minutes(a, b):
    return [(b[k] - a[k]).total_seconds() / 60 for k in a if k in b and b[k] >= a[k]]


def median_or_none(values):
    if not values:
        return None
    v = round(statistics.median(values), 1)
    return int(v) if v == int(v) else v


def measure(file, expect):
    title, first, last = None, None, None
    ctx, arm, requests, waits, preps = {}, None, [], [], []
    order, index, next_mid = [], {}, None
    m = dict(waiter=0, worker=0, subagent=0, other=0, operator=0, operator_turns=0,
             judge_requests=0, judge_dispatches=0, hook_timeouts=0, milestones=0, go_owed=0, refused=0)
    kinds, seen, reads_output = collections.Counter(), set(), {}
    read_episodes, waiter_episodes, credited = set(), set(), set()
    ready, go, merged = {}, {}, {}
    episode = 0
    trigger = None

    def first_sight(kind, sources, line):
        keys = [(kind, s, line) for s in sources]
        if any(k in seen for k in keys):
            return False
        seen.update(keys)
        return True

    def scan(text, t, sources):
        if WAKE_LINE.search(text) or DUTY_GO_OWED.search(text):
            if all(s not in credited for s in sources):
                read_episodes.add(episode)
                credited.update(sources)
        for w in WAKE_LINE.finditer(text):
            if not first_sight("W", sources, w.group(1).strip()):
                continue
            kinds[w.group(2)] += 1
            pr = None
            if w.group(2) == "ready":
                pr = re.match(r"\s*(\d+)\b", w.group(3))
            elif w.group(2) == "worker-ready":
                pr = re.search(r"\bpr=(\d+)\b", w.group(3))
            if pr:
                ready.setdefault(int(pr.group(1)), t)
        for g in MERGED_LINE.finditer(text):
            for pr in re.findall(r"#(\d+)", g.group(1)):
                merged.setdefault(int(pr), t)
        for g in DUTY_GO_OWED.finditer(text):
            if first_sight("D", sources, g.group(1).strip()):
                m["go_owed"] += 1

    fh = open(file, errors="replace")
    for line in fh:
        try:
            d = json.loads(line)
        except ValueError:
            continue
        if not isinstance(d, dict):
            continue
        if d.get("type") == "custom-title":
            title = d.get("customTitle")
            continue
        if d.get("isSidechain") or not d.get("timestamp"):
            continue
        t = ts(d["timestamp"])
        first = t if first is None or t < first else first
        last = t if last is None or t > last else last
        msg = d.get("message") or {}
        if d.get("type") == "user":
            content = msg.get("content") or ""
            if isinstance(content, list):
                for b in content:
                    if isinstance(b, dict) and b.get("type") == "tool_result":
                        for x in block_texts(b):
                            m["hook_timeouts"] += 1 if HOOK_TIMEOUT.search(x) else 0
                            if reads_output.get(b.get("tool_use_id")):
                                scan(x, t, reads_output[b.get("tool_use_id")])
            txt = user_text(content)
            if txt is None:
                continue
            episode += 1
            trigger = wake_kind(txt)
            m[trigger] += 1
            if trigger == "waiter":
                waiter_episodes.add(episode)
                for ev in re.findall(r"<event>(.*?)</event>", txt, re.S):
                    scan(ev, t, (("event", episode),))
            if trigger == "worker":
                if "JUDGE-REQUEST" in txt:
                    m["judge_requests"] += 1
                    requests.append((t, len(order)))
                body = PEER_BODY.search(txt)
                body = body.group(1) if body else ""
                if MILESTONE.match(body):
                    m["milestones"] += 1
                if REFUSED.match(body):
                    m["refused"] += 1
                r = READY_MSG.match(body)
                if r:
                    ready.setdefault(int(r.group(1)), t)
                r = MERGED_MSG.match(body)
                if r:
                    merged.setdefault(int(r.group(1)), t)
        elif d.get("type") == "assistant":
            mid = msg.get("id") or d.get("uuid")
            u = msg.get("usage") or {}
            size = sum(u.get(k) or 0 for k in ("input_tokens", "cache_read_input_tokens", "cache_creation_input_tokens"))
            if mid not in ctx and trigger == "operator":
                m["operator_turns"] += 1
            if mid not in index:
                index[mid] = len(order)
                order.append(mid)
            ctx[mid] = max(ctx.get(mid, 0), size)
            for b in msg.get("content") or []:
                if not isinstance(b, dict) or b.get("type") != "tool_use":
                    continue
                inp = b.get("input") or {}
                reads_output[b.get("id")] = tuple(sorted(set(WAITER_OUTPUT.findall(json.dumps(inp))))) or None
                cmd = str(inp.get("command") or "")
                if b.get("name") == "Bash":
                    if arm is None and runs_script(cmd, "chief-wait.sh"):
                        arm = mid
                    if runs_script(cmd, "chief.sh", "next"):
                        next_mid = mid
                    g = GO_SH.search(cmd) if runs_script(cmd, "go.sh") else None
                    if g:
                        go.setdefault(int(g.group(1)), t)
                if b.get("name") == "SendMessage":
                    g = GO_MSG.match(str(inp.get("message") or ""))
                    if g:
                        go.setdefault(int(g.group(1)), t)
                if b.get("name") in ("Agent", "Task") and inp.get("subagent_type") in ("judge", "judge-ro"):
                    m["judge_dispatches"] += 1
                    if requests:
                        asked, calls_then = requests.pop(0)
                        waits.append((t - asked).total_seconds() / 60)
                        preps.append(index[mid] - calls_then)
    fh.close()
    if first is None or title is None or (expect is not None and title != expect):
        return None
    m["title"] = title
    m["hours"] = round((last - first).total_seconds() / 3600, 3)
    m["started_at"] = iso(first)
    m["ended_at"] = iso(last)
    m["ctx_start"] = ctx[arm] if arm is not None else None
    m["ctx_end"] = max(ctx.values()) if ctx else None
    m["judge_wait_min"] = median_or_none(waits)
    m["wakes_read"] = len(read_episodes & waiter_episodes)
    unread = m["waiter"] > 0 and m["wakes_read"] == 0
    m["wakes_by_kind"] = None if unread else dict(kinds)
    m["go_owed"] = None if unread else m["go_owed"]
    m["boot_calls"] = index[arm] + 1 if arm is not None else None
    m["tail_calls"] = len(order) - 1 - index[next_mid] if next_mid is not None else None
    m["ready_to_go_min"] = median_or_none(minutes(ready, go))
    m["go_to_merge_min"] = median_or_none(minutes(go, merged))
    m["judge_prep_calls"] = median_or_none(preps)
    return m


def predecessor_tail_calls(prev_shift, own):
    files = []
    for f in glob.glob(os.path.join(config_dir, "projects", "*", "*.jsonl")):
        try:
            st = os.stat(f)
        except OSError:
            continue
        if stat.S_ISREG(st.st_mode):
            files.append((st.st_mtime, f))
    needle = ('"customTitle":"%s"' % prev_shift).encode()
    for _, f in sorted(files, reverse=True)[:400]:
        if own and os.path.abspath(f) == os.path.abspath(own):
            continue
        try:
            with open(f, "rb") as fh:
                head = fh.read(65536)
        except OSError:
            continue
        if needle not in head:
            continue
        try:
            pm = measure(f, prev_shift)
        except Exception:
            pm = None
        if pm is not None and pm["tail_calls"] is not None:
            return pm["tail_calls"]
    return None


def refuse(rec_path):
    print("chief-load-row: refusing %s, it is not a regular file" % rec_path, file=sys.stderr)
    return 3


def record_rows(content):
    for line in content.decode("utf-8", "replace").splitlines():
        try:
            r = json.loads(line)
        except ValueError:
            continue
        if isinstance(r, dict):
            yield r


def append_row(rec_path, row_shift, build):
    try:
        fd = os.open(rec_path, os.O_RDWR | os.O_APPEND | os.O_CREAT | os.O_NOFOLLOW | os.O_NONBLOCK, 0o600)
    except OSError as e:
        if e.errno in (errno.ELOOP, errno.ENXIO, errno.EISDIR):
            return refuse(rec_path)
        raise
    try:
        if not stat.S_ISREG(os.fstat(fd).st_mode):
            return refuse(rec_path)
        fcntl.flock(fd, fcntl.LOCK_EX)
        with os.fdopen(os.dup(fd), "rb") as reader:
            content = reader.read()
        previous = list(record_rows(content))
        if any(r.get("shift") == row_shift for r in previous):
            print("chief-load-row: %s already has its row in %s, nothing appended" % (row_shift, rec_path), file=sys.stderr)
            return 0
        data = (json.dumps(build(previous), separators=(",", ":")) + "\n").encode()
        if content and not content.endswith(b"\n"):
            data = b"\n" + data
        written = os.write(fd, data)
    finally:
        os.close(fd)
    if written != len(data):
        print("chief-load-row: wrote %d of %d bytes of the row to %s" % (written, len(data), rec_path), file=sys.stderr)
        return 1
    print("chief-load: %s" % rec_path)
    return 0


def build_row(previous, row_shift, mm, partial, transcript_state, backfill_tag=False):
    workers_start = None
    prev_tail_calls = None
    if not partial:
        prev_shift = None
        for r in previous:
            if r.get("next_shift") == row_shift:
                prev_shift = r.get("shift")
                if isinstance(r.get("workers_end"), int):
                    workers_start = r["workers_end"]
        if prev_shift:
            try:
                prev_tail_calls = predecessor_tail_calls(prev_shift, transcript)
            except Exception:
                prev_tail_calls = None
    ends = [x for x in (workers_start, workers_end) if x is not None]
    ctx_end = mm.get("ctx_end")
    row_reason = reason
    if not row_reason:
        row_reason = "fill" if ctx_end is not None and ctx_end * 100 >= fill_percent * window else "unstated"
    try:
        load = round(os.getloadavg()[0], 2)
    except OSError:
        load = None
    row = {
        "schema": 2,
        "shift": row_shift,
        "next_shift": None if partial else next_shift,
        "started_at": mm.get("started_at"),
        "ended_at": mm.get("ended_at") if partial else datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "hours": mm.get("hours"),
        "workers_start": workers_start,
        "workers_end": None if partial else workers_end,
        "workers_mean": None if partial else sum(ends) / len(ends),
        "workers_peak": None if partial else max(ends),
        "ctx_window": None if partial else window,
        "ctx_start": mm.get("ctx_start"),
        "ctx_end": ctx_end,
        "wakes_waiter": mm.get("waiter"),
        "wakes_worker": mm.get("worker"),
        "wakes_subagent": mm.get("subagent"),
        "wakes_other": mm.get("other"),
        "operator_lines": mm.get("operator"),
        "operator_turns": mm.get("operator_turns"),
        "judge_requests": mm.get("judge_requests"),
        "judge_dispatches": mm.get("judge_dispatches"),
        "judge_wait_min": mm.get("judge_wait_min"),
        "rulings": None if partial else rulings,
        "spans_unknown": None if partial else spans_unknown,
        "hook_timeouts": mm.get("hook_timeouts"),
        "host_load": None if partial else load,
        "reason": None if partial else row_reason,
        "transcript": transcript_state,
        "wakes_by_kind": mm.get("wakes_by_kind"),
        "wakes_read": mm.get("wakes_read"),
        "boot_calls": mm.get("boot_calls"),
        "prev_tail_calls": prev_tail_calls,
        "ready_to_go_min": mm.get("ready_to_go_min"),
        "go_to_merge_min": mm.get("go_to_merge_min"),
        "go_owed_lines": mm.get("go_owed"),
        "milestone_msgs": mm.get("milestones"),
        "judge_prep_calls": mm.get("judge_prep_calls"),
        "refused_milestone_msgs": mm.get("refused"),
    }
    if backfill_tag:
        row["backfill"] = True
    return row


def write_atomic(dest, obj):
    tmp = "%s.tmp.%d" % (dest, os.getpid())
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
    try:
        with os.fdopen(fd, "w") as fh:
            json.dump(obj, fh, separators=(",", ":"))
            fh.write("\n")
        os.replace(tmp, dest)
    except BaseException:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise


def claude_sessions(cutoff):
    found = []
    for f in glob.glob(os.path.join(config_dir, "projects", "*", "*.jsonl")):
        try:
            st = os.lstat(f)
        except OSError:
            continue
        if stat.S_ISREG(st.st_mode) and st.st_mtime >= cutoff:
            found.append((st.st_mtime, f))
    out = []
    for mtime, f in sorted(found, reverse=True)[:400]:
        try:
            with open(f, "rb") as fh:
                head = fh.read(65536)
                fh.seek(0, os.SEEK_END)
                size = fh.tell()
                fh.seek(max(0, size - 65536))
                tail = fh.read()
        except OSError:
            continue
        if not CHIEF_TITLE_BYTES.search(head) and not CHIEF_TITLE_BYTES.search(tail):
            continue
        try:
            mm = measure(f, None)
        except Exception:
            mm = None
        if not mm or not CHIEF_TITLE.search(str(mm["title"])):
            continue
        out.append({
            "source": "claude", "id": os.path.basename(f)[:-6], "title": mm["title"],
            "started_at": mm["started_at"], "last_active_at": iso(datetime.datetime.fromtimestamp(mtime, datetime.timezone.utc)),
            "ctx_end": mm["ctx_end"], "hours": mm["hours"], "wakes_worker": mm["worker"],
            "milestone_msgs": mm["milestones"], "refused_milestone_msgs": mm["refused"], "transcript": f,
        })
    return out


def registered_chiefs():
    root = os.environ.get("CP_STATE_DIR") or os.path.join(os.path.expanduser("~"), ".himmel", "state", "cp")
    try:
        with open(os.path.join(root, "chief-target.json"), errors="replace") as fh:
            entries = json.load(fh)["chiefs"].values()
        return {e["threadId"] for e in entries
                if isinstance(e, dict) and e.get("state") == "active" and isinstance(e.get("threadId"), str)}
    except (OSError, ValueError, KeyError, TypeError, AttributeError):
        return set()


def t3_sessions(cutoff):
    if not os.path.isfile(t3_db):
        raise OSError("no database")
    con = sqlite3.connect("file:%s?mode=ro" % urllib.parse.quote(os.path.abspath(t3_db)), uri=True, timeout=5)
    try:
        con.execute("PRAGMA query_only=ON")
        stems = [os.path.basename(f)[:-3] for f in glob.glob(os.path.join(bucket, "chief-*.md"))]
        columns = {c[1] for c in con.execute("PRAGMA table_info(orchestration_v2_projection_threads)")}
        payload = "CASE WHEN json_valid(payload_json) THEN payload_json END" if "payload_json" in columns else "NULL"
        rows = con.execute(
            "SELECT thread_id, title, created_at, updated_at, archived_at, "
            "json_extract({0}, '$.lineage.parentThreadId'), json_extract({0}, '$.lineage.relationshipToParent'), "
            "coalesce(json_extract({0}, '$.providerInstanceId'), json_extract({0}, '$.modelSelection.instanceId')) "
            "FROM orchestration_v2_projection_threads WHERE deleted_at IS NULL".format(payload)).fetchall()
        delegators = {r[5] for r in rows if r[5] and r[6] == "subagent"}
        registered = registered_chiefs()
        out = []
        for tid, title, created, updated, archived, parent, _, instance in rows:
            if archived is not None:
                continue
            if not (tid in registered
                    or str(instance or "").endswith("_chief")
                    or (tid in delegators and T3_CHIEF_WORD.search(title))
                    or (not parent and (T3_DOC_TITLE.search(title) or any(st in title for st in stems)))):
                continue
            try:
                if ts(updated).timestamp() < cutoff:
                    continue
            except ValueError:
                continue
            runs = con.execute("SELECT count(*) FROM orchestration_v2_projection_runs WHERE thread_id=?", (tid,)).fetchone()[0]
            msgs = con.execute("SELECT count(*) FROM orchestration_v2_projection_messages WHERE thread_id=?", (tid,)).fetchone()[0]
            out.append({"source": "t3", "id": tid, "title": title, "started_at": created, "last_active_at": updated,
                        "runs": runs, "messages": msgs})
        return out
    finally:
        con.close()


def is_num(v):
    return isinstance(v, (int, float)) and not isinstance(v, bool)


def read_context(tid):
    try:
        done = subprocess.run(["env", "T3_CTX_DB=" + t3_db, "bash", context_reader, "--thread", tid, "--json",
                               "--gen-start", str(gen_start)],
                              capture_output=True, text=True, timeout=5)
    except (OSError, subprocess.TimeoutExpired) as e:
        return None, type(e).__name__
    if done.returncode != 0:
        return None, "exit %d" % done.returncode
    try:
        row = json.loads(done.stdout)
    except ValueError:
        return None, "unreadable output"
    return (row, "") if isinstance(row, dict) else (None, "unreadable output")


@contextmanager
def generation_lock():
    fd = os.open(bucket, os.O_RDONLY | os.O_DIRECTORY)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX)
        yield
    finally:
        os.close(fd)


def resume_pulse(state):
    key = state["key"]
    try:
        if not stat.S_ISREG(os.lstat(path).st_mode):
            return
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    except FileNotFoundError:
        return
    with os.fdopen(fd, "rb") as fh:
        if not stat.S_ISREG(os.fstat(fd).st_mode):
            return
        latest = None
        for row in record_rows(fh.read()):
            shift = row.get("shift")
            if shift == key or (isinstance(shift, str) and shift.startswith(key + "#resume")):
                latest = row
    if not latest or latest.get("closed_by") != "pulse":
        return
    last = int(ts(latest["ended_at"]).timestamp())
    start = int(ts(latest["started_at"]).timestamp())
    for field in ("workers_start", "workers_peak", "workers_end", "ctx_start", "ctx_peak", "ctx_end",
                  "context_known", "provider"):
        state[field] = latest[field]
    if "turn_base" in latest:
        state["turn_base"] = latest["turn_base"]
    state.update(gen_start=start, last_call=last, turns=latest["runs"], supersedes=latest["shift"],
                 resume_key="%s#resume%d" % (key, last),
                 worker_seconds=latest.get("worker_seconds", latest["workers_mean"] * (last - start)))


def close_generation(state, closed_by):
    key = state.get("resume_key", state["key"])
    span = max(0, state["last_call"] - state["gen_start"])
    mean = state["worker_seconds"] / span if span > 0 else state["workers_end"]
    at = lambda t: iso(datetime.datetime.fromtimestamp(t, datetime.timezone.utc))
    mm = dict(started_at=at(state["gen_start"]), ended_at=at(state["last_call"]), hours=round(span / 3600, 3),
              ctx_start=state["ctx_start"], ctx_end=state["ctx_end"])

    def build(previous):
        row = build_row(previous, key, mm, True, "unavailable")
        row.update(schema=3, workers_start=state["workers_start"], workers_end=state["workers_end"],
                   workers_mean=round(mean, 3), workers_peak=state["workers_peak"])
        row.update(role=state["role"], slots=state["slots"], gen=state["gen"], runs=state["turns"],
                   ctx_peak=state["ctx_peak"], context_known=state["context_known"], provider=state["provider"],
                   closed_by=closed_by)
        if closed_by == "pulse":
            row["worker_seconds"] = state["worker_seconds"]
            if "turn_base" in state:
                row["turn_base"] = state["turn_base"]
        if "supersedes" in state:
            row["supersedes"] = state["supersedes"]
        return row
    return append_row(os.path.join(bucket, "chief-load.jsonl"), key, build)


def thread_turn():
    now = int(time.time())
    if gen_start > now:
        print("chief-load-row: --gen-start is in the future", file=sys.stderr)
        return 2
    row, why = read_context(thread)
    with generation_lock():
        return checkpoint_turn(now, row, why)


def checkpoint_turn(now, row, why):
    live_path = os.path.join(bucket, "chief-load-live.%s.json" % thread)
    key = "t3:%s#gen%d" % (thread, gen)
    try:
        with open(live_path, errors="replace") as fh:
            state = json.load(fh)
    except (OSError, ValueError):
        state = None
    if isinstance(state, dict) and state.get("key") != key and close_generation(state, "superseded") != 0:
        return 1
    if not isinstance(state, dict) or state.get("key") != key:
        state = dict(key=key, thread=thread, gen=gen, gen_start=gen_start, role=role, slots=slots, provider=None,
                     ctx_start=None, ctx_peak=None, ctx_end=None, turns=None, context_known=0,
                     workers_start=workers, workers_peak=workers, workers_end=workers, worker_seconds=0,
                     last_call=gen_start)
        resume_pulse(state)
    state["worker_seconds"] += state["workers_end"] * max(0, now - state["last_call"])
    state.update(role=role, slots=slots, workers_end=workers, workers_peak=max(state["workers_peak"], workers),
                 last_call=max(now, state["last_call"]))
    known, used = 0, None
    if row is None:
        print("chief-load-row: no context read for %s (%s)" % (thread, why), file=sys.stderr)
    else:
        known, used = (1 if row.get("context_known") else 0), row.get("used_tokens")
        turns = row.get("turns")
        if "provider_turns" in row:
            total = row["provider_turns"]
            base = total - turns
            state["turn_base"] = min(base, state.get("turn_base", base))
            turns = total - state["turn_base"]
        state.update(provider=row.get("driver"), turns=turns, context_known=known)
        if known and is_num(used):
            first = row.get("first_used_tokens")
            if state["ctx_start"] is None:
                state["ctx_start"] = first if is_num(first) else used
            state["ctx_end"] = used
            state["ctx_peak"] = max(used, state["ctx_peak"] or 0)
    write_atomic(live_path, state)
    print("ctx=%s known=%d turns=%d" % (used if known and is_num(used) else "-", known,
                                        state["turns"] if is_num(state["turns"]) else 0))
    if not close:
        return 0
    rc = close_generation(state, "close")
    if rc == 0:
        os.unlink(live_path)
    return rc


def close_stale_generations(now):
    failed = 0
    for f in sorted(glob.glob(os.path.join(bucket, "chief-load-live.*.json"))):
        try:
            with open(f, errors="replace") as fh:
                state = json.load(fh)
            if not is_num(state["last_call"]) or now - state["last_call"] < STALE_LIVE_SECONDS:
                continue
            rc = close_generation(state, "pulse")
        except (OSError, ValueError, KeyError, TypeError) as e:
            print("chief-load-row: closing %s failed: %s" % (f, type(e).__name__), file=sys.stderr)
            rc = 1
        if rc == 0:
            try:
                os.unlink(f)
            except FileNotFoundError:
                pass
        else:
            failed += 1
    return failed


def live_checkpoint():
    now = datetime.datetime.now(datetime.timezone.utc)
    cutoff = now.timestamp() - active_minutes * 60
    live_path = os.path.join(bucket, "chief-load-live.json")
    record_path = os.path.join(bucket, "chief-load.jsonl")
    try:
        with open(live_path, errors="replace") as fh:
            before = json.load(fh)
        before = [s for s in before.get("sessions", []) if isinstance(s, dict)]
    except (OSError, ValueError, AttributeError):
        before = []
    sessions = claude_sessions(cutoff)
    sources = {"claude": {"available": True}}
    try:
        sessions += t3_sessions(cutoff)
        sources["t3"] = {"available": True}
    except Exception as e:
        sources["t3"] = {"available": False, "error": type(e).__name__}
        sessions += [s for s in before if s.get("source") == "t3"]
    now_keys = {(s["source"], s["id"]) for s in sessions}
    with generation_lock():
        failed = close_stale_generations(now.timestamp())
    for s in before:
        if s.get("source") != "t3" or (s["source"], s.get("id")) in now_keys or not sources["t3"]["available"]:
            continue
        row_m = dict(started_at=s.get("started_at"), ended_at=s.get("last_active_at"))
        row_shift = "t3:%s@%s" % (s.get("id"), s.get("last_active_at"))
        try:
            rc = append_row(record_path, row_shift, lambda previous: build_row(previous, row_shift, row_m, True, "unavailable"))
        except Exception as e:
            print("chief-load-row: closing %s failed: %s" % (row_shift, type(e).__name__), file=sys.stderr)
            rc = 1
        if rc != 0:
            failed += 1
            sessions.append(s)
    write_atomic(live_path, {"schema": 1, "generated_at": iso(now), "active_minutes": active_minutes,
                             "claude": sources["claude"], "t3": sources["t3"], "sessions": sessions})
    print("chief-load-live: %s" % live_path)
    print("chief-load-live: a listed T3 session gets its record row once it leaves the active list, "
          "because the record holds one row per shift")
    return 1 if failed else 0


if live and thread:
    sys.exit(thread_turn())
if live:
    sys.exit(live_checkpoint())

m = None
if transcript:
    try:
        m = measure(transcript, None if backfill else shift)
    except Exception:
        m = None
m = m or {}
if backfill:
    if not m:
        print("chief-load-row: %s has no custom title or no timestamped turn, nothing appended" % transcript, file=sys.stderr)
        sys.exit(1)
    shift = m["title"]

sys.exit(append_row(path, shift, lambda previous: build_row(previous, shift, m, backfill, "read" if m else "unavailable", backfill)))
PY
