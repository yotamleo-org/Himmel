#!/usr/bin/env python3
"""wire_parity_guard.py — point a hermes profile config.yaml's pre_tool_call
hook at parity_guard.py. Stdlib only (no PyYAML) so it runs under any python.

Two modes:
  set    — replace (or insert) the top-level `hooks:` block with our canonical
           parity_guard pre_tool_call hook. Used for the `himmel_agent`
           profile, whose hooks block this installer owns.
  ensure — universal-guard mode: guarantee the profile carries
           parity_guard, whatever guard state it starts in. Already on
           parity_guard -> no-op; has NO parity_guard hook -> ADD the
           canonical parity_guard pre_tool_call entry
           WITHOUT clobbering any other hooks the profile already has. Also
           rewrites the one legacy hand-listed matcher to `.*`,
           and sets `fail_closed: true` on every parity_guard entry.

Every parity_guard entry this writes carries `fail_closed: true`: hermes
defaults a shell hook to fail open, so a guard that crashed or could not start
would let the tool call through.

`set` optionally also wires the END-side hook: pass
<node_bin> <repo_root> and the block gains an `on_session_finalize` entry
running himmel's end-side hooks through run-hook-with-bash.js --chain
--lifecycle. on_session_finalize (not on_session_end) is the once-per-identity
teardown; on_session_end is turn-scoped and would fire every turn. Only
himmel_agent gets it -- `ensure` (the universal guard pass over OTHER
profiles) never writes an end hook, because himmel owns only himmel_agent's
hooks block.

Usage: wire_parity_guard.py <mode> <config.yaml> <guard_path> <interpreter>
                            [<node_bin> <repo_root>]      # set mode only
Idempotent. Exit 0 on success/skip, non-zero only on bad input.
"""

import sys

MATCHER = ".*"

LEGACY_MATCHER = ("write_file|patch|read_file|search_files|terminal|"
                  "delete_file|remove_file|move_file|rename_file|mcp__.*")


def _hook_body(interp: str, guard: str) -> str:
    return (
        "  pre_tool_call:\n"
        f"  - matcher: {MATCHER}\n"
        f"    command: '\"{interp}\" \"{guard}\"'\n"
        "    timeout: 10\n"
        "    fail_closed: true\n"
    )


def _list_item(interp: str, guard: str) -> str:
    return (
        f"  - matcher: {MATCHER}\n"
        f"    command: '\"{interp}\" \"{guard}\"'\n"
        "    timeout: 10\n"
        "    fail_closed: true\n"
    )


END_MEMBERS = (
    "scripts/hooks/refresh-where-are-we-on-end.sh",
    "scripts/hooks/telegram-session-end.sh",
)


def _end_body(node: str, repo: str) -> str:
    """The `on_session_finalize` sub-block, 2-space indented.

    ONE entry, not one per member: run-hook-with-bash.js --chain runs every
    member from a single node launch and resolves the right bash
    itself, which a bare `bash` from hermes on Windows would not (the
    System32 WSL-stub trap). --lifecycle marks the chain ADVISORY: every member
    runs, stderr is forwarded, and the chain always exits 0, so an end hook can
    never colour a hermes teardown."""
    repo = repo.replace("\\", "/").rstrip("/")
    launcher = f"{repo}/scripts/hooks/run-hook-with-bash.js"
    members = " ".join(f'"{repo}/{m}"' for m in END_MEMBERS)
    command = f'"{node}" "{launcher}" --chain --lifecycle {members}'
    command = command.replace("'", "''")
    return (
        "  on_session_finalize:\n"
        f"  - command: '{command}'\n"
        "    timeout: 20\n"
    )


def canonical_block(interp: str, guard: str, end_hook=None) -> str:
    block = "hooks:\n" + _hook_body(interp, guard)
    if end_hook:
        block += _end_body(*end_hook)
    return block


def do_set(cfg_path: str, guard: str, interp: str, end_hook=None) -> None:
    with open(cfg_path, "r", encoding="utf-8") as f:
        lines = f.readlines()
    block = canonical_block(interp, guard, end_hook)
    start = None
    for i, ln in enumerate(lines):
        if ln.startswith("hooks:") and not ln[:1].isspace():
            start = i
            break
    if start is None:
        if lines and not lines[-1].endswith("\n"):
            lines[-1] += "\n"
        new = lines + [block]
    else:
        end = len(lines)
        for j in range(start + 1, len(lines)):
            ln = lines[j]
            if ln.strip() and not ln[:1].isspace():
                end = j
                break
        new = lines[:start] + [block] + lines[end:]
    with open(cfg_path, "w", encoding="utf-8", newline="\n") as f:
        f.writelines(new)
    print(f"set parity_guard hook in {cfg_path}")


def do_add(cfg_path: str, guard: str, interp: str) -> None:
    """Add the canonical parity_guard pre_tool_call hook to a config that has
    no guard hook, without clobbering any other hooks it already carries."""
    with open(cfg_path, "r", encoding="utf-8") as f:
        lines = f.readlines()
    start = None
    for i, ln in enumerate(lines):
        if ln.startswith("hooks:") and not ln[:1].isspace():
            start = i
            break
    if start is None:
        if lines and not lines[-1].endswith("\n"):
            lines[-1] += "\n"
        new = lines + [canonical_block(interp, guard)]
    elif lines[start].strip() in ("hooks: {}", "hooks:{}"):
        new = lines[:start] + [canonical_block(interp, guard)] + lines[start + 1:]
    else:
        end = len(lines)
        for j in range(start + 1, len(lines)):
            if lines[j].strip() and not lines[j][:1].isspace():
                end = j
                break
        ptc = None
        for k in range(start + 1, end):
            if lines[k].lstrip().startswith("pre_tool_call:"):
                ptc = k
                break
        if ptc is not None:
            new = lines[:ptc + 1] + [_list_item(interp, guard)] + lines[ptc + 1:]
        else:
            new = lines[:start + 1] + [_hook_body(interp, guard)] + lines[start + 1:]
    with open(cfg_path, "w", encoding="utf-8", newline="\n") as f:
        f.writelines(new)
    print(f"added parity_guard hook to {cfg_path}")


def _insignificant(line: str) -> bool:
    """A blank or comment-only line: YAML allows either between an entry's keys."""
    return not line.strip() or line.lstrip().startswith("#")


def migrate_matcher(cfg_path: str) -> None:
    """Rewrite the older hand-listed matcher to MATCHER (idempotent).

    Only an entry whose own `command:` runs parity_guard.py is touched: another
    hook that happens to carry the same pattern keeps it, so it is not widened
    to every tool."""
    with open(cfg_path, "r", encoding="utf-8") as f:
        lines = f.readlines()
    old = f"- matcher: {LEGACY_MATCHER}\n"
    changed = False
    for i, ln in enumerate(lines):
        if ln.lstrip() != old:
            continue
        j = i + 1
        while j < len(lines) and (_insignificant(lines[j]) or (
                not lines[j].lstrip().startswith("- ") and lines[j][:1].isspace())):
            j += 1
        if any("parity_guard.py" in body for body in lines[i + 1:j]):
            lines[i] = ln.replace(old, f"- matcher: {MATCHER}\n")
            changed = True
    if not changed:
        return
    with open(cfg_path, "w", encoding="utf-8", newline="\n") as f:
        f.writelines(lines)
    print(f"migrated the legacy parity_guard matcher to {MATCHER} in {cfg_path}")


def migrate_fail_closed(cfg_path: str) -> None:
    """Make every parity_guard pre_tool_call entry fail closed (idempotent).

    hermes registers a shell hook with fail_closed=False unless told otherwise,
    so a guard that crashes, times out or cannot start ALLOWS the call. Only an
    entry whose own keys run parity_guard.py is touched: a hook himmel does not
    own keeps its own setting."""
    with open(cfg_path, "r", encoding="utf-8") as f:
        lines = f.readlines()
    hooks = event_pre = False
    changed = False
    i = 0
    while i < len(lines):
        ln = lines[i]
        indent = len(ln) - len(ln.lstrip())
        if _insignificant(ln):
            i += 1
            continue
        if not ln[:1].isspace():
            hooks, event_pre = ln.startswith("hooks:"), False
            i += 1
            continue
        stripped = ln.strip()
        if hooks and stripped.endswith(":") and not stripped.startswith("- "):
            event_pre = stripped == "pre_tool_call:"
            i += 1
            continue
        if not (hooks and event_pre and stripped.startswith("- ")):
            i += 1
            continue
        key_indent = indent + 2
        j = end = i + 1
        while j < len(lines) and (_insignificant(lines[j])
                                  or len(lines[j]) - len(lines[j].lstrip()) >= key_indent):
            j += 1
            if not _insignificant(lines[j - 1]):
                end = j
        j = end
        if any("parity_guard.py" in body for body in lines[i:j]):
            fc = [k for k in range(i, j)
                  if lines[k].strip().lstrip("- ").startswith(("fail_closed:", "failClosed:"))]
            if not fc:
                if not lines[j - 1].endswith("\n"):
                    lines[j - 1] += "\n"
                lines.insert(j, " " * key_indent + "fail_closed: true\n")
                j += 1
                changed = True
            else:
                for k in fc:
                    key, _, value = lines[k].partition(":")
                    if value.strip() != "true":
                        lines[k] = f"{key}: true\n"
                        changed = True
        i = j
    if not changed:
        return
    with open(cfg_path, "w", encoding="utf-8", newline="\n") as f:
        f.writelines(lines)
    print(f"set fail_closed: true on the parity_guard hook in {cfg_path}")


def do_ensure(cfg_path: str, guard: str, interp: str) -> None:
    migrate_matcher(cfg_path)
    with open(cfg_path, "r", encoding="utf-8") as f:
        text = f.read()
    if "parity_guard.py" in text:
        print(f"SKIP {cfg_path}: already on parity_guard")
    else:
        do_add(cfg_path, guard, interp)
    migrate_fail_closed(cfg_path)


def main() -> int:
    if len(sys.argv) < 3:
        print(__doc__, file=sys.stderr)
        return 2
    mode, cfg_path = sys.argv[1], sys.argv[2]
    if mode == "set":
        if len(sys.argv) not in (5, 7):
            print("set mode needs: <config> <guard> <interpreter> "
                  "[<node_bin> <repo_root>]", file=sys.stderr)
            return 2
        end_hook = tuple(sys.argv[5:7]) or None
        do_set(cfg_path, sys.argv[3], sys.argv[4], end_hook)
    elif mode == "ensure":
        if len(sys.argv) != 5:
            print("ensure mode needs: <config> <guard> <interpreter>",
                  file=sys.stderr)
            return 2
        do_ensure(cfg_path, sys.argv[3], sys.argv[4])
    else:
        print(f"unknown mode {mode!r} (set|ensure)", file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main())
