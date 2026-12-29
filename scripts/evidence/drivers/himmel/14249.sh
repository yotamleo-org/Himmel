#!/usr/bin/env bash
# evidence: with 95 pull requests of up to 100 files and no renames or copies the clash check makes at most five requests. The fixture with one rename and one 101-file change takes at most ten and names all three clashes.
# verify: fix
# mutate: scripts/handover/chief-kit/chain-push-check.sh::prs += listed['nodes']
# not-shown: GitHub itself and its limit (gh is a stand-in that answers the old and the new questions and counts one for each page); refused and cut-off lists, which test-chain-push-check.sh covers (https://docs.github.com/en/graphql)
set -u
unset PLAIN
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t

setup() { echo "setup: $1"; exit 2; }
no() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
ROOT="$(cd "${EVIDENCE_REPO:-$PWD}" && pwd -P)" || setup "no tree under test"
work="$(mktemp -d "${TMPDIR:?}/ev-14249.XXXXXX")" || setup "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$work"' EXIT
repo="$work/repo"
{ git init -q -b main "$repo" && echo base > "$repo/shared" && git -C "$repo" add shared && git -C "$repo" commit -qm base; } || setup "no fixture repository"
side() { { git -C "$repo" checkout -q -b "$1" main && echo "$1" > "$repo/shared" && git -C "$repo" commit -qam "$1"; } || setup "no branch $1"; }
side peer
PEER="$(git -C "$repo" rev-parse HEAD)" || setup "no peer head"
side mine
export PEER WORK="$work"

cat > "$work/gh" <<'PY' || setup "no stand-in gh"
#!/usr/bin/env python3
import json, os, re, sys
args, peer = sys.argv[1:], os.environ['PEER']
RENAMED, BIG, EDITED = (0, 0, 130) if os.environ.get('PLAIN') else (150, 140, 130)
prs = list(range(195, 100, -1))


def asked(n=1):
    with open(os.environ['WORK'] + '/asked', 'a') as log:
        log.write('question\n' * n)


def files(n):
    if n == RENAMED:
        return [{'filename': 'moved', 'status': 'renamed', 'previous_filename': 'shared'}]
    if n == BIG:
        return [{'filename': 'f%d' % i, 'status': 'added'} for i in range(100)] + [{'filename': 'shared', 'status': 'modified'}]
    if n == 120:
        return [{'filename': 'g%d' % i, 'status': 'added'} for i in range(100)]
    return [{'filename': 'shared' if n == EDITED else 'other', 'status': 'modified'}]


def parts(rows, size):
    return [rows[i:i + size] for i in range(0, len(rows), size)]


def node(n):
    rows = [{'path': f['filename'], 'changeType': f['status'].upper()} for f in files(n)]
    return {'number': n, 'headRefOid': peer, 'headRefName': 'b%d' % n, 'headRepository': {'nameWithOwner': 'o/r'},
            'files': {'totalCount': len(rows), 'nodes': rows[:100]}}


if args[:2] == ['repo', 'view']:
    asked()
    print('o/r')
elif args[:2] == ['api', 'graphql']:
    pages = parts(prs, int(re.search(r'pullRequests\([^)]*first:([0-9]+)', ' '.join(args))[1]))
    asked(len(pages))
    print(json.dumps([{'data': {'repository': {'pullRequests': {'pageInfo': {'hasNextPage': i + 1 < len(pages), 'endCursor': 'c'},
                                                              'nodes': [node(n) for n in page]}}}} for i, page in enumerate(pages)]))
elif args[1].startswith('repos/o/r/pulls?'):
    asked()
    print(json.dumps([[{'number': n, 'head': {'sha': peer, 'ref': 'b%d' % n, 'repo': {'full_name': 'o/r'}}} for n in prs]]))
elif args[1].endswith('/files?per_page=100'):
    pages = parts(files(int(args[1].split('/')[4])), 100)
    asked(len(pages))
    print(json.dumps(pages))
elif args[2:] == ['--jq', '.head.sha']:
    asked()
    print(peer)
else:
    sys.exit('unexpected question: %r' % args)
PY
chmod +x "$work/gh" || setup "no stand-in gh"

run() {
    : > "$work/asked"
    kit="$ROOT/scripts/handover/chief-kit"
    out="$(GH_CMD="$work/gh" bash "$kit/chain-push-check.sh" --repo-dir "$repo" --base main 2>&1)"
    rc=$?
    n="$(wc -l < "$work/asked" | tr -d ' ')"
}
run
echo "clashes named: $(sed -n 's/^CONFLICT \([0-9]*\) .*/\1/p' <<<"$out" | tr '\n' ' ')(want 150 140 130), exit $rc (want 1)"
sed -n 's/^PEERS/pull requests:/p' <<<"$out" | tr '=' ' '
[ "$(sed -n 's/^CONFLICT \([0-9]*\) .*/\1/p' <<<"$out" | tr '\n' ' ')" = "150 140 130 " ] && [ "$rc" = 1 ] || no "a clash is missing"
grep -qx 'PEERS checked=95 skipped=0 conflicting=3' <<<"$out" || no "not every pull request was checked"
echo "questions including the rename and the 101-file change: $n (want at most 10)"
[ "$n" -le 10 ] || no "the mixed list took $n questions"

export PLAIN=1
run
echo "questions for 95 open pull requests of up to 100 files, none renamed: $n (want at most 5)"
[ "$rc" = 1 ] && [ "$(sed -n 's/^CONFLICT \([0-9]*\) .*/\1/p' <<<"$out")" = 130 ] || no "expected only clash 130 in the plain list"
grep -qx 'PEERS checked=95 skipped=0 conflicting=1' <<<"$out" || no "the plain peer count is wrong"
[ "$n" -le 5 ] || no "the check asked $n questions"
echo "EVIDENCE-CLAIM holds"
