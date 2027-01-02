---
description: Any repo; start or recover a chief from its handover page. Use when asked to run, start, or hand over a chief session from its handover page.
user-invocable: false
argument-hint: new|start|recover|next [--doc <path>] [--bucket <slug>] [--name <slug>] [--dry-run] [--model <m>] [--project <dir>]
---

Starts or recovers a chief from its handover page from **any directory**
(`docs/handover/running-a-chief.md` in the Himmel checkout). Resolves Himmel
through the trusted path (`$HIMMEL_REPO`, else canonical install paths — never
the cwd) and passes `--project` for `new` so the handover folder and naming
follow the current project while the chief runs in Himmel.

```bash
REPO="${HIMMEL_REPO:-}"
if [ -z "$REPO" ] || [ ! -f "$REPO/scripts/handover/chief/chief.sh" ]; then
  for c in "$HOME/Documents/github/himmel" "$HOME/Documents/github/Himmel" "$HOME/github/himmel" "$HOME/github/Himmel" "$HOME/Himmel" "$HOME/himmel"; do
    [ -f "$c/scripts/handover/chief/chief.sh" ] && { REPO="$c"; break; }
  done
fi
[ -n "$REPO" ] && [ -f "$REPO/scripts/handover/chief/chief.sh" ] || { echo "ERR: cannot locate himmel checkout — set HIMMEL_REPO to your himmel clone" >&2; exit 1; }

PROJECT="$PWD"
if TOPLEVEL="$(git rev-parse --show-toplevel 2>/dev/null)"; then
  PROJECT="$TOPLEVEL"
  MAIN_WT="$(git worktree list --porcelain 2>/dev/null | sed -n 's/^worktree //p' | head -n1)"
  [ -n "$MAIN_WT" ] && PROJECT="$MAIN_WT"
fi

case "$ARGUMENTS" in
  new|"new "*)
    case "$ARGUMENTS" in
      *--project*) bash "$REPO/scripts/handover/chief/chief.sh" $ARGUMENTS ;;
      *) bash "$REPO/scripts/handover/chief/chief.sh" $ARGUMENTS --project "$PROJECT" ;;
    esac
    ;;
  "")
    bash "$REPO/scripts/handover/chief/chief.sh"
    ;;
  *)
    bash "$REPO/scripts/handover/chief/chief.sh" $ARGUMENTS
    ;;
esac
```

- `/chief new` — create a new handover page for this project, acquire its queue
  lock (`queue-lock.sh`, one chief per page), and print the launch line.
- `/chief start <page>` (or `--doc <page>`) — start a chief on an existing
  handover page; refuses if another chief already holds that page's lock.
- `/chief recover <page>` (or `--doc <page>`) — carry open work and running
  workers into the next handover page, acquire its lock, and print the launch
  line.
- `/chief next [--doc <page>]` — successor handover keeping predecessor
  artifacts; inherits the recorded project path unless `--project` is passed.
- `--project <dir>` / `--bucket <slug>` / `--prefix <P>` / `--dry-run` —
  override the derived project or naming, or preview without writing handover
  pages or acquiring queue locks.

Record the printed `release-token:` line in the chief's first `## Results`
bullet; releasing the lock at wrap requires it.
