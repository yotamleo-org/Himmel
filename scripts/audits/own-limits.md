# Public account details

The daily station audit looks for account names, plan terms, allowances,
credit, dates, spending and machine limits that could identify the operator.
It reads only the rules you supply. Put a JSON array in
`~/.himmel/own-limits-rules.json`. Make it a regular file owned by you
with mode 600. Never check this file in.

Each rule is a nonempty array of literal terms that must all occur on
one line, ignoring case. Use distinguishing words alongside a number.
A number alone is refused. A made-up example is
`[["fictional account name"],["our example allocation","example amount"]]`.
Use a phrase specific to your own account so that an adjustable default,
a price list or a test number alone does not match. Review candidates
before deciding a match needs editing. The scan cannot infer ownership.

Run `python3 scripts/audits/own-limits.py` from the primary checkout.
Refresh origin/main before scanning. The output contains locations, line
numbers and one-based rule indices. A changed file in a pull request is
identified by its blob ID. Use the pull request's file list to look it up.
A rule in a path causes the path to be withheld. No matching text is printed.
Exit 0 means no new matches or the check was never set up.
Exit 1 means review the candidates and 2 means the scan was incomplete.
A match with the same place, rule terms and line content as in the last complete
daily run stays in the report and raises no new warning. While a notice is
undelivered, every match counts again.

Coverage includes text on origin/main, main commit messages, open pull
requests including their changed files, commits, discussion, reviews and
inline comments, plus merged titles and descriptions for rules found in
the current tree or open changes. Remote queries never contain the private
terms. If the rules file is missing, the check skips the scan, prints
`not set up`, ends with 0 and reports `setup: false`, only if there is no previous daily report or that report
also says `setup: false`. Status then shows "not set up".
Otherwise the missing file makes each run incomplete (exit 2)
until the rules return. An invalid rules file, a stale main tip, failed pages
and short lists with known totals also make the scan incomplete.
A concurrent edit can require a second pass.
Binary files, ticket trackers, deleted discussions and
older merged conversations are outside this check.

A detail that one commit of an open pull request adds to a file and a later
commit removes is not found, although the commit stays public: only the
net changed files and the commit messages are read.

The staged leak check already has a station denylist for exact strings.
It skips a missing list and runs before commit. No push check sees all
of these sources. Running the network scan there would delay every push.
