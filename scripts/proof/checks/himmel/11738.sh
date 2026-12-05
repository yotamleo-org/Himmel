#!/usr/bin/env bash
# expires: 2026-12-20
# needs: station
specs="$PROOF_BUCKET/specs"
[ -d "$specs" ] || { echo "no specs folder at $specs: nothing to read yet"; exit 2; }
bun_bin="$(command -v bun || true)"
[ -n "$bun_bin" ] || bun_bin="$HOME/.bun/bin/bun"
[ -x "$bun_bin" ] || { echo "no bun on this station: round-status cannot run"; exit 2; }
out="$TMPDIR/round-status.json"
"$bun_bin" scripts/telegram/chief-route.ts round-status --all --specs "$specs" --json > "$out" || { echo "round-status --all failed"; exit 2; }
total="$(jq -e '.keys | length' "$out")" || { echo "round-status --all printed no keys object"; exit 2; }
[ "$total" -gt 0 ] || { echo "round-status --all listed no key"; exit 2; }
closure="$(jq '[.keys[] | select(.next == "closure")] | length' "$out")" || { echo "cannot count the keys at closure"; exit 2; }
signed_at_closure="$(jq '[.keys[] | select(.next == "closure" and ((.why // "") | test("^signed")))] | length' "$out")" || { echo "cannot count the signed keys at closure"; exit 2; }
signed="$(jq '[.keys[] | select(.next == "signed")] | length' "$out")" || { echo "cannot count the signed keys"; exit 2; }
echo "round-status --all over $total keys: $signed signed, $closure at next=closure, $signed_at_closure of those signed"
jq -r '.keys[] | select(.next == "closure") | "at next=closure: " + .key + " (" + ((.why // "") | .[0:80]) + ")"' "$out"
[ "$signed_at_closure" -eq 0 ] || exit 1
[ "$signed" -gt 0 ] || { echo "no key reads signed: the signature record may be unreadable"; exit 2; }
echo "no signed key sits at next=closure"
exit 0
