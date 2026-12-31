#!/usr/bin/env bash
# evidence: himmelctl t3-compact plan lists only a settled childless thread that no exclusion source names and whose repository pull requests can be read, apply with its sha deletes only that thread through the T3 CLI, and a CLI without thread delete is refused.
# not-shown: a real T3 Code build with thread delete, which upstream does not ship yet; the t3 and gh here are stubs
# not-shown: the live telemetry ingest reader; the driver supplies the covered thread ids
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

src="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-12725.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
export HOME="$w/home" HANDOVER_DIR="$w/handover"
unset T3CODE_HOME
export CP_STATE_DIR="$w/cp"
mkdir -p "$HOME/.t3/bin" "$CP_STATE_DIR" "$w/handover/u/repo/verdicts/q" "$w/bin"
echo '{"chiefs":{"c":{"threadId":"chief-named"}}}' >"$w/cp/chief-target.json"
echo 'judged thread verdict-named' >"$w/handover/u/repo/verdicts/q/v.md"
cat >"$w/bin/gh" <<'EOF'
#!/bin/sh
case "$*" in
    *--repo*down*) exit 1 ;;
    *--repo*) echo '[{"number":2,"body":"work in thread repo-named"}]' ;;
    search*) echo '[]' ;;
    *) echo '[{"number":1,"body":"work in thread pr-named"}]' ;;
esac
EOF

cat >"$HOME/.t3/bin/t3" <<'EOF'
#!/usr/bin/env node
const fs = require('fs');
const argv = process.argv.slice(2);
const file = `${__dirname}/threads.json`;
const u4 = !fs.existsSync(`${__dirname}/no-u4`);
const threads = JSON.parse(fs.readFileSync(file, 'utf8'));
if (argv.includes('--help')) console.log(argv[1] === 'list' ? '--all-projects --include-subagents' : u4 ? 'list show delete' : 'list show');
else if (argv[1] === 'list') console.log(JSON.stringify(threads));
else if (argv[1] === 'show') {
  const found = threads.find((t) => argv.includes(t.threadId));
  const name = found.threadId === 'repo-down' ? 'down' : 'checkout';
  const tree = found.threadId === 'no-repo' ? null : `${__dirname}/../../../${name}`;
  console.log(JSON.stringify({ thread: { ...found, worktreePath: tree } }));
}
else if (argv[1] === 'delete') fs.writeFileSync(file, JSON.stringify(threads.filter((t) => t.threadId !== argv.at(-1))));
EOF
chmod +x "$HOME/.t3/bin/t3" "$w/bin/gh"
export PATH="$w/bin:$PATH"
git init -q "$w/checkout" || fail "no scratch checkout"
git -C "$w/checkout" remote add origin https://github.com/other/proj.git || fail "no scratch remote"
git init -q "$w/down" || fail "no second checkout"
git -C "$w/down" remote add origin https://github.com/other/down.git || fail "no second remote"

node - "$HOME/.t3/bin/threads.json" <<'EOF'
const one = (threadId, parentThreadId = 'top') => ({ threadId, parentThreadId, relationshipToParent: parentThreadId && 'subagent', settled: true,
  settledAt: '2026-01-01T00:00:00Z', updatedAt: '2026-01-01T00:00:00Z', openPullRequestCount: 0, pendingBackgroundTasks: [], status: 'completed' });
require('fs').writeFileSync(process.argv[2], JSON.stringify([one('top', null), one('idle-leaf'), one('chief-named'), one('verdict-named'),
  one('pr-named'), one('forked'), one('the-fork', 'forked'), one('no-repo'), one('repo-down'), one('repo-named')].map((t) => (t.threadId === 'the-fork' ? { ...t, settled: false, settledAt: null } : t))));
EOF

cat >"$w/compact.js" <<'EOF'
const [lib, ...argv] = process.argv.slice(2);
const ids = () => new Set(JSON.parse(require('fs').readFileSync(`${process.env.HOME}/.t3/bin/threads.json`, 'utf8')).map((t) => t.threadId));
require(lib).run(argv, { ingest: async () => ({ live: true, covered: ids() }) }).then((rc) => { process.exitCode = rc; });
EOF
compact() { node "$w/compact.js" "$src/scripts/himmelctl/lib/t3-compact.js" "$@" 2>&1; }
left() { node -e 'console.log(JSON.parse(require("fs").readFileSync(process.argv[1], "utf8")).map((t) => t.threadId).join(" "))' "$HOME/.t3/bin/threads.json"; }
show() { sed -e "s#$w#<w>#g" -e "s#plan-[0-9TZ-]*[.]json#plan-<time>.json#g"; }

echo "== 1. plan"
planned="$(compact plan)"
plan_rc=$?
printf '%s\n' "$planned" | show
echo "   exit $plan_rc"
file="$(printf '%s\n' "$planned" | sed -n 's/^plan: //p')"
sha="$(printf '%s\n' "$planned" | sed -n 's/^sha256: //p')"
ids=""
[ -z "$file" ] || ids="$(node -e 'console.log(require(process.argv[1]).threads.map((t) => t.threadId).join(" "))' "$file")"
echo "   planned: $ids"

echo
echo "== 2. apply with the printed sha"
applied="$(compact apply --plan "$file" --confirm "$sha")"
apply_rc=$?
printf '%s\n' "$applied" | show
echo "   exit $apply_rc"
after="$(left)"
echo "   threads left: $after"

echo
echo "== 3. a CLI without thread delete"
: >"$HOME/.t3/bin/no-u4"
refused="$(compact plan)"
refused_rc=$?
printf '%s\n' "$refused" | show
echo "   exit $refused_rc"

bad=""
[ "$plan_rc" -eq 0 ] && [ "$ids" = idle-leaf ] || bad="$bad plan-wrong"
[ "$apply_rc" -eq 0 ] && [ "$after" = "top chief-named verdict-named pr-named forked the-fork no-repo repo-down repo-named" ] || bad="$bad apply-wrong"
case "$planned" in *"left out: repo-down (unverified-repo-prs)"*) ;; *) bad="$bad failed-query-not-kept" ;; esac
case "$planned" in *"left out: repo-named (named by an open PR body in its repository)"*) ;; *) bad="$bad repo-pr-not-kept" ;; esac
case "$planned" in *"left out: no-repo (unverified-repo-prs)"*) ;; *) bad="$bad unverified-repo-kept-silent" ;; esac
case "$refused_rc:$refused" in 1:*"needs t3 thread list"*) ;; *) bad="$bad no-u4-not-refused" ;; esac

echo
if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
