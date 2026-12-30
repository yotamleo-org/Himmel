#!/usr/bin/env bash
# scripts/upstreams/resync-fork.sh — mechanically audit (and, on request,
# push) a rebase of a TRUE FORK's delta onto a newer upstream base.
#
# Seams: RESYNC_GIT_BASE (default https://github.com), RESYNC_WORK_DIR
set -uo pipefail

SELF_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
REPO_ROOT="${DRIFT_REPO_ROOT:-$(cd "$SELF_DIR/../.." && pwd)}"
REGISTRY="${DRIFT_REGISTRY:-$REPO_ROOT/scripts/upstreams.json}"

usage() {
  echo "usage: resync-fork.sh <name> [--target <ref>] [--dry-run] [--push]" >&2
  echo "       resync-fork.sh --sync <owner/repo> [--dry-run]   (automatic fork sync, never a PR)" >&2
  echo "  <name>     a tag_release/base entry in scripts/upstreams.json that declares a 'fork' block" >&2
  echo "  --target   upstream ref to rebase onto (default: latest stable tag)" >&2
  echo "  --dry-run  run the audit, never push (even with --push)" >&2
  echo "  --push     push the rebased branch to fork_repo when clean + additive" >&2
  echo "  exit: 0 clean+additive | 1 already on target | 2 usage/registry/refs" >&2
  echo "        | 3 SKIP no fork block | 4 conflicted/non-additive or pin-literal (PIN_FILE_MISSING/PIN_NOT_FOUND/PIN_AMBIGUOUS)" >&2
  echo "  --sync exit: 0 synced | 1 already contains upstream | 2 usage/unregistered/refs/clone/fetch/gh/push/rebase failure | 3 use-upstream | 4 conflicted" >&2
}

NAME=""
SYNC=0
TARGET=""
DRY_RUN=0
PUSH=0
while [ $# -gt 0 ]; do
  case "$1" in
    --target)
      if [ $# -lt 2 ]; then
        echo "resync-fork: --target requires a value" >&2
        usage; exit 2
      fi
      TARGET="$2"; shift 2 ;;
    --target=*) TARGET="${1#--target=}"; shift ;;
    --dry-run) DRY_RUN=1; shift ;;
    --push)    PUSH=1; shift ;;
    --sync)    SYNC=1; shift ;;
    -h|--help) usage; exit 2 ;;
    -*) echo "resync-fork: unknown flag '$1'" >&2; usage; exit 2 ;;
    *)
      if [ -z "$NAME" ]; then
        NAME="$1"
      else
        echo "resync-fork: unexpected extra argument '$1'" >&2
        usage; exit 2
      fi
      shift ;;
  esac
done

if [ -z "$NAME" ]; then
  usage
  exit 2
fi

sync_fork() {
  local nwo="$1" reg="$REPO_ROOT/scripts/guardrails/himmel-adapters.json"
  local row upstream branch base dir def updef ahead behind old conflicted rebase_out
  if ! [[ "$nwo" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || [[ "$nwo" == *..* ]]; then
    echo "resync-fork: --sync needs <owner/repo>, got '$nwo'" >&2; return 2
  fi
  row=$(jq -r --arg n "$nwo" '.[] | select((.nwo | ascii_downcase) == ($n | ascii_downcase) and .upstream != null) | "\(.upstream) \(.himmel_branch)"' "$reg" 2>/dev/null)
  if [ -z "$row" ]; then
    echo "resync-fork: $nwo is not a registered fork with an upstream ($reg)" >&2; return 2
  fi
  upstream="${row%% *}"; branch="${row#* }"
  base="${RESYNC_GIT_BASE:-https://github.com}"
  dir="${RESYNC_WORK_DIR:-$HOME/.himmel/fork-resync}/sync-${nwo%%/*}--${nwo#*/}"
  rm -rf "$dir"; mkdir -p "$(dirname "$dir")"
  git clone -q --origin fork "$base/$nwo.git" "$dir" || { echo "resync-fork: cannot clone $nwo" >&2; return 2; }
  git -C "$dir" remote add upstream "$base/$upstream.git"
  git -C "$dir" fetch -q upstream || { echo "resync-fork: cannot fetch $upstream" >&2; return 2; }
  git -C "$dir" remote set-head fork -a >/dev/null 2>&1
  git -C "$dir" remote set-head upstream -a >/dev/null 2>&1
  def=$(git -C "$dir" symbolic-ref --short refs/remotes/fork/HEAD 2>/dev/null); def="${def#fork/}"
  updef=$(git -C "$dir" symbolic-ref --short refs/remotes/upstream/HEAD 2>/dev/null); updef="${updef#upstream/}"
  if [ -z "$def" ] || [ -z "$updef" ] || ! git -C "$dir" rev-parse -q --verify "refs/remotes/fork/$branch" >/dev/null; then
    echo "resync-fork: cannot resolve the default branches or fork/$branch of $nwo" >&2; return 2
  fi
  ahead=$(git -C "$dir" rev-list --count "upstream/$updef..fork/$branch")
  behind=$(git -C "$dir" rev-list --count "fork/$branch..upstream/$updef")
  if [ "$ahead" = 0 ]; then
    echo "resync-fork: use-upstream $upstream — $nwo@$branch carries no commits of ours; point pins and installs at upstream, no sync"
    return 3
  fi
  if [ "$behind" = 0 ]; then
    echo "resync-fork: $nwo@$branch already contains $upstream@$updef (ahead=$ahead)"; return 1
  fi
  old=$(git -C "$dir" rev-parse "fork/$branch")
  git -C "$dir" checkout -q -B "$branch" "fork/$branch"
  if [ -z "$(git -C "$dir" config user.email)" ]; then
    git -C "$dir" config user.email "himmel-resync@users.noreply.github.com"
    git -C "$dir" config user.name "himmel resync"
  fi
  if ! rebase_out=$(git -C "$dir" rebase -q "upstream/$updef" 2>&1); then
    conflicted=$(git -C "$dir" diff --name-only --diff-filter=U | tr '\n' ' ')
    git -C "$dir" rebase --abort >/dev/null 2>&1
    if [ -z "$conflicted" ]; then
      echo "resync-fork: --sync $nwo rebase failed without conflicts: $rebase_out" >&2; return 2
    fi
    echo "resync-fork: --sync $nwo CONFLICTED rebasing $ahead carried commit(s) onto $upstream@$updef; paths: ${conflicted:-?}"
    echo "resync-fork: FORK-REBASE step, owed in this drift fix (nothing pushed, no PR yet):"
    echo "    1. git -C $dir rebase upstream/$updef   (replays the $ahead carried commit(s); stops at each conflict)"
    echo "    2. resolve each conflicted path keeping both sides' intent, then git rebase --continue"
    echo "    3. test the result, push it to a NEW branch and a NEW tag, never over $branch; the old tip stays reachable"
    return 4
  fi
  echo "resync-fork: $nwo@$branch rebased onto $upstream@$updef: $ahead carried, $behind upstream commit(s) absorbed, new tip $(git -C "$dir" rev-parse HEAD)"
  if [ "$DRY_RUN" = 1 ]; then
    echo "resync-fork: --dry-run — no gh repo sync, nothing pushed"; return 0
  fi
  moved="nothing moved"
  if [ "$def" != "$branch" ]; then
    if git -C "$dir" rev-parse -q --verify "refs/remotes/upstream/$def" >/dev/null; then
      gh repo sync "$nwo" --branch "$def" || { echo "resync-fork: gh repo sync $nwo --branch $def failed" >&2; return 2; }
      moved="$nwo@$def was already synced, $branch unchanged"
    else
      echo "resync-fork: $nwo@$def has no upstream counterpart in $upstream; left as is"
    fi
  fi
  git -C "$dir" push -q --atomic --force-with-lease="refs/heads/$branch:$old" fork \
    "HEAD:refs/heads/$branch" "$old:refs/tags/himmel-presync/$branch-${old:0:12}" \
    || { echo "resync-fork: push to $nwo@$branch failed; $moved" >&2; return 2; }
  echo "resync-fork: pushed $nwo@$branch; old tip kept as himmel-presync/$branch-${old:0:12}"
}

if [ "$SYNC" = 1 ]; then
  sync_fork "$NAME"
  exit $?
fi

case "$NAME" in
  */*|*..*)
    echo "resync-fork: '$NAME' is not a safe registry entry name (no '/' or '..' allowed) -- refusing to compose a scratch-clone path from it" >&2
    exit 2 ;;
esac

if ! command -v python3 >/dev/null 2>&1; then
  echo "resync-fork: python3 not on PATH — cannot parse the registry." >&2
  exit 2
fi
if ! command -v git >/dev/null 2>&1; then
  echo "resync-fork: git not on PATH — cannot audit anything." >&2
  exit 2
fi
if [ ! -f "$REGISTRY" ]; then
  echo "resync-fork: registry not found: $REGISTRY" >&2
  exit 2
fi

entry_out=$(python3 - "$REGISTRY" "$NAME" "$REPO_ROOT" <<'PY' 2>&1 | tr -d '\r'
import json, os, re, sys

reg_path, name, repo_root = sys.argv[1], sys.argv[2], sys.argv[3]

def out(status, *fields):
    print('\x1f'.join([status] + [str(f) for f in fields]))

try:
    reg = json.load(open(reg_path, encoding='utf-8'))
except Exception as exc:
    sys.stderr.write('resync-fork: could not parse registry %s: %s\n' % (reg_path, exc))
    sys.exit(2)

entries = reg.get('entries', [])
match = [e for e in entries if e.get('name') == name]
if not match:
    out('NO_ENTRY'); sys.exit(0)
if len(match) > 1:
    out('DUP_ENTRY'); sys.exit(0)
entry = match[0]

fork = entry.get('fork')
if not fork:
    out('NO_FORK'); sys.exit(0)

if entry.get('kind') != 'tag_release' or entry.get('mode') != 'base':
    out('WRONG_KIND', entry.get('kind', ''), entry.get('mode', '')); sys.exit(0)

synced_base = entry.get('synced_base') or ''
if not synced_base:
    out('NO_SYNCED_BASE'); sys.exit(0)

if not isinstance(fork, dict):
    out('MALFORMED_FORK', 'fork is not an object'); sys.exit(0)

required = ['fork_repo', 'upstream_repo', 'pin_file', 'work_dir']
missing = [k for k in required if not fork.get(k)]
if missing:
    out('MALFORMED_FORK', ','.join(missing)); sys.exit(0)

pin_file = fork['pin_file']
sha_template = fork.get('pin_template') or ''
ref_template = fork.get('pin_ref_template') or ''
if bool(sha_template) == bool(ref_template):
    out('MALFORMED_FORK', 'declare exactly one of pin_template or pin_ref_template'); sys.exit(0)
if sha_template:
    pin_kind, pin_template, placeholder = 'sha', sha_template, '{sha}'
else:
    pin_kind, pin_template, placeholder = 'ref', ref_template, '{ref}'

# Same repo-relative safety as apply-drift-bump.sh's version_pin.file: the
# registry is in-repo, but a pin path is still a READ target here (and would
# be a write target for whatever eventually moves the pin), so keep it
# provably inside the repo rather than trusting the field.
if os.path.isabs(pin_file) or '..' in pin_file.replace('\\', '/').split('/'):
    out('BAD_PIN_PATH', pin_file); sys.exit(0)

if pin_template.count(placeholder) != 1:
    out('BAD_PLACEHOLDER', 'pin_template' if pin_kind == 'sha' else 'pin_ref_template', placeholder); sys.exit(0)

pin_path = os.path.join(repo_root, pin_file)
if not os.path.isfile(pin_path):
    out('PIN_FILE_MISSING', pin_path); sys.exit(0)

with open(pin_path, encoding='utf-8', newline='') as fh:
    text = fh.read()

# Unlike apply-drift-bump.sh (which already KNOWS the old version from
# synced_base, so it can look for an exact literal), this script does not know
# the pin in advance — extracting it IS the point. A SHA template accepts a
# short-or-full hex commit; a ref template accepts the installable tag spelling
# from marketplace.json, then the shell resolves that exact tag to a commit.
prefix, suffix = pin_template.split(placeholder)
value_rx = r'([0-9a-fA-F]{7,40})' if pin_kind == 'sha' else r'([0-9A-Za-z][0-9A-Za-z._/-]*)'
rx = re.compile(re.escape(prefix) + value_rx + re.escape(suffix))
hits = rx.findall(text)
if len(hits) == 0:
    out('PIN_NOT_FOUND', pin_template); sys.exit(0)
if len(hits) > 1:
    out('PIN_AMBIGUOUS', str(len(hits))); sys.exit(0)
old_pin = hits[0]

def expand(p):
    # Cross-platform env expansion ($VAR / ${VAR} / %VAR%), mirroring
    # check-plugin-drift.sh's expand() helper so work_dir resolves the same
    # way that script's checkout_path does.
    def rep(m):
        return os.environ.get(m.group(1) or m.group(2), '')
    p = re.sub(r'\$\{([A-Za-z_][A-Za-z0-9_]*)\}|\$([A-Za-z_][A-Za-z0-9_]*)', rep, p)
    p = re.sub(r'%([A-Za-z_][A-Za-z0-9_]*)%', lambda m: os.environ.get(m.group(1), ''), p)
    return os.path.expanduser(p).replace('\\', '/')

work_dir = expand(fork['work_dir'])
# An unresolved $VAR/${VAR}/%VAR% collapses to '', so a work_dir like
# "${HOME}/.himmel/fork-resync" with HOME unset would resolve to
# "/.himmel/fork-resync" -- and this script `rm -rf`s a subdirectory of
# work_dir before every clone. `mkdir -p` on that path usually fails first,
# but not when the process is root (containers/CI), so refuse an expansion
# that plainly didn't fully resolve rather than rely on that.
if not work_dir or work_dir.startswith('/.') or work_dir == '/' or '//' in work_dir:
    out('BAD_WORK_DIR', fork['work_dir'], work_dir); sys.exit(0)

out('OK', fork['fork_repo'], fork['upstream_repo'], pin_file, work_dir, synced_base, pin_kind, old_pin)
PY
)
entry_rc=$?

if [ "$entry_rc" -ne 0 ]; then
  [ -n "$entry_out" ] && printf '%s\n' "$entry_out" >&2
  exit 2
fi

STATUS=""
F1=""; F2=""; F3=""; F4=""; F5=""; F6=""; F7=""
IFS=$'\x1f' read -r STATUS F1 F2 F3 F4 F5 F6 F7 <<< "$entry_out"

case "$STATUS" in
  NO_ENTRY)
    echo "resync-fork: no registry entry named '$NAME' in $REGISTRY" >&2
    exit 2 ;;
  DUP_ENTRY)
    echo "resync-fork: registry has more than one entry named '$NAME' — names must be unique" >&2
    exit 2 ;;
  NO_FORK)
    echo "resync-fork: SKIP $NAME — no 'fork' block declared. This script only resyncs a" >&2
    echo "    true fork (a pinned SHA carrying its own delta); a plain tag_release/commit_head" >&2
    echo "    entry has nothing here to rebase." >&2
    exit 3 ;;
  WRONG_KIND)
    echo "resync-fork: entry '$NAME' is kind=$F1 mode=$F2 — a 'fork' block requires" >&2
    echo "    kind=tag_release mode=base (the resync needs synced_base as the rebase base)." >&2
    exit 2 ;;
  NO_SYNCED_BASE)
    echo "resync-fork: entry '$NAME' has a 'fork' block but no synced_base — malformed." >&2
    exit 2 ;;
  MALFORMED_FORK)
    echo "resync-fork: entry '$NAME' has a malformed 'fork' block: $F1" >&2
    exit 2 ;;
  BAD_PIN_PATH)
    echo "resync-fork: entry '$NAME' fork.pin_file must be a repo-relative path without '..' (got '$F1')" >&2
    exit 2 ;;
  BAD_PLACEHOLDER)
    echo "resync-fork: entry '$NAME' fork.$F1 must contain the $F2 placeholder exactly once" >&2
    exit 2 ;;
  PIN_FILE_MISSING)
    echo "resync-fork: fork.pin_file not found: $F1" >&2
    exit 4 ;;
  PIN_NOT_FOUND)
    echo "resync-fork: pin literal (template '$F1') not found in $REPO_ROOT — fix the fork pin template" >&2
    exit 4 ;;
  PIN_AMBIGUOUS)
    echo "resync-fork: pin literal occurs $F1 time(s) — expected exactly 1; fix the fork pin template" >&2
    exit 4 ;;
  BAD_WORK_DIR)
    echo "resync-fork: entry '$NAME' fork.work_dir did not fully resolve — refusing to mkdir/rm -rf it:" >&2
    echo "    template : $F1" >&2
    echo "    resolved : $F2" >&2
    echo "    likely an unresolved \$VAR/\${VAR}/%VAR% (e.g. HOME unset) collapsing to ''" >&2
    exit 2 ;;
  OK) : ;;
  *)
    echo "resync-fork: internal error — unrecognized parser status '$STATUS'" >&2
    exit 2 ;;
esac

FORK_REPO="$F1"
UPSTREAM_REPO="$F2"
PIN_FILE="$F3"
WORK_DIR="$F4"
SYNCED_BASE="$F5"
PIN_KIND="$F6"
OLD_PIN="$F7"
OLD_SHA=""

if ! mkdir -p "$WORK_DIR" 2>/dev/null; then
  echo "resync-fork: could not create work_dir: $WORK_DIR" >&2
  exit 2
fi
CLONE_DIR="$WORK_DIR/$NAME"
rm -rf "$CLONE_DIR"

clone_err=$(git clone --quiet --origin fork "$FORK_REPO" "$CLONE_DIR" 2>&1)
clone_rc=$?
if [ "$clone_rc" -ne 0 ]; then
  echo "resync-fork: could not clone fork_repo '$FORK_REPO' into $CLONE_DIR" >&2
  printf '%s\n' "$clone_err" >&2
  exit 2
fi

git -C "$CLONE_DIR" config user.email "resync-fork@himmel.local"
git -C "$CLONE_DIR" config user.name "himmel resync-fork"
git -C "$CLONE_DIR" config commit.gpgsign false
git -C "$CLONE_DIR" config core.hooksPath .git/hooks

if [ "$PIN_KIND" = "ref" ]; then
  if ! git check-ref-format "refs/tags/$OLD_PIN" >/dev/null 2>&1; then
    echo "resync-fork: pinned ref '$OLD_PIN' (from $PIN_FILE) is not a valid immutable tag name" >&2
    exit 2
  fi
  if ! git -C "$CLONE_DIR" show-ref --verify --quiet "refs/tags/$OLD_PIN"; then
    echo "resync-fork: pinned tag '$OLD_PIN' (from $PIN_FILE) was not found in the fork clone" >&2
    echo "    — is the marketplace pin stale, or was the tag never pushed to fork_repo?" >&2
    exit 2
  fi
  OLD_SHA=$(git -C "$CLONE_DIR" rev-parse "refs/tags/${OLD_PIN}^{commit}")
else
  if ! git -C "$CLONE_DIR" cat-file -e "${OLD_PIN}^{commit}" 2>/dev/null; then
    echo "resync-fork: pinned commit $OLD_PIN (from $PIN_FILE) was not found in the fork clone" >&2
    echo "    — is the pin stale, or does fork_repo not carry the branch it's on?" >&2
    exit 2
  fi
  OLD_SHA=$(git -C "$CLONE_DIR" rev-parse "${OLD_PIN}^{commit}")
fi

if ! git -C "$CLONE_DIR" remote add upstream "$UPSTREAM_REPO" 2>&1; then
  echo "resync-fork: could not add upstream_repo '$UPSTREAM_REPO' as a remote" >&2
  exit 2
fi
fetch_err=$(git -C "$CLONE_DIR" fetch --quiet upstream \
  '+refs/heads/*:refs/remotes/upstream/*' '+refs/tags/*:refs/upstream-tags/*' 2>&1)
fetch_rc=$?
if [ "$fetch_rc" -ne 0 ]; then
  echo "resync-fork: could not fetch upstream_repo '$UPSTREAM_REPO'" >&2
  printf '%s\n' "$fetch_err" >&2
  exit 2
fi

upstream_tag_ref() {
  local want="$1" cand ref
  for cand in "$want" "v$want" "${want#v}"; do
    ref="refs/upstream-tags/$cand"
    if git -C "$CLONE_DIR" show-ref --verify --quiet "$ref"; then
      printf '%s\n' "$ref"
      return 0
    fi
  done
  return 1
}

resolve_upstream_tag() {
  local ref
  ref=$(upstream_tag_ref "$1") || return 1
  git -C "$CLONE_DIR" rev-parse --verify --quiet "$ref^{commit}"
}

BASE_SHA=$(resolve_upstream_tag "$SYNCED_BASE")
if [ -z "$BASE_SHA" ]; then
  echo "resync-fork: could not resolve synced_base '$SYNCED_BASE' as a tag on upstream_repo" >&2
  echo "    '$UPSTREAM_REPO' (tried with and without a leading 'v')." >&2
  exit 2
fi

TARGET_LABEL=""
TARGET_SHA=""
if [ -n "$TARGET" ]; then
  TARGET_SHA=$(resolve_upstream_tag "$TARGET")
  if [ -z "$TARGET_SHA" ] && git -C "$CLONE_DIR" show-ref --verify --quiet "refs/remotes/upstream/$TARGET"; then
    TARGET_SHA=$(git -C "$CLONE_DIR" rev-parse "refs/remotes/upstream/$TARGET")
  fi
  if [ -z "$TARGET_SHA" ]; then
    echo "resync-fork: could not resolve --target '$TARGET' as a tag or branch on upstream_repo '$UPSTREAM_REPO'" >&2
    exit 2
  fi
  TARGET_LABEL="$TARGET"
else
  TARGET_LABEL=$(git -C "$CLONE_DIR" for-each-ref --sort=-version:refname --sort=-creatordate \
    --format='%(refname:strip=2)' refs/upstream-tags/ \
    | awk -v base="${SYNCED_BASE#v}" '
        BEGIN { split(base, b, ".") }
        found || !/^v?[0-9]+\.[0-9]+(\.[0-9]+)?$/ { next }
        {
          v = $0; sub(/^v/, "", v); split(v ".0.0", a, ".")
          for (i = 1; i <= 3; i++) {
            if (a[i] + 0 < b[i] + 0) next
            if (a[i] + 0 > b[i] + 0) break
          }
          print; found = 1
        }')
  if [ -z "$TARGET_LABEL" ]; then
    echo "resync-fork: no stable version tags found on upstream_repo '$UPSTREAM_REPO' — pass --target explicitly" >&2
    exit 2
  fi
  TARGET_SHA=$(resolve_upstream_tag "$TARGET_LABEL") || {
    echo "resync-fork: '$TARGET_LABEL' does not point to a commit — pass --target explicitly" >&2
    exit 2
  }
fi

if [ "$TARGET_SHA" = "$BASE_SHA" ]; then
  echo "resync-fork: $NAME is already on the target base — synced_base '$SYNCED_BASE' and"
  echo "    target '$TARGET_LABEL' both resolve to $TARGET_SHA. Nothing to resync."
  exit 1
fi

if target_ref=$(upstream_tag_ref "$TARGET_LABEL"); then
  target_date=$(git -C "$CLONE_DIR" for-each-ref --format='%(creatordate:unix)' "$target_ref")
  base_date=$(git -C "$CLONE_DIR" for-each-ref --format='%(creatordate:unix)' "$(upstream_tag_ref "$SYNCED_BASE")")
else
  target_date=$(git -C "$CLONE_DIR" log -1 --format=%ct "$TARGET_SHA")
  base_date=$(git -C "$CLONE_DIR" log -1 --format=%ct "$BASE_SHA")
fi

if git -C "$CLONE_DIR" merge-base --is-ancestor "$TARGET_SHA" "$BASE_SHA" 2>/dev/null ||
   { { [ -z "$target_date" ] || [ -z "$base_date" ] || [ "$target_date" -lt "$base_date" ]; } &&
     ! git -C "$CLONE_DIR" merge-base --is-ancestor "$BASE_SHA" "$TARGET_SHA" 2>/dev/null; }; then
  echo "resync-fork: refusing to resync $NAME BACKWARDS — target '$TARGET_LABEL' ($TARGET_SHA)" >&2
  echo "    predates synced_base '$SYNCED_BASE' ($BASE_SHA). Choose a newer ref with --target." >&2
  exit 2
fi

delta_log=$(git -C "$CLONE_DIR" log --oneline "$BASE_SHA..$OLD_SHA")
delta_stat=$(git -C "$CLONE_DIR" diff --stat "$BASE_SHA" "$OLD_SHA")
delta_status=$(git -C "$CLONE_DIR" diff --name-status "$BASE_SHA" "$OLD_SHA")

NON_ADDITIVE=()
while IFS=$'\t' read -r st a b; do
  [ -n "$st" ] || continue
  if [ "$st" = "A" ]; then
    continue
  fi
  if [ -n "$b" ]; then
    NON_ADDITIVE+=("$st  $a -> $b")
  else
    NON_ADDITIVE+=("$st  $a")
  fi
done <<< "$delta_status"

ADDITIVE=1
if [ "${#NON_ADDITIVE[@]}" -gt 0 ]; then
  ADDITIVE=0
fi

git -C "$CLONE_DIR" checkout --quiet -b resync-tmp "$OLD_SHA"
rebase_out=$(git -C "$CLONE_DIR" rebase --onto "$TARGET_SHA" "$BASE_SHA" resync-tmp 2>&1)
rebase_rc=$?

CONFLICT_PATHS=""
NEW_SHA=""
if [ "$rebase_rc" -ne 0 ]; then
  CONFLICT_PATHS=$(git -C "$CLONE_DIR" diff --name-only --diff-filter=U 2>/dev/null)
  git -C "$CLONE_DIR" rebase --abort >/dev/null 2>&1 || true
else
  NEW_SHA=$(git -C "$CLONE_DIR" rev-parse resync-tmp)
fi

echo "== resync-fork: $NAME =="
echo "  fork_repo:      $FORK_REPO"
echo "  upstream_repo:  $UPSTREAM_REPO"
if [ "$PIN_KIND" = "ref" ]; then
  echo "  pinned tag:     $OLD_PIN -> $OLD_SHA  (from $PIN_FILE)"
else
  echo "  pinned SHA:     $OLD_PIN  (resolved $OLD_SHA; from $PIN_FILE)"
fi
echo "  base:           $SYNCED_BASE  ($BASE_SHA)"
echo "  target:         $TARGET_LABEL  ($TARGET_SHA)"
echo ""
echo "  fork delta (base..pinned):"
if [ -n "$delta_log" ]; then
  printf '%s\n' "$delta_log" | sed 's/^/    /'
else
  echo "    (no commits — the fork is at its own recorded base)"
fi
echo ""
printf '%s\n' "$delta_stat" | sed 's/^/  /'
echo ""
if [ "$ADDITIVE" -eq 1 ]; then
  echo "  additive:       YES — every changed path is a NEW file the fork adds; the delta"
  echo "                  modifies or deletes no file that already existed upstream."
else
  echo "  additive:       NO — the delta touches existing upstream file(s):"
  for line in "${NON_ADDITIVE[@]}"; do
    echo "    $line"
  done
fi
echo ""
if [ "$rebase_rc" -ne 0 ]; then
  echo "  rebase:         CONFLICTED onto $TARGET_LABEL"
  echo "  conflicting paths:"
  if [ -n "$CONFLICT_PATHS" ]; then
    printf '%s\n' "$CONFLICT_PATHS" | sed 's/^/    /'
  else
    echo "    (rebase failed before producing unmerged paths — see below)"
    printf '%s\n' "$rebase_out" | sed 's/^/    /'
  fi
  echo ""
  echo "  FORK-REBASE step, owed in this drift fix:"
  echo "    1. git -C $CLONE_DIR rebase --onto $TARGET_SHA $BASE_SHA resync-tmp   (replays the fork delta; stops at each conflict)"
  echo "    2. resolve each conflicted path keeping both sides' intent, one commit per carried commit, then git rebase --continue"
  echo "    3. test the result, push it to a NEW branch and a NEW tag at the new tip, never over the fork's own branch"
  echo "    4. move the pin and synced_base to the new tip in the same drift PR"
else
  echo "  rebase:         CLEAN onto $TARGET_LABEL"
  echo "  new SHA:        $NEW_SHA"
fi
echo ""

if [ "$rebase_rc" -ne 0 ]; then
  FINAL_RC=4
elif [ "$ADDITIVE" -ne 1 ]; then
  FINAL_RC=4
else
  FINAL_RC=0
fi

if [ "$PUSH" -eq 1 ]; then
  if [ "$FINAL_RC" -ne 0 ]; then
    echo "resync-fork: --push refused — the result above is not clean+additive; nothing was pushed." >&2
  elif [ "$DRY_RUN" -eq 1 ]; then
    echo "DRY resync-fork: --dry-run set — would push resync-tmp to $FORK_REPO:refs/heads/himmel-resync/$NAME (skipped)"
  else
    push_ref="refs/heads/himmel-resync/$NAME"
    push_err=$(git -C "$CLONE_DIR" push --quiet --force fork "resync-tmp:$push_ref" 2>&1)
    push_rc=$?
    if [ "$push_rc" -ne 0 ]; then
      echo "resync-fork: push to $FORK_REPO failed:" >&2
      printf '%s\n' "$push_err" >&2
      exit 2
    fi
    echo "resync-fork: pushed rebased branch to $FORK_REPO ($push_ref)"
  fi
fi

if [ "$FINAL_RC" -eq 0 ]; then
  echo "resync-fork: rebase clean, delta additive. Review $CLONE_DIR (branch resync-tmp, $NEW_SHA),"
  echo "    then move the pin by hand — this script never edits $PIN_FILE itself:"
  if [ "$PIN_KIND" = "ref" ]; then
    echo "      1. cut and push a NEW immutable fork tag at $NEW_SHA (current tag: $OLD_PIN)"
    echo "      2. replace $OLD_PIN with that new tag in $PIN_FILE"
    echo "      3. bump synced_base for '$NAME' in scripts/upstreams.json from $SYNCED_BASE to $TARGET_LABEL"
  else
    echo "      1. replace $OLD_PIN with $NEW_SHA in $PIN_FILE"
    echo "      2. bump synced_base for '$NAME' in scripts/upstreams.json from $SYNCED_BASE to $TARGET_LABEL"
  fi
  echo "    (apply-drift-bump.sh does not cover fork SHA/tag pins, so this stays a"
  echo "    reviewed, hand-driven step.)"
elif [ "$rebase_rc" -ne 0 ]; then
  echo "resync-fork: the FORK-REBASE step above is part of this drift fix; the pin moves once the rebased tip is pushed." >&2
else
  echo "resync-fork: the delta is not additive; review the modified upstream files above before the pin can move." >&2
fi

exit "$FINAL_RC"
