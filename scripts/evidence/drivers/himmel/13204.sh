#!/usr/bin/env bash
# evidence: the readiness SessionStart hook adopts its lease while the transcript file does not exist yet, an act refuses until that file exists, and an empty, relative, traversal or misnamed transcript path adopts nothing.
# verify: fix
# mutate: scripts/hooks/readiness-session.sh::[ "$need" = shape ] ||
set -u
# not-shown: that Claude Code runs the hook before it creates the transcript, or an interactive readiness session (https://docs.claude.com/en/docs/claude-code/hooks)

repo="${EVIDENCE_REPO:-$PWD}"
hook="$repo/scripts/hooks/readiness-session.sh"
ql="$repo/scripts/handover/queue-lock.sh"

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

tmp="$(mktemp -d "${TMPDIR:?}/ev13204.XXXXXX")" || fail "mktemp failed" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$tmp"' EXIT
tmp="$(cd "$tmp" && pwd -P)"
mkdir -p "$tmp/hd/u/r" "$tmp/home"
mkdir -m 700 "$tmp/xdg" "$tmp/xdg/himmel-readiness"

run() { env -i PATH="$PATH" HOME="$tmp/home" XDG_RUNTIME_DIR="$tmp/xdg" HANDOVER_DIR="$tmp/hd" CLAUDE_PROJECT_DIR="$repo" "$@"; }

n=0
attempt() {
    n=$((n + 1))
    sid="00000000-0000-4000-8000-00000000000$n"
    dir="$tmp/xdg/himmel-readiness/$sid"
    doc="$tmp/hd/u/r/readiness-v1.$n.0.md"
    printf -- '---\ndescription: fixture\n---\n' > "$doc"
    mkdir -m 700 "$dir"
    jq -n --arg sid "$sid" --arg ver "v1.$n.0" --arg doc "$doc" --arg ql "$ql" --arg xdg "$tmp/xdg" --arg hd "$tmp/hd" \
        '{schema:"readiness-startup-v1",attempt_id:"a",session_scope:$sid,version:$ver,doc:$doc,lane:"native",queue_lock:$ql,runtime_dir:$xdg,handover_dir:$hd}' > "$dir/startup.json"
    chmod 600 "$dir/startup.json"
    run env QUEUE_LOCK_ON_BEHALF=1 bash "$ql" acquire "$doc" "fixture-holder-$n" >/dev/null 2>&1 || fail "the fixture lease could not be acquired"
    printf 'fixture-holder-%s\n' "$n" > "$dir/lease-token"
    chmod 600 "$dir/lease-token"
}
start() {
    jq -cn --arg sid "$sid" --arg tr "$1" '{session_id:$sid,hook_event_name:"SessionStart",transcript_path:$tr}' \
        | run bash "$hook" startup 2>&1
}

attempt
tr="$tmp/projects/$sid.jsonl"
start "$tr" >/dev/null
[ -f "$dir/confirmation.json" ] || fail "startup did not adopt while the transcript file was absent"
run bash "$hook" verify "$dir" >/dev/null 2>&1 && fail "an act passed with the transcript still absent"
mkdir -p "$tmp/projects"; : > "$tr"
run bash "$hook" verify "$dir" >/dev/null 2>&1 || fail "the act refused after the transcript was created"

registrations() { find "$tmp/xdg/himmel-queue-lock" -type f; }
registered="$(registrations)" || fail "the registrations could not be listed"
for kind in empty relative traversal misnamed; do
    attempt
    case "$kind" in
        empty) bad="" ;;
        relative) bad="projects/$sid.jsonl" ;;
        traversal) bad="$tmp/projects/../projects/$sid.jsonl" ;;
        misnamed) bad="$tmp/projects/other.jsonl" ;;
    esac
    [ "$(start "$bad")" = "readiness-session: no-transcript" ] || fail "startup did not refuse a $kind transcript path"
    [ -s "$dir/lease-token" ] || fail "the lease was taken on a $kind transcript path"
    now="$(registrations)" || fail "the registrations could not be listed"
    [ "$(printf '%s\n' "$now" | wc -l)" = "$(printf '%s\n' "$registered" | wc -l)" ] || fail "a registration was written on a $kind transcript path"
    [ ! -e "$dir/confirmation.json" ] || fail "startup adopted on a $kind transcript path"
done

echo "adoption at SessionStart without a transcript file, refusal at the act until it exists, no adoption on a bad path"
echo "EVIDENCE-CLAIM holds"
