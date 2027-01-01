#!/usr/bin/env bash
# Promise: Reject missing or unreadable lists and permission-request entries that can't refuse in Codex's form.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)" || exit 1
command -v node >/dev/null 2>&1 || { echo "FAIL - node is missing"; exit 1; }
command -v python3 >/dev/null 2>&1 || { echo "FAIL - python3 is missing"; exit 1; }

pass=0; fail=0
ok()  { pass=$((pass+1)); printf '  ok   %s\n' "$1"; }
bad() { fail=$((fail+1)); printf '  FAIL %s\n' "$1"; }

. "$ROOT/scripts/lib/prim.sh" || exit 1
T="$(tmpdir)" || exit 1
trap 'rm -rf "$T"' EXIT

cat > "$T/lists.py" <<'PY'
import json, os, re, subprocess, sys
from pathlib import Path
try:
    import tomllib
except ImportError:
    try:
        import tomli as tomllib
    except ImportError:
        sys.exit('Python 3.11+ or a system installation of tomli is required to read TOML')

root = Path(sys.argv[1])
plugin_set = 'scripts/codex/himmel-plugin-set.conf'
problems = []

def read(rel):
    return (root / rel).read_text(encoding='utf-8')

def unreadable(rel, reason):
    problems.append(f'UNREADABLE {rel}: {reason}')

plugins = {'himmel-ops', 'himmel-guard'}
try:
    config = read(plugin_set)
    for key in ('default', 'all-extra'):
        row = re.search(rf'^{key}:[ \t]*(.+)$', config, re.M)
        if not row:
            raise ValueError(f'no {key} row')
        for name in row[1].split():
            if not re.fullmatch(r'[a-zA-Z0-9_][a-zA-Z0-9_.-]*', name):
                raise ValueError('invalid plugin name')
            plugins.add(name)
except (OSError, ValueError) as error:
    unreadable(plugin_set, error)

lists = {'project': '.codex/hooks.json'}
optional = {'handover', 'luna-correlate'}
for name in sorted(plugins):
    folder = f'marketplace/plugins/{name}'
    rel = f'{folder}/hooks/hooks.json'
    if name not in optional or (root / rel).exists() or (root / rel).is_symlink():
        lists[name] = rel
    manifest = f'{folder}/.claude-plugin/plugin.json'
    try:
        data = json.loads(read(manifest))
        if not isinstance(data, dict) or 'hooks' in data:
            unreadable(manifest, 'expected a plugin object without inline hooks')
    except (OSError, ValueError) as error:
        unreadable(manifest, error)

for rel in ('.codex/config.toml', 'scripts/codex/codex-requirements.toml'):
    try:
        if 'hooks' in tomllib.loads(read(rel)):
            unreadable(rel, 'contains a separate hook list')
    except FileNotFoundError:
        pass
    except (OSError, ValueError) as error:
        unreadable(rel, error)

entry = re.compile(r'''sh -c 'r=\$\(git rev-parse --show-toplevel 2>/dev/null\) && \[ -f "\$r/\.codex/run-hook\.sh" \] \|\| '''
    r'''\{ printf "%s\\n" "((?:[^"\\$`']|\\")*)"; exit 0; \}; exec bash "\$r/\.codex/run-hook\.sh" "\$@"' '''
    r'''run-hook\.sh --permission-request (?:--(?:no-)?sandbox )?[A-Za-z0-9][A-Za-z0-9._-]*(?:\+[A-Za-z0-9][A-Za-z0-9._-]*)*''')

def refuses(text):
    try:
        answer = json.loads(text)
    except ValueError:
        return False
    made = Path(__file__).parent / 'answer.json'
    made.write_text(text, encoding='utf-8')
    if subprocess.run(['node', *os.environ['ANSWER_CHECK'].split('\n'), str(made)], capture_output=True).returncode:
        return False
    answer = answer.get('hookSpecificOutput') or {}
    return answer.get('hookEventName') == 'PermissionRequest' and (answer.get('decision') or {}).get('behavior') == 'deny'

def inspect(command, rel, permission):
    if not isinstance(command, str) or not command.strip():
        raise ValueError('missing command')
    # Check literal words even inside quoted commands, without running a shell.
    text = re.sub(r'\\\n|[\\\'"]', '', command)
    option = '--permission-request' in re.split(r'[\s;&|()<>]+', text)
    if option and not permission:
        problems.append(f'WRONG-OPTION {rel}: --permission-request on another event')
    if permission:
        form = entry.fullmatch(command)
        if not form:
            problems.append(f'OTHER-FORM {rel}: a permission request that is not started in the one known form')
        elif not refuses(form[1].replace('\\"', '"')):
            problems.append(f"NO-FALLBACK {rel}: no refusal in Codex's form without a checkout")

count = 0
for rel in lists.values():
    try:
        events = json.loads(read(rel))['hooks']
        if not isinstance(events, dict):
            raise ValueError('no hooks object')
        for event, blocks in events.items():
            permission = bool(re.fullmatch('permission_?request', event, re.I))
            if not isinstance(blocks, list):
                raise ValueError('expected a list of matchers')
            for block in blocks:
                if not isinstance(block, dict) or not isinstance(block.get('matcher', ''), str):
                    raise ValueError('expected a matcher string')
                if not isinstance(block['hooks'], list):
                    raise ValueError('expected a list of hooks')
                for hook in block['hooks']:
                    if hook['type'] != 'command':
                        raise ValueError('unsupported hook type')
                    inspect(hook['command'], rel, permission)
                    count += 1
    except (OSError, ValueError, KeyError, TypeError) as error:
        unreadable(rel, error)

if problems:
    print(*problems, sep='\n')
    sys.exit(1)
if len(sys.argv) > 2:
    for name in lists:
        print(name, 'none' if name in optional else 'UNREADABLE')
else:
    print(f'{len(lists)} lists, {count} entries')
PY

export ANSWER_CHECK="$ROOT/scripts/himmel/testlib-schema-lite.mjs
$ROOT/scripts/hooks/fixtures/codex-hook-schemas/permission-request.command.output.schema.json"

cat > "$T/copy.js" <<'JS'
const fs = require('fs'), path = require('path');
const [root, copy, edit] = process.argv.slice(2);
const take = (rel) => {
  if (!fs.existsSync(path.join(root, rel))) return;
  fs.mkdirSync(path.dirname(path.join(copy, rel)), { recursive: true });
  fs.copyFileSync(path.join(root, rel), path.join(copy, rel));
};
['.codex/hooks.json', '.codex/config.toml', 'scripts/codex/himmel-plugin-set.conf', 'scripts/codex/codex-requirements.toml'].forEach(take);
for (const p of fs.readdirSync(path.join(root, 'marketplace/plugins')))
  ['hooks/hooks.json', '.claude-plugin/plugin.json'].forEach((f) => take(`marketplace/plugins/${p}/${f}`));
const at = (rel) => path.join(copy, rel);
const list = (p) => (p === 'project' ? '.codex/hooks.json' : `marketplace/plugins/${p}/hooks/hooks.json`);
const change = (rel, fn) => {
  const doc = JSON.parse(fs.readFileSync(at(rel), 'utf8'));
  fn(doc);
  fs.writeFileSync(at(rel), JSON.stringify(doc));
};
const add = (p, event, command) =>
  change(list(p), (doc) => { (doc.hooks[event] ??= []).push({ hooks: [{ type: 'command', command }] }); });
const refusal = { hookSpecificOutput: { hookEventName: 'PermissionRequest', decision: { behavior: 'deny', message: 'no checkout' } } };
const ask = (p, args, answer = refusal, rest = '; exit 0') => add(p, 'PermissionRequest',
  `sh -c 'r=$(git rev-parse --show-toplevel 2>/dev/null) && [ -f "$r/.codex/run-hook.sh" ] || { printf "%s\\n" "${JSON.stringify(answer).replaceAll('"', '\\"')}"${rest}; }; exec bash "$r/.codex/run-hook.sh" "$@"' run-hook.sh ${args}`);
new Function('fs', 'at', 'list', 'change', 'add', 'ask', 'refusal', edit)(fs, at, list, change, add, ask, refusal);
JS

echo "== hook lists Codex loads =="

if out="$(python3 -I "$T/lists.py" "$ROOT")"; then ok "today's lists: $out"
else bad "today's lists: $out"; fi

only_problem_in_copy() {
  local kind="$1" label="$2" edit="$3" out rc
  rm -rf "$T/copy"
  node "$T/copy.js" "$ROOT" "$T/copy" "$edit" || { bad "$label: the copy could not be made"; return; }
  out="$(python3 -I "$T/lists.py" "$T/copy")"; rc=$?
  case "$kind:$rc:$out" in
    *$'\n'*) bad "$label (rc=$rc, more than one problem: $out)" ;;
    none:0:*|"$kind:1:$kind "*) ok "$label" ;;
    *) bad "$label (rc=$rc, $out)" ;;
  esac
}

only_problem_in_copy none "an unchanged copy passes" ''
python3 -I "$T/lists.py" "$ROOT" --names > "$T/names" || exit 1
while read -r p missing; do
  only_problem_in_copy none "a permission request in the list of $p, with option and fallback" "ask('$p', '--permission-request a.sh')"
  only_problem_in_copy OTHER-FORM "a permission request in the list of $p needs the option" "ask('$p', 'a.sh')"
  only_problem_in_copy NO-FALLBACK "a permission request in the list of $p needs its fallback" "ask('$p', '--permission-request a.sh', {})"
  only_problem_in_copy "$missing" "a missing list of $p gives $missing" "fs.rmSync(at(list('$p')))"
done < "$T/names"
only_problem_in_copy UNREADABLE "a list that is not JSON is refused" "fs.writeFileSync(at(list('himmel-ops')), '{')"
only_problem_in_copy UNREADABLE "a list without a hooks object is refused" "fs.writeFileSync(at(list('himmel-ops')), '{}')"
only_problem_in_copy UNREADABLE "a missing plugin set is refused" "fs.rmSync(at('scripts/codex/himmel-plugin-set.conf'))"
only_problem_in_copy UNREADABLE "a hook list named in a plugin's manifest is refused" "change('marketplace/plugins/himmel-ops/.claude-plugin/plugin.json', (doc) => { doc.hooks = './more.json'; })"
only_problem_in_copy UNREADABLE "a hook list in the project's config.toml is refused" "fs.writeFileSync(at('.codex/config.toml'), '[[hooks.PermissionRequest]]')"
only_problem_in_copy UNREADABLE "a quoted TOML table name is read" "fs.writeFileSync(at('.codex/config.toml'), '[[\"hooks\".PermissionRequest]]')"
only_problem_in_copy none "a table name in a TOML string is text" "fs.writeFileSync(at('.codex/config.toml'), 'note = \"\"\"\\n[[hooks.PreToolUse]]\\n\"\"\"')"
only_problem_in_copy UNREADABLE "a command entry needs a command" "add('project', 'PreToolUse', undefined)"
only_problem_in_copy UNREADABLE "a matcher must be text" "change(list('project'), doc => { doc.hooks.PreToolUse = [{matcher:123,hooks:[]}]; })"
only_problem_in_copy none "an optional plugin can supply a list" "const f = at(list('handover')); fs.mkdirSync(at('marketplace/plugins/handover/hooks'), {recursive:true}); fs.writeFileSync(f, JSON.stringify({hooks:{}}))"
only_problem_in_copy UNREADABLE "a supplied optional list is read" "fs.mkdirSync(at('marketplace/plugins/handover/hooks'), {recursive:true}); fs.writeFileSync(at(list('handover')), '{')"
only_problem_in_copy UNREADABLE "a broken optional link is unreadable" "const f = at(list('handover')); fs.mkdirSync(at('marketplace/plugins/handover/hooks'), {recursive:true}); fs.rmSync(f, {force:true}); fs.symlinkSync('missing.json', f)"
only_problem_in_copy none "unselected plugins are ignored" "const f = at('scripts/codex/himmel-plugin-set.conf'); fs.writeFileSync(f, fs.readFileSync(f, 'utf8').replace(/\\blean-skills\\b/g, '')); fs.rmSync(at(list('lean-skills')), {force:true})"

only_problem_in_copy WRONG-OPTION "--permission-request on a tool call is refused" "add('project', 'PreToolUse', 'run-hook.sh --permission-request a.sh')"
only_problem_in_copy WRONG-OPTION "a continued command receives the same check" "add('project', 'PreToolUse', 'run-hook.sh --lifecycle ' + String.fromCharCode(92, 10) + ' --permission-request a.sh')"
only_problem_in_copy WRONG-OPTION "a login shell receives the same check" "add('project', 'PreToolUse', \"bash -lc 'run-hook.sh --lifecycle --permission-request a.sh'\")"

only_problem_in_copy NO-FALLBACK "a tool call's fallback does not count for a permission request" "ask('project', '--permission-request a.sh', {decision:'block',reason:'x'})"
only_problem_in_copy NO-FALLBACK "a message that is no text does not count" "ask('project', '--permission-request a.sh', {hookSpecificOutput:{hookEventName:'PermissionRequest',decision:{behavior:'deny',message:7}}})"
only_problem_in_copy none "a fallback in another order counts" "ask('project', '--permission-request a.sh', {hookSpecificOutput:{decision:{message:'x',behavior:'deny'},hookEventName:'PermissionRequest'}})"
only_problem_in_copy OTHER-FORM "the option behind the name of the check does not reach the adapter" "ask('project', 'a.sh --permission-request')"

only_problem_in_copy OTHER-FORM "the option of a session start beside it is refused" "ask('project', '--lifecycle --permission-request a.sh')"
only_problem_in_copy OTHER-FORM "a fallback that ends with an error is refused" "ask('project', '--permission-request a.sh', refusal, '; exit 1')"
only_problem_in_copy OTHER-FORM "a command of another form is refused and not started" "add('project', 'PermissionRequest', 'touch $T/started')"
if [ ! -e "$T/started" ]; then ok "the test starts no command of a list"; else bad "the test starts no command of a list"; fi

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
