#!/usr/bin/env bash
# Promise: docs/what-holds-for-your-agent.md and docs/every-guardrail.md give each agent the checks that a real install into a project gives it, no more and no fewer
# selector: names docs/what-holds-for-your-agent.md docs/every-guardrail.md scripts/guardrails/checks.json scripts/docs/gen-checks-pages.mjs scripts/adopt.sh scripts/lib/wire-pretooluse-hooks.sh scripts/precommit-packs/run.sh marketplace/plugins/himmel-ops/hooks/hooks.json docs/setup/settings-template.json
# Usage: bash scripts/docs/test-checks-pages-installed.sh
set -u
# shellcheck source=../tests/testlib-adopt-sequences.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../tests/testlib-adopt-sequences.sh"
LIST="$R/scripts/guardrails/checks.json"
fails=0
ok() { echo "ok   $1"; }
bad() { fails=$((fails + 1)); echo "FAIL $1"; [ -z "${2:-}" ] || printf '     %s\n' "$2"; }

if out=$(node "$R/scripts/docs/gen-checks-pages.mjs" --check 2>&1); then ok 'both pages say what the list says'; else bad 'both pages say what the list says' "$out"; fi

X="$TMP/install"
if ! mkdir "$X" || ! new_fixture "$X"; then fail 'the project for the install could not be made'; fi
P="$X/home/proj"
rm "$P/.git/hooks/pre-commit"
printf '#!/bin/sh\nexit 0\n' > "$X/bin/codex"
cp "$X/bin/codex" "$X/bin/npm"
chmod 755 "$X/bin/codex" "$X/bin/npm"
ln -s "$REALNODE" "$X/bin/node"
if ! (fixture_env; cd "$P" && bash "$R/scripts/adopt.sh" --profile core --scope project --target "$P" </dev/null) > "$X/out" 2>&1; then
  tail -n 8 "$X/out"
  fail 'the install did not work'
fi

IFS= read -r -d '' COMPARE <<'EOF'
import { existsSync, readFileSync } from 'node:fs';
import { join } from 'node:path';
const [root, project, file] = process.argv.slice(1);
const read = (dir, path) => (existsSync(join(dir, path)) ? JSON.parse(readFileSync(join(dir, path), 'utf8')) : {});
const say = (name, wrong) => console.log(wrong.length ? `FAIL ${name}: ${wrong.join(', ')}` : `ok   ${name}`);
const checks = JSON.parse(readFileSync(file, 'utf8')).checks.filter((c) => c.audience === 'everybody');

const settings = ['.claude/settings.json', '.claude/settings.local.json'].map((f) => read(project, f));
const plugins = settings.flatMap((s) => Object.entries(s.enabledPlugins ?? {}).filter(([, on]) => on).map(([id]) => id.split('@')[0]));
const ofPlugins = plugins.flatMap((p) => Object.values(read(root, `marketplace/plugins/${p}/hooks/hooks.json`).hooks ?? {}))
  .flatMap((stanzas) => stanzas.flatMap((s) => s.hooks.map((h) => h.command)))
  .map((command) => command.replace(/--himmel-scope (--optional )?"[^"]*"/g, ''));
const started = {
  claude: JSON.stringify([settings.map((s) => s.hooks), ofPlugins]),
  codex: JSON.stringify(read(project, '.codex/hooks.json')),
  antigravity: JSON.stringify(read(project, '.agents/hooks.json')),
};
const names = (text, c) => c.members.some((m) => text.includes(m.replace(/\.sh$/, '')));
const starts = (agent, c) => names(started[agent], c);
const holds = (c, agent) => ['yes', 'partly'].includes(c.agents[agent]);
const canBeAdded = {
  claude: (c) => c.default === 'off',
  codex: (c) => names(JSON.stringify(ofPlugins), c),
  antigravity: () => false,
};
const atCall = checks.filter((c) => c.members.length);
say('the install sets up checks for Claude and Codex', ['claude', 'codex'].filter((a) => !atCall.some((c) => starts(a, c))));
for (const agent of Object.keys(started)) {
  const given = (c) => starts(agent, c) && c.default === 'on' && (agent === 'claude' || c.stops);
  say(`${agent}: a check that the pages promise is set up`, atCall.filter((c) => holds(c, agent) && !given(c)).map((c) => c.id));
  say(`${agent}: a check that is set up stands on the pages`, atCall.filter((c) => given(c) && !holds(c, agent)).map((c) => c.id));
  say(`${agent}: a check that is not set up is "if switched on" where you can add it, else "no"`, atCall
    .filter((c) => !given(c) && !holds(c, agent) && c.agents[agent] !== (canBeAdded[agent](c) ? 'if-switched-on' : 'no')).map((c) => c.id));
}
say('grok: what the pages promise is among the checks of Claude Code, which it reads', atCall
  .filter((c) => c.agents.grok !== 'no' && !(c.agents.grok === 'with-full-access' && starts('claude', c))).map((c) => c.id));

const packs = readFileSync(join(root, 'scripts/precommit-packs/run.sh'), 'utf8').match(/cfg HIMMEL_PACKS packs packs (\S+?)\)/)?.[1].split(',') ?? [];
say('the install sets up the git hooks', [
  ...['pre-commit', 'commit-msg', 'pre-push'].filter((h) => !existsSync(join(project, '.git/hooks', h))),
  ...(packs.length ? [] : ['no default pack found']),
]);
const word = (c) => (!c.switch?.value || packs.includes(c.switch.value) ? 'yes' : 'if-switched-on');
say('a git hook holds for every agent, at once or after you switch its pack on', checks
  .filter((c) => !c.members.length && Object.values(c.agents).some((w) => w !== word(c))).map((c) => c.id));
EOF
compare() { node --input-type=module -e "$COMPARE" "$R" "$P" "$1" 2>&1; }

out=$(compare "$LIST")
printf '%s\n' "$out"
fails=$((fails + $(printf '%s\n' "$out" | grep -c '^FAIL ')))
case "$out" in *'a git hook holds for every agent'*) ;; *) bad 'the comparison reached its end' ;; esac

red() {
  node -e "const f=require('fs'),d=JSON.parse(f.readFileSync(process.argv[1],'utf8')),c=(id)=>d.checks.find((c)=>c.id===id).agents;$2;f.writeFileSync(process.argv[2],JSON.stringify(d))" "$LIST" "$TMP/wrong.json"
  case "$(compare "$TMP/wrong.json")" in
    *"FAIL $3"*) ok "noticed: $1" ;;
    *) bad "noticed: $1" ;;
  esac
}
red 'the merge check missing for Codex' "c('no-open-findings').codex='no'" 'codex: a check that is set up stands on the pages: no-open-findings'
red 'a plugin check promised for Codex' "c('private-folders').codex='partly'" 'codex: a check that the pages promise is set up: private-folders'
red 'a check promised for Gemini' "c('no-key-in-web-search').antigravity='yes'" 'antigravity: a check that the pages promise is set up: no-key-in-web-search'
red 'another word than "no" for Gemini' "c('no-key-in-web-search').antigravity='if-switched-on'" 'antigravity: a check that is not set up is "if switched on" where you can add it, else "no": no-key-in-web-search'
red 'a check promised for Grok that Claude Code does not have' "c('no-key-in-web-search').grok='with-full-access'" 'grok: what the pages promise is among the checks of Claude Code, which it reads: no-key-in-web-search'
red 'a commit check missing for Grok' "c('commit-text').grok='no'" 'a git hook holds for every agent, at once or after you switch its pack on: commit-text'

[ "$fails" -eq 0 ] || { echo "test-checks-pages-installed: $fails failed"; exit 1; }
echo 'test-checks-pages-installed: all passed'
