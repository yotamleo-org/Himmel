---
description: Himmel checkout; start or hand over a chief.
argument-hint: new|next [--bucket <slug>] [--name <slug>] [--arm] [--dry-run] [--doc <path>] [--model <m>] [--project [<dir|name>]]
---

Starts or hands over a chief (defined in
[`docs/glossary.md`](../../docs/glossary.md)). Background + the operating
contract:
[`docs/handover/running-a-chief.md`](../../docs/handover/running-a-chief.md).
The himmel-ops plugin ships its own copy of this command that runs from any
repo, resolving the himmel checkout and passing `--project` at that project's
cwd — see `marketplace/plugins/himmel-ops/commands/chief.md`.

Run:

```bash
CHIEF=scripts/handover/chief/chief.sh
case "$ARGUMENTS" in
  new|"new "*)
    # `new` arms unless --arm, --no-arm or --dry-run is given, and asks which
    # project (a bare --project) when this folder is not a registered one.
    PROJECT="$PWD"
    if TOPLEVEL="$(git rev-parse --show-toplevel 2>/dev/null)"; then
      PROJECT="$TOPLEVEL"
      MAIN_WT="$(git worktree list --porcelain 2>/dev/null | sed -n 's/^worktree //p' | head -n1)"
      [ -n "$MAIN_WT" ] && PROJECT="$MAIN_WT"
    fi
    ARGS=($ARGUMENTS)
    OUT=(); ARM=(--arm); PROJ=(--project "$PROJECT")
    bash "$CHIEF" project-registered "$PROJECT" || PROJ=(--project)
    for A in "${ARGS[@]}"; do
      case "$A" in
        --no-arm) ARM=() ;;
        --arm|--dry-run) ARM=(); OUT+=("$A") ;;
        --project|--project=*) PROJ=(); OUT+=("$A") ;;
        *) OUT+=("$A") ;;
      esac
    done
    bash "$CHIEF" "${OUT[@]}" "${ARM[@]+"${ARM[@]}"}" "${PROJ[@]+"${PROJ[@]}"}"
    ;;
  *)
    bash "$CHIEF" $ARGUMENTS
    ;;
esac
```

If the output starts with `projects:`, show the operator that numbered list,
ask which project (they may answer with a number or a name), then run the
same command again with `--project <name>` in place of the bare `--project`,
keeping every other flag.

- `/chief new` — write `<handover-root>/<user>/<bucket>/<PREFIX>-nextleg-<date>A-chief.md`
  from `docs/handover/chief-template.md`, acquire the queue lock on it, and
  print the launch line. A second `new` the same day bumps the letter; it never
  overwrites.
- `/chief next` — from a running chief, write the successor stub (letter
  bumped, pointed at this chief and its HANDOFF) plus this chief's
  `-HANDOFF.md` skeleton. Run it at 45 % context fill or after 90 k input
  tokens in one turn.
- `new` arms unless `--no-arm` (or `--dry-run`), and a folder that is not a
  registered project asks which project (a bare `--project`).
- `--arm` — also arm the session headed via `scripts/handover/headed-arm.sh`,
  on a signal file plus a deadline; prints the arm log path. Launches with
  1m context with `--autocompact auto` by default.
- `--context 1m|standard` — on `new` or `next`, override the default and
  environment choice. `--context standard` (or `CHIEF_CONTEXT=standard`
  in the launching shell) opts down to `--autocompact 200000`.
  Non-chief arms keep their standard default.
- `--dry-run` — print what it would write, prefixed `would-`, and touch nothing.
- `--project <dir|name|alias>` (a bare `--project` lists the registered
  projects and exits 2) — a repo other than this himmel checkout: bucket/prefix
  derive from it instead of himmel's own repo basename/`JIRA_PROJECT_KEY`, and
  it is recorded in the chief doc as data; the chief itself still
  opens in this himmel checkout, also under `--arm`. `--bucket`/`--prefix`
  still override it.

`new` prints the `release-token: ` line (backticked around the token, so
trailing punctuation never trips the secret scanner) and writes the same token
into the doc's first Results bullet itself; the new session's action-zero
`--acquire` adopts the lock with it. Releasing the lock at wrap requires the
token.

`--arm` launches through konsole on Linux and the `konsole-macos.sh` shim on
macOS (an `open -a` terminal, no Konsole needed); the Windows station arms
through its scheduled-task backend. `new --arm` starts
the session at once.
