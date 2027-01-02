#!/usr/bin/env bash
# evidence: a fork whose sync conflicts gets a fork-rebase step from resync-fork.sh, never a deferral.
# not-shown: a real fork, a real upstream release and the network, two local git repos stand in for both
# not-shown: the publish of a rebased fork, check-plugin-drift.sh and the nightly report, which their own suites cover
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

src="$PWD"
. scripts/lib/prim.sh || fail "no prim.sh"
w="$(tmpdir)" || fail "no scratch directory"
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/u"
export HOME="$w/u" GIT_CONFIG_GLOBAL="$w/u/.gitconfig"
git config --global user.name t
git config --global user.email t
git config --global init.defaultBranch main
git config --global commit.gpgsign false

up="$w/root/upstream"; fk="$w/root/fork"
git init -q "$up" || fail "setup: upstream"
printf 'one\n' > "$up/README.md"
git -C "$up" add README.md && git -C "$up" commit -q -m base && git -C "$up" tag 1.0.0
printf 'upstream NEWFILE\n' > "$up/NEWFILE.md"
git -C "$up" add NEWFILE.md && git -C "$up" commit -q -m "upstream: add NEWFILE" && git -C "$up" tag 1.1.0
git clone -q "$up" "$fk" || fail "setup: clone"
git -C "$fk" checkout -q 1.0.0 || fail "setup: fork"
printf 'fork NEWFILE\n' > "$fk/NEWFILE.md"
git -C "$fk" add NEWFILE.md && git -C "$fk" commit -q -m "fork: add NEWFILE"
pin="$(git -C "$fk" rev-parse HEAD)"

root="$w/root"
mkdir -p "$root/scripts/lib"
printf '%s\n' "FAKEFORK_REF:-$pin" > "$root/scripts/lib/fakefork-bin.sh"
cat > "$root/scripts/upstreams.json" <<JSON
{"_comment": "fixture", "entries": [{"name": "fakefork", "kind": "tag_release", "mode": "base",
  "tracked_repo": "acme/fakefork", "synced_base": "1.0.0", "tier": "B", "note": "fixture entry",
  "fork": {"fork_repo": "$fk", "upstream_repo": "$up", "work_dir": "\${RESYNC_TEST_WORKROOT}",
           "pin_file": "scripts/lib/fakefork-bin.sh", "pin_template": "FAKEFORK_REF:-{sha}"}}]}
JSON

echo "A fork carries one commit that conflicts with upstream release 1.1.0."
echo "resync-fork.sh fakefork prints:"
out="$(RESYNC_TEST_WORKROOT="$root/scratch" DRIFT_REPO_ROOT="$root" DRIFT_REGISTRY="$root/scripts/upstreams.json" \
    bash "$src/scripts/upstreams/resync-fork.sh" fakefork 2>&1 </dev/null)"
rc=$?
printf '%s\n' "$out" | grep -E 'CONFLICTED|FORK-REBASE' | cut -c1-150 | sed 's/^/   /'
echo "   exit $rc"
[ "$rc" = 4 ] || fail "want exit 4 for a conflicted rebase, got $rc"
case "$out" in *"FORK-REBASE step"*) ;; *) fail "the conflict prints no fork-rebase step" ;; esac
case "$out" in *"human must"*|*"defer"*|*"ticket"*) fail "the conflict reads as a deferral" ;; esac
echo "the conflict is a fork-rebase step, not a deferral"
echo "EVIDENCE-CLAIM holds"
