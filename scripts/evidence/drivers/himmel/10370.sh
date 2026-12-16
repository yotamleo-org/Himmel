#!/usr/bin/env bash
# evidence: the pending-events collector offers a READY pending between two identical handled bullets with its digest, refuses a manifest without a workers array and holds a refusal behind a diagnostic line.
# not-shown: the relay's digest check and the one-shot waiter's rule-table read and owed marker (the t4, owed and test-chief-wait rows)
# not-shown: the waiter running against a live fleet and macOS
set -u

kit=scripts/handover/chief-kit
pe=$kit/pending-events.py
tmp="$(mktemp -d "${TMPDIR:?}/ev-10370.XXXXXX")" || { echo "EVIDENCE-CLAIM fails: no scratch directory"; exit 1; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$tmp"' EXIT

collect() { python3 -I "$pe" "$tmp/fleet.json" "$tmp/inbox" '' 2>"$tmp/err"; }
printf '{"workers": [{"label": "N1", "doc": "%s/N1.md"}]}\n' "$tmp" > "$tmp/fleet.json"
bad=""

echo "1. a READY pending between two identical handled bullets"
printf '# t\n- READY #101 a\n' > "$tmp/N1.md"
collect > /dev/null
printf 'N1\t2\n' > "$tmp/inbox.wait.ready"
collect > /dev/null
printf -- '- READY #102 b\n- READY #101 a\n' >> "$tmp/N1.md"
offer="$(collect)"
echo "   offered: '$(printf '%s' "$offer" | cut -d' ' -f1-3)' (want 'N1 READY 3')"
[ "$(printf '%s' "$offer" | cut -d' ' -f1-3)" = "N1 READY 3" ] || bad="$bad pending-skipped"

echo "2. the offer carries the bullet's digest"
want="$(printf '%s\n' '- READY #102 b' | cksum | cut -d' ' -f1)"
echo "   digest field present: $([ "$(printf '%s' "$offer" | cut -d' ' -f4)" = "$want" ] && echo yes || echo no) (want yes)"
[ "$(printf '%s' "$offer" | cut -d' ' -f4)" = "$want" ] || bad="$bad no-digest"

echo "3. a manifest without a workers array"
before="$(cat "$tmp/inbox.wait.ready" "$tmp/inbox.wait.ready-docs" 2>/dev/null | cksum)"
printf '{}\n' > "$tmp/fleet.json"
collect > /dev/null; rc=$?
after="$(cat "$tmp/inbox.wait.ready" "$tmp/inbox.wait.ready-docs" 2>/dev/null | cksum)"
echo "   exit status $rc (want 2), state kept: $([ "$before" = "$after" ] && echo yes || echo no) (want yes)"
[ "$rc" -eq 2 ] || bad="$bad empty-manifest-rc"
[ "$before" = "$after" ] || bad="$bad state-wiped"

echo "4. a refusal behind a diagnostic line is held like one on the first line"
for text in 'ESCALATE wrap-merged-failed rc=4 worker still alive' $'wrap-merged: note: lock probe took 3s\nESCALATE wrap-merged-failed rc=4 worker still alive'; do
    printf '%s\n' "$text" | python3 -I "$pe" --refused > /dev/null 2>&1; rc=$?
    echo "   $(printf '%s' "$text" | wc -l) extra line(s): held=$([ "$rc" -eq 0 ] && echo yes || echo no) (want yes)"
    [ "$rc" -eq 0 ] || bad="$bad refusal-not-held"
done

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
