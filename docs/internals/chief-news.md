# News for the chief

A small service for the chief's own computer. It wakes the registered chief when there is news, so the chief needs no
watch in its own session. Linux with systemd only. No installer and no update turns it on.

```bash
bash scripts/station-ops/periodic-state.sh arm --unit chief-news
bash scripts/station-ops/periodic-state.sh disarm --unit chief-news
journalctl --user -u himmel-chief-news     # what it did
```

Each round starts a minute after the last one ended. It looks at:

| Where | What is news | When it is sent |
|---|---|---|
| `~/.himmel/state/chief-inbox.tsv` | Lines for the chief: kind `stop`, `red-main`, `danger`, `ready`, `sign`, `signable`, `decide` or `page`, or a last field that starts with `CHIEF` | The first three at once, the others after five minutes, together |
| `~/.himmel/state/cadence-alerts.log` | An alarm that `known.tsv` does not cover | At once |
| The open pull requests on GitHub | All checks of a version ended; merged or closed; a clash with main, once per version | At once |
| Drafts older than three days | One line for all of them | Once a day |

Checks and clashes of drafts are no news. The message goes to the primary chief in
`~/.himmel/state/cp/chief-target.json`, through `scripts/audits/chief-alert.sh`. It names
only what happened and where to read it: the kind, the number of the change, the file and the line. The words of a line
and the names of red checks are not in it, because they can come from anybody. While no chief can be reached, the news
waits and goes out later, once.

The folder `~/.himmel/state/chief-news/` holds `state.json` (what was told and what waits) and, when you want it,
`known.tsv`: alarms that somebody already works on, one per line as `<kind>` tab `<the whole text as a Python regex>`
tab `<who>`.

A source that cannot be read for 15 minutes is told once, and so is a round that broke off.
