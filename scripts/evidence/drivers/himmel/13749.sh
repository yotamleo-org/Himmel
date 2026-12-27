#!/usr/bin/env bash
# evidence: worker-pr-open.sh ends with exit 0 and prints its one result line when the create command writes more lines after the pull request's address.
# not-shown: the live create call, a stand-in answers for it (https://cli.github.com/manual/gh_pr_create), and the search for an open pull request, which test-worker-pr-open.sh covers
# verify: fix
# mutate: scripts/lanes/worker-pr-open.sh::url=${out%%$'\n'*}
set -u
while read -r v; do unset "$v"; done < <(git rev-parse --local-env-vars)

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

src="${EVIDENCE_REPO:-$PWD}"
sut="$src/scripts/lanes/worker-pr-open.sh"
[ -f "$sut" ] || fail "setup: worker-pr-open.sh is absent"
mkdir -p "${HOME:?}/himmel_tmp" || fail "setup: scratch root"
T=$(mktemp -d "$HOME/himmel_tmp/ev13749.XXXXXX") || fail "setup: scratch" # prim-ok: the driver runs alone and sources nothing
trap 'rm -rf "$T"' EXIT
T=$(cd -P "$T" && pwd) || fail "setup: scratch"

export HOME="$T/home" HANDOVER_DIR="$T/h" XDG_RUNTIME_DIR="$T/xdg" HIMMELCTL_CACHE_DIR="$T/cache" HIMMEL_CONFIG_DIR="$T/cfg"
export XDG_CONFIG_HOME="$T/xdgc" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 HIMMEL_REPO="$src" WORKER_SESSION_JIRA_STATUS=0 JIRA_PROJECT_KEY="ACME"
unset HIMMEL_HOLD_KEY HIMMEL_HOLD_DOC HIMMEL_HOLD_LABEL HIMMEL_WORKER_SESSION_DOC WORKER_SESSION_DOC GH_REPO GH_HOST CR_LEDGER HIMMEL_CONSOLE_LEG
mkdir -p "$HOME" "$HANDOVER_DIR" "$XDG_RUNTIME_DIR" "$HIMMELCTL_CACHE_DIR" "$HIMMEL_CONFIG_DIR" || fail "setup: folders"
chmod 700 "$XDG_RUNTIME_DIR"

g() { git -c user.email=evidence -c user.name=t -c commit.gpgsign=false -c core.hooksPath=/dev/null "$@" >/dev/null 2>&1; }
g init --bare "$T/origin.git" || fail "setup: origin"
g -C "$T/origin.git" symbolic-ref HEAD refs/heads/main || fail "setup: default branch"
g init "$T/repo" || fail "setup: repo"
cd "$T/repo" || fail "setup: repo folder"
g checkout -b main
g remote add origin "$T/origin.git" || fail "setup: remote"
echo base > f
g add f || fail "setup: add"
g commit -m base || fail "setup: base commit"
g push origin main || fail "setup: push main"
g checkout -b feat/acme-3031-x || fail "setup: branch"
echo change > f
g commit -am change || fail "setup: change commit"
g push -u origin feat/acme-3031-x || fail "setup: push branch"
head=$(git rev-parse HEAD)
printf '{"kind":"avail","ts":"2026-10-25T00:00:00Z","branch":"feat/acme-3031-x","head":"%s","model":"codex","status":"ok","artifact":"diff","perspective":"off"}\n' "$head" > .git/cr-critic-scores.jsonl

cat > "$T/gh" <<'STUB'
#!/usr/bin/env bash
case "$* " in
    *"pr list"*"--state open"*) ;;
    *"pr create"*)
        echo "https://github.com/owner/repo/pull/9"
        awk -v n="$MORE_LINES" 'BEGIN { for (i = 0; i < n; i++) print "more output after the address, longer in all than a pipe holds" }'
        ;;
    *"repo view"*) echo owner/repo ;;
    *) exit 99 ;;
esac
STUB
chmod +x "$T/gh"
printf 'feat(lanes): [ACME-3031] a sample change\n' > "$T/title.txt"
printf '## User summary\nWorkers and operators can read what this pull request changes for them.\n\n## Ticket coverage\n- the ask: done\n' > "$T/body.txt"

want="PR 9 https://github.com/owner/repo/pull/9 $head"
bad=""
for lines in 0 4000; do
    rc=0
    out=$(FORGE=github CR_APP=0 GH_CMD="$T/gh" MORE_LINES="$lines" bash "$sut" "$T/title.txt" "$T/body.txt" 2>"$T/err") || rc=$?
    if [ "$out" = "$want" ]; then line=printed; else line=missing; fi
    echo "$lines more lines after the address: exit $rc, result line $line"
    if [ "$rc" -ne 0 ] || [ "$line" != printed ]; then
        bad="$bad $lines-lines-exit-$rc-line-$line"
        err=$(tail -n 3 "$T/err")
        printf "%s\n" "${err//"$T"/<scratch>}"
    fi
done

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
