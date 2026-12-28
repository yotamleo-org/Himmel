#!/usr/bin/env bash
# Promise: A missing, unreadable or incompatible Codex hook list fails the check
# before an unsupported entry can reach a session.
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
import json, re, shlex, sys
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
adapter = '.codex/codex-hook-adapter.sh'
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

alone = set()
try:
    arms = re.findall(r'^[ \t]*((?:\*:[\w.-]+\.sh\s*\|\s*)*\*:[\w.-]+\.sh)\s*\)\s*;;', read(adapter), re.M)
    if not arms:
        raise ValueError('standalone checks not found')
    alone = {part.strip()[2:] for arm in arms for part in arm.split('|')}
except (OSError, ValueError) as error:
    unreadable(adapter, error)

def inspect(command, rel):
    if not isinstance(command, str) or not command.strip():
        raise ValueError('missing command')
    # shlex preserves escaped newlines. The shell joins lines before splitting words.
    def join_lines(match):
        if match[0].startswith("'"):
            return match[0]
        return re.sub(r'\\(.)', lambda m: '' if m[1] == '\n' else m[0], match[0], flags=re.S)

    command = re.sub(r"""'[^']*'|"(?:[^"\\]|\\.)*"|\\.""", join_lines, command, flags=re.S)
    lexer = shlex.shlex(command, posix=True, punctuation_chars='();&|<>\n')
    lexer.whitespace_split = True
    lexer.commenters = ''
    lexer.whitespace = ' \t\r'
    words = []
    for token in lexer:
        if re.fullmatch(r'[;&|()\n]+', token):
            inspect_words(words, rel)
            words = []
        else:
            words.append(token)
    inspect_words(words, rel)

def inspect_words(words, rel):
    for pos, word in enumerate(words):
        if word.split('/')[-1] in ('sh', 'bash', 'zsh', 'dash', 'ksh'):
            for idx in range(pos + 1, len(words) - 1):
                if not words[idx].startswith('-'):
                    break
                if re.fullmatch(r'-[a-zA-Z]*c[a-zA-Z]*', words[idx]):
                    inspect(words[idx + 1], rel)
                    words[idx + 1] = ''
                    break
    if '--permission-request' in words and '--lifecycle' in words:
        problems.append(f'BOTH-FLAGS {rel}: incompatible event flags')
    for word in words:
        chain = word.split('+')
        if len(chain) > 1 and alone.intersection(part.split('/')[-1] for part in chain):
            problems.append(f'NOT-ALONE {rel}: a standalone check is in a chain')

count = 0
for rel in lists.values():
    try:
        events = json.loads(read(rel))['hooks']
        if not isinstance(events, dict):
            raise ValueError('no hooks object')
        for event, blocks in events.items():
            if re.fullmatch('permission_?request', event, re.I):
                problems.append(f'PERMISSION-ENTRY {rel}: {event}')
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
                    inspect(hook['command'], rel)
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

cat > "$T/copy.js" <<'JS'
const fs = require('fs'), path = require('path');
const [root, copy, edit] = process.argv.slice(2);
const take = (rel) => {
  if (!fs.existsSync(path.join(root, rel))) return;
  fs.mkdirSync(path.dirname(path.join(copy, rel)), { recursive: true });
  fs.copyFileSync(path.join(root, rel), path.join(copy, rel));
};
['.codex/hooks.json', '.codex/codex-hook-adapter.sh', '.codex/config.toml', 'scripts/codex/himmel-plugin-set.conf', 'scripts/codex/codex-requirements.toml'].forEach(take);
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
new Function('fs', 'at', 'list', 'change', 'add', edit)(fs, at, list, change, add);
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
  only_problem_in_copy PERMISSION-ENTRY "a permission request in the list of $p is refused" "add('$p', 'PermissionRequest', 'true')"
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

only_problem_in_copy none "spaces between case patterns are accepted" "const f = at('.codex/codex-hook-adapter.sh'); fs.writeFileSync(f, fs.readFileSync(f, 'utf8').replace('.sh|*:', '.sh | *:'))"
only_problem_in_copy NOT-ALONE "a second case arm is read" "const f = at('.codex/codex-hook-adapter.sh'); fs.writeFileSync(f, fs.readFileSync(f, 'utf8').replace('.sh|*:', '.sh) ;;\\n    *:')); add('project', 'PreToolUse', 'run-hook.sh guard-worker-context-handoff.sh+other.sh')"
for name in auto-arm-on-cap.sh guard-worker-context-handoff.sh; do
  only_problem_in_copy NOT-ALONE "$name in a login shell is read" "add('project', 'PreToolUse', \"bash -lc 'run-hook.sh $name+block-read-secrets.sh'\")"
  only_problem_in_copy NOT-ALONE "$name in a shell command is read" "add('project', 'PreToolUse', \"sh -c 'run-hook.sh --sandbox $name+block-read-secrets.sh'\")"
  only_problem_in_copy NOT-ALONE "$name in a quoted argument is read" "add('project', 'PreToolUse', 'run-hook.sh --sandbox \"$name\"+block-read-secrets.sh')"
  only_problem_in_copy none "$name alone in an entry passes" "add('project', 'PreToolUse', 'run-hook.sh --sandbox $name')"
  only_problem_in_copy NOT-ALONE "$name before another check is refused" "add('project', 'PreToolUse', 'run-hook.sh --sandbox $name+block-read-secrets.sh')"
  only_problem_in_copy NOT-ALONE "$name after another check is refused" "add('himmel-ops', 'PreToolUse', 'run-hook.sh --sandbox block-read-secrets.sh+$name')"
done

only_problem_in_copy none "--permission-request without --lifecycle passes" "add('project', 'PreToolUse', 'run-hook.sh --permission-request a.sh')"
only_problem_in_copy BOTH-FLAGS "--permission-request with --lifecycle is refused" "add('project', 'PreToolUse', 'run-hook.sh --lifecycle --sandbox --permission-request a.sh')"
only_problem_in_copy BOTH-FLAGS "a continued command keeps both flags" "add('project', 'PreToolUse', 'run-hook.sh --lifecycle ' + String.fromCharCode(92, 10) + ' --permission-request a.sh')"
only_problem_in_copy BOTH-FLAGS "a login shell receives the same check" "add('project', 'PreToolUse', \"bash -lc 'run-hook.sh --lifecycle --permission-request a.sh'\")"
only_problem_in_copy none "separate commands have independent flags" "add('project', 'PreToolUse', \"sh -c 'run-hook.sh --lifecycle a.sh; run-hook.sh --permission-request b.sh'\")"

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
