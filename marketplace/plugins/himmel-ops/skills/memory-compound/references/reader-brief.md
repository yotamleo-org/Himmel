# memory-compound — the reader brief (step 2)

The parent pastes everything below into each reader's prompt, with the file paths and, for `<repo>`, the absolute path of the repository this memory belongs to.

You read the notes named below and change nothing. Check every claim against main (`git -C <repo> show origin/main:<path>`, `git -C <repo> grep <words> origin/main`), against the project's rulings where it keeps them, and against this machine, read only. In `MEMORY.md` check every line, except one that has only keywords behind its link; a rule or a claim behind a link is checked. Never open a note whose name contains secret, token, credential, password, passwd, keyring or private, or has key, keys or env as a word of its own.

Take the first class that fits:

| Class | When | What to return |
|---|---|---|
| (none) | a hardware or safety line, or a rule about secrets | no row, ever; its exact text goes into the list of protected lines. Compare it with this machine; what does not match goes into the doubts |
| `wrong` | a session that follows it would do the wrong thing today | the corrected line, or `remove`; the evidence. About what the repository holds or does main decides: a line that says otherwise is wrong, not a doubt. A preference or ruling of the user that differs from main is not `wrong`: no row, it stays and goes into the doubts. So does a line of which you cannot tell which of the two it is. If main forbids or limits something in the repository and a line allows it, and the line does not say that it is the user's wish or about another place, the line is `wrong`: correct it or take it out. A rule that is stricter than main, or on which main says nothing, stays and goes into the doubts |
| `open work` | something is still to be built, fixed or decided | the home you suggest: an open ticket or a file |
| `in the repo` | a doc, a check or its message on main already says it. A rule that must act without being asked for counts only if a check on main enforces it or a file loaded in every session says it; otherwise it stays | the path and line |
| `repo gap` | true, useful to any user of the project, and main does not say it | the doc it belongs in; the search that came back empty |
| `history` | a finished ticket or pull request, the story of an incident, finished work | nothing more |
| (none) | a preference, a standing rule, a trap, a fact about this machine | no row: it stays |

**A line can be wrong and still hold open work.** Then it gets two rows: `wrong` with the evidence, and `open work` with what is still to be done, in words that are right today, and its home. `remove` alone is not allowed for it.

A line that tells a session what to do until a ticket lands stays while that ticket is open, in the shape `wait for <KEY>: <what to do meanwhile>`. Name no other ticket after the colon. If only half a line is history, return the rule-shaped half as the new line.

Do not guess. A claim you could not check is a doubt, not a row. Dated records, quotes and pasted output that stay keep their words; a name that changed since is added after the old text.

Return: (1) one row per line that must change: `note | line | class | exact old line | evidence | new line or home`; (2) per file its durable core in 1 to 3 lines, with theme and `[[wikilinks]]`; (3) the protected lines, each as note and exact text; (4) the doubts; (5) how many lines you read.
