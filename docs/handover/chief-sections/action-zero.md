# Chief section — ACTION ZERO steps 2 to 7

Read on demand from the chief doc's `## ACTION ZERO`, when a verdict line is not `ok`. `action-zero.sh` already runs steps 2 through 6 and step 8 and prints one verdict line each; the full output sits in the `.action-zero.txt` file beside the chief doc. `<repo>` is the repo and `<root>` the handover root, both named in the doc's preface; `<prefix>` is the session prefix of the doc's step-1 call. Moved verbatim from the template.

2. **Locks at the ROOT, not your bucket** (the bucket reports a false "no held
   locks"): `HANDOVER_DIR="<root>" bash "<repo>/scripts/handover/queue-lock.sh" status --sweep "<root>"`.
   Expect the predecessor's lock plus one per live worker; quote every path.
3. **Head + remote:** `git -C "<repo>" log -1 --format=%H` and
   `git -C "<repo>" remote -v`, in the first bullet verbatim: every worker is cut
   from that head and remote.
4. **Usage:** `bash "<repo>/scripts/lib/usage-preflight.sh"` — never dispatch
   past a refusal.
5. **Worker processes:** `pgrep -af 'claude .*-n <prefix>-'` against step 1, then
   `bash "<repo>/scripts/himmel-doctor.sh" | grep C29`: **if it names YOU, your
   transcript is not being saved**, `scripts/context-fill.sh --percent` reads
   `UNKNOWN`, so hand over on a proxy and say so in bullet 1.
6. **Host load:** `uptime`; a vanished watcher proves nothing — poll CI by hand.
7. **The kit:** the path the doc's step 2 line names (tick, arm, `inbox-send.sh`).

A verdict line reads `ok`, or `<n> not ok` with each item (at most 10, then `+<n> more`; the whole list is in the `.action-zero.txt` file):

| line | meaning |
|---|---|
| `locks:` | the sweep of step 2. `STALE-DEAD <slug>` is a dead lock to clear; `manifest rows with no lock: <stem>` is a worker row whose doc is not held. |
| `head:` | step 3, the head sha and remote, for the first bullet. |
| `bank:` | step 4, the usage verdict. Anything but `PROCEED` stops dispatching. |
| `procs:` | step 5. `no manifest row: <session>` is a worker process the fleet manifest does not list; `manifest row with no process: <stem>` is a listed worker that is not running. |
| `c29:` | step 5's C29 line, only when it ran. |
| `load:` | step 6. |
| `lock:` | this document's lock state (step 8). |
