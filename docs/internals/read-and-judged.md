# What the reviewers said, tied to the version

`scripts/station-ops/read-result.py` marks a version of a pull request on GitHub with what its reviewers said about
exactly that version. Nobody's word is passed on by hand: the command reads the reviewer's own last answer and model
from T3 Code's record. GitHub ties a status to one commit, so a new version has none.

```bash
python3 scripts/station-ops/read-result.py <pr> reader <thread>      # judge and guard the same way
python3 scripts/station-ops/read-result.py <pr> reader accepted      # a point the chief accepted
python3 scripts/station-ops/read-result.py <pr> join <old version>   # after a pure join with main
```

| Status | Set when |
|---|---|
| `reader`, `judge`, `guard reader` | The last answer of that thread ends with the line `<full version> reader: none` (or `judge`, `guard reader`) and the version is GitHub's current one |
| `read-and-judged` | Reader and judge are there, and for a path of main's `scripts/ci/ci-trust-paths.txt` the guard reader too; also for a change of 300 files or more, because GitHub names no more |

It marks nothing when the answer names findings or another version, when the model that read also wrote a part of the
change (the `Co-Authored-By` lines), or when the pull request is not open or does not go to main.

- **Text of a status:** the model, the lines of the change at the first reading and now, and the round. These numbers
  only show that a change grows; they refuse nothing.
- **A point the chief accepted** instead of a repair: the registered chief writes the line
  `<full version> reader accepted: <file>:<line>` in the chief's own thread. The status then says "accepted by the
  chief" and that place. Free text and a file outside the change are not taken, because everybody can read a status.
- **A join with main** makes a new version of the same change. The marks go over when every new commit is a join with
  main exactly as Git makes it, and the change against main has the same patch sum. Otherwise the reviewer looks again.

For now the statuses only inform; no check asks for them. All agents use one GitHub account, so they stop mistakes, not
somebody who sets a status by hand.
