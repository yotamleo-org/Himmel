#!/usr/bin/env bash
# Promise: pair-scope.sh answers from the base registry and the anchor's own code, never from the reviewed branch.
set -uo pipefail
unset HIMMEL_REPO CRITICS_JSON CRITICS_BASE_JSON CRITICS_LOCAL_JSON HIMMELCTL_CACHE_DIR BASH_ENV GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_PREFIX GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT
HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPTS="$(cd "$HERE/.." && pwd)"
W=$(mktemp -d -t pair-scope.XXXXXX) || exit 1
trap 'rm -rf "$W"' EXIT
export HOME="$W/home"
mkdir -p "$HOME"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.test GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.test
export GIT_CONFIG_GLOBAL="$W/gitconfig"
git config --global init.defaultBranch main
git config --global protocol.file.allow always

fails=0
die() { echo "FAIL - setup: $*" >&2; exit 1; }
check() { if [ "$2" = "$3" ]; then echo "ok - $1"; else echo "FAIL - $1: [$2] != [$3]"; fails=$((fails + 1)); fi; }

anchor_copy() {
  local dst="$1" f
  mkdir -p "$dst/scripts/lib" "$dst/scripts/cr" "$dst/scripts/ci" "$dst/scripts/handover"
  for f in "$SCRIPTS"/lib/*.sh "$SCRIPTS"/lib/*.cjs "$SCRIPTS"/lib/*.mjs; do
    case "$f" in */test-*) continue ;; esac
    [ -f "$f" ] && cp "$f" "$dst/scripts/lib/"
  done
  for f in ledger-amend-auth.js finding-fingerprint.js; do
    [ -f "$SCRIPTS/cr/$f" ] && cp "$SCRIPTS/cr/$f" "$dst/scripts/cr/"
  done
  cp "$SCRIPTS"/handover/known-findings.json "$SCRIPTS"/handover/critics.json "$SCRIPTS"/handover/blast-scope.cjs "$SCRIPTS"/handover/critic-pair.cjs "$dst/scripts/handover/"
  cp "$SCRIPTS"/ci/ci-trust-paths.txt "$SCRIPTS"/ci/ci-trust-paths-core.txt "$dst/scripts/ci/"
}
new_fixture() {
  local d="$W/$1"
  mkdir -p "$d"
  git init -q --bare "$d/origin.git"
  git clone -q "$d/origin.git" "$d/repo" 2>/dev/null
  anchor_copy "$d/repo"
  git -C "$d/repo" add -A
  git -C "$d/repo" commit -q -m "main: anchor"
  git -C "$d/repo" push -q origin main
  git -C "$d/repo" fetch -q origin
}
set_registry() {
  printf '%s\n' "$2" > "$1/scripts/handover/critics.json"
  git -C "$1" add scripts/handover/critics.json
  git -C "$1" commit -q -m "main: registry"
  git -C "$1" push -q origin main
  git -C "$1" fetch -q origin
}
REG_BASE='"panel": [{"slug":"codex","model":"gpt-6.2-sol","provider":"openai-codex","mode":"hard"}]'
branch() {
  local repo="$1" name="$2" path="$3" content="${4:-x}"
  git -C "$repo" worktree add -q -b "$name" "$W/wt-${name//\//-}" main 2>/dev/null
  local wt="$W/wt-${name//\//-}"
  mkdir -p "$wt/$(dirname "$path")"
  printf '%s\n' "$content" > "$wt/$path"
  git -C "$wt" add -A || return 1
  git -C "$wt" commit -q -m "$name: $path" || return 1
  git -C "$wt" rev-parse HEAD
}
base_of() { git -C "$1" merge-base "$2" refs/remotes/origin/main; }
scope() {
  bash "$1" --root "$2" --branch "$3" --head "$4" --default main 2>/dev/null
}

F1="$W/f1"; new_fixture f1
R1="$F1/repo"; PS1="$R1/scripts/lib/pair-scope.sh"
set_registry "$R1" "{ $REG_BASE }"
H1=$(branch "$R1" feat/s1 scripts/hooks/x.sh) || die "branch"
check "QS1 no pair_scope prints single off" "$(scope "$PS1" "$R1" feat/s1 "$H1")" "single off"
B1=$(base_of "$R1" "$H1")

set_registry "$R1" "{ \"pair_scope\": \"blast\", $REG_BASE }"
check "QS2 blast prints the blast line with the real merge base" "$(scope "$PS1" "$R1" feat/s1 "$H1")" "pair blast base=$B1 scripts/hooks/x.sh"

mkdir -p "$R1/scripts/hooks"
printf 'old\n' > "$R1/scripts/hooks/old.sh"
git -C "$R1" add scripts/hooks/old.sh
git -C "$R1" commit -q -m "main: a hook"
git -C "$R1" push -q origin main
git -C "$R1" fetch -q origin
git -C "$R1" worktree add -q -b feat/s3 "$W/wt-feat-s3" main 2>/dev/null
git -C "$W/wt-feat-s3" mv scripts/hooks/old.sh docs-moved.md
git -C "$W/wt-feat-s3" commit -q -m rename
H3=$(git -C "$W/wt-feat-s3" rev-parse HEAD)
B3=$(base_of "$R1" "$H3")
check "QS3 a rename lists the old name" "$(scope "$PS1" "$R1" feat/s3 "$H3")" "pair blast base=$B3 scripts/hooks/old.sh"

set_registry "$R1" "{ \"pair_scope\": \"trust\", $REG_BASE }"
HT=$(branch "$R1" feat/s4 scripts/lanes/route.mjs) || die "branch"
BT=$(base_of "$R1" "$HT")
check "QS4 trust prints pair trust for a trust-only path" "$(scope "$PS1" "$R1" feat/s4 "$HT")" "pair trust base=$BT scripts/lanes/route.mjs"
set_registry "$R1" "{ \"pair_scope\": \"blast\", $REG_BASE }"
check "QS4 blast prints single base for the same branch" "$(scope "$PS1" "$R1" feat/s4 "$HT")" "single base=$BT"
HC=$(branch "$R1" feat/s11 $'scripts/hooks/n\n') || die "branch"
BC=$(base_of "$R1" "$HC")
check "QS11 a hit path ending in a newline is refused as unprintable" "$(scope "$PS1" "$R1" feat/s11 "$HC")" "pair refused base=$BC unprintable-path"
HD=$(branch "$R1" feat/s5 docs/x.md) || die "branch"
BD=$(base_of "$R1" "$HD")
check "QS5 docs-only is single base under blast" "$(scope "$PS1" "$R1" feat/s5 "$HD")" "single base=$BD"
set_registry "$R1" "{ \"pair_scope\": \"trust\", $REG_BASE }"
check "QS5 docs-only is single base under trust" "$(scope "$PS1" "$R1" feat/s5 "$HD")" "single base=$BD"
git -C "$W/wt-feat-s4" rm -q scripts/ci/ci-trust-paths.txt || die "git rm of the trust list"
git -C "$W/wt-feat-s4" commit -q -m "drop the trust list" || die "commit dropping the trust list"
H9=$(git -C "$W/wt-feat-s4" rev-parse HEAD) || die "rev-parse H9"
git -C "$W/wt-feat-s4" cat-file -e "$H9:scripts/ci/ci-trust-paths.txt" 2>/dev/null && die "the trust list is still present at H9"
check "QS9 a head that deletes the trust rule still prints pair trust" "$(scope "$PS1" "$R1" feat/s4 "$H9" | cut -d' ' -f1-3)" "pair trust base=$BT"

check "QS6 a head object the repo lacks" "$(scope "$PS1" "$R1" feat/s4 "$(printf 'f%.0s' $(seq 1 40))")" "pair refused base=none head-missing"
git -C "$R1" worktree add -q --detach "$W/wt-orphan" main 2>/dev/null
git -C "$W/wt-orphan" checkout -q --orphan orphan
git -C "$W/wt-orphan" rm -rqf . 2>/dev/null
printf 'o\n' > "$W/wt-orphan/o.txt"
git -C "$W/wt-orphan" add o.txt
git -C "$W/wt-orphan" commit -q -m orphan
HO=$(git -C "$W/wt-orphan" rev-parse HEAD)
check "QS6 an orphan head has no merge base" "$(scope "$PS1" "$R1" orphan "$HO")" "pair refused base=none no-merge-base"
set_registry "$R1" "{ \"pair_scope\": \"all\", $REG_BASE }"
check "QS6 pair_scope all is refused with the base" "$(scope "$PS1" "$R1" feat/s1 "$H1")" "pair refused base=$B1 invalid-pair-scope"
set_registry "$R1" "{ \"pair_scope\": true, $REG_BASE }"
check "QS6 a non-string pair_scope is refused with the base" "$(scope "$PS1" "$R1" feat/s1 "$H1")" "pair refused base=$B1 invalid-pair-scope"
set_registry "$R1" "{ \"pair_scope\": \"trust\", $REG_BASE }"
git clone -q "$F1/origin.git" "$W/f1-other" 2>/dev/null
printf 'later\n' > "$W/f1-other/later.txt"
git -C "$W/f1-other" add later.txt
git -C "$W/f1-other" commit -q -m later
git -C "$W/f1-other" push -q origin main
git -C "$R1" fetch -q origin
check "QS6 local main behind origin main is refused under trust" "$(scope "$PS1" "$R1" feat/s4 "$HT")" "pair refused base=$BT default-ref-differs"
git -C "$R1" merge -q --ff-only origin/main
set_registry "$R1" "{ \"pair_scope\": \"blast\", $REG_BASE }"
check "QS6 the same drift is no refusal under blast" "$(scope "$PS1" "$R1" feat/s4 "$HT")" "single base=$BT"
git -C "$R1" update-ref -d refs/remotes/origin/main
check "QS6 a missing origin ref" "$(scope "$PS1" "$R1" feat/s1 "$H1")" "pair refused base=none origin-ref-missing"
git -C "$R1" fetch -q origin
set_registry "$R1" "{ \"pair_scope\": \"trust\", $REG_BASE }"
O="$W/other"
mkdir -p "$O"
git init -q --bare "$O/origin.git"
git clone -q "$O/origin.git" "$O/repo" 2>/dev/null
printf 'r\n' > "$O/repo/README"
git -C "$O/repo" add -A
git -C "$O/repo" commit -q -m init
git -C "$O/repo" push -q origin main
git -C "$O/repo" checkout -q -b feat/o
printf 'y\n' > "$O/repo/y.txt"
git -C "$O/repo" add -A
git -C "$O/repo" commit -q -m y
HOT=$(git -C "$O/repo" rev-parse HEAD)
BOT=$(base_of "$O/repo" "$HOT")
check "QS6 a repo with no trust list is not-adopted" "$(scope "$PS1" "$O/repo" feat/o "$HOT")" "pair refused base=$BOT not-adopted"

set_registry "$R1" "{ \"pair_scope\": \"blast\", $REG_BASE }"
HS=$(branch "$R1" feat/s7 scripts/hooks/y.sh) || die "branch"
BS=$(base_of "$R1" "$HS")
WT7="$W/wt-feat-s7"
printf 'module.exports = { inScope: () => false };\n' > "$WT7/scripts/handover/blast-scope.cjs"
printf '{ %s }\n' "$REG_BASE" > "$WT7/scripts/handover/critics.json"
git -C "$WT7" add -A
git -C "$WT7" commit -q -m "branch shrinks its own scope and drops pair_scope"
HS=$(git -C "$WT7" rev-parse HEAD)
check "QS7 the anchor's scope and registry decide, not the branch's" "$(scope "$PS1" "$R1" feat/s7 "$HS")" "pair blast base=$BS scripts/handover/critics.json"

mkdir -p "$HOME/.claude/himmel"
printf '{ "pair_scope": "trust", "roles": ["pair"], "panel": [{"slug":"codex","mode":"hard"}] }\n' > "$HOME/.claude/himmel/critics.local.json"
check "QS8 an overlay carrying pair_scope trust changes nothing" "$(scope "$PS1" "$R1" feat/s1 "$H1")" "pair blast base=$B1 scripts/hooks/x.sh"
rm -f "$HOME/.claude/himmel/critics.local.json"

printf '{ "pair_scope": "blast", %s }\n' "$REG_BASE" > "$W/seam-blast.json"
printf '{ %s }\n' "$REG_BASE" > "$W/seam-none.json"
set_registry "$R1" "{ $REG_BASE }"
check "QS10 CRITICS_BASE_JSON with pair_scope blast gives the blast line" "$(CRITICS_BASE_JSON="$W/seam-blast.json" scope "$PS1" "$R1" feat/s1 "$H1")" "pair blast base=$B1 scripts/hooks/x.sh"
check "QS10 CRITICS_JSON without pair_scope reads single off before any git read" "$(CRITICS_JSON="$W/seam-none.json" scope "$PS1" "$R1" feat/s1 "$(printf 'e%.0s' $(seq 1 40))")" "single off"
set_registry "$R1" "{ \"pair_scope\": \"blast\", $REG_BASE }"
check "QS10 the branch's own critics.json has no pair_scope" "$(grep -c pair_scope "$W/wt-feat-s1/scripts/handover/critics.json")" "0"
check "QS10 neither seam: the main copy decides, not the branch's edited critics.json" "$(scope "$W/wt-feat-s1/scripts/lib/pair-scope.sh" "$R1" feat/s1 "$H1")" "pair blast base=$B1 scripts/hooks/x.sh"

bash "$PS1" --root "$R1" --branch feat/s1 --head nothex --default main >/dev/null 2>&1
check "usage: a head that is not 40 hex exits 2" "$?" "2"
bash "$PS1" --root "$R1" >/dev/null 2>&1
check "usage: missing arguments exit 2" "$?" "2"

if [ "$fails" -eq 0 ]; then echo "ALL PASS"; else echo "$fails FAILED"; exit 1; fi
