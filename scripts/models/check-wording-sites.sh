#!/usr/bin/env bash
# check-wording-sites.sh — a sentence that states how a model behaves needs a row
# in scripts/models/wording-sites.json, so a model or guide change re-checks it.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
tree="$ROOT"
inv=""
while [ $# -gt 0 ]; do
  case "$1" in
    --root) tree="${2:?--root needs a directory}"; shift 2 ;;
    --inventory) inv="${2:?--inventory needs a file}"; shift 2 ;;
    *) echo "usage: check-wording-sites.sh [--root <dir>] [--inventory <file>]" >&2; exit 2 ;;
  esac
done
[ -n "$inv" ] || inv="$tree/scripts/models/wording-sites.json"

# shellcheck source=../lib/current-models.sh
. "$ROOT/scripts/lib/current-models.sh" || exit 2

python3 -I - "$tree" "$inv" "$(current_models_family_regex)" <<'PY'
import hashlib, json, os, re, subprocess, sys

root, inv_path, families = sys.argv[1:4]
MODEL = re.compile(families + r'|Gemini[ -][0-9]+(\.[0-9]+)?|gemini-(helium|[0-9])')
CUE = re.compile(
    r'\b(tends? to|tends?|by default|(is|are) (more|less|better|worse|faster|slower)|(more|less) \w+ than|\w+er than'
    r'|cheaper|faster|slower|stronger|weaker|better|worse|denser'
    r'|(ends?|stops?|wraps?)( \w+)? early|stops? before|ends? (its |the )?turns?'
    r'|over-?(think|explain|engineer|trigger|use)\w*|under-?(trigger|use|think)\w*|pads?|hallucinat\w*|refus\w+|compacts'
    r'|equivalent to|roughly (equals?|matches)|defaults? to \w+ effort|default effort|always thinks|thinks? (more|less)'
    r'|context window|at (low|medium|high|xhigh|max) effort)\b|≈', re.I)
SCANNED = re.compile(r'^(docs/|scripts/|\.claude/(agents|commands)/|marketplace/plugins/[^/]+/(skills|agents|commands)/)')
SKIPPED = re.compile(r'(^|/)(fixtures?|tests?)/|^docs/tooling-catalog\.md$')

def die(msg):
    print(f'check-wording-sites: {msg}', file=sys.stderr)
    sys.exit(2)

try:
    with open(inv_path, encoding='utf-8') as fh:
        inv = json.load(fh)
    listed = {}
    for row in inv['sites']:
        listed.setdefault(row['file'], []).append(row['anchor'])
    exempt = [(r['file'], r['anchor'], r['why'], r['line_sha256']) for r in inv.get('not_claims', [])]
except (OSError, ValueError, KeyError, TypeError) as err:
    die(f'cannot read the inventory {inv_path}: {err!r}')

def matches(line, anchor, digest):
    return anchor in line and hashlib.sha256(line.encode()).hexdigest() == digest

if os.path.exists(os.path.join(root, '.git')):
    res = subprocess.run(['git', '-C', root, 'ls-files', '-z'], capture_output=True, text=True)
    if res.returncode:
        die('git ls-files failed')
    files = res.stdout.split('\0')
else:
    files = [os.path.relpath(os.path.join(d, f), root).replace(os.sep, '/')
             for d, _, names in os.walk(root) for f in names]
files = sorted(f for f in files if f.endswith('.md') and not SKIPPED.search(f)
               and (SCANNED.match(f) or os.path.basename(f) == 'CLAUDE.md'))
if not files:
    die(f'no page to scan under {root}')

bad, seen = 0, {}
for name in files:
    path = os.path.join(root, name)
    if not os.path.isfile(path):
        continue
    with open(path, encoding='utf-8', errors='replace') as fh:
        lines = fh.read().split('\n')
    seen[name] = lines
    exceptions = [(a, digest) for file, a, _, digest in exempt if file == name]
    for number, line in enumerate(lines, 1):
        covered = [(at, at + len(a)) for a in listed.get(name, []) for at in [line.find(a)] if at >= 0]
        for anchor, digest in exceptions:
            if matches(line, anchor, digest):
                at = line.index(anchor)
                covered.append((at, at + len(anchor)))
        end = 0
        for sentence in re.split(r'(?<!e\.g\.)(?<!i\.e\.)(?<=[.!?])[*_`~]*\s+', line):
            start = line.index(sentence, end)
            end = start + len(sentence)
            if any(start < b and a < end for a, b in covered):
                continue
            if MODEL.search(sentence) and CUE.search(sentence):
                print(f'{name}:{number}: unlisted model-behaviour sentence: {sentence}')
                bad += 1
                break
for name, anchor, why, digest in exempt:
    if not (anchor and why and any(matches(line, anchor, digest) for line in seen.get(name, []))):
        print(f'not_claims: stale or incomplete row for {name}: {anchor}')
        bad += 1
if bad:
    print('Add a sites[] row (scripts/models/README.md), or a not_claims row when the sentence states no behaviour.')
    sys.exit(1)
print(f'check-wording-sites: OK ({len(files)} pages)')
PY
