#!/usr/bin/env bash
# Promise: ShellCheck runs on the shared rented machine or the other machine in the pinned version, its findings come back with the paths of this checkout, its copy is removed, and no answer is never a pass.
# selector: names shellcheck-away.sh shellcheck-away-there.sh shellcheck-away-run.py pinned-shellcheck.sh requirements-shellcheck.txt
set -uo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
# shellcheck source=scripts/lib/prim.sh
. "$root/scripts/lib/prim.sh" || exit 2
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR XDG_CACHE_HOME
t=$(tmpdir) && t=$(cd "$t" && pwd -P) || exit 2
trap 'rm -rf "$t"' EXIT
export HOME="$t/home" FAR="$t/far" RENTED="$t/rented" HIMMEL_REPO="$t/tool" HIMMEL_MACHINES_CONFIG="$t/machines.json"
mkdir -p "$HOME" "$t/bin" "$t/work/lib" || exit 2
mkdir -p "$t/tool/scripts/cr" "$t/tool/scripts/vm/boat" && cp -R "$root/scripts/lib" "$t/tool/scripts/" && cp "$root"/scripts/cr/{shellcheck-away.sh,shellcheck-away-there.sh,shellcheck-away-run.py,pinned-shellcheck.sh} "$t/tool/scripts/cr/" || exit 2
cat > "$t/tool/scripts/vm/boat/boat-pool.sh" <<'FAKE'
#!/usr/bin/env bash
printf '%s\n' "$*" > "$RENTED.asked"
[ -f "$RENTED" ] && echo "$(cat "$RENTED") $(git -C "$4" rev-parse HEAD)" || { echo "not for a rented machine" >&2; exit 125; }
FAKE
away=$t/tool/scripts/cr/shellcheck-away.sh pinned=$root/scripts/cr/pinned-shellcheck.sh pins=$root/.github/ci-image/requirements-shellcheck.txt
version=$(sed -n 's/^shellcheck-py==\([0-9.]*\).*/\1/p' "$pins")

cat > "$t/bin/ssh" <<'FAKE'
#!/usr/bin/env bash
while [ "$#" -gt 0 ]; do case "$1" in -o) shift 2 ;; -O) exit 0 ;; *) break ;; esac; done
[ "$1" != dead ] || { echo 'ssh: no route to dead' >&2; exit 255; }
cd "$FAR" && HOME=$FAR exec sh -c "$2"
FAKE
program() {
    mkdir -p "$1/bin" && cat > "$1/bin/shellcheck" <<FAKE && chmod +x "$1/bin/shellcheck"
#!/usr/bin/env bash
if [ "\$1" = --version ]; then echo "version: $2"; exit 0; fi
printf '%s\n' "\$PWD" "\$@" > "$t/called"
if grep -q slowly "\${!#}"; then echo one >> "$t/slow"; sleep 2; fi
if grep -q broken lib/a.sh; then echo '[{"file":"lib/a.sh","line":1,"code":1,"message":"from there"}]'; exit 1; fi
if grep -q dies lib/a.sh; then exit 137; fi
if grep -q full lib/a.sh; then echo one >> "$t/tries"; echo "ShellCheck waits for a free place, 30 s so far" >&2; exit 75; fi
if grep -q mute lib/a.sh; then exit 0; fi
if grep -q object lib/a.sh; then echo '{}'; exit 0; fi
if grep -q false lib/a.sh; then echo '[{"file":"lib/a.sh"}]'; exit 0; fi
echo '[]'
FAKE
}
cat > "$t/bin/instabox" <<FAKE
#!/usr/bin/env bash
if [ "\$1" = delete-after ]; then echo "\$*" > "$t/renewed"; exit 0; fi
[ "\$1 \$3 \$4 \$6" = 'exec --stdin --timeout --' ] && [ "\$2" != gone ] || { echo 'no such machine' >&2; exit 1; }
cd "$t/box" && HOME=$t/box exec sh -c "\$7"
FAKE
printf '#!/usr/bin/env bash\nshift 3\nexec "$@"\n' > "$t/bin/timeout"
cat > "$t/bin/vm_stat" <<FAKE && echo 700000 > "$t/pages" || exit 2
#!/usr/bin/env bash
echo "Mach Virtual Memory Statistics: (page size of 16384 bytes)"
echo "Pages free:    \$(cat "$t/pages")."
FAKE
chmod +x "$t/bin/vm_stat" "$t/bin/ssh" "$t/bin/instabox" "$t/bin/timeout" && program "$t/box/.cache/himmel/shellcheck-$version" "${version%.*}" && program "$FAR/.cache/himmel/shellcheck-$version" "${version%.*}" || exit 2
export PATH="$t/bin:$PATH"
machine() { printf '{"machines":[{"id":"me","sshAlias":"localhost","capabilities":["shell"],"enabled":true}%s]}\n' "$1" > "$HIMMEL_MACHINES_CONFIG"; }
other=',{"id":"off","sshAlias":"dead","capabilities":["shell"],"enabled":false},{"id":"m","sshAlias":"mac","capabilities":["shell"],"enabled":true}'
cd "$t/work" && git init -q && echo ok > lib/a.sh && echo notes > notes.md && echo plain > app.cfg && printf '#!/bin/sh\n' > tool && echo 'external-sources=true' > .shellcheckrc && mkdir -p away/scripts/cr && echo "echo '[]'" > away/scripts/cr/shellcheck-away-there.sh && mkdir -p .github/ci-image && cp "$pins" .github/ci-image/ || exit 2
commit() { git add -A && git -c user.name=t -c user.email=t@localhost commit -qm "${1:-x}"; }
commit || exit 2
bad=0
say() { local rc=$?; if [ "$rc" = 0 ]; then echo "PASS $1"; else echo "FAIL $1"; bad=1; fi; }
copies() { find "$FAR" -maxdepth 1 -name '.himmel-shellcheck.*' | wc -l | tr -d ' '; }

bash "$away" open "$t/none" 2> /dev/null; [ "$?" = 3 ]; say "without a list of machines there is no other machine"
machine ""; bash "$away" open "$t/none" 2> /dev/null; [ "$?" = 3 ]; say "this computer is no other machine"
machine ',{"id":"d","sshAlias":"dead","capabilities":["shell"],"enabled":true}'
said=$(bash "$away" open "$t/gone" 2>&1); [ "$?:${said##*: }" = '1:no route to dead' ]; say "a machine that does not answer is an error with its reason"

machine "$other"
[ "$(bash "$away" open "$t/a")" = mac ] && [ "$(copies)" = 1 ]; say "the first machine in use is taken"
out=$("$t/a/shellcheck" --format=json -- "$t/work/lib/a.sh"); [ "$?:$out" = '0:[]' ]; say "a clean file passes"
[ "$(sed 1d "$t/called" | paste -sd ' ' -)" = '--format=json -- lib/a.sh' ] && case "$(head -n 1 "$t/called")" in */.himmel-shellcheck.*) ;; *) false ;; esac; say "it ran in the copy over there"
hold() { python3 -I -c 'import fcntl, sys, time; f = open(sys.argv[1], "a"); fcntl.flock(f, fcntl.LOCK_EX); time.sleep(20)' "$FAR/.cache/himmel/shellcheck-slot.$1" & }
forget() { rm -rf "$FAR/.cache/himmel/shellcheck-answers"; }
rm "$t/called"; out=$("$t/a/shellcheck" --format=json -- "$t/work/lib/a.sh"); [ "$?:$out" = '0:[]' ] && [ ! -e "$t/called" ]; say "the same content is not read a second time when it was clean"
"$t/a/shellcheck" --other -- "$t/work/lib/a.sh" > /dev/null; [ -e "$t/called" ]; say "but again with other options"
forget; hold 0
sleep 1; SECONDS=0
"$t/a/shellcheck" -- "$t/work/lib/a.sh" > /dev/null && [ "$SECONDS" -lt 10 ]; say "with one place taken it takes the free one"
{ echo slowly && head -c 200000 /dev/zero | tr '\0' '#'; } > lib/big.sh && commit && bash "$away" open "$t/m" > /dev/null
for n in $(jobs -p); do kill "$n"; done
hold 0
sleep 1; "$t/m/shellcheck" -- "$t/work/lib/big.sh" > /dev/null & waits=$!
sleep 3; kill -0 "$waits" 2> /dev/null && [ ! -e "$t/slow" ]; say "a big file does not take it: only one of them is read at a time"
for n in $(jobs -p); do kill "$n"; done
"$t/m/shellcheck" -- "$t/work/lib/big.sh" > /dev/null & waits=$!
"$t/m/shellcheck" -- "$t/work/lib/big.sh" > /dev/null; wait "$waits"; [ "$(cat "$t/slow")" = one ]; say "two checks that want the same big file at once read it one time"
bash "$away" close "$t/m"; git rm -qf lib/big.sh && commit
forget; hold 0
sleep 1; echo 400000 > "$t/pages"
"$t/a/shellcheck" -- "$t/work/lib/a.sh" > /dev/null & waits=$!
sleep 3; kill -0 "$waits" 2> /dev/null; say "with less than 8 GB free there is one place"
echo 700000 > "$t/pages"; wait "$waits"; say "and it goes on when memory is free again"
forget; hold 1
sleep 1; "$t/a/shellcheck" -- "$t/work/lib/a.sh" > /dev/null & waits=$!
sleep 3; kill -0 "$waits" 2> /dev/null; say "with both places taken it waits"
for n in $(jobs -p); do kill "$n"; done
there=$(head -n 1 "$t/called"); [ "$(cd "$there" && find . -type f | sort | paste -sd ' ' -)" = './.shellcheckrc ./away/scripts/cr/shellcheck-away-there.sh ./lib/a.sh ./tool' ]; say "only shell files and the settings of ShellCheck are copied"
bash "$away" close "$t/a"; [ "$(copies)" = 0 ]; say "the copy is removed"
mkdir "$FAR/.himmel-shellcheck.old" "$FAR/.himmel-shellcheck.new" && touch -t 202001010000 "$FAR/.himmel-shellcheck.old"
bash "$away" open "$t/d" > /dev/null; [ ! -e "$FAR/.himmel-shellcheck.old" ] && [ -e "$FAR/.himmel-shellcheck.new" ]; say "a copy that a killed check left is removed after a day, a newer one stays"
bash "$away" close "$t/d"; rmdir "$FAR/.himmel-shellcheck.new"

echo ". \"\$here/My A.sh\"" > lib/c.sh && echo ok > "lib/my a.sh" && ln -s nowhere a.sh && echo "# lib/a.sh" > lib/d.sh && commit && bash "$away" open "$t/k" > /dev/null && "$t/k/shellcheck" -- "$t/work/lib/c.sh" "$t/work/lib/d.sh" > /dev/null; bash "$away" close "$t/k"
echo 'ok 2' > "lib/my a.sh" && commit && bash "$away" open "$t/l" > /dev/null; rm "$t/called"
"$t/l/shellcheck" -- "$t/work/lib/d.sh" > /dev/null && [ ! -e "$t/called" ] && "$t/l/shellcheck" -- "$t/work/lib/c.sh" > /dev/null && [ -e "$t/called" ]; say "a file is read again when one that it loads changed, and only then, also with a space, other capitals and a dead link of that name"
bash "$away" close "$t/l"
echo broken > lib/a.sh && commit && echo ok > lib/a.sh
bash "$away" open "$t/b" > /dev/null; out=$("$t/b/shellcheck" -- "$t/work/lib/a.sh"); [ "$?:$(jq -r '.[0].file' <<< "$out")" = "1:$t/work/lib/a.sh" ]; say "a finding comes back with the path of this checkout, from what is committed, also when the checkout holds a file named like the runner"
rm "$t/called"; again=$("$t/b/shellcheck" -- "$t/work/lib/a.sh"); [ "$?:$again" = "1:$out" ] && [ ! -e "$t/called" ]; say "a finding is not looked for a second time either, and stays a finding"
bash "$away" close "$t/b"
echo ok > lib/a.sh && echo '. lib/a.sh' > lib/e.sh && commit && bash "$away" open "$t/p" > /dev/null && out=$("$t/p/shellcheck" -- "$t/work/lib/e.sh"); first="$?:$out"; bash "$away" close "$t/p"
echo broken again > lib/a.sh && commit && bash "$away" open "$t/q" > /dev/null; "$t/q/shellcheck" -- "$t/work/lib/e.sh" > /dev/null; [ "$first:$?" = '0:[]:1' ]; say "a clean file turns red when a file that it loads changed"
bash "$away" close "$t/q"; git rm -qf lib/e.sh && commit
echo dies > lib/a.sh && commit
bash "$away" open "$t/c" > /dev/null; "$t/c/shellcheck" -- "$t/work/lib/a.sh" > /dev/null; [ "$?" = 137 ]; say "a ShellCheck that dies there is no pass"
bash "$away" close "$t/c"
echo full > lib/a.sh && commit
bash "$away" open "$t/n" > /dev/null; said=$("$t/n/shellcheck" -- "$t/work/lib/a.sh" 2>&1); [ "$?:$said:$(cat "$t/tries")" = 75::one ]; say "a place that did not come free in time is not waited for twice"
for _ in 1 2 3 4 5; do [ -s "$t/n/waits" ] || sleep 1; done; [ "$(cat "$t/n/waits")" = 'ShellCheck waits for a free place, 30 s so far' ]; say "the line of a waiting run is kept apart for the check to show"
bash "$away" close "$t/n"
echo false > lib/a.sh && commit
bash "$away" open "$t/f" > /dev/null; "$t/f/shellcheck" -- "$t/work/lib/a.sh" > /dev/null 2>&1; [ "$?" = 2 ]; say "a good end with findings is no pass"
bash "$away" close "$t/f"
echo object > lib/a.sh && commit
bash "$away" open "$t/o" > /dev/null; "$t/o/shellcheck" -- "$t/work/lib/a.sh" > /dev/null 2>&1; [ "$?" = 2 ]; say "a good end without a list is no pass"
bash "$away" close "$t/o"
echo mute > lib/a.sh && commit
bash "$away" open "$t/e" > /dev/null; "$t/e/shellcheck" -- "$t/work/lib/a.sh" > /dev/null 2>&1; [ "$?" = 2 ]; say "an end without a result is no pass"
bash "$away" close "$t/e"

boxed() { find "$t/box" -maxdepth 1 -name '.himmel-shellcheck.*' | wc -l | tr -d ' '; }
echo broken > lib/a.sh && commit
bash "$away" open "$t/g" "$t/work" 2> "$t/why" > "$t/host"; [ "$(cat "$t/host"):$(cat "$t/why")" = 'mac:not for a rented machine' ] && [ "$(cat "$RENTED.asked")" = "lint-machine --billed --worktree $t/work" ]; say "a change that may not go to a rented machine goes to the other one, with the reason"
bash "$away" close "$t/g"
echo gone > "$RENTED"; [ "$(bash "$away" open "$t/h" "$t/work" 2> /dev/null)" = mac ]; say "a rented machine without an answer: the other one takes it"
bash "$away" close "$t/h"
echo box > "$RENTED"; git clone -q "$t/work" "$t/moved" && git -C "$t/moved" -c user.name=t -c user.email=t@localhost commit -q --allow-empty -m later
[ "$(bash "$away" open "$t/m" "$t/moved" 2> /dev/null)" = mac ]; say "a worktree that moved on after the files were packed sends nothing to the rented machine"
bash "$away" close "$t/m"
[ "$(bash "$away" open "$t/i" "$t/work")" = box ] && [ "$(boxed):$(copies):$(cat "$t/i/places")" = 1:0:8 ]; say "a change that may go there runs on the shared rented machine, eight at once"
out=$("$t/i/shellcheck" -- "$t/work/lib/a.sh"); [ "$?:$(jq -r '.[0].file' <<< "$out")" = "1:$t/work/lib/a.sh" ] && [ "$(cat "$t/renewed")" = 'delete-after box 12m --yes' ]; say "its findings come back, and each use moves the end of the machine"
bash "$away" close "$t/i"; [ "$(boxed)" = 0 ]; say "its copy is removed"

rm "$RENTED"; git checkout -q -b change && echo ok > lib/a.sh && echo ok > lib/é.sh && commit && git checkout -q - && echo '. lib/a.sh' > lib/b.sh && commit && git -c user.name=t -c user.email=t@localhost merge -q -m join change
bash "$away" open "$t/j" > /dev/null 2>&1; rm -f "$t/called"; forget
out=$("$t/j/shellcheck" -- "$t/work/lib/b.sh"); [ "$?:$out" = '0:[]' ] && [ ! -e "$t/called" ] && [ -s "$t/j/left" ]; say "the other machine does not read a file the change does not touch, and it is noted"
"$t/j/shellcheck" -- "$t/work/lib/a.sh" > /dev/null && [ -e "$t/called" ]; say "a file the change touches is read"
rm -f "$t/called"; forget; "$t/j/shellcheck" -- "$t/work/lib/é.sh" > /dev/null && [ -e "$t/called" ]; say "also when git would quote its name"
bash "$away" close "$t/j"

cat > "$t/bin/python3" <<'FAKE'
#!/usr/bin/env bash
while [ "$1" != --target ]; do shift; done
[ -d "$MADE" ] && cp -R "$MADE/bin" "$2/"
FAKE
chmod +x "$t/bin/python3" && program "$t/right" "${version%.*}" && program "$t/wrong" 0.1 || exit 2
MADE=$t/wrong bash "$pinned" "$pins" > /dev/null 2>&1; [ "$?" = 1 ] && [ ! -e "$HOME/.cache/himmel/shellcheck-$version" ]; say "another version is refused and not kept"
at=$(MADE=$t/right bash "$pinned" "$pins" 2> /dev/null) && [ -x "$at/shellcheck" ]; say "the pinned version is installed once"
[ "$(MADE=$t/none bash "$pinned" "$pins")" = "$at" ]; say "and used again without an install"
exit "$bad"
