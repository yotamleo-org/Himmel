#!/usr/bin/env bash
# evidence: A known-bugs sync run with no --tsv leaves the checkout clean and writes its rows under HOME, outside the checkout.
# not-shown: a live Jira project and the focus-refresh.sh caller
# not-shown: the himmelctl update that a clean checkout unblocks
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup_error() { echo 'known-bugs fixture setup failed' >&2; exit 2; }

. scripts/lib/prim.sh || setup_error
. scripts/lib/git-clean.sh || setup_error
git_env_scrub
work="$(tmpdir)" || setup_error
trap 'rm -rf -- "$work"' EXIT
co="$work/checkout"
export HOME="$work/home"
mkdir -p "$co/scripts/handover" "$HOME" || setup_error
cp -R scripts/lib "$co/scripts/lib" || setup_error
cp -R scripts/handover/chief-kit "$co/scripts/handover/chief-kit" || setup_error
co_git() { git -C "$co" -c user.name=t -c user.email=t@example.invalid "$@"; }
co_git init -q || setup_error
co_git add -A || setup_error
co_git commit -qm fixture || setup_error

cat > "$work/jira" <<'EOF' || setup_error
#!/usr/bin/env bash
case "$1" in
    links) printf '99\tRelates\tinward=PROJ-7980\toutward=PROJ-7900\tPROJ-7980 relates to PROJ-7900\n' ;;
    history) echo '[]' ;;
    *) exit 2 ;;
esac
EOF
chmod +x "$work/jira" || setup_error

echo "one known-bugs sync with no --tsv, Jira holds one pairing the file does not"
KBS_JIRA="$work/jira" bash "$co/scripts/handover/chief-kit/known-bugs-sync.sh" --checker PROJ-7980 >/dev/null 2>&1
rc=$?
dirty="$(co_git status --porcelain)" || setup_error
rows="$(find "$HOME" -type f -name known-checker-bugs.tsv -exec grep -h PROJ-7900 {} + | grep -c PROJ-7900)"
echo "   sync exit code: $rc"
echo "   git status --porcelain: ${dirty:-<clean>}"
echo "   rows in the file under HOME: ${rows:-0}"
[ "$rc" -eq 0 ] || fail "the sync failed"
[ -z "$dirty" ] || fail "the sync dirtied the checkout"
[ "${rows:-0}" -eq 1 ] || fail "the pairing is not in the file under HOME"

echo "EVIDENCE-CLAIM holds"
