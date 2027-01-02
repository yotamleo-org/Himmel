#!/usr/bin/env bash
# Promise: a project can use its GitHub issues as tickets, its commits must name one, and the project beside it keeps its own ticket system.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=scripts/lib/fixture-tempdir.sh
. "$ROOT/scripts/lib/fixture-tempdir.sh"
T=$(fixture_mktemp_dir) || exit 1
trap 'rm -rf "$T"' EXIT

FAILED=0
eq() { if [ "$2" = "$3" ]; then echo "PASS: $1"; else echo "FAIL: $1: want [$2] got [$3]"; FAILED=1; fi; }
has() { case "$3" in *"$2"*) echo "PASS: $1" ;; *) echo "FAIL: $1: [$2] not in [$3]"; FAILED=1 ;; esac; }

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR TRACKER FORGE TICKET_ID_PATTERN TICKET_ID_REQUIRED JIRA_PROJECT_KEY GH_CMD TRACKER_STORE HIMMEL_PROFILE HANDOVER_DIR USER_SLUG
mkdir "$T/home" "$T/config" "$T/garden" "$T/shed"
export HOME="$T/home" HIMMEL_CONFIG_DIR="$T/config" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null GH_STATE="$T/gh.json"

cat > "$T/gh" <<'STUB'
#!/usr/bin/env node
const fs = require('fs');
const argv = process.argv.slice(2), file = process.env.GH_STATE;
const s = JSON.parse(fs.readFileSync(file, 'utf8'));
const opt = (n) => { const i = argv.indexOf(n); return i < 0 ? undefined : argv[i + 1]; };
const end = (code, text) => { process.stderr.write(text); process.exit(code); };
s.calls.push(argv.join(' '));
fs.writeFileSync(file, JSON.stringify(s));
if (opt('--repo') !== 'github.com/o/garden') end(1, `wrong repo ${opt('--repo')}`);
if (s.mode === 'signed-out') end(4, 'To get started with GitHub CLI, please run:  gh auth login');
if (s.mode === 'issues-off') end(1, "the 'o/garden' repository has disabled issues");
if (s.mode === 'hangs') { setTimeout(() => {}, 60000); return; }
const [what, verb, n] = argv, url = (i) => `https://github.com/o/garden/${i.pull ? 'pull' : 'issues'}/${i.number}`;
const issue = () => s.issues.find((i) => i.number === Number(n)) || end(1, `GraphQL: Could not resolve to an issue or pull request with the number of ${n}. (repository.issue)`);
const shown = (i) => ({ ...i, url: url(i), labels: i.labels.map((name) => ({ name })) });
const text = () => (opt('--body-file') ? fs.readFileSync(opt('--body-file'), 'utf8') : opt('--body'));
if (what === 'issue' && verb === 'create') {
  const i = { number: s.issues.length + 1, title: opt('--title'), body: text(), state: 'OPEN', labels: [], comments: [] };
  s.issues.push(i);
  console.log(url(i));
} else if (what === 'issue' && verb === 'view') console.log(JSON.stringify(shown(issue())));
else if (what === 'issue' && verb === 'comment') issue().comments.push(text());
else if (what === 'issue' && verb === 'close') issue().state = 'CLOSED';
else if (what === 'issue' && verb === 'edit') {
  const i = issue(), add = opt('--add-label'), drop = (opt('--remove-label') || '').split(',');
  if (add && !s.labels.includes(add)) end(1, `'${add}' not found`);
  i.labels = i.labels.filter((l) => !drop.includes(l)).concat(add || []);
} else if (what === 'issue' && verb === 'list') {
  console.log(JSON.stringify(s.issues.filter((i) => !i.pull && (opt('--state') === 'all' || i.state === (opt('--state') === 'closed' ? 'CLOSED' : 'OPEN'))).map(shown)));
} else if (what === 'label' && verb === 'list') console.log(JSON.stringify(s.labels.map((name) => ({ name }))));
else if (what === 'label' && verb === 'create') s.labels.push(n);
else end(2, `stub: ${argv.join(' ')}`);
fs.writeFileSync(file, JSON.stringify(s));
STUB
chmod +x "$T/gh"
export GH_CMD="$T/gh"

state() { node -e 'const fs=require("fs"),f=process.env.GH_STATE,s=fs.existsSync(f)?JSON.parse(fs.readFileSync(f,"utf8")):{mode:"",issues:[],labels:["bug"],calls:[]};const r=new Function("s","return "+process.argv[1])(s);fs.writeFileSync(f,JSON.stringify(s));if(typeof r==="string")process.stdout.write(r)' "$1"; }
ticket() { bash "$ROOT/scripts/ticket.sh" "$@"; }
field() { ticket get "$1" | node -e 'process.stdout.write(String(JSON.parse(require("fs").readFileSync(0,"utf8"))[process.argv[1]]))' "$2"; }

git init -q "$T/garden"
git -C "$T/garden" remote add origin git@github.com:o/garden.git
git init -q "$T/shed"
mkdir "$T/garden/.himmel"
echo 'TRACKER=github' > "$T/garden/.himmel/project.conf"
echo 'TRACKER=local' > "$T/config/himmel.conf"
cd "$T/garden" || exit 1
state '""'

printf 'The roses are dry.\n' > "$T/body.md"
eq "a new ticket prints the number of the issue" '#1' "$(ticket new 'Water the roses' "$T/body.md")"
eq "its title is read back" 'Water the roses' "$(field '#1' title)"
has "its text is read back" 'The roses are dry.' "$(field '#1' body)"
eq "a new ticket is to do" 'To Do' "$(field '#1' status)"

export HIMMEL_MINERVA_GATE=off
ticket status '#1' 'In Progress'
eq "begun: the status" 'In Progress' "$(field 1 status)"
eq "begun: a project without such a label gets one" 'bug,in progress' "$(state 's.labels.join()')"
ticket status '#1' 'In Review'
eq "in review: one label, the old one is off" 'in review' "$(state 's.issues[0].labels.join()')"
ticket status '#1' 'In Progress'
eq "sent back from review" 'In Progress' "$(field '#1' status)"
ticket comment '#1' "$T/body.md"
has "a comment arrives" 'The roses are dry.' "$(state 's.issues[0].comments.join()')"
ticket status '#1' Done
eq "done: the issue is closed" 'CLOSED' "$(state 's.issues[0].state')"
eq "done: its label is off" '' "$(state 's.issues[0].labels.join()')"
state 's.issues[0].labels=["in review"],""'
ticket status '#1' Done
eq "closed by the merge: Done still takes the label off" '' "$(state 's.issues[0].labels.join()')"

state 's.labels=["bug","Status: Doing","Needs review"],""'
eq "a second ticket" '#2' "$(ticket new 'Cut the grass')"
has "begun: it says how a pull request names the issue" 'Write "Fixes #2"' "$(ticket status '#2' 'In Progress' 2>&1)"
eq "a label of the project that means it is used" 'Status: Doing' "$(state 's.issues[1].labels.join()')"
ticket status '#2' 'In Review'
eq "the same for review" 'Needs review' "$(state 's.issues[1].labels.join()')"
eq "no second label was made" 'bug,Status: Doing,Needs review' "$(state 's.labels.join()')"
eq "the list names both" "$(printf '#1\tDone\tWater the roses\n#2\tIn Review\tCut the grass')" "$(ticket list)"
eq "the list of one status" "$(printf '#2\tIn Review\tCut the grass')" "$(ticket list 'status=In Review')"

eq "himmelctl ticket is the same command" "$(ticket list)" "$(node "$ROOT/scripts/himmelctl/bin.js" ticket list)"

ln -s "$ROOT" "$T/linked"
bash "$T/linked/scripts/ticket.sh" status '#2' 'In Progress' 2> "$T/said"
eq "reached through a linked folder, Himmel still sets the status" 'Status: Doing' "$(state 's.issues[1].labels.join()')"

state 's.issues.push({number:3,pull:true,title:"a change",body:"",state:"OPEN",labels:[],comments:[]}),""'
out=$(ticket comment '#3' "$T/body.md" 2>&1); rc=$?
eq "a pull request is no ticket: exit" 3 "$rc"
eq "a pull request is no ticket: nothing is written" 0 "$(state 'String(s.issues[2].comments.length)')"
out=$(ticket get '#99' 2>&1); rc=$?
eq "an unknown ticket: exit" 3 "$rc"
has "an unknown ticket: one sentence" 'There is no ticket #99' "$out"
out=$(ticket get 'x; y' 2>&1); rc=$?
eq "something that is no number" 2 "$rc"

says() {
    local out rc
    state "s.mode='$1',''"
    out=$(TRACKER_GITHUB_TIMEOUT_SECS=2 ticket new x 2>&1); rc=$?
    eq "$1: exit" 1 "$rc"
    eq "$1: one sentence says what to do" "$2" "$out"
    state "s.mode='',''"
}
says signed-out 'You are not signed in to GitHub. Run: gh auth login'
says issues-off "Issues are turned off for this project. Turn them on in the project's settings on GitHub, or choose another ticket system."
says hangs 'GitHub did not answer in time. Try again.'
out=$(GH_CMD="$T/no-gh" ticket list 2>&1)
eq "without gh" "GitHub's tool \"gh\" is not installed. Get it at cli.github.com, then try again." "$out"

commit() { printf '%s\n' "$1" > "$T/msg"; bash "$ROOT/scripts/hooks/check-commit-msg.sh" "$T/msg" >/dev/null 2>&1; echo $?; }
eq "a commit with #2 passes" 0 "$(commit 'fix: cut the grass (#2)')"
eq "a commit without a ticket is refused" 1 "$(commit 'fix: cut the grass')"
eq "a commit with a number of the local list is refused" 1 "$(commit 'fix: cut the grass (LOCAL-2)')"

cd "$T/shed" || exit 1
export TRACKER_STORE="$T/list"
eq "the other project keeps its local list" 'LOCAL-1' "$(ticket new 'Mend the door')"
eq "and GitHub heard nothing of it" 3 "$(state 'String(s.issues.length)')"
eq "himmelctl ticket reads it too" "$(printf 'LOCAL-1\tTo Do\tMend the door')" "$(node "$ROOT/scripts/himmelctl/bin.js" ticket list)"
unset TRACKER_STORE
git config user.name t
git config user.email t@example.invalid
eq "a project that never had a ticket: an empty list" 'rc=0' "$(ticket list 2>&1; echo "rc=$?")"
eq "and its first ticket" 'LOCAL-1' "$(ticket new 'Oil the hinge' 2>&1)"
git commit -q --allow-empty -m start
git worktree add -q "$T/shed-2"
eq "a worker's worktree sees the same list" "$(printf 'LOCAL-1\tTo Do\tOil the hinge')" "$(cd "$T/shed-2" && ticket list)"
mkdir "$T/shed-2/handovers"
eq "also when the worktree has a folder of that name" 'LOCAL-2' "$(cd "$T/shed-2" && ticket new 'Paint the gate')"
git init -q --separate-git-dir "$T/barn-git" "$T/barn"
git -C "$T/barn" config user.name t
eq "Git's data stands elsewhere: the first ticket" 'LOCAL-1' "$(cd "$T/barn" && ticket new 'Sweep the floor' 2>&1)"
eq "and the list is in the project" 1 "$(find "$T/barn/handovers" -name LOCAL-1.md | wc -l | tr -d ' ')"
mkdir "$T/meta"
git init -q --separate-git-dir "$T/meta/.git" "$T/mill"
git -C "$T/mill" config user.name t
git -C "$T/mill" config user.email t@example.invalid
git -C "$T/mill" config core.worktree "$T/mill"
git -C "$T/mill" commit -q --allow-empty -m start
git -C "$T/mill" worktree add -q "$T/mill-2"
out=$(cd "$T/mill-2" && ticket new 'Grease the wheel' 2>&1); rc=$?
eq "a worktree that cannot know the main folder: exit" 2 "$rc"
has "says what to set" 'set HANDOVER_DIR' "$out"
eq "and writes nothing beside Git's data" '' "$(find "$T/meta/handovers" 2>/dev/null)"
out=$(TRACKER=none ticket list 2>&1); rc=$?
eq "no tickets: exit" 4 "$rc"

exit "$FAILED"
