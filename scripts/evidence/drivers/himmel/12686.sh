#!/usr/bin/env bash
# evidence: A himmel marketplace entry in a project's shared settings file is listed once by list mode and named by the given-scopes scan on an unlisted project, projects remove leaves the file as it was, and another marketplace key lists nothing.
# not-shown: the line projects remove would print for the entry, which this change does not add; a real claude binary (https://docs.claude.com/en/docs/claude-code/plugin-marketplaces), a repo with a git remote, and macOS
# verify: fix
# mutate: scripts/himmelctl/lib/install-engine.js::add('claude-plugins-pluginSet', 'marketplace', 'himmel'
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

src="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-12686.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
w="$(cd "$w" && pwd -P)" || fail "no scratch directory"
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/u/.claude"
export HOME="$w/u" CLAUDE_CONFIG_DIR="$w/u/.claude" HIMMELCTL_CACHE_DIR="$w/cache"
export HIMMEL_PROVENANCE_DIR="$w/prov" WORKSPACE_TRUST_CONFIG="$w/u/claude.json" HANDOVER_REGISTRY="$w/u/registry.json"
export HIMMELCTL_INTERACTIVE=0 HIMMELCTL_UI_HANDOFF=0 GIT_CONFIG_GLOBAL="$w/u/.gitconfig"
git config --global user.name t
git config --global user.email t
git config --global init.defaultBranch main
noclaude=(env -u CLAUDECODE)
for v in $(compgen -e); do case "$v" in CLAUDE_CODE_*) noclaude+=(-u "$v") ;; esac; done

project() {
    mkdir -p "$w/$1/.claude"
    git -C "$w/$1" init -q || return 1
    printf '{"extraKnownMarketplaces":{"%s":{"source":{"source":"github","repo":"example/%s"}}}}\n' "$2" "$2" > "$w/$1/.claude/settings.json"
    git -C "$w/$1" add -A && git -C "$w/$1" -c core.hooksPath=/dev/null commit -q -m entry
}
rows() {
    # shellcheck disable=SC2016
    node -e '
        const { runUnwire } = require(process.argv[1]);
        const rows = runUnwire({ repoRoot: process.argv[2], projectPath: process.argv[3], refs: [], worktrees: [] }, { list: true });
        for (const r of rows) console.log(`${r.kind} ${r.key} station=${r.station}`);
    ' "$src/scripts/himmelctl/lib/install-engine.js" "$src" "$1"
}

project mine himmel || fail "setup: cannot make the project"
project theirs other || fail "setup: cannot make the control"
jq -n --arg a "$w/mine" '{projects: {($a): {}}}' > "$WORKSPACE_TRUST_CONFIG" || fail "setup: cannot write the known projects"

echo "1. list mode on a project whose shared file carries the himmel entry"
got="$(rows "$w/mine")" || fail "list mode failed"
printf '%s\n' "${got:-(no row)}"
[ "$got" = "marketplace himmel station=true" ] || fail "want one marketplace row, got: ${got:-none}"

echo "2. control: a project with another marketplace key"
got="$(rows "$w/theirs")" || fail "list mode failed on the control"
printf '%s\n' "${got:-(no row)}"
[ -z "$got" ] || fail "another marketplace key is listed: $got"

echo "3. the given-scopes scan on the unlisted project"
scan="$(node "$src/scripts/himmelctl/lib/candidates.js" findings "$src" "$w/theirs")" || fail "the scan failed"
line="$(printf '%s\n' "$scan" | jq -r 'select(.sev == "WARN") | .msg' | sed "s#$w#<w>#g")"
printf '%s\n' "${line:-(no warning)}"
case "$line" in *"unlisted project <w>/mine carries old station items"*) ;; *) fail "the scan does not name the project" ;; esac

echo "4. projects remove on it"
before="$(cat "$w/mine/.claude/settings.json")"
( cd "$w/mine" && "${noclaude[@]}" node "$src/scripts/himmelctl/bin.js" projects remove "$w/mine" ) > "$w/remove.log" 2>&1
rc=$?
sed -n "s#$w#<w>#g;1,3p" "$w/remove.log"
echo "   exit $rc"
[ "$rc" -eq 0 ] || fail "projects remove did not accept the project"
[ "$(cat "$w/mine/.claude/settings.json")" = "$before" ] || fail "projects remove changed the shared file"
echo "EVIDENCE-CLAIM holds"
