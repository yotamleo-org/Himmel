#!/usr/bin/env bash
# evidence: origin_slug and the himmel-update held-edits parse give their results with a sed that refuses GNU-only T and ;-terminated t/b, as BSD sed does.
# not-shown: real BSD sed and bash 3.2 (the sandbox has neither; the macOS run proves them)
# not-shown: the suites' results before and after
set -u

kit=scripts/handover/chief-kit
sweep=$kit/chief-duty-sweep.sh
update=scripts/himmel-update.sh
tmp="$(mktemp -d "${TMPDIR:?}/ev-12651.XXXXXX")" || { echo "EVIDENCE-CLAIM fails: no scratch directory"; exit 1; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$tmp"' EXIT

real=$(command -v sed)
cat > "$tmp/sed" <<SH
#!/usr/bin/env bash
re='(^|[;{}])[[:space:]]*(T([[:space:]]*(;|\$))|[bt][[:space:]]*;)'
for a in "\$@"; do
    [[ \$a =~ \$re ]] && { echo "sed: GNU-only command in: \$a" >&2; exit 1; }
done
exec "$real" "\$@"
SH
chmod +x "$tmp/sed"
if PATH="$tmp:$PATH" sed -n 'p; T' </dev/null 2>/dev/null; then
    echo "EVIDENCE-CLAIM fails: the sed shim is not in effect"
    exit 1
fi

bad=""
eval "$("$real" -n '/^origin_slug()/,/^}/p' "$sweep")"
user=git
host=github.com
git init -q "$tmp/repo" && git -C "$tmp/repo" remote add origin "$user@$host:owner/name.git" || exit 2
slug=$(PATH="$tmp:$PATH" origin_slug "$tmp/repo")
echo "origin_slug: '$slug', wanted 'owner/name'"
[ "$slug" = owner/name ] || bad="$bad origin_slug"

# shellcheck disable=SC2016
line=$(grep -F 'held=$(printf' "$update")
sample=$(printf '%s\n' '  local edits withheld (not overwritten): a.md b.md (backup: x)' \
    '  local edits withheld (not overwritten): c.md')
# shellcheck disable=SC2016
printf 'PATH=%q:$PATH\nout=%q\nheld=""\n%s\nprintf %%s "$held"\n' "$tmp" "$sample" "$line" > "$tmp/held.sh"
held=$(bash "$tmp/held.sh")
echo "held: '$held'"
[ "$held" = $'a.md b.md\nc.md' ] || bad="$bad held"

# shellcheck disable=SC2016
n=$(grep -F -c -- 'case "$t3_live" in (*" $key "*) continue ;; esac' "$sweep")
echo "leading-paren case pattern: $n line(s), wanted 1"
[ "$n" = 1 ] || bad="$bad case-paren"

if [ -n "$bad" ]; then
    echo "EVIDENCE-CLAIM fails:$bad"
    exit 1
fi
echo "EVIDENCE-CLAIM holds"
