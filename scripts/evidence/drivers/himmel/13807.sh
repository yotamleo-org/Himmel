#!/usr/bin/env bash
# evidence: with a Claude Code that is too old, or gives no version, adopt.sh stops before it writes a file and names the minimum.
# verify: fix
# mutate: scripts/adopt.sh::chain_floor_install_gate adopt.sh
# not-shown: user scope, a direct install-plugins.sh start, the cloud setup, the repeat with a new enough version, and a real Claude Code (https://code.claude.com/docs/en/setup)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
src="$PWD"
[ -f "$src/scripts/adopt.sh" ] || fail "no adopt.sh"
w="$(mktemp -d "${TMPDIR:?}/ev-floor.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

export GIT_CONFIG_NOSYSTEM=1
export QMD_SYSTEMCTL="$w/bin/systemctl" QMD_UNIT_DIR="$w/units" QMD_DAEMON_OFF_FLAG="$w/qmd-daemon.off" # t13b-ok: points the off flag at the scratch dir, starts nothing
mkdir -p "$w/bin" || fail "cannot build fixtures"
for t in pre-commit systemctl; do
    printf '#!/usr/bin/env bash\nexit 0\n' > "$w/bin/$t"
    chmod +x "$w/bin/$t"
done
cat > "$w/bin/claude" <<'STUB'
#!/usr/bin/env bash
if [ "${1:-}" = --version ]; then
    [ -z "$STAND_IN_VERSION" ] || echo "$STAND_IN_VERSION (Claude Code)"
    exit 0
fi
if [ "${1:-} ${2:-}" = "plugin install" ]; then echo "$3" >> "$STAND_IN_INSTALLED"; fi
if [ "${1:-} ${2:-}" = "plugin list" ]; then cat "$STAND_IN_INSTALLED" 2>/dev/null; fi
exit 0
STUB
chmod +x "$w/bin/claude"
export PATH="$w/bin:$PATH"
git -C "$src" rev-parse --git-dir >/dev/null 2>&1 || git -C "$src" init -q || fail "cannot make the checkout a repository"

why=""
run() {
    local label="$1" version="$2" says="$3" d="$w/$1" out rc n
    mkdir -p "$d/home/.claude" "$d/project" "$d/prov" || fail "cannot build fixtures"
    git init -q "$d/project" || fail "cannot make the target project"
    find "$d" -type f | LC_ALL=C sort > "$w/$label.before"
    out="$(cd "$d/project" && env HOME="$d/home" CLAUDE_CONFIG_DIR="$d/home/.claude" HIMMEL_PROVENANCE_DIR="$d/prov" \
        GIT_CONFIG_GLOBAL="$d/home/.gitconfig" STAND_IN_VERSION="$version" STAND_IN_INSTALLED="$w/$label.installed" \
        bash "$src/scripts/adopt.sh" --profile core --scope project --target "$d/project" 2>&1 </dev/null)"
    rc=$?
    find "$d" -type f | LC_ALL=C sort > "$w/$label.after"
    n="$(LC_ALL=C comm -13 "$w/$label.before" "$w/$label.after" | grep -c . || true)"
    echo "$label: adopt.sh exit $rc, files written: $n"
    [ "$rc" != 0 ] || why="$label: the install did not stop"
    [ "$n" = 0 ] || why="$label: $n files were written before the install stopped"
    if grep -q "$says" <<<"$out"; then
        echo "$label: the text says: $(grep -o "$says" <<<"$out" | head -n 1)"
    else
        why="$label: the text does not name the versions"
    fi
}

run too-old 2.1.290 'Claude Code 2\.1\.290 is too old for himmel-ops, which needs 2\.1\.295 or newer'
run no-version "" 'The version of Claude Code cannot be read, and himmel-ops needs 2\.1\.295 or newer'
[ -z "$why" ] || fail "$why"
echo "EVIDENCE-CLAIM holds"
