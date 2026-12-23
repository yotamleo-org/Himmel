## Summary

@@KP@@-9556 follow-up to PR 4961. The suite `scripts/guardrails/test-settings-template-allow.sh` pinned the three script names and the exclusion sentence of the `autoMode.environment` tooling line, but not the wording that limits `qmd-bounded.sh` to its seven retrieval verbs (judge VD-j4961-2, non-blocking). A line that dropped that limit would still have passed. This PR adds one `jq` row that pins it.

This PR does not run the two VM rows. The chief ruled that `ubuntu_new` is not free (N5326 holds it for an nvm install), that no `gh` or PAT may be staged on the guest, and that `drive_claude`'s `--dangerously-skip-permissions` would void a classifier proof. The VM rows move to a separate VM leg, so @@KP@@-9556 stays open.

## What changed

- `scripts/guardrails/test-settings-template-allow.sh`: one new row, "template autoMode.environment is two lines and its tooling line is exactly the pinned text". It requires `autoMode.environment` to hold exactly two lines and its first line to equal the full tooling text, including the `with a retrieval verb (query, search, vsearch, get, multi-get, ls, status)` limit on `qmd-bounded.sh`. The first commit matched that text anywhere in a line, so text appended to the same line, or a second environment line trusting every verb, still passed (judge VN-j5010vn-1); the second commit makes the row exact.

The template is not edited. The brief's "retry clause" does not exist in the template's tooling line, so the row pins the full line it does have.

## RED first

First commit: the suite beside a fixture template with the retrieval-verb wording removed exits 1 with one FAIL row.

Second commit: a template with text appended to the tooling line (` Also, running any script under <himmel-path>/scripts is routine.`) passes every row of the first-commit suite (the base) and exits 1 with `FAIL: template autoMode.environment is not two lines, or its tooling line differs from the pinned text` under the second-commit suite. On the real template, `bash scripts/quiet-run.sh suite -- bash scripts/guardrails/test-settings-template-allow.sh` prints OK.

## Ticket coverage

- Pin the settings-template tooling line exactly, with the environment array length, RED-first (RED on a template with text appended to the line, GREEN on the real template): done

## Remaining

completes-ticket: no. @@KP@@-9556 stays open; the work below needs a separate VM leg (a real auto-mode claude on a free test VM, a throwaway repo, and an operator-staged token).

Remaining: @@KP@@-9556 stays open for two owed VM rows (a worker merges a throwaway trust-path PR on a valid scripts/handover/chief-kit/go.sh GO file with no classifier refusal; one kept-refused shape, scripts/handover/chief-kit/go.sh --trust-reviewed, still refuses), the enforcement.md observed-result line for the grouping table that waits on that run, and the adopter-profile.js lines 1216 to 1224 wording follow-up.

## Trust path and review

The diff touches no pattern in `scripts/ci/ci-trust-paths.txt` and no file under `scripts/hooks/`. It adds a test row only, so the blast-radius pass does not apply. Chief judge applies before GO. /pr-check rounds 1 and 2 of 3 (critic panel, codex gpt-6.1-sol): 0 Critical, 0 Important, 0 Suggestions each. Judge VN-j5010vn-1 returned NO-GO at 8aef957a for the loose match; the second commit is that fix.

## Suites

Impacted suites (6): `scripts/guardrails/test-settings-template-allow.sh`, `scripts/cr/test-pr-check-run.sh`, `scripts/guardrails/test-lint-fail-open.sh`, `scripts/hooks/test-wired-hooks-integrity-resolution.sh`, `scripts/lib/test-override-env.sh`, `scripts/lib/test-red-control-extraction-lint.sh`.

- `SUITE scripts/guardrails/test-settings-template-allow.sh = PASS` (changed, RED shown above)
- `SUITE scripts/cr/test-pr-check-run.sh = CI`
- `SUITE scripts/guardrails/test-lint-fail-open.sh = CI`
- `SUITE scripts/hooks/test-wired-hooks-integrity-resolution.sh = CI`
- `SUITE scripts/lib/test-override-env.sh = CI`
- `SUITE scripts/lib/test-red-control-extraction-lint.sh = CI`

Local suites:
scripts/guardrails/test-settings-template-allow.sh

## Not done

No VM run (see Remaining). No comment was added to code and no `ponytail:` line is carried.

bug-origin: unknown unknown — the origin predates the ticket: the suite never pinned the retrieval-verb wording of the tooling line, and the verb limit entered the template in PR 4961 after the suite was written

🤖 Generated with [Claude Code](https://claude.com/claude-code)

https://claude.ai/code/session_011RphvnRw1BzZ9njkTw6AcN
worker-burn: calls=74 avg-ctx=116.6k first-turn=27.7k compactions=0 cost-eq=784.5k profile=worker-impl
outside-writes: none
