#!/usr/bin/env bash
# expires: 2026-12-20
# needs: station
specs="$PROOF_BUCKET/specs"
[ -d "$specs" ] || { echo "no specs folder at $specs: nothing to read yet"; exit 2; }
bun_bin="$(command -v bun || true)"
[ -n "$bun_bin" ] || bun_bin="$HOME/.bun/bin/bun"
[ -x "$bun_bin" ] || { echo "no bun on this station: round-status cannot run"; exit 2; }
sum_bin=""
if command -v sha256sum >/dev/null 2>&1; then sum_bin="sha256sum"; elif command -v shasum >/dev/null 2>&1; then sum_bin="shasum -a 256"; fi
[ -n "$sum_bin" ] || { echo "no sha256 tool on this station"; exit 2; }
hash_of() { local h; h="$($sum_bin "$1")" || return 1; printf '%s\n' "${h%% *}"; }
out="$TMPDIR/round-status.json"
"$bun_bin" scripts/telegram/chief-route.ts round-status --all --specs "$specs" --json > "$out" || { echo "round-status --all failed"; exit 2; }
total="$(jq -e '.keys | length' "$out")" || { echo "round-status --all printed no keys object"; exit 2; }
[ "$total" -gt 0 ] || { echo "round-status --all listed no key"; exit 2; }
recs="$TMPDIR/signed-records.tsv"
: > "$recs" || { echo "cannot write the signature record list"; exit 2; }
for chain in "$PROOF_BUCKET"/release/*/operator.jsonl; do
    [ -f "$chain" ] || continue
    jq -r --arg sp "$specs/" 'select(.kind == "spec") | select(.spec_path | startswith($sp)) | .keys[] as $k | [$k, .spec_path, .spec_sha256, (.plan_path // "-"), (.plan_sha256 // "-")] | @tsv' "$chain" >> "$recs" || { echo "cannot read the signature records in $chain"; exit 2; }
done
last="$TMPDIR/signed-last.tsv"
latest="$TMPDIR/signed-latest.tsv"
awk -F '\t' '{ r[$1] = $0 } END { for (k in r) print r[k] }' "$recs" > "$last" || { echo "cannot reduce the signature records"; exit 2; }
sort "$last" > "$latest" || { echo "cannot sort the signature records"; exit 2; }
same_bytes() {
    [ -f "$1" ] || return 1
    local disk
    disk="$(hash_of "$1")" || { echo "cannot hash $1"; exit 2; }
    [ "$disk" = "$2" ]
}
agree=0
bad=0
while IFS="$(printf '\t')" read -r key spec_path spec_sha plan_path plan_sha; do
    same_bytes "$spec_path" "$spec_sha" || continue
    if [ "$plan_path" != "-" ]; then
        same_bytes "$plan_path" "$plan_sha" || continue
    fi
    next="$(jq -r --arg k "$key" '.keys[$k].next // "absent"' "$out")" || { echo "cannot read the state of $key"; exit 2; }
    case "$next" in
        signed) agree=$((agree + 1)) ;;
        closure)
            bad=$((bad + 1))
            echo "signature record bytes match the disk but round-status reads next=closure: $key"
            ;;
    esac
done < "$latest"
closure="$(jq '[.keys[] | select(.next == "closure")] | length' "$out")" || { echo "cannot count the keys at closure"; exit 2; }
echo "round-status --all over $total keys, $closure at next=closure; $agree keys read signed with a signature record matching the disk, $bad keys with such a record read next=closure"
[ "$bad" -eq 0 ] || exit 1
[ "$agree" -gt 0 ] || { echo "no key reads signed against a signature record: the records or the state may be unreadable"; exit 2; }
echo "no key with a matching signature record reads next=closure"
exit 0
