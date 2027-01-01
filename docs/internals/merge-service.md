# The merge service

A small service for the chief's own computer. It merges the finished changes that the chief hands in, as soon as
GitHub is green. Linux with systemd only. No installer and no update turns it on.

## Turn it on and off

```bash
bash scripts/station-ops/merge-green.sh arm
bash scripts/station-ops/merge-green.sh disarm
journalctl --user -u himmel-merge-green     # what it did
```

`arm` writes a user service and a timer that run the main checkout's program. One start is one round, and the next
one comes 4 minutes after the last one ended, so two rounds never overlap. After a restart the timer starts by itself,
before anybody signs in when lingering is on (`loginctl enable-linger`; `arm` says when it is off).

## Hand a change in

```bash
bash scripts/station-ops/merge-green.sh add <pr> <full version> <reader model> <judge model> [<guard reader model>]
```

`add` refuses when GitHub has another version, when the change clashes with main, when it makes the sums in
`core/internal/guards/ported.sha256` worse than on main, or when it touches a path of `scripts/ci/ci-trust-paths.txt`
and no guard reader is named. Otherwise it writes the note:

```text
<full version>
reader <model>: none
judge <model>: none
guard reader <model>: none
```

## The folder `~/.himmel/state/merge-green/`

| Name | What it is |
|---|---|
| `<pr>` | A handed-in change |
| `done/`, `back/` | Merged; handed back |
| `holds` | Numbers that never merge, one per line. Without this file nothing merges |
| `only` | While it holds numbers, just those merge and the others wait |
| `last-round` | Its time is the end of the last good round |
| `told-stuck` | The chief was told that the service stands still |

## When it merges

All of this at exactly the noted version: the change is open and goes to main, no check is red or running, `tests` (or
`ci-gate`) and `lint` passed, no review asks for changes, the reader and judge lines are there, and for a protected
path the guard reader line too.

- **Handed back**, with one line in `~/.himmel/state/chief-inbox.tsv`: a missing line, a red check, a new version,
  a hold, a clash, another base, a refusal from GitHub.
- **Tried again in the next round:** a check still runs, GitHub does not answer, or GitHub says "not mergeable".
- **Said once, until a round ends well again:** a round that failed or took over 10 minutes, and a GitHub that did
  not answer fully for 15 minutes.
