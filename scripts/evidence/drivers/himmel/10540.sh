#!/usr/bin/env bash
# evidence: a fork whose sync conflicts gets a fork-rebase step from resync-fork.sh and from the generated drift brief, never a deferral, and the brief names CURRENT, REBASED or HELD per fork.
# not-shown: a real fork, a real upstream release and the network, two local git repos stand in for both
# not-shown: the publish of a rebased fork, check-plugin-drift.sh and the nightly report, which their own suites cover
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

src="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-10540.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/home"
export HOME="$w/home" GIT_CONFIG_GLOBAL="$w/home/.gitconfig" HANDOVER_DIR="$w/handover"
git config --global user.name t
git config --global user.email t
git config --global init.defaultBranch main
git config --global commit.gpgsign false
mkdir -p "$HANDOVER_DIR"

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

H="$w/himmel"
mkdir -p "$H/.claude/worktrees/w" "$H/bucket"
cp -R scripts "$H/"
git -C "$H" init -q
cat > "$H/body.md" <<'MD'
### Needs update (1)

| Name | Kind | Current pin | Target | Action |
|---|---|---|---|---|
| fakefork | fork | 1.0.0 | 1.1.0 | fork-rebase |

<details>
<summary>Current and other rows (1)</summary>

```
  claude-obsidian: CURRENT  (fork tracks AgriciDaniel/claude-obsidian @ v3.0.1; pin v3.0.1)
```

</details>
MD
printf '{"holds": []}\n' > "$H/holds.json"
echo
echo "The generated drift brief says, for forks:"
path="$(DRIFT_NOW=2026-11-24T12:00Z python3 -I "$H/scripts/handover/chief-kit/drift-brief.py" brief \
    --body-file "$H/body.md" --holds "$H/holds.json" --out "$H/bucket" --worktree "$H/.claude/worktrees/w" \
    --chief CHIEF --worker D1 --date 2026-11-24 2>"$w/brief.err" </dev/null | tail -n 1)"
[ -f "$path" ] || fail "no brief: $(head -c 200 "$w/brief.err")"
contract="$(grep '^> 2\. Deliverables' "$path")"
printf '%s\n' "$contract" | grep -o -E '(each fork brought current|a conflicting sync is a fork-rebase step[^;:]*|report each fork as [^;]*)' | cut -c1-150 | sed 's/^/   /'
printf '%s\n' "$contract" | grep -o -E 'A [^.]*cannot move[^.]*\.' | cut -c1-150 | sed 's/^/   /'

case "$contract" in *"fork-rebase step"*) ;; *) fail "the brief has no fork-rebase step for a conflicting fork" ;; esac
case "$contract" in *"CURRENT, REBASED in this fix, HELD with"*) ;; *) fail "the brief does not name CURRENT, REBASED or HELD per fork" ;; esac
case "$contract" in *"conflicting fork"*"deferred"*) fail "the brief defers a conflicting fork" ;; esac
echo "the brief never defers a conflicting fork"
echo "EVIDENCE-CLAIM holds"
