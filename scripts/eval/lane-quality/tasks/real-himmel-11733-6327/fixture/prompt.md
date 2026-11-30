# The Codex hook smoke demo proves the project hooks load

Impact
The Codex hook smoke demo can report a pass while Codex never loaded our project hooks, so a broken Codex guard setup looks healthy.
What
Make the hook smoke demo run Codex in a folder Codex trusts, and fail when no project hook fired.
Why
Found by signing sub-chief E while signing HIMMEL-11559 (Codex hooks subfolder launcher): the demo's Codex run uses an untrusted folder, and Codex 0.172.0 loads no project hooks from an untrusted folder, so the demo cannot prove the hooks load.
Plan
1. Investigate in scripts/ how the hook smoke demo starts Codex and which folder it passes, and confirm on Codex 0.172.0 whether project hooks load there.
2. Mark the demo folder trusted for that run (or run from a trusted project folder), in the demo script only.
3. Add a check in the demo that a known project hook fired, failing the demo when none did.
DoD
- The demo fails (non-zero exit) when run in an untrusted folder or with the hooks file removed.
- The demo passes in the trusted folder with the hooks file present, and its output names the hook that fired.
Proof
One run of the demo with the hooks file removed exits non-zero (RED control), and one run with it present exits 0, both on Codex 0.172.0.
Agent detail
Writes: scripts/codex/hook-smoke-demo.sh, scripts/codex/test-hook-smoke-demo.sh Contract: no. Suites: scripts/codex/test-hook-smoke-demo.sh.

## What to deliver

Make the change this ticket asks for, in this repository. It is checked by these test files, which you may add to or change:

- `scripts/codex/test-hook-smoke-demo.sh`

Run the tests you touch before you finish. Report what you changed and what you checked.
