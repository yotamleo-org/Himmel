#!/usr/bin/env bash
# evidence: when the critic panel exits 5, both review wrappers exit 5, keep the finding on screen and emit no availability row.
# verify: fix
# mutate: scripts/cr/panel-first-pass.sh::could not record its result (CR-ledger append failed::+4
# not-shown: a real panel or ledger write failure (stubbed exit, https://man7.org/linux/man-pages/man3/exit.3.html), the rtk retry and the outside-PR path
set -uo pipefail
export HIMMEL_SECRETS_KEYRING=off

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
src=$PWD
F=$(mktemp -d "${TMPDIR:?}/ev13034.XXXXXX") || fail "no scratch" # prim-ok: the driver runs alone and sources nothing
trap 'rm -rf "$F"' EXIT
export HOME="$F/home" HIMMEL_POLICY_FOLLOWS_HOME=1
mkdir -p "$HOME" "$F/root/scripts" "$F/repo" || fail "no fixture"
cp -R "$src/scripts/cr" "$src/scripts/lib" "$src/scripts/guardrails" "$F/root/scripts/" || fail "no toolroot"
mkdir -p "$F/root/scripts/handover" || fail "no shared folder"; find "$src/scripts/handover" -maxdepth 1 -type f ! -name 'test-*' -exec cp {} "$F/root/scripts/handover/" \;
cat > "$F/root/scripts/cr/critic-panel.sh" <<'STUB'
#!/usr/bin/env bash
cat >/dev/null
echo "[codex-1] f.txt:1 unsaved finding"
echo "panel-availability: codex ok" >&2
echo "critic-panel.sh: CR-ledger append failed; this run is NOT certified" >&2
exit 5
STUB
g() { git -C "$F/repo" -c user.name=ev -c user.email=ev -c commit.gpgsign=false "$@"; }
{ g init -q --template= && g symbolic-ref HEAD refs/heads/main && echo base > "$F/repo/f.txt" \
    && g add -A && g commit -qm base && g checkout -qb feat && echo change >> "$F/repo/f.txt" \
    && g commit -qam change; } || fail "no fixture repo"
head=$(g rev-parse HEAD) || fail "no head"
mkdir -p "$F/bin" || fail "no bin"
cat > "$F/bin/gh" <<'GH'
#!/usr/bin/env bash
case "${2:-}" in
    'repos/{owner}/{repo}') echo main ;;
    repos/*/compare/*) echo ahead ;;
    *) exit 1 ;;
esac
GH
chmod +x "$F/bin/gh"
PATH="$F/bin:$PATH"

bad=""
for name in docs-audit-panel panel-first-pass; do
    rc=0
    (cd "$F/repo" && bash "$F/root/scripts/cr/$name.sh" --head "$head" --branch feat) >"$F/out" 2>"$F/err" || rc=$?
    shown=no; grep -qF 'unsaved finding' "$F/out" && shown=yes
    rows=$(grep -c '^panel-availability: ' "$F/err")
    echo "$name: exit $rc, finding shown: $shown, availability rows: $rows"
    [ "$rc" = 5 ] && [ "$shown" = yes ] && [ "$rows" = 0 ] || bad="$bad $name"
done
[ -z "$bad" ] || fail "passed or certified an unrecorded review:$bad"
echo "EVIDENCE-CLAIM holds"
