#!/usr/bin/env bash
# evidence: The notes of a T3 thread that only answers a question can end in MERGED or WRAPPED without a clean-up wake, a worker's notes still give one, and such a row is written with its kind in the first write.
# verify: fix
# mutate: scripts/handover/chief-kit/pending-events.py::if worker.get('t3_kind') != 'ask' and cleanup and matches[-1][0] == floor:
# not-shown: a live relay that binds a real T3 thread; the relay's own suite runs it against stand-ins (https://github.com/pingdotgg/t3code)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
kit="$PWD/scripts/handover/chief-kit"
tmp="$(mktemp -d "${TMPDIR:?}/relay-ask-10660.XXXXXX")" || fail "no temp folder" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$tmp"' EXIT

events() {
  printf '{"workers":[{"label":"N1","doc":"%s"%s}]}\n' "$tmp/notes.md" "$2" > "$tmp/fleet.json"
  out="$(python3 -I "$kit/pending-events.py" "$tmp/fleet.json" "$tmp/$1" '')" || fail "the event reader stopped"
  echo "$3: [$(printf '%s' "$out" | cut -d ' ' -f1-3)]"
}

for marker in MERGED WRAPPED; do
  printf '%s\n' '- READY #1 h1' "- $marker #1" > "$tmp/notes.md"
  events "worker-$marker" '' "a worker whose notes end in $marker"
  case "$out" in "N1 $marker 2 "*) ;; *) fail "a worker's $marker gives no clean-up wake" ;; esac
  events "ask-$marker" ',"t3_kind":"ask"' "a question thread whose notes end in $marker"
  [ -z "$out" ] || fail "a question thread's $marker wakes the chief for a clean-up"
done

mkdir -p "$tmp/u/himmel" || fail "no notes folder"
day=2026-12-24
doc="$tmp/u/himmel/T3ASK-one-$day.md"
printf '# ask\n\n## Results\n- READY #1 h1\n' > "$doc"
bash "$kit/fleet-manifest.sh" add "$tmp/u/himmel/chief.fleet.json" "$doc" --lane t3 --lockless --thread one --kind ask --notice pending:0 > "$tmp/add.out" 2>&1 \
  || fail "a row cannot be added together with its kind"
row="$(jq -r '.workers[] | "\(.t3_thread) \(.t3_kind) \(.t3_notice)"' "$tmp/u/himmel/chief.fleet.json")"
echo "the row after its first write: [$row]"
[ "$row" = "one ask pending:0" ] || fail "the first write leaves out the row's kind"
echo "EVIDENCE-CLAIM holds"
