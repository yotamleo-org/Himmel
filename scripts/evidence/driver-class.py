"""Print `safety|plain<TAB>driver<TAB>reason` for every proof driver of the tree in argv[1].

A driver is a safety proof when the file it breaks (`# mutate:`) matches a rule of the
trust list (argv[2], else the tree's own) or lies in a hook or guardrail folder, when it
names none, or when the path cannot be normalised. Any error exits non-zero."""
import glob
import posixpath
import re
import sys

root = sys.argv[1]
source = sys.argv[2] if len(sys.argv) > 2 else root + '/scripts/ci/ci-trust-paths.txt'
patterns = [x for x in open(source).read().split('\n') if x.strip() and not x.startswith('#')]
if not patterns or any('[[:' in x for x in patterns):
    sys.exit('driver-class: the trust list is empty or holds a pattern Python reads differently')
rules = [re.compile(x) for x in patterns]
rules.append(re.compile(r'^(scripts/(hooks|guardrails)|marketplace/plugins/[^/]+/hooks)/|^templates/(.*/)?(hooks|guardrails)/'))


def safe(value):
    path = value.split(':', 1)[0].strip()
    if not re.fullmatch(r'[A-Za-z0-9_./-]+', path) or path.startswith('/') or '..' in path.split('/'):
        return True
    path = posixpath.normpath(path)
    return any(r.search(path) for r in rules)


for driver in sorted(x[len(root) + 1:] for x in glob.glob(glob.escape(root) + '/scripts/evidence/drivers/*/*.sh')):
    text = open(root + '/' + driver, encoding='utf-8', errors='replace').read()
    broken = re.findall(r'^# mutate:[ \t]*([^\r\n]*)', text, re.M)
    if not broken:
        print('safety', driver, 'names no file it breaks', sep='\t')
    else:
        print('safety' if any(map(safe, broken)) else 'plain', driver, broken[0], sep='\t')
