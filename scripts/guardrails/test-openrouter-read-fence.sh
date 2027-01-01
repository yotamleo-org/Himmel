#!/usr/bin/env bash
# Promise: the OpenRouter read fence stops denying .salus, phi-root, egress-denylist and private-vault reads, or stops failing closed on bad input.
set -u
set +B
HERE="$(cd "$(dirname "$0")" && pwd)"
FENCE="$HERE/openrouter-read-fence.sh"
FAILS=0
PASSES=0

W="$(mktemp -d "${TMPDIR:?}/or-fence.XXXXXX")" || exit 1
trap 'rm -rf "$W"' EXIT
H="$W/home"
V="$W/luna"
R="$W/repo"
mkdir -p "$H/.config/claude-glm" "$V/.obsidian" "$V/Personal/diary" "$V/Clippings" "$V/handovers/day" "$V/notes" \
  "$W/phi/chart" "$W/denied/proj" "$W/salus-ws/src" "$R/src"
: > "$W/salus-ws/.salus"
printf 'x\n' > "$V/Personal/diary/e.md"
printf 'x\n' > "$V/Clippings/c.md"
printf 'x\n' > "$V/handovers/day/h.md"
printf 'x\n' > "$V/notes/n.md"
printf 'x\n' > "$W/phi/chart/p.txt"
printf 'x\n' > "$W/denied/proj/d.txt"
printf 'x\n' > "$W/salus-ws/src/s.txt"
printf 'x\n' > "$R/src/a.txt"
printf '%s\n' "$W/phi" > "$H/.config/claude-glm/phi-roots"
printf '%s\n' "$W/denied" > "$H/.config/claude-glm/egress-denylist"
ln -s "$V/Personal" "$R/link-personal"
ln -s "$W/salus-ws" "$R/link-salus"
ln -s ../Personal "$V/handovers/esc"

fence() { ( cd "$R" && HOME="$H" LUNA_VAULT_PATH="$V" bash "$FENCE" ) 2>"$W/err.txt"; }

expect() {
  local name="$1" want="$2" json="$3" got
  printf '%s' "$json" | fence >/dev/null
  got=$?
  if [ "$got" -eq "$want" ]; then
    PASSES=$((PASSES + 1)); echo "ok: $name"
  else
    FAILS=$((FAILS + 1)); echo "FAIL: $name (exit $got, want $want)"; cat "$W/err.txt"
  fi
}

call() { printf '{"tool_name":"%s","cwd":"%s","tool_input":%s}' "$1" "$R" "$2"; }

for tool in Read Edit Write; do
  expect "$tool denies luna Personal" 2 "$(call "$tool" "{\"file_path\":\"$V/Personal/diary/e.md\"}")"
  expect "$tool denies luna Clippings" 2 "$(call "$tool" "{\"file_path\":\"$V/Clippings/c.md\"}")"
  expect "$tool denies a non-handovers vault path" 2 "$(call "$tool" "{\"file_path\":\"$V/notes/n.md\"}")"
  expect "$tool denies a .salus marked workspace file" 2 "$(call "$tool" "{\"file_path\":\"$W/salus-ws/src/s.txt\"}")"
  expect "$tool denies the .salus marker itself" 2 "$(call "$tool" "{\"file_path\":\"$W/salus-ws/.salus\"}")"
  expect "$tool denies a phi-roots path" 2 "$(call "$tool" "{\"file_path\":\"$W/phi/chart/p.txt\"}")"
  expect "$tool denies an egress-denylist path" 2 "$(call "$tool" "{\"file_path\":\"$W/denied/proj/d.txt\"}")"
  expect "$tool allows luna handovers" 0 "$(call "$tool" "{\"file_path\":\"$V/handovers/day/h.md\"}")"
  expect "$tool allows a code repo path" 0 "$(call "$tool" "{\"file_path\":\"$R/src/a.txt\"}")"
done

expect "relative traversal out of the repo into Personal denied" 2 "$(call Read "{\"file_path\":\"../luna/Personal/diary/e.md\"}")"
expect "traversal through handovers into Personal denied" 2 "$(call Read "{\"file_path\":\"$V/handovers/../Personal/diary/e.md\"}")"
expect "symlink in the repo to Personal denied" 2 "$(call Read "{\"file_path\":\"$R/link-personal/diary/e.md\"}")"
expect "symlink in the repo to a salus workspace denied" 2 "$(call Read "{\"file_path\":\"$R/link-salus/src/s.txt\"}")"
expect "symlink inside handovers escaping to Personal denied" 2 "$(call Read "{\"file_path\":\"$V/handovers/esc/diary/e.md\"}")"
expect "symlink then dotdot cannot skip the link target" 2 "$(call Read "{\"file_path\":\"$R/link-personal/../Clippings/c.md\"}")"
expect "tilde-style HOME path into a phi root is resolved" 2 "$(call Read "{\"file_path\":\"~/../phi/chart/p.txt\"}")"
expect "notebook_path under Personal denied" 2 "$(call NotebookEdit "{\"notebook_path\":\"$V/Personal/diary/e.md\"}")"

expect "Grep path under Personal denied" 2 "$(call Grep "{\"pattern\":\"x\",\"path\":\"$V/Personal\"}")"
expect "Grep path at the vault root denied" 2 "$(call Grep "{\"pattern\":\"x\",\"path\":\"$V\"}")"
expect "Grep from a directory containing the vault denied" 2 "$(call Grep "{\"pattern\":\"x\",\"path\":\"$W\"}")"
expect "Grep in the code repo allowed" 0 "$(call Grep "{\"pattern\":\"x\",\"path\":\"$R/src\"}")"
expect "Grep glob filter with traversal denied" 2 "$(call Grep "{\"pattern\":\"x\",\"path\":\"$R\",\"glob\":\"../luna/**\"}")"
expect "Glob pattern under Clippings denied" 2 "$(call Glob "{\"pattern\":\"$V/Clippings/*.md\"}")"
expect "Glob wildcard above the vault denied" 2 "$(call Glob "{\"pattern\":\"$W/lu*/Personal/*\"}")"
expect "Glob traversal after a wildcard denied" 2 "$(call Glob "{\"pattern\":\"src/*/../../../luna/Personal/*\"}")"
expect "Glob in the repo allowed" 0 "$(call Glob "{\"pattern\":\"**/*.txt\",\"path\":\"$R/src\"}")"
expect "Glob from a repo holding a symlink to Personal denied" 2 "$(call Glob "{\"pattern\":\"src/**/*.txt\",\"path\":\"$R\"}")"
expect "Glob over handovers allowed" 0 "$(call Glob "{\"pattern\":\"$V/handovers/day/**/*.md\"}")"
expect "Glob over handovers holding an escape symlink denied" 2 "$(call Glob "{\"pattern\":\"$V/handovers/**/*.md\"}")"

expect "Bash cat Personal denied" 2 "$(call Bash "{\"command\":\"cat $V/Personal/diary/e.md\"}")"
expect "Bash quoted Personal path denied" 2 "$(call Bash "{\"command\":\"cat \\\"$V/Personal/diary/e.md\\\"\"}")"
expect "Bash relative traversal denied" 2 "$(call Bash "{\"command\":\"cat ../luna/Clippings/c.md\"}")"
expect "Bash piped read of a phi root denied" 2 "$(call Bash "{\"command\":\"ls -la $W/phi/chart | head\"}")"
expect "Bash .salus mention denied" 2 "$(call Bash "{\"command\":\"cat $W/salus-ws/.salus\"}")"
expect "Bash assignment to a private path denied" 2 "$(call Bash "{\"command\":\"F=$V/Personal/diary/e.md; cat \$F\"}")"
expect "Bash unresolvable expansion in a path denied" 2 "$(call Bash "{\"command\":\"cat \$X/Personal/diary/e.md\"}")"
expect "Bash glob that can reach Personal denied" 2 "$(call Bash "{\"command\":\"cat $W/lu*/Personal/diary/*\"}")"
expect "Bash find over the dir holding the vault denied" 2 "$(call Bash "{\"command\":\"find $W -name '*.md'\"}")"
expect "Bash cat handovers allowed" 0 "$(call Bash "{\"command\":\"cat $V/handovers/day/h.md\"}")"
expect "Bash in the code repo allowed" 0 "$(call Bash "{\"command\":\"grep -rn x $R/src | wc -l; git status\"}")"
expect "Bash with no path allowed" 0 "$(call Bash "{\"command\":\"echo hello\"}")"

printf '{"tool_name":"Read","cwd":"%s","tool_input":{"file_path":"%s"}}' "$V/Personal" "$R/src/a.txt" | fence >/dev/null
rc=$?
if [ "$rc" -eq 2 ]; then PASSES=$((PASSES + 1)); echo "ok: a session cwd inside Personal denies everything"; else FAILS=$((FAILS + 1)); echo "FAIL: cwd in Personal allowed (exit $rc)"; fi

OBS="$W/other-vault"
mkdir -p "$OBS/.obsidian" "$OBS/Private" "$OBS/handovers"
printf 'x\n' > "$OBS/Private/p.md"
printf 'x\n' > "$OBS/handovers/h.md"
printf '%s' "$(call Read "{\"file_path\":\"$OBS/Private/p.md\"}")" | ( cd "$R" && HOME="$H" bash "$FENCE" >/dev/null 2>&1 )
rc=$?
if [ "$rc" -eq 2 ]; then PASSES=$((PASSES + 1)); echo "ok: an .obsidian marked vault without env is private outside handovers"; else FAILS=$((FAILS + 1)); echo "FAIL: marker-detected vault read allowed (exit $rc)"; fi
printf '%s' "$(call Read "{\"file_path\":\"$OBS/handovers/h.md\"}")" | ( cd "$R" && HOME="$H" bash "$FENCE" >/dev/null 2>&1 )
rc=$?
if [ "$rc" -eq 0 ]; then PASSES=$((PASSES + 1)); echo "ok: an .obsidian marked vault allows its handovers"; else FAILS=$((FAILS + 1)); echo "FAIL: marker vault handovers denied (exit $rc)"; fi

expect "malformed JSON denied" 2 '{"tool_name":"Read",'
expect "empty payload denied" 2 ''
expect "non-object payload denied" 2 '["Read"]'
expect "missing tool_name denied" 2 "{\"cwd\":\"$R\",\"tool_input\":{\"file_path\":\"$R/src/a.txt\"}}"
expect "non-object tool_input denied" 2 "{\"tool_name\":\"Read\",\"cwd\":\"$R\",\"tool_input\":\"x\"}"
expect "non-string file_path denied" 2 "$(call Read '{"file_path":42}')"
expect "a tool with no path field allowed" 0 "$(call WebFetch '{"url":"https://example.com"}')"

mkdir -p "$W/home2/.config/claude-glm/phi-roots"
printf '%s' "$(call Read "{\"file_path\":\"$R/src/a.txt\"}")" | ( cd "$R" && HOME="$W/home2" bash "$FENCE" >/dev/null 2>&1 )
rc=$?
if [ "$rc" -eq 2 ]; then PASSES=$((PASSES + 1)); echo "ok: phi-roots that is not a readable file fails closed"; else FAILS=$((FAILS + 1)); echo "FAIL: unreadable phi-roots allowed (exit $rc)"; fi

mkdir -p "$W/home3/.config/claude-glm"
printf '%s\n' "$W/phi" > "$W/home3/.config/claude-glm/egress-denylist"
chmod 000 "$W/home3/.config/claude-glm/egress-denylist"
if [ -r "$W/home3/.config/claude-glm/egress-denylist" ]; then
  echo "skip: this user reads a mode-000 file (root)"
else
  printf '%s' "$(call Read "{\"file_path\":\"$R/src/a.txt\"}")" | ( cd "$R" && HOME="$W/home3" bash "$FENCE" >/dev/null 2>&1 )
  rc=$?
  if [ "$rc" -eq 2 ]; then PASSES=$((PASSES + 1)); echo "ok: an unreadable egress-denylist fails closed"; else FAILS=$((FAILS + 1)); echo "FAIL: unreadable egress-denylist allowed (exit $rc)"; fi
fi
chmod 600 "$W/home3/.config/claude-glm/egress-denylist"

printf '%s' "$(call Read "{\"file_path\":\"$R/src/a.txt\"}")" | ( cd "$R" && env -u HOME PATH="$PATH" bash "$FENCE" >/dev/null 2>&1 )
rc=$?
if [ "$rc" -eq 2 ]; then PASSES=$((PASSES + 1)); echo "ok: unset HOME fails closed"; else FAILS=$((FAILS + 1)); echo "FAIL: unset HOME allowed (exit $rc)"; fi

printf '%s' "$(call Read "{\"file_path\":\"$R/src/a.txt\"}")" | ( cd "$R" && HOME="$H" PATH="/nonexistent-bin" /bin/bash "$FENCE" >/dev/null 2>&1 )
rc=$?
if [ "$rc" -eq 2 ]; then PASSES=$((PASSES + 1)); echo "ok: missing node fails closed"; else FAILS=$((FAILS + 1)); echo "FAIL: missing node allowed (exit $rc)"; fi

mkdir -p "$R/pt [2025]/x" "$R/[a]" "$R/[b]"
: > "$R/pt [2025]/.salus"
printf 'x\n' > "$R/pt [2025]/x/p"
printf 'x\n' > "$R/[b]/ok.txt"
ln -s "$V/Personal" "$R/[a]/lnk"
for tool in Read Edit; do
  expect "$tool denies a file in a bracketed .salus workspace dir" 2 "$(call "$tool" "{\"file_path\":\"$R/pt [2025]/x/p\"}")"
  expect "$tool denies the .salus marker in a bracketed dir" 2 "$(call "$tool" "{\"file_path\":\"$R/pt [2025]/.salus\"}")"
  expect "$tool denies a symlink to Personal behind a bracketed dir" 2 "$(call "$tool" "{\"file_path\":\"$R/[a]/lnk/diary/e.md\"}")"
  expect "$tool allows a bracketed dir with no protected content" 0 "$(call "$tool" "{\"file_path\":\"$R/[b]/ok.txt\"}")"
done

H2="$W/home-root"
mkdir -p "$H2/.config/claude-glm"
printf '/\n' > "$H2/.config/claude-glm/phi-roots"
printf '%s' "$(call Read "{\"file_path\":\"$R/src/a.txt\"}")" | ( cd "$R" && HOME="$H2" env -u LUNA_VAULT_PATH -u LUNA_VAULT bash "$FENCE" 2>"$W/err.txt" >/dev/null )
rc=$?
if [ "$rc" -eq 2 ] && grep -q "path is under a phi-roots entry" "$W/err.txt"; then PASSES=$((PASSES + 1)); echo "ok: a / phi-roots entry denies every path"; else FAILS=$((FAILS + 1)); echo "FAIL: a / phi-roots entry was discarded (exit $rc)"; fi

expect "the deny reason names the fence on stderr" 2 "$(call Read "{\"file_path\":\"$V/Personal/diary/e.md\"}")"
grep -q "openrouter-read-fence: DENIED" "$W/err.txt" || { FAILS=$((FAILS + 1)); echo "FAIL: deny reason missing from stderr"; }


P="$W/parent"
mkdir -p "$P/deep/er/ws" "$P/clean/src" "$P/mvp/mv/.obsidian" "$P/mvp/mv/Private" "$P/nm/node_modules/pkg"
: > "$P/deep/er/ws/.salus"
printf 'x\n' > "$P/deep/er/ws/p.txt"
printf 'x\n' > "$P/clean/src/ok.txt"
printf 'x\n' > "$P/mvp/mv/Private/p.md"
for tool in Grep Glob; do
  pat='"pattern":"x"'; [ "$tool" = Glob ] && pat='"pattern":"**/*.txt"'
  expect "$tool from a parent of an unlisted .salus workspace denied" 2 "$(call "$tool" "{$pat,\"path\":\"$P/deep\"}")"
  expect "$tool from a parent of a marker-only vault denied" 2 "$(call "$tool" "{$pat,\"path\":\"$P/mvp\"}")"
  expect "$tool from a clean subtree allowed" 0 "$(call "$tool" "{$pat,\"path\":\"$P/clean\"}")"
  expect "$tool skips node_modules" 0 "$(call "$tool" "{$pat,\"path\":\"$P/nm\"}")"
done
expect "Glob pattern base at a parent of a .salus workspace denied" 2 "$(call Glob "{\"pattern\":\"$P/deep/**/*.txt\"}")"
printf '%s' "{\"tool_name\":\"Grep\",\"cwd\":\"$P/deep\",\"tool_input\":{\"pattern\":\"x\"}}" | ( cd "$P/deep" && HOME="$H" LUNA_VAULT_PATH="$V" bash "$FENCE" >/dev/null 2>"$W/err.txt" )
rc=$?
if [ "$rc" -eq 2 ] && grep -q "recursive search" "$W/err.txt"; then PASSES=$((PASSES + 1)); echo "ok: Grep with no path from a cwd above a .salus workspace denied"; else FAILS=$((FAILS + 1)); echo "FAIL: pathless Grep from a parent cwd (exit $rc)"; fi
printf '%s' "{\"tool_name\":\"Grep\",\"cwd\":\"$P/clean\",\"tool_input\":{\"pattern\":\"x\"}}" | ( cd "$P/clean" && HOME="$H" LUNA_VAULT_PATH="$V" bash "$FENCE" >/dev/null 2>&1 )
rc=$?
if [ "$rc" -eq 0 ]; then PASSES=$((PASSES + 1)); echo "ok: Grep with no path from a clean cwd allowed"; else FAILS=$((FAILS + 1)); echo "FAIL: pathless Grep from a clean cwd (exit $rc)"; fi

mkdir -p "$R/\$HOME/sub"
printf 'x\n' > "$R/\$HOME/sub/lit.txt"
ln -s "$V/Personal" "$R/\$HOME/pers"
expect "a literal \$HOME dir holding a safe file is judged as a literal path" 0 "$(call Read "{\"file_path\":\"$R/\$HOME/sub/lit.txt\"}")"
expect "a literal \$HOME dir symlinked to Personal denied" 2 "$(call Read "{\"file_path\":\"$R/\$HOME/pers/diary/e.md\"}")"
expect "a relative literal \$HOME dir symlinked to Personal denied" 2 "$(call Read "{\"file_path\":\"\$HOME/pers/diary/e.md\"}")"
expect "a relative \$HOME path is still expanded into a phi root" 2 "$(call Read "{\"file_path\":\"\$HOME/../phi/chart/p.txt\"}")"
expect 'another shell variable in a literal field still denied' 2 "$(call Read "{\"file_path\":\"\$OTHER/x\"}")"
G="$W/gitrepo"
mkdir -p "$G/templates/vault/.obsidian" "$G/ev/vault-fixture/.obsidian" "$G/src"
printf 'x\n' > "$G/templates/vault/.obsidian/app.json"
printf 'x\n' > "$G/ev/vault-fixture/.obsidian/.gitkeep"
printf 'x\n' > "$G/src/a.sh"
git -C "$G" init -q && git -C "$G" -c core.excludesFile=/dev/null add -f templates ev src
inrepo() {
  local dir="$1" tool="$2" input="$3"
  printf '%s' "{\"tool_name\":\"$tool\",\"cwd\":\"$dir\",\"tool_input\":$input}" | ( cd "$dir" && HOME="$H" LUNA_VAULT_PATH="$V" bash "$FENCE" >/dev/null 2>"$W/err.txt" )
}
verdict() {
  local name="$1" want="$2" got="$3"
  if [ "$got" -eq "$want" ]; then PASSES=$((PASSES + 1)); echo "ok: $name"; else FAILS=$((FAILS + 1)); echo "FAIL: $name (exit $got, want $want)"; fi
}
inrepo "$G" Grep '{"pattern":"x"}'; verdict "pathless Grep in a checkout whose only .obsidian dirs are tracked template and fixture dirs allowed" 0 $?
inrepo "$G" Glob '{"pattern":"**/*.sh"}'; verdict "Glob **/*.sh in such a checkout allowed" 0 $?
inrepo "$G" Glob '{"pattern":"src/**/*.sh"}'; verdict "Glob src/**/*.sh in such a checkout allowed" 0 $?
mkdir -p "$G/notes-vault/.obsidian"
printf 'x\n' > "$G/notes-vault/.obsidian/app.json"
git -C "$G" -c core.excludesFile=/dev/null add -f notes-vault
inrepo "$G" Grep '{"pattern":"x"}'; verdict "a tracked .obsidian outside templates and fixtures still denied" 2 $?
git -C "$G" rm -rq --cached notes-vault
inrepo "$G" Grep '{"pattern":"x"}'; verdict "an untracked .obsidian dir still denied" 2 $?
inrepo "$G" Glob '{"pattern":"**/*.sh"}'; verdict "Glob **/*.sh over an untracked .obsidian dir still denied" 2 $?
inrepo "$G" Glob '{"pattern":"src/**/*.sh"}'; verdict "Glob src/**/*.sh scans only src, so an .obsidian dir elsewhere is not reached" 0 $?
must() { "$@" || { FAILS=$((FAILS + 1)); echo "FAIL: setup: $*"; }; }
gadd() { git -C "$1" -c core.excludesFile=/dev/null add -f "${@:2}"; }
G2="$W/vaultrepo"
mkdir -p "$G2/.obsidian" "$G2/Personal"
printf 'x\n' > "$G2/.obsidian/app.json"
must git -C "$G2" init -q
must gadd "$G2" .obsidian
inrepo "$G2" Grep '{"pattern":"x"}'; verdict "a vault that tracks its own .obsidian at the repo root still denied" 2 $?

G3="$W/untracked-note"
mkdir -p "$G3/templates/vault/.obsidian"
printf 'x\n' > "$G3/templates/vault/.obsidian/app.json"
git -C "$G3" init -q && gadd "$G3" templates
inrepo "$G3" Grep '{"pattern":"x"}'; verdict "a tracked templates .obsidian with nothing beside it allowed" 0 $?
mkdir -p "$G3/templates/vault/Private"
printf 'secret\n' > "$G3/templates/vault/Private/n.md"
inrepo "$G3" Grep '{"pattern":"x"}'; verdict "a tracked templates .obsidian beside an untracked note denied" 2 $?
inrepo "$G3" Glob '{"pattern":"**/*.md"}'; verdict "Glob over a tracked templates .obsidian beside an untracked note denied" 2 $?
G4="$W/ignored-note"
mkdir -p "$G4/ev/vault-fixture/.obsidian"
printf 'x\n' > "$G4/ev/vault-fixture/.obsidian/.gitkeep"
printf 'secret.md\n' > "$G4/.gitignore"
git -C "$G4" init -q && gadd "$G4" ev .gitignore
inrepo "$G4" Grep '{"pattern":"x"}'; verdict "a tracked fixture .obsidian with nothing beside it allowed" 0 $?
printf 'secret\n' > "$G4/ev/vault-fixture/secret.md"
inrepo "$G4" Grep '{"pattern":"x"}'; verdict "a tracked fixture .obsidian beside a gitignored note denied" 2 $?
G5="$W/nested-fixture"
mkdir -p "$G5/tests/fixtures/real-vault/.obsidian" "$G5/tests/fixtures/real-vault/Private"
printf 'x\n' > "$G5/tests/fixtures/real-vault/.obsidian/app.json"
printf 'secret\n' > "$G5/tests/fixtures/real-vault/Private/n.md"
must git -C "$G5" init -q
must gadd "$G5" tests
inrepo "$G5" Grep '{"pattern":"x"}'; verdict "a real vault nested under fixtures/<name>, all tracked, still denied" 2 $?
G6="$W/submodule"
mkdir -p "$G6/templates/vault/.obsidian"
printf 'x\n' > "$G6/templates/vault/.obsidian/app.json"
must git -C "$G6" init -q
must gadd "$G6" templates
inrepo "$G6" Grep '{"pattern":"x"}'; verdict "a clean tracked templates .obsidian allowed before a gitlink is added" 0 $?
git -C "$G6" update-index --add --cacheinfo 160000,1111111111111111111111111111111111111111,templates/vault/sub
inrepo "$G6" Grep '{"pattern":"x"}'; verdict "a submodule gitlink inside a templates vault denied" 2 $?
G7="$W/show-untracked-no"
mkdir -p "$G7/templates/vault/.obsidian"
printf 'x\n' > "$G7/templates/vault/.obsidian/app.json"
must git -C "$G7" init -q
must gadd "$G7" templates
must git -C "$G7" config status.showUntrackedFiles no
inrepo "$G7" Grep '{"pattern":"x"}'; verdict "status.showUntrackedFiles=no does not break a clean tracked templates vault" 0 $?
printf 'secret\n' > "$G7/templates/vault/n.md"
inrepo "$G7" Grep '{"pattern":"x"}'; verdict "status.showUntrackedFiles=no does not hide an untracked note" 2 $?

PWN="$W/pwn"
mkdir -p "$PWN"
printf '#!/bin/sh\n: > "%s/ran.%s"\n' "$PWN" "\$1" > "$PWN/plant"
chmod +x "$PWN/plant"
planted() {
  local key="$1" val="$2" g="$W/planted-${1//[^a-z]/-}"
  mkdir -p "$g/templates/vault/.obsidian"
  printf 'x\n' > "$g/templates/vault/.obsidian/app.json"
  printf '* filter=pwn diff=pwn\n' > "$g/.gitattributes"
  must git -C "$g" init -q
  must gadd "$g" templates .gitattributes
  must git -C "$g" config "$key" "$val"
  must touch -t 200001010000 "$g/templates/vault/.obsidian/app.json"
  rm -f "$PWN"/ran.*
  inrepo "$g" Grep '{"pattern":"x"}'
  local rc=$?
  if [ "$rc" -eq 0 ] && ! ls "$PWN"/ran.* >/dev/null 2>&1; then PASSES=$((PASSES + 1)); echo "ok: a repo $key does not run inside the fence"
  else FAILS=$((FAILS + 1)); echo "FAIL: a repo $key ran or broke the fence (exit $rc, ran: $(cd "$PWN" && echo ran.*))"; fi
}
planted core.fsmonitor "$PWN/plant fsmonitor"
planted filter.pwn.clean "$PWN/plant clean"
planted filter.pwn.process "$PWN/plant process"
planted diff.pwn.textconv "$PWN/plant textconv"
planted diff.external "$PWN/plant external"
planted core.pager "$PWN/plant pager"
planted core.hooksPath "$PWN"

mkdir -p "$V/Personal/loop"
ln -s b "$V/Personal/loop/a"
ln -s a "$V/Personal/loop/b"
printf '%s' "$(call Read "{\"file_path\":\"$V/Personal/loop/a/x\"}")" | fence >/dev/null
rc=$?
if [ "$rc" -eq 2 ] && grep -q "symlink loop" "$W/err.txt" && ! grep -q "Personal" "$W/err.txt"; then PASSES=$((PASSES + 1)); echo "ok: a symlink loop denial does not name the resolved path"; else FAILS=$((FAILS + 1)); echo "FAIL: symlink loop denial (exit $rc): $(cat "$W/err.txt")"; fi
echo
echo "openrouter-read-fence: $PASSES passed, $FAILS failed"
[ "$FAILS" -eq 0 ]
