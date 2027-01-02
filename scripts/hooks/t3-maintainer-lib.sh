#!/usr/bin/env bash
# t3-maintainer-lib.sh: sourced by guard-t3-thread-tools.sh; judges maintainer threads, schedules, sessions and the chief allow.
# Verdicts are tri-state: 0 maintainer or set, 1 not, 2 unknown. Lookups read T3 state read-only through python3 and jq from fixed dirs, never PATH. t3m_ask_linked has a linked computer run this file over SSH.

_t3m_bin() {
    local d
    for d in /usr/bin /bin /usr/local/bin; do
        if [ -x "$d/$1" ] && [ ! -d "$d/$1" ]; then printf '%s' "$d/$1"; return 0; fi
    done
    return 1
}

_t3m_settings() { printf '%s' "${T3CODE_HOME:-${HOME:-/nonexistent}/.t3}/userdata/settings.json"; }
_t3m_db() { printf '%s' "${T3M_DB:-${T3CODE_HOME:-${HOME:-/nonexistent}/.t3}/userdata/statev2.sqlite}"; }

t3m_is_maintainer_id() {
    [[ "$1" =~ ^claudeAgent_maintainer-(hooks|billed)(_relay)?$ ]]
}

t3m_id_wellformed() {
    [[ "$1" =~ ^[A-Za-z0-9:%-]+$ ]] && [ "${#1}" -le 512 ]
}

_t3m_py_src='
import json, os, re, sqlite3, sys
from datetime import datetime, timezone
from urllib.parse import quote
mode, db, key = sys.argv[1], sys.argv[2], sys.argv[3]
extra = sys.argv[4] if len(sys.argv) > 4 else ""
MAINT = re.compile(r"^claudeAgent_maintainer-(hooks|billed)(_relay)?$")
def emit(v):
    if v is None or str(v) == "":
        sys.exit(4)
    sys.stdout.write(str(v))
    sys.exit(0)
THREADS = "orchestration_v2_projection_threads"
RUNS = "orchestration_v2_projection_runs"
NO_ROLE = {"lead", "builder", "the", "for", "of", "and"}
def role_words(title):
    head = re.sub(r"[^\w\s]", "", title.split(":")[0].lower())
    return frozenset(w for w in head.split() if w not in NO_ROLE and not re.fullmatch(r"e[0-9]+", w))
def title_epoch(title):
    m = re.match(r"E([0-9]{1,3})[ :]", title)
    return int(m.group(1)) if m else None
def send_rule(con, key):
    call = json.load(sys.stdin)
    args = call["tool_input"]
    if args.get("threadId") != key:
        return None
    def thread(tid):
        row = con.execute(
            "SELECT thread_id, project_id, title, created_at, archived_at, deleted_at, json_extract(payload_json, ?), json_extract(payload_json, ?) FROM " + THREADS + " WHERE thread_id = ?",
            ("$.lineage.parentThreadId", "$.lineage.rootThreadId", tid)).fetchone()
        return row and dict(zip(("id", "project", "title", "created", "archived", "deleted", "parent", "root"), row))
    def above(tid):
        out = []
        while tid and tid not in out and len(out) < 21:
            out.append(tid)
            tid = (thread(tid) or {}).get("parent")
        return out[1:]
    me = thread(key)
    def count(*states):
        marks = ", ".join("?" * len(states))
        return con.execute("SELECT count(*) FROM " + RUNS + " WHERE thread_id = ? AND status IN (" + marks + ")", (key, *states)).fetchone()[0]
    waiting = count("queued")
    working = count("preparing", "starting", "running", "waiting")
    last = con.execute(
        "SELECT coalesce(completed_at, requested_at) FROM " + RUNS + " WHERE thread_id = ? AND status <> ? AND NOT (status = ? AND json_extract(payload_json, ?) IS NULL) ORDER BY ordinal DESC LIMIT 1",
        (key, "queued", "cancelled", "$.startedAt")).fetchone()
    then = datetime.fromisoformat((last[0] if last else me["created"]).replace("Z", "+00:00"))
    silent = int((datetime.now(timezone.utc) - then).total_seconds() // 60)
    now, chief = None, None
    try:
        with open(os.environ["HOME"] + "/.himmel/state/cp/chief-target.json") as fh:
            entries = json.load(fh)["chiefs"]
        for name, e in entries.items():
            m = re.fullmatch(r"chief-epoch([0-9]+)", name)
            if m and e.get("state") == "active" and e.get("mode") == "t3" and (now is None or int(m.group(1)) > now):
                held = thread(e.get("threadId"))
                if held and held["project"] == me["project"]:
                    now, chief = int(m.group(1)), held
    except Exception:
        now, chief = None, None
    root = thread(me["root"]) or me
    epoch = title_epoch(root["title"])
    leads = {}
    def read_leads():
        rows = con.execute(
            "SELECT thread_id, title, created_at FROM " + THREADS + " WHERE project_id = ? AND archived_at IS NULL AND deleted_at IS NULL AND json_extract(payload_json, ?) IS NULL ORDER BY created_at",
            (me["project"], "$.lineage.parentThreadId"))
        for tid, title, created in rows:
            if title_epoch(title) == now and role_words(title):
                leads[role_words(title)] = {"id": tid, "title": title}
    rule = None
    if me["archived"] or me["deleted"]:
        rule = "archived"
    elif waiting > 20 and args.get("mode") != "steer":
        rule = "queue-full"
    elif working or now is None or key == chief["id"]:
        return None
    found = con.execute(
        "SELECT t.thread_id FROM orchestration_v2_projection_provider_threads p JOIN " + THREADS + " t ON t.active_provider_thread_id = p.provider_thread_id WHERE json_extract(p.payload_json, ?) = ?",
        ("$.nativeThreadRef.nativeId", call.get("session_id"))).fetchone()
    sender = found and found[0]
    if rule is None and (not sender or key == sender or sender in above(key) or key in above(sender)):
        return None
    if rule is None and epoch is not None and epoch < now:
        rule = "epoch"
    elif rule is None:
        read_leads()
        dormant = silent > 60
        if not dormant or key in [h["id"] for h in leads.values()]:
            return None
        rule = "dormant"
    to = None
    if now is not None:
        if not leads:
            read_leads()
        own = role_words(root["title"])
        holders = {h["id"]: h for h in leads.values()}
        holders[chief["id"]] = {"id": chief["id"], "title": chief["title"]}
        fits = sorted((-len(own & words), len(words), h["id"]) for words, h in leads.items() if own & words)
        to = holders[chief["id"]]
        if fits and (len(fits) == 1 or fits[0][:2] != fits[1][:2]):
            to = holders[fits[0][2]]
        to = next((holders[tid] for tid in above(key) if tid in holders), to)
        if to["id"] == sender:
            to = None
    reason = None
    for line in (args.get("message") or "").split("\n"):
        if re.match(r"[\s*+\-0-9.)]*(?:```|~~~)", line):
            break
        if line.startswith("REASON:") and len(line[7:].strip()) >= 10:
            reason = line[7:].strip()
            break
    return {"rule": rule, "title": me["title"], "epoch": epoch, "now": now, "silent_minutes": silent, "waiting": waiting, "to": to, "reason": reason}
try:
    con = sqlite3.connect("file:" + quote(db) + "?mode=ro", uri=True, timeout=2.0)
    try:
        if mode == "thread":
            row = con.execute("SELECT provider_instance_id FROM orchestration_v2_projection_threads WHERE thread_id = ?", (key,)).fetchone()
            if row is None:
                sys.exit(3)
            emit(row[0])
        elif mode == "send":
            row = con.execute("SELECT provider_instance_id FROM orchestration_v2_projection_threads WHERE thread_id = ?", (key,)).fetchone()
            if row is None:
                sys.exit(3)
            if row[0] is None or str(row[0]) == "":
                sys.exit(4)
            sys.stdout.write(str(row[0]))
            sys.stdout.flush()
            try:
                found = None if "\n" in str(row[0]) else send_rule(con, key)
            except Exception:
                found = None
            if found:
                sys.stdout.write("\n" + json.dumps(found))
            sys.exit(0)
        elif mode == "field":
            row = con.execute("SELECT json_extract(payload_json, ?) FROM orchestration_v2_projection_threads WHERE thread_id = ?", (extra, key)).fetchone()
            if row is None:
                sys.exit(3)
            emit(row[0])
        elif mode == "schedule":
            row = con.execute("SELECT thread_id, model_selection_json FROM scheduled_tasks WHERE task_id = ?", (key,)).fetchone()
            if row is None:
                sys.exit(3)
            try:
                sel = json.loads(row[1]) if row[1] else {}
            except ValueError:
                sys.exit(4)
            if not isinstance(sel, dict):
                sys.exit(4)
            named = sel.get("instanceId") or sel.get("providerInstanceId")
            if row[0]:
                bound = con.execute("SELECT provider_instance_id FROM orchestration_v2_projection_threads WHERE thread_id = ?", (row[0],)).fetchone()
                if bound is None or bound[0] is None or str(bound[0]) == "":
                    if isinstance(named, str) and named:
                        sys.stdout.write(named)
                    sys.exit(3 if bound is None else 4)
                if isinstance(named, str) and named and named != bound[0]:
                    sys.stdout.write(str(bound[0]) + "\n" + named)
                    sys.exit(0)
                emit(bound[0])
            emit(named)
        elif mode == "session":
            rows = con.execute(
                "SELECT t.provider_instance_id FROM orchestration_v2_projection_provider_threads pth "
                "JOIN orchestration_v2_projection_threads t ON t.active_provider_thread_id = pth.provider_thread_id "
                "WHERE json_extract(pth.payload_json, ?) = ?", ("$.nativeThreadRef.nativeId", key)).fetchall()
            if not rows:
                sys.exit(3)
            ids = [r[0] for r in rows]
            if any(i is None or i == "" for i in ids):
                sys.exit(4)
            emit(next((i for i in ids if MAINT.match(i)), ids[0]))
        elif mode == "anymaint":
            rows = con.execute("SELECT DISTINCT provider_instance_id FROM orchestration_v2_projection_threads WHERE provider_instance_id LIKE ?", ("claudeAgent_maintainer-%",)).fetchall()
            sys.exit(0 if any(r[0] and MAINT.match(r[0]) for r in rows) else 3)
        else:
            sys.exit(1)
    finally:
        con.close()
except SystemExit:
    raise
except Exception:
    sys.exit(1)
'

_t3m_query() {
    local py rc
    py=$(_t3m_bin python3) || return 1
    "$py" -I -c "$_t3m_py_src" "$1" "$(_t3m_db)" "$2" "${3:-}"
    rc=$?
    case "$rc" in 0 | 3 | 4) return "$rc" ;; *) return 1 ;; esac
}

t3m_thread_instance() { t3m_id_wellformed "$1" || return 1; _t3m_query thread "$1"; }
t3m_send_lookup() { t3m_id_wellformed "$1" || return 1; _t3m_query send "$1"; }
t3m_schedule_instance() {
    local out rc id first="" vr
    t3m_id_wellformed "$1" || return 1
    out=$(_t3m_query schedule "$1"); rc=$?
    if [ "$rc" != 0 ]; then
        [ -n "$out" ] && t3m_instance_is_maintainer "$out" && { printf '%s' "$out"; return 0; }
        return "$rc"
    fi
    while IFS= read -r id; do
        [ -n "$id" ] || continue
        [ -n "$first" ] || first="$id"
        t3m_instance_is_maintainer "$id"; vr=$?
        if [ "$vr" != 1 ]; then printf '%s' "$id"; return 0; fi
    done <<<"$out"
    printf '%s' "$first"
}
t3m_session_instance() { t3m_id_wellformed "$1" || return 1; _t3m_query session "$1"; }

t3m_child_parent() {
    local safe='^[A-Za-z0-9:%._~-]+$' out jq
    { [[ "$1" =~ $safe ]] && [ "${#1}" -le 512 ]; } || return 2
    out=$(_t3m_query field "$1" '$.lineage') || return 2
    jq=$(_t3m_bin jq) || return 2
    # shellcheck disable=SC2016 # a jq program, not shell
    out=$(HOME=/dev/null "$jq" -r 'if type != "object" or (has("relationshipToParent") | not) then error("lineage")
        elif .relationshipToParent == "subagent" and (.parentThreadId | type) == "string" then .parentThreadId
        else "" end' <<<"$out" 2>/dev/null) || return 2
    [ -n "$out" ] || return 1
    [[ "$out" =~ $safe ]] || return 2
    printf '%s' "$out"
}

t3m_log_unknown() {
    (
        umask 077
        f="${HIMMEL_GUARD_REFUSALS_LOG:-${HOME:-/nonexistent}/.himmel/state/guard-refusals.jsonl}"
        mkdir -p "$(dirname "$f")" || exit 0
        [ ! -e "$f" ] || [ -f "$f" ] || exit 0
        printf '{"v":1,"ts":"%s","source":"%s","kind":"lookup-unknown","guard":"%s","rule":"thread-parent-lookup"}\n' \
            "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$1" "$1" >>"$f"
    ) >/dev/null 2>&1 || true
}

t3m_thread_field() {
    t3m_id_wellformed "$1" || return 1
    [[ "$2" =~ ^\$(\.[A-Za-z][A-Za-z0-9_]*){1,4}$ ]] || return 2
    _t3m_query field "$1" "$2"
}

_t3m_instances() {
    local jq f
    jq=$(_t3m_bin jq) || return 1
    f="${1:-$(_t3m_settings)}"
    { [ -f "$f" ] && [ ! -L "$f" ] && [ -r "$f" ]; } || return 1
    # shellcheck disable=SC2016 # a jq program, not shell
    HOME=/dev/null "$jq" -rs '
        def maint: split(" ") as $t
            | any(range(0; $t | length);
                (if $t[.] == "--settings" then ($t[. + 1] // "")
                 elif ($t[.] | startswith("--settings=")) then $t[.][11:] else "" end)
                | (split("/")[-1] // "") | rtrimstr(".json") | ascii_downcase | IN("maintainer-hooks", "maintainer-billed"));
        if length != 1 then error("not one JSON document") else .[0] end
        | if (.providerInstances | type) != "object" then error("providerInstances")
        else .providerInstances | to_entries[]
        | .key as $k | .value as $v
        | if ($v | type) != "object" then [$k, "bad", "-", ""]
          else ([$v.launchArgs, ($v.config | objects | .launchArgs)] | map(strings) | join(" ")) as $a
               | [$k, (if $v.enabled == null then "true" else ($v.enabled | tostring) end), (if ($a | maint) then "m" else "-" end), $a] end
        | join("\t") end' "$f" 2>/dev/null
}

t3m_instance_is_maintainer() {
    local id="$1" rows k en m args found=1
    if t3m_is_maintainer_id "$id"; then return 0; fi
    rows=$(_t3m_instances "${2:-}") || return 2
    while IFS=$'\t' read -r k en m args; do
        [ "$k" = "$id" ] || continue
        [ "$en" != bad ] || return 2
        [ "$m" != m ] || return 0
        found=0
    done <<<"$rows"
    [ "$found" = 0 ] && return 1
    return 2
}

t3m_any_maintainer() {
    local rows k en m args rc=1 db_rc
    if rows=$(_t3m_instances "${1:-}"); then
        while IFS=$'\t' read -r k en m args; do
            [ -n "$k" ] || continue
            if t3m_is_maintainer_id "$k" || [ "$m" = m ]; then return 0; fi
        done <<<"$rows"
    else
        rc=2
    fi
    _t3m_query anymaint x >/dev/null 2>&1; db_rc=$?
    [ "$db_rc" = 0 ] && return 0
    return "$rc"
}

_t3m_sha12() {
    if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" 2>/dev/null | cut -c1-12
    elif command -v shasum >/dev/null 2>&1; then shasum -a 256 "$1" 2>/dev/null | cut -c1-12
    else return 1; fi
}

t3m_instance_ok() {
    local id="$1" rows k en m args dir line="" n=0 st mc h f
    t3m_is_maintainer_id "$id" || return 1
    rows=$(_t3m_instances) || return 1
    while IFS=$'\t' read -r k en m args; do
        [ "$k" = "$id" ] || continue
        [ "$en" = true ] || return 1
        line="$args"
    done <<<"$rows"
    [ -n "$line" ] || return 1
    if [ -n "${HIMMEL_PROFILE_SETTINGS_DIR:-}" ]; then dir="$HIMMEL_PROFILE_SETTINGS_DIR"
    elif [ -n "${HOME:-}" ]; then dir="$HOME/.himmel/launch-profiles"
    else return 1; fi
    [[ "$dir" =~ ^/[A-Za-z0-9._/-]*$ ]] || return 1
    case "$dir" in *//* | */ | */./* | */../* | */. | */..) return 1 ;; esac
    set -f
    # shellcheck disable=SC2086 # split on spaces by design; globbing is off
    set -- $line
    set +f
    n=$#
    { [ "$n" = 2 ] || [ "$n" = 5 ]; } || return 1
    [ "$1" = --settings ] || return 1
    st="$2"
    if [ "$n" = 5 ]; then
        { [ "$3" = --mcp-config ] && [ "$5" = --strict-mcp-config ]; } || return 1
        mc="$4"
    fi
    [[ "${st#"$dir"/}" =~ ^[0-9a-f]{12}/[A-Za-z0-9._-]+\.json$ ]] && [ "${st#"$dir"/}" != "$st" ] || return 1
    [ "${st##*/}" = maintainer-hooks.json ] || return 1
    h="${st#"$dir"/}"; h="${h%%/*}"
    { [ -f "$st" ] && [ -r "$st" ] && f=$(_t3m_sha12 "$st") && [ "$f" = "$h" ]; } || return 1
    if [ -n "${mc:-}" ]; then
        [[ "${mc#"$dir"/}" =~ ^mcp-[0-9a-f]{12}/[A-Za-z0-9._-]+\.mcp\.json$ ]] && [ "${mc#"$dir"/}" != "$mc" ] || return 1
        h="${mc#"$dir"/mcp-}"; h="${h%%/*}"
        { [ -f "$mc" ] && [ -r "$mc" ] && f=$(_t3m_sha12 "$mc") && [ "$f" = "$h" ]; } || return 1
    fi
    return 0
}

t3m_require_telegram() {
    local home="${HOME:-/nonexistent}" cfg jq v
    cfg="$home/.himmel/config.json"
    jq=$(_t3m_bin jq) || return 2
    if [ -L "$home/.himmel" ] || [ -L "$cfg" ]; then return 2; fi
    { [ -d "$home" ] && [ -x "$home" ]; } || return 2
    [ -e "$home/.himmel" ] || return 1
    { [ -d "$home/.himmel" ] && [ -x "$home/.himmel" ]; } || return 2
    [ -e "$cfg" ] || return 1
    { [ -f "$cfg" ] && [ -r "$cfg" ]; } || return 2
    # shellcheck disable=SC2016 # a jq program, not shell
    v=$(HOME=/dev/null "$jq" -rs '
        if length != 1 then error("not one JSON document") else .[0] end
        | if type != "object" then error("not an object")
          elif .t3 == null then "open"
          elif (.t3 | type) != "object" then error(".t3 is not an object")
          else .t3.maintainer_hooks_require_telegram as $v
               | if $v == null or $v == false then "open" elif $v == true then "set" else error("not a boolean") end
          end' "$cfg" 2>/dev/null) || return 2
    case "$v" in set) return 0 ;; open) return 1 ;; *) return 2 ;; esac
}

_t3m_chief_py='
import json, os, re, sqlite3, subprocess, sys
from urllib.parse import quote
mode = sys.argv[1]
KEY = r"[A-Z][A-Z0-9]+-[0-9]+"
def repo(checkout, home):
    env = {"PATH": "/usr/bin:/bin:/usr/local/bin", "HOME": home}
    url = subprocess.run(["git", "-C", checkout, "config", "--get", "remote.origin.url"], env=env, capture_output=True, text=True, timeout=5).stdout.strip()
    m = re.search(r"[:/]([A-Za-z0-9._-]+)/([A-Za-z0-9._-]+?)(?:\.git)?/?$", url)
    return (m.group(1) + "/" + m.group(2)).lower()
def chief(home, checkout, session):
    con = sqlite3.connect("file:" + quote(home + "/.t3/userdata/statev2.sqlite") + "?mode=ro", uri=True, timeout=2.0)
    threads = set(con.execute(
        "SELECT t.thread_id, t.provider_instance_id FROM orchestration_v2_projection_provider_threads p "
        "JOIN orchestration_v2_projection_threads t ON t.active_provider_thread_id = p.provider_thread_id "
        "WHERE json_extract(p.payload_json, ?) = ?", ("$.nativeThreadRef.nativeId", session)))
    with open(home + "/.himmel/state/cp/chief-target.json") as fh:
        doc = json.load(fh)
    if doc["v"] is True or doc["v"] != 1 or not isinstance(doc["chiefs"], dict) or len(threads) != 1:
        return False
    thread, instance = threads.pop()
    here = repo(checkout, home)
    print(instance or "")
    return any(
        e.get("mode") == "t3"
        and e.get("state") == "active"
        and e.get("threadId") == thread
        and str(e.get("nwo")).lower() == here
        for e in doc["chiefs"].values())
def text(*values):
    return all(isinstance(v, str) and v.strip() for v in values)
def sha(v):
    return isinstance(v, str) and re.fullmatch(r"[0-9a-f]{64}", v) is not None
def filled(v, ok):
    return isinstance(v, list) and len(v) > 0 and all(ok(x) for x in v)
def is_key(v):
    return isinstance(v, str) and re.fullmatch(KEY, v) is not None
def release_row(r):
    return (text(r["id"], r["kind"], r["ts"], r["mac"]) and isinstance(r["prev"], str)
            and re.fullmatch(r"[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}([.][0-9]{3})?Z", r["ts"])
            and (r["decision"] is None or text(r["decision"])) and ("keys" not in r or filled(r["keys"], text))
            and (r.get("supersedes") is None or text(r["supersedes"]))
            and ("operator_keys" not in r or r["operator_keys"] == [] or filled(r["operator_keys"], text)))
def ruling_row(r):
    return (type(r["id"]) is int and r["id"] >= 0 and text(r["date"], r["line"], r["path"], r["status"])
            and re.fullmatch(r"[0-9]{4}-[0-9]{2}-[0-9]{2}", r["date"]) and "\n" not in r["line"]
            and re.fullmatch(r"in-force|done|superseded-by [0-9]+", r["status"])
            and (r.get("topic") is None or re.fullmatch(r"[A-Za-z0-9._-]+", r["topic"]))
            and ("kind" not in r or r["kind"] in ("rule", "disposition"))
            and ("tickets" not in r or filled(r["tickets"], is_key))
            and (r.get("kind") != "disposition" or "tickets" in r)
            and ("replaces" not in r or filled(r["replaces"], lambda x: type(x) is int and 0 <= x < r["id"]))
            and ("reserved" not in r or r["reserved"] is True))
def rows(path, whole):
    with open(path, encoding="utf-8") as fh:
        out = [json.loads(line) for line in fh if line.strip()]
    if not all(whole(r) for r in out):
        raise ValueError(path)
    return out
def ruled(bucket, number, key):
    last = {r["id"]: r for r in rows(bucket + "/specs/decisions/rulings-in-force.jsonl", ruling_row)}
    live = {i: r for i, r in last.items() if r["status"] == "in-force" and "reserved" not in r}
    try:
        with open(bucket + "/specs/decisions/closed-keys.txt", encoding="utf-8") as fh:
            closed = {line.split("#")[0].strip() for line in fh}
    except FileNotFoundError:
        closed = set()
    tickets = live[number].get("tickets", [])
    if any(number in r.get("replaces", []) for r in live.values()):
        return False
    if live[number].get("kind") == "disposition" and set(tickets) <= closed:
        return False
    return key in tickets
def when(r):
    return r["ts"] if "." in r["ts"] else r["ts"][:-1] + ".000Z"
def operator_only(ticket, at, marks):
    own = [m for m in marks if ticket in m.get("keys", [])]
    station = [m for m in marks if "keys" not in m and when(m) <= at]
    return any(m.get("signer") != "chief" for m in own[-1:] + station[-1:])
def is_declared(folder):
    try:
        names = os.listdir(folder)
    except NotADirectoryError:
        return False
    return "release.json" in names and bool(os.stat(folder + "/release.json"))
def signed(bucket, work, key):
    root = bucket + "/release/"
    declared = {d: rows(root + d + "/operator.jsonl", release_row) for d in sorted(os.listdir(root)) if is_declared(root + d)}
    named = [r for r in declared[work[2:work.rindex("-")]] if r["id"] == work]
    every = [r for d in declared.values() for r in d]
    if len(named) != 1 or any(r.get("supersedes") == work for r in every):
        return False
    r = named[0]
    if r["kind"] not in ("spec", "spec-review") or (r["decision"] is None) != (r["kind"] == "spec-review"):
        return False
    if key not in r.get("keys", []) or not text(r.get("spec_path")) or not sha(r.get("spec_sha256")):
        return False
    if r["plan_path"] is not None and not (text(r["plan_path"]) and sha(r.get("plan_sha256"))):
        return False
    marks = sorted((m for m in every if m["kind"] == "spec-signer"), key=when)
    by_operator = r.get("operator_keys", []) if r.get("signer") == "operator" else []
    tickets = set(r["keys"]) - set(by_operator)
    if r.get("signer") != "operator":
        tickets |= {k for m in marks for k in m.get("keys", [])}
    held = sorted(k for k in tickets if operator_only(k, when(r), marks))
    print("".join(held[:1]))
    return not held
def work(bucket, name, key):
    return ruled(bucket, int(name[9:]), key) if name.startswith("decision ") else signed(bucket, name, key)
sys.exit(0 if (chief if mode == "chief" else work)(*sys.argv[2:5]) else 3)
'

_t3m_account_home() {
    local py
    py=$(_t3m_bin python3) || return 1
    "$py" -I -c 'import os, pwd; print(pwd.getpwuid(os.getuid()).pw_dir)'
}

_t3m_ask() {
    local py
    py=$(_t3m_bin python3) || return 1
    "$py" -I -c "$_t3m_chief_py" "$@" 2>/dev/null
}

t3m_caller_is_chief() {
    local home inst
    declare -F chief_worker >/dev/null 2>&1 || return 1
    if chief_worker; then return 1; fi
    [ "${1:-}" = 1 ] || return 1
    t3m_id_wellformed "${2:-}" || return 1
    home=$(_t3m_account_home) && [ -n "$home" ] || return 1
    inst=$(_t3m_ask chief "$home" "$3" "$2") || return 1
    [ -n "$inst" ] || return 1
    t3m_instance_is_maintainer "$inst" "$home/.t3/userdata/settings.json"
    [ "$?" = 1 ]
}

t3m_signed_work() { _t3m_ask work "$1" "$2" "$3"; }

t3m_own_environment() {
    local f id=""
    f="$(_t3m_settings)"
    f="${f%/*}/environment-id"
    { [ -f "$f" ] && [ -r "$f" ]; } || return 1
    read -r id < "$f"
    printf '%s' "$id"
}

t3m_answer() {
    local inst role=unknown
    if inst=$(t3m_thread_instance "$1"); then
        t3m_instance_is_maintainer "$inst"
        case "$?" in 0) role=maintainer ;; 1) role=worker ;; esac
    fi
    printf 'himmel-t3-role %s %s %s\n' "$(t3m_own_environment)" "$1" "$role"
}

# shellcheck disable=SC2016 # a Python program, not shell
_t3m_linked_py='
import os, re, select, signal, subprocess, sys, tempfile, time
ssh, name, lib, env = sys.argv[1:5]
end = time.monotonic() + 3
options = ("BatchMode=yes", "StrictHostKeyChecking=yes", "ForwardAgent=no", "ForwardX11=no", "ClearAllForwardings=yes",
           "PermitLocalCommand=no", "RequestTTY=no", "ControlPath=none", "ConnectionAttempts=1", "ConnectTimeout=2")
remote = "/bin/sh -c \x27IFS= read -r id && exec /bin/bash --noprofile --norc -s -- \"$id\"\x27"
command = [ssh] + [word for option in options for word in ("-o", option)] + [name, remote]
with open(lib, "rb") as fh:
    text = fh.read() + b"\nunset T3M_DB\nt3m_answer \"$1\" </dev/null\n"
def stop(p):
    os.killpg(p.pid, signal.SIGKILL)
    p.wait()
for thread in sys.argv[5:]:
    with tempfile.TemporaryFile() as script:
        script.write(thread.encode() + b"\n" + text)
        script.seek(0)
        p = subprocess.Popen(command, bufsize=0, stdin=script, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, start_new_session=True)
    out, chunk = b"", b"-"
    while chunk and len(out) <= 4096:
        if not select.select([p.stdout], [], [], max(0, end - time.monotonic()))[0]:
            stop(p)
            sys.exit(1)
        chunk = os.read(p.stdout.fileno(), 4096)
        out += chunk
    role = "unreadable"
    if len(out) > 4096:
        stop(p)
        break
    try:
        p.wait(max(0, end - time.monotonic()))
    except subprocess.TimeoutExpired:
        stop(p)
        sys.exit(1)
    if p.returncode != 0:
        sys.exit(1)
    for known in ("worker", "maintainer", "unknown"):
        if out == ("himmel-t3-role %s %s %s\n" % (env, thread, known)).encode():
            role = known
    other = re.fullmatch(rb"himmel-t3-role ([0-9A-Fa-f-]*) " + re.escape(thread.encode()) + rb" (worker|maintainer|unknown)\n", out)
    if other and other.group(1) != env.encode():
        role = "other-data"
    if role != "worker":
        break
print(role)
'

_t3m_linked_name() {
    local jq
    t3m_require_telegram
    [ "$?" != 2 ] || return 1
    jq=$(_t3m_bin jq) || return 1
    # shellcheck disable=SC2016 # a jq program, not shell
    HOME=/dev/null "$jq" -er --arg e "$1" '.t3.linked_computers | objects | .[$e] | strings | select(test("\\A[A-Za-z0-9][A-Za-z0-9._-]*\\z"))' \
        2>/dev/null < "$HOME/.himmel/config.json"
}

t3m_ask_linked() {
    local env="$1" id name ssh py
    shift
    [[ "$env" =~ ^[0-9A-Fa-f]{8}(-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}$ ]] || { printf no-entry; return 0; }
    for id in "$@"; do
        t3m_id_wellformed "$id" || { printf unknown; return 0; }
    done
    name=$(_t3m_linked_name "$env") || { printf no-entry; return 0; }
    { ssh=$(_t3m_bin ssh) && py=$(_t3m_bin python3); } || { printf no-answer; return 0; }
    "$py" -I -c "$_t3m_linked_py" "$ssh" "$name" "${BASH_SOURCE[0]}" "$env" "$@" 2>/dev/null || printf no-answer
}
