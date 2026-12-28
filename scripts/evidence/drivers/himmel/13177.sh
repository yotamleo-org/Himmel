#!/usr/bin/env bash
# evidence: With more untried clips than the limit, one nightly X media run takes both the newest and the oldest; the nightly queue check counts the clip that waits, and a thread sweep takes only that clip and sends a deleted post to a terminal state.
# not-shown: the live queue falling over three nights, which needs the merge and a re-armed station; the js-yaml check of the written note, a stand-in here (https://github.com/nodeca/js-yaml)
# verify: fix
# mutate: marketplace/plugins/obsidian-triage/tools/x-media-fetch.py::cands = _reserve_oldest(cands, args.limit)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
tools="$PWD/marketplace/plugins/obsidian-triage/tools"
tmp="$(mktemp -d "${TMPDIR:?}/ev13177.XXXXXX")" || fail "no scratch" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$tmp"' EXIT

mkdir -p "$tmp/media/Clippings" "$tmp/thread/Clippings"
n=0
for row in a-oldest:2026-01-01 b-older:2026-02-01 c-mid:2026-06-01 d-new:2026-11-01 e-newest:2026-11-02; do
    n=$((n + 1))
    printf -- '---\nsource: "https://x.com/u/status/80%s"\ndate_clipped: %s\n---\n<video src="https://video.twimg.com/v/%s.mp4"></video>\n' \
        "$n" "${row#*:}" "$n" > "$tmp/media/Clippings/${row%:*}.md"
done
echo "1. x-media-fetch.py --dry-run --limit 2 over five untried made-up clips"
out="$(LUNA_STATE_DIR="$tmp/state" PYTHONUTF8=1 python3 "$tools/x-media-fetch.py" "$tmp/media" --dry-run --limit 2 2>&1)"
plans="$(printf '%s\n' "$out" | sed -n 's/^PLAN Clippings\/\([a-z-]*\)\.md.*/\1/p' | tr '\n' ' ')"
echo "   taken: $plans"
[ "$plans" = "e-newest a-oldest " ] || fail "the run did not take the newest and the oldest clip"

printf -- '---\nsource: https://x.com/solo/status/81\nneeds_thread: true\n---\nonly post\n' > "$tmp/thread/Clippings/waiting.md"
printf -- '---\nsource: https://x.com/solo/status/82\n---\nnot waiting\n' > "$tmp/thread/Clippings/done.md"
printf '{"code": 404}' > "$tmp/gone.json"
printf '{"status": "error"}' > "$tmp/scrapling.json"
mkdir -p "$tmp/tools/node_modules/js-yaml" || fail "no scratch for the tools"
cp -R "$tools/lib" "$tools"/*.mjs "$tmp/tools/" || fail "no copy of the tools"
printf '{"name":"js-yaml","type":"module","main":"index.js"}\n' > "$tmp/tools/node_modules/js-yaml/package.json"
printf 'export function load() {}\n' > "$tmp/tools/node_modules/js-yaml/index.js"
echo "2. enrich-queue-alert.sh over the one clip that waits for a thread"
out="$(HIMMEL_STATE_DIR="$tmp/state" bash scripts/luna/enrich-queue-alert.sh "$tmp/thread" 2>&1)"
printf '   %s\n' "$out"
grep -q '1 pending (thread 1, media 0)' <<<"$out" || fail "the queue check did not count the waiting clip"
echo "3. x-thread-backfill.mjs --needs-thread --apply, the endpoint answering 404"
out="$(LUNA_STATE_DIR="$tmp/state" FXT_THREAD_FIXTURE="$tmp/gone.json" FXT_SCRAPLING_FIXTURE="$tmp/scrapling.json" \
    node "$tmp/tools/x-thread-backfill.mjs" --vault "$tmp/thread" --apply --needs-thread 2>/dev/null)"
printf '%s\n' "$out" | grep '^summary:'
grep -q '^summary: seen=1 ' <<<"$out" ||fail "the sweep did not take only the waiting clip"
grep -q '^terminal_reason: source_gone$' "$tmp/thread/Clippings/waiting.md" || fail "the deleted post is not terminal"
echo "EVIDENCE-CLAIM holds"
