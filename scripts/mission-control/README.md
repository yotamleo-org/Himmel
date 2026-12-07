# Mission control: emergency brake (build F, freeze-only)

`emergency-brake.py` is the one writer of the brake files under `$HOME/.himmel/state/cp/`.
`scripts/lib/brake-gate.sh` is the fail-closed reader for merge and launch chokepoints. In build F no merge or launch path
sources it, so live admission is unchanged until Slice B.

- `python3 -I scripts/mission-control/emergency-brake.py <verb>`
- `bash scripts/mission-control/test-emergency-brake.sh` (executor rows H1-H9, EB1-EB71 of build F)
- `bash scripts/lib/test-brake-gate.sh` (gate rows BG1-BG17; `--emit-corpus <dir>` writes the shared corpus)

## Verbs

| Verb | What it does |
|---|---|
| `soft-halt` | Publishes a soft halt (`HALT.json`, then `PAUSE`). Stdin `{message, pause_launches, hold_merges}`. |
| `lift` | Lifts a soft halt only. Never touches a hard `HALT.json` or `MERGE_FREEZE`. |
| `status` | Prints the derived state, commit integrity, recovery and the tagged lines. Read-only. |
| `coverage` | Prints which gates are covered, with evidence tags. |
| `snapshot` | Read-only census: roots, confirmed set, spared providers, protected processes, digest. |
| `designate` | Records the designated chiefs and the signals switch. Needs the station authorization contract. |
| `protect` | Binds a chief thread to its provider process by challenge and answer. |
| `hard-kill` | Writes the freeze (receipt, `HALT.json`, `MERGE_FREEZE`, `PAUSE`), records the census, wakes the chief. |
| `resume` | Releases a hard freeze after five checks and an authorization (station or Telegram token). |
| `clear` | Station-only removal of a freeze that is not a valid hard freeze (the manual row). |
| `bridge-txn` | Write-ahead transaction log for the Telegram claims, codes and resume tokens. |

## States

`none`, `soft:<hold>:<pause>:<pause_present>`, `hard`, `broken`. `hard` and `broken` refuse both gate classes.
The gate returns 97 for a refused class (`merge` or `launch`) and 2 for an unknown class.

## Builds and the signals switch

This is build F: the executor never signals a process.
`hard-kill` writes the freeze, records the census and the digest, and returns rc 5 with the outcome
`NOT_ACTIVATED` when an enforcement probe fails and `SIGNALS_DISABLED` otherwise.
`designate --signals on` refuses with `SIGNALS_NOT_BUILT`. Live worker signalling (R-6) is not granted
and is not built.

## Evidence tags

Every status line carries one tag: `[enforced: ...]`, `[observed: ...]` or `[not active: ...]`.
A line is `observed` only when the executor saw the fact in this run. Probes that cannot run print
`[not active: probe failed]`.

## Designation, protect and restart

Run `designate --chief <key>` at the station. A chief then runs
`protect --thread <its threadId>` from a shell under its own provider, and answers the challenge it
receives. After any chief or server restart the binding is stale: run `protect` again.
An unbound or contradicted chief is reported by `snapshot` with its code
(`CHIEF_UNVERIFIED`, `CHIEF_CONTRADICTED`, and so on).

## Resume and clear

`resume --receipt <id>` accepts exactly one authorization:

- `--station`: five-step sudo contract on a TTY (`-k`, `-n -v` fails, `-v` succeeds);
  station-only flags are `--from-incomplete-freeze <why>`, `--accept-incomplete <why>`,
  `--accept-unknown-merges <why>` and `--accept-server-restart`.
- `--telegram-token <token_id>`: a token minted by `bridge-txn` after a confirmed code,
  valid for 60 s of uptime and renamed to `.used-<token_id>` on use.

`resume --continue` finishes a release that stopped part way. `clear --station --why <text>` removes a
freeze only in the manual row (a lone sentinel, an invalid `HALT.json`, or a hard `HALT.json` without a
matching receipt). Removing the files by hand is outside the brake's guarantees.

## Limits

The brake runs under the same uid as the processes it governs. It does not stop T3-native launches, a
raw `gh pr merge`, `dependabot-go.sh`, a run already past its gate, or other checkouts; these are listed
under `Not gated:` in the wake text.
A wake is sent at most once per `<id>:<event>` key (at-most-once delivery).
