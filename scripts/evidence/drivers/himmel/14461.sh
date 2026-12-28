#!/usr/bin/env bash
# evidence: a hook library read by a script that the hook settings start counts as used; a reader they do not start, or a name in a comment only, leaves it unused
# verify: fix
# mutate: scripts/testing/check-added-unwired.sh::grep -qE -- "$(bn_re "${r##*/}")" <<<"$wiring_text" && lc_names
# not-shown: a real push through pre-commit and the ready check on a real pull request
# not-shown: macOS
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
tree="$PWD"
w="$(mktemp -d "${HOME:?}/ev-14461.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT

R="$w/repo"
mkdir -p "$R/scripts/testing" "$R/scripts/lint" "$R/scripts/tools" "$R/scripts/hooks/lib" "$R/.claude" || fail "fixture folders"
cp "$tree/scripts/testing/check-added-unwired.sh" "$tree/scripts/testing/check-live-caller.sh" \
    "$tree/scripts/testing/check-unwired-hooks.sh" "$R/scripts/testing/" || fail "fixture scripts"
cp "$tree/scripts/lint/ticket-ref-allow.tsv" "$R/scripts/lint/" || fail "fixture list"
printf '{"a":"bash scripts/tools/started.sh","b":"bash scripts/tools/remarks.sh"}\n' > "$R/.claude/settings.json"
printf '#!/usr/bin/env bash\n. scripts/hooks/lib/read-by-started.sh\n' > "$R/scripts/tools/started.sh"
printf '#!/usr/bin/env bash\n# . scripts/hooks/lib/in-a-comment.sh\n:\n' > "$R/scripts/tools/remarks.sh"
printf '#!/usr/bin/env bash\n. scripts/hooks/lib/read-by-unstarted.sh\n' > "$R/scripts/tools/unstarted.sh"
for n in read-by-started read-by-unstarted in-a-comment; do
    printf '#!/usr/bin/env bash\n:\n' > "$R/scripts/hooks/lib/$n.sh"
done
{ git init -q "$R" && git -C "$R" config user.email t@t && git -C "$R" config user.name t &&
    git -C "$R" add -A && git -C "$R" commit -q -m "chore: fixture"; } || fail "fixture repository"

says() {
    local rc=0
    (cd "$R" && bash scripts/testing/check-added-unwired.sh HEAD "scripts/hooks/lib/$1.sh") >/dev/null 2>&1 || rc=$?
    case "$rc" in 0) echo used ;; 1) echo unused ;; *) echo "rc $rc" ;; esac
}
started=$(says read-by-started) unstarted=$(says read-by-unstarted) comment=$(says in-a-comment)
echo "read by a started script: $started"
echo "read by a script nobody starts: $unstarted"
echo "named in a comment only: $comment"
[ "$started" = used ] || fail "a library that a started script reads is called unused"
[ "$unstarted/$comment" = unused/unused ] || fail "a library that nothing reads is called used"
echo "EVIDENCE-CLAIM holds"
exit 0
