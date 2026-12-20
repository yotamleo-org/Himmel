#!/usr/bin/env bash
# Promise: lane publication requires both the review and the checked-out branch certificate after activation.
set -Euo pipefail
trap 'exit 1' ERR
root=$(cd "$(dirname "$0")/../.." && pwd)
. "$root/scripts/lib/pr-head-reviewed.sh"
tmp=$(mktemp -d -t publish.XXXXXX) || exit 1
trap 'rm -rf "$tmp"' EXIT
export HIMMEL_REPO="$tmp/anchor"
mkdir -p "$HIMMEL_REPO/scripts/cr"
git init -q --bare -b main "$tmp/origin"
git clone -q "$tmp/origin" "$tmp/work"
cd "$tmp/work" || exit 1
git -c user.name=fixture -c user.email=fixture commit -qm base --allow-empty
git push -q origin main
git checkout -qb topic
tip=$(git rev-parse HEAD)
printf '{"kind":"avail","head":"%s","status":"ok"}\n' "$tip" > .git/cr-critic-scores.jsonl
cat > "$HIMMEL_REPO/scripts/cr/pr-check-prepublish.sh" <<'STUB'
if [ "$1" = active ]; then [ -f .git/active ] || exit 3; exit 0; fi
verify() {
    while [ $# -gt 0 ]; do
        case "$1" in
            --branch) [ "$2" = topic ] || return 1; shift 2 ;;
            --tip) [ "$2" = "$(git rev-parse HEAD)" ] || return 1; shift 2 ;;
            --record-only) shift ;;
            --title-file) [ "$(cat "$2")" = "$(cat .git/certified-title 2>/dev/null)" ] || return 1; shift 2 ;; # read-sink-ok: test stub reads fixture title/body under scratch temp dir
            --body-file) [ "$(cat "$2")" = "$(cat .git/certified-body 2>/dev/null)" ] || return 1; shift 2 ;; # read-sink-ok: test stub reads fixture title/body under scratch temp dir
            *) return 1 ;;
        esac
    done
    [ -f .git/certificate ]
}
verify "${@:2}"
STUB
reviewed() { pr_head_reviewed "$PWD" "$PWD/.git" "$tip"; }
reviewed
touch .git/active
if reviewed; then echo "FAIL uncertified publication"; exit 1; fi
touch .git/certificate
reviewed
: > t.txt
: > b.md
pr_head_reviewed "$PWD" "$PWD/.git" "$tip" t.txt b.md || { echo "FAIL title and body files not passed to verify"; exit 1; }
printf 'changed\n' > t.txt
if pr_head_reviewed "$PWD" "$PWD/.git" "$tip" t.txt b.md; then echo "FAIL changed title certified on the new anchor"; exit 1; fi
: > t.txt
f6=$tmp/f6-anchor
mkdir -p "$f6/scripts/cr"
cat > "$f6/scripts/cr/pr-check-prepublish.sh" <<'STUB'
if [ "$1" = active ]; then [ -f .git/active ] || exit 3; exit 0; fi
check() {
    while [ $# -gt 0 ]; do
        case "$1" in
            --title-file|--body-file) shift 2 ;;
            *) shift ;;
        esac
    done
}
verify() {
    while [ $# -gt 0 ]; do
        case "$1" in
            --branch|--tip) shift 2 ;;
            --record-only) shift ;;
            *) exit 2 ;;
        esac
    done
    [ -f .git/certificate ]
}
verify "${@:2}"
STUB
HIMMEL_REPO=$f6 pr_head_reviewed "$PWD" "$PWD/.git" "$tip" t.txt b.md || { echo "FAIL F6 older anchor rejected a record-only verify"; exit 1; }
git checkout -q --detach
if reviewed; then echo "FAIL detached publication"; exit 1; fi
git remote set-url origin https://github.com/yotamleo-org/himmel-voice.git
reviewed

export HOME="$tmp/home" HANDOVER_DIR="$tmp/handover" USER_SLUG=tuser HIMMEL_TMP_ROOT="$tmp/disktmp"
export HIMMEL_VERDICT_MODEL=claude-opus-5-5 HIMMEL_VERDICT_EFFORT=high HIMMEL_CEILINGS_LEDGER="$tmp/no-ceilings.tsv"
export HIMMEL_SECRETS_KEYRING=off MERGE_BLOCK_ALERT_CMD=true
unset CLAUDECODE GH_TOKEN GITHUB_TOKEN CREDENTIALS_DIRECTORY HIMMEL_CONSOLE_LEG HIMMEL_CONSOLE_RELAY CR_LEDGER
mkdir -p "$HOME/.config/himmel" "$HANDOVER_DIR" "$tmp/bin" "$tmp/real/scripts/"{cr,lib,guardrails,lint,handover/chief-kit}
printf '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef\n' > "$HOME/.config/himmel/go-hmac.key"
chmod 600 "$HOME/.config/himmel/go-hmac.key"
for d in cr lib; do
    for f in "$root/scripts/$d/"*; do
        case ${f##*/} in test-*) continue ;; esac
        [ -f "$f" ] && cp "$f" "$tmp/real/scripts/$d/"
    done
done
cp "$root/scripts/guardrails/lib.sh" "$tmp/real/scripts/guardrails/"
cp "$root/scripts/chokepoints.json" "$tmp/real/scripts/"
cp "$root/scripts/lint/"{check-history-comments.sh,ticket-refs.awk,ticket-ref-allow.tsv} "$tmp/real/scripts/lint/"
cp "$root/scripts/handover/chief-kit/"{write-verdict.sh,delta-class.sh} "$tmp/real/scripts/handover/chief-kit/"
cp "$HIMMEL_REPO/scripts/cr/pr-check-prepublish.sh" "$tmp/real/scripts/cr/"
export HIMMEL_REPO="$tmp/real"
git -c init.defaultBranch=main -C "$HIMMEL_REPO" init -q
cat > "$tmp/bin/gh" <<'STUB'
#!/usr/bin/env bash
[ "$1 $2" = "pr list" ] && exit 0
exit 1
STUB
chmod +x "$tmp/bin/gh"
export PATH="$tmp/bin:$PATH"
. "$root/scripts/lib/himmel-tmp.sh"
jev=$(himmel_judge_scratch_root)
mkdir -p "$jev" && chmod 700 "$jev"
jev=$(mktemp -d "$jev/pr-head-reviewed.XXXXXX") || exit 1
trap 'rm -rf "$tmp" "$jev"' EXIT

git remote set-url origin "$tmp/origin"
git checkout -q topic
ledger="$PWD/.git/cr-critic-scores.jsonl"
: > "$ledger"
la() { CR_LEDGER="$ledger" bash "$HIMMEL_REPO/scripts/cr/ledger-append.sh" "$@" --branch topic >/dev/null; }
for n in 1 2 3 4; do
    printf '%s\n' "$n" > a.sh
    git add a.sh
    git -c user.name=fixture -c user.email=fixture commit -qm "change $n"
    tip=$(git rev-parse HEAD)
    if [ "$n" != 4 ]; then
        reviewed_at=$tip
        la avail --head "$tip" --model codex --status ok
        la finding --head "$tip" --model codex --id "c-$n" --severity imp --file a.sh --line 1
    fi
done
mkdir -p .git/cr-review-rounds
printf '3\n' > .git/cr-review-rounds/topic.round
printf '%s\n' "$reviewed_at" > .git/cr-review-rounds/topic.head

verdict() {
    printf 'ruling %s\n%s\n' "$1" "${4:-}" > "$jev/$1.md"
    CLAUDE_CODE_SESSION_ID=judge-sess bash "$HIMMEL_REPO/scripts/handover/chief-kit/write-verdict.sh" \
        "$1" GO "$2" --branch "$3" --base main --evidence-file "$jev/$1.md" >/dev/null 2>"$tmp/wv.err" ||
        { cat "$tmp/wv.err"; echo "FAIL write-verdict $1"; exit 1; }
}
refused() { if reviewed 2>/dev/null; then echo "FAIL published: $1"; exit 1; fi; }

refused "no judge GO"
if ! { { cat "$ledger"; printf '{"kind":"judge-go","branch":"topic","head":"%s","status":"ok","source":"judge:fake/judge"}\n' "$tip"; } > "$ledger.forged" && mv "$ledger.forged" "$ledger"; }; then
    echo "FAIL forged ledger row was not written"; exit 1
fi
refused "raw ledger row without a signed verdict"
verdict other-head "$reviewed_at" topic "repeat-ruling: cut drop it"
refused "judge GO for another head"
git branch -q other
verdict other-branch "$tip" other "repeat-ruling: cut drop it"
refused "judge GO for another branch"
verdict unruled "$tip" topic
refused "repeat-stop judge GO without repeat-ruling"
unruled=$(find "$HANDOVER_DIR" -path '*/verdicts/unruled/*.md')
printf 'repeat-ruling: cut hand-added\n' >> "$unruled"
refused "tampered judge GO"
verdict ruled "$tip" topic "repeat-ruling: cut drop it"
reviewed || { echo "FAIL signed repeat-stop judge GO did not publish"; exit 1; }
anchor_rr="$HIMMEL_REPO/scripts/cr/review-round.sh"
mv "$anchor_rr" "$tmp/review-round.sh.held"
refused "judge GO with the HIMMEL_REPO review-round.sh anchor missing"
mkdir -p scripts/cr
printf '#!/usr/bin/env bash\nexit 0\n' > scripts/cr/review-round.sh
refused "judge GO verified by a review-round.sh shadow in the reviewed worktree"
rm -r scripts
mv "$tmp/review-round.sh.held" "$anchor_rr"
reviewed || { echo "FAIL anchor restore did not publish"; exit 1; }
rm .git/certificate
refused "judge GO without a prepublish certificate"
touch .git/certificate
rm .git/active
refused "judge GO on the legacy no-prepublish path"
echo "PASS pr-head-reviewed"
