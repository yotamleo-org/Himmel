# Decision 3106: the code map leaves Himmel

## Context

Himmel installed the graphify program, kept a map of its own code and of the notes vault, and told agents to ask the map first. A comparison over the same questions found no better answers with the map. Refreshing and publishing it cost processor time after every merge.

## Decision

- Himmel no longer installs, updates, pins, registers or offers graphify, and nothing schedules, refreshes or publishes a map.
- The scripts, commands, tests and docs of the map leave the repository.
- An update takes the scheduled jobs of an older install off the computer, together with the entries that are still exactly as Himmel wrote them. An entry somebody changed stays.
- An update leaves the installed program, an MCP entry the user made and every `graphify-out` folder. Where it takes an entry out, it says in one line which files it changed, where the copies are and how to remove the program.
- `uninstall.sh` still removes from an older install what it removed before.
- The guard `block-graphify-egress`, its fence and its tests stay. The guard answers every command as before; only its advice text is gone, because it named scripts that no longer exist. The guard keeps private notes from being sent out by a graphify program that is still on a computer.

## Consequences

- Agents look up code with search and by reading files; notes and docs with qmd.
- The five script names old scheduled jobs call stay as short scripts that remove those jobs and end without an error. Two more names, which an updater from before the removal calls, stay as short scripts that say there is nothing to do.
- `--with-graphify`, `--graphify-only` and `/graph-publish` and `/graph-refresh` are gone.
- The `graph-data` branch is no longer written. It is not deleted.
