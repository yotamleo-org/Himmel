#!/usr/bin/env bash
# t3-maintainer-lib.sh: sourced by guard-t3-thread-tools.sh; judges maintainer threads, schedules, sessions and the chief allow.
# Verdicts are tri-state: 0 maintainer or set, 1 not, 2 unknown. Lookups read T3 state read-only through python3 and jq from fixed dirs, never PATH.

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
import json, re, sqlite3, sys
from urllib.parse import quote
mode, db, key = sys.argv[1], sys.argv[2], sys.argv[3]
extra = sys.argv[4] if len(sys.argv) > 4 else ""
MAINT = re.compile(r"^claudeAgent_maintainer-(hooks|billed)(_relay)?$")
def emit(v):
    if v is None or str(v) == "":
        sys.exit(4)
    sys.stdout.write(str(v))
    sys.exit(0)
try:
    con = sqlite3.connect("file:" + quote(db) + "?mode=ro", uri=True, timeout=2.0)
    try:
        if mode == "thread":
            row = con.execute("SELECT provider_instance_id FROM orchestration_v2_projection_threads WHERE thread_id = ?", (key,)).fetchone()
            if row is None:
                sys.exit(3)
            emit(row[0])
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
    "$jq" -rs '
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
    v=$("$jq" -rs '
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
        return "release.json" in os.listdir(folder)
    except NotADirectoryError:
        return False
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
