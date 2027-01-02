#!/usr/bin/env bash
# compacted-check.sh - G11: prove a chief's COMPACTED bullet matches the pre-compaction snapshot. Nothing in Himmel writes that snapshot any more; older ones can still be checked.
# Platform guard: POSIX bash 3.2+, sha256sum or shasum.
# Exit: 0 match, 1 loss, 2 no or corrupt snapshot (treat as a loss), 64 usage.
set -uo pipefail
case "${1:-}" in
-h|--help)
  cat <<'EOF'
compacted-check.sh: check a chief doc's last COMPACTED bullet against the newest pre-compaction snapshot.
Nothing in Himmel writes a snapshot any more; older ones can still be checked.
Usage: compacted-check.sh <chief-doc> <snap-dir>
Exit: 0 match; 1 a field differs or there is no bullet; 2 no or corrupt snapshot
(preservation unverified, treat as a loss); 64 usage.
EOF
  exit 2 ;;
esac

if [ "$#" -ne 2 ]; then
    echo "usage: compacted-check.sh <chief-doc> <snap-dir>" >&2
    exit 64
fi
DOC="$1"; SNAPDIR="$2"

sha_of() {
    if command -v sha256sum >/dev/null 2>&1; then sha256sum | cut -d' ' -f1
    else shasum -a 256 | cut -d' ' -f1; fi
}

snap=""; best=-1; f=""; n=""
if [ -d "$SNAPDIR" ]; then
    for f in "$SNAPDIR"/precompact-*.snap; do
        [ -f "$f" ] || continue
        n="${f##*/precompact-}"; n="${n%.snap}"
        case "$n" in ''|*[!0123456789]*) continue ;; esac
        if [ "$((10#$n))" -gt "$best" ]; then best="$((10#$n))"; snap="$f"; fi
    done
fi
if [ -z "$snap" ]; then
    echo "no snapshot: no precompact-<n>.snap in $SNAPDIR"
    exit 2
fi

want="$(head -n 1 "$snap")"
want="${want#sha256=}"
got="$(tail -n +2 "$snap" | sha_of)"
if [ -z "$want" ] || [ "$want" != "$got" ]; then
    echo "snapshot corrupt: $snap (sha256 line does not match its content)"
    exit 2
fi

snap_field() {
    tail -n +2 "$snap" | awk -v k="$1" '
        $0 == "--- tick" { exit }
        index($0, k "=") == 1 { print substr($0, length(k) + 2); exit }'
}

wk_re=workers
bullet="$(grep -E "^- .*COMPACTED.* $wk_re: .*, queue: .*, last GO: " "$DOC" 2>/dev/null | tail -n 1 | tr -d '`')"
if [ -z "$bullet" ]; then
    echo "G11 LOSS bullet: no COMPACTED bullet found in $DOC"
    exit 1
fi

rest="${bullet#* workers: }"
b_workers="${rest%%, queue: *}"
rest="${rest#*, queue: }"
b_queue="${rest%%, last GO: *}"
rest="${rest#*, last GO: }"
b_acked=""; has_acked=0
case "$rest" in
    *", acked: "*) b_lastgo="${rest%%, acked: *}"; b_acked="${rest#*, acked: }"; has_acked=1 ;;
    *) b_lastgo="$rest" ;;
esac

trim() { local t="$1"; t="${t#"${t%%[![:space:]]*}"}"; t="${t%"${t##*[![:space:]]}"}"; printf '%s' "$t"; }

rc=0
compare() {
    local field="$1" bval="$2" sval
    sval="$(snap_field "$field")"
    if [ "$(trim "$bval")" != "$(trim "$sval")" ]; then
        echo "G11 LOSS $field: snapshot=[$sval] bullet=[$bval]"
        rc=1
    fi
}
compare workers "$b_workers"
compare queue "$b_queue"
compare last-go "$b_lastgo"
[ "$has_acked" -eq 1 ] && compare acked "$b_acked"

[ "$rc" -eq 0 ] && echo "G11 ok ($(basename "$snap"))"
exit "$rc"
