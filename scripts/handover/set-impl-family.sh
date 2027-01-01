#!/usr/bin/env bash
# Usage: set-impl-family.sh <family> [<branch>] | --model <id> --source <s> --actor <a> --worktree <path> | --author none --source <s> --actor chief --worktree <path> | --void <source> --model <id> --actor chief --worktree <path>
# git-env-ok: the positional form uses the caller's repository; --worktree clears repo selectors before resolving its own.
# Exit: 0 ok, 2 flags, 10 family or model, 11 branch, 12 path, lookup or write, 13 verification, 14 no signing key.
set -uo pipefail
case "${1:-}" in
-h|--help)
  cat <<'EOF'
set-impl-family.sh: record the model family that wrote a branch.
Usage: set-impl-family.sh <family> [<branch>]                       (legacy record; default: current branch)
       set-impl-family.sh --model <id> --source <s> --actor <a> --worktree <path>
       set-impl-family.sh --author none --source <s> --actor chief --worktree <path>
       set-impl-family.sh --void <source> --model <id> --actor chief --worktree <path>
Exit: 0 ok, 2 invalid flags, 10 invalid family or unmappable model (stamped unknown),
11 detached or default branch, 12 bad path or repository, failed policy or family lookup,
or unwritable record, 13 failed verification, 14 no readable signing key.
EOF
  exit 2 ;;
esac

if [[ "${1:-}" == --* ]]; then
    here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd) || exit 12
    model="" source="" actor="" worktree="" kind=model
    while [ "$#" -gt 0 ]; do
        [ "$#" -ge 2 ] || { echo "set-impl-family: $1 requires a value" >&2; exit 2; }
        case "$1" in
            --model) model="$2" ;;
            --source) source="$2" ;;
            --actor) actor="$2" ;;
            --worktree) worktree="$2" ;;
            --author) [ "$2" = none ] || exit 2; kind=none ;;
            --void) source="$2"; kind=void ;;
            *) echo "set-impl-family: unknown option $1" >&2; exit 2 ;;
        esac
        shift 2
    done
    [ -n "$worktree" ] && [ -d "$worktree" ] || { echo "set-impl-family: missing worktree" >&2; exit 12; }
    unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE
    cd -- "$worktree" || exit 12
    gd=$(git rev-parse --path-format=absolute --git-common-dir) || exit 12
    branch=$(git symbolic-ref --quiet --short HEAD) || exit 11
    # shellcheck source=scripts/guardrails/lib.sh
    . "$here/../guardrails/lib.sh" || exit 12
    default=$(default_branch "$PWD") || exit 12
    [ "$branch" != "$default" ] || exit 11
    case "$kind:$actor:$model" in
        model:launcher:?*|model:sweep:?*|model:chief:?*|void:chief:?*|none:chief:) ;;
        *) echo "set-impl-family: invalid author kind, model or actor" >&2; exit 2 ;;
    esac
    [ -n "$source" ] || { echo "set-impl-family: missing source" >&2; exit 2; }
    module="$here/../lib/model-family.cjs"
    rc=0
    family=$(node "$module" family "$model") || rc=$?
    case "$rc" in 0) ;; 3) family=unknown ;; *) exit "$rc" ;; esac
    result=0
    if [ "$kind" = model ] && [ "$family" = unknown ]; then result=10; fi
    export CR_LEDGER="$gd/cr-critic-scores.jsonl"
    if [ "$kind" = model ]; then
        state=$(node "$module" source-state "$branch") || exit 13
        if node -e '
            const [text, source, model, family] = process.argv.slice(1);
            const state = JSON.parse(text);
            const row = Object.hasOwn(state, source) ? state[source] : null;
            process.exit(row?.kind_of === "model" && row.model === model && row.family === family ? 0 : 1);
        ' "$state" "$source" "$model" "$family"; then
            exit "$result"
        fi
    fi
    row=$(bash "$here/../cr/ledger-append.sh" lineage --branch "$branch" --kind-of "$kind" \
        --family "$family" --model "$model" --source "$source" --actor "$actor") || exit $?
    if ! node -e '
        const [auth, row] = process.argv.slice(1);
        const { verifyLineage } = require(auth);
        const lines = require("node:fs").readFileSync(process.env.CR_LEDGER, "utf8").split("\n");
        process.exit(lines.includes(row) && verifyLineage(JSON.parse(row)) ? 0 : 1);
    ' "$here/../cr/ledger-amend-auth.js" "$row"; then
        echo "set-impl-family: appended lineage did not verify" >&2
        exit 13
    fi
    exit "$result"
fi

family=$(printf '%s' "${1:-}" | tr '[:upper:]' '[:lower:]')
case "$family" in
    ""|*[!a-z0-9_.]*) echo "usage: set-impl-family.sh <family> [<branch>]  (family: lowercase a-z 0-9 _ .)" >&2; exit 10 ;;
esac
branch="${2:-$(git rev-parse --abbrev-ref HEAD 2>/dev/null)}" # swallow-ok: an empty branch is refused two lines below
gd=$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || { echo "set-impl-family: not in a git repo" >&2; exit 12; } # swallow-ok: failure exits 12 here
case "$branch" in ""|HEAD|*..*|/*) echo "set-impl-family: bad branch '$branch'" >&2; exit 12 ;; esac
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd) || exit 12
if [ -f "$here/../lib/load-dotenv.sh" ]; then
    # shellcheck source=scripts/lib/load-dotenv.sh
    . "$here/../lib/load-dotenv.sh" || exit 12
    if ! load_policy --root "$(_load_dotenv_primary_for "$here/../..")" CR_IMPL_FAMILY_SINCE >/dev/null 2>&1; then
        echo "set-impl-family: could not read the author-family cutover policy" >&2
        exit 12
    fi
    if [ "${CR_IMPL_FAMILY_SINCE+set}" = set ]; then
        module="$here/../lib/model-family.cjs"
        rc=0
        node "$module" family "$family" >/dev/null || rc=$?
        case "$rc" in
            0) ;;
            3)
                tip=$(git rev-parse --verify "refs/heads/$branch^{commit}") || exit 12
                default=$(BASH_ENV='' bash -c '. "$1" && default_branch "$2"' _ "$here/../guardrails/lib.sh" "$PWD") || default=""
                branch_mode=$(CR_LEDGER="$gd/cr-critic-scores.jsonl" node "$module" mode "$branch" "$tip" --default "$default") || exit 12
                case "$branch_mode" in
                    '{"mode":"legacy","reason":""}') ;;
                    '{"mode":"family","reason":""}')
                        echo "set-impl-family: unmapped positional family '$family' after cutover" >&2
                        exit 10 ;;
                    *)
                        echo "set-impl-family: could not determine the review mode for '$branch'" >&2
                        exit 12 ;;
                esac ;;
            *) exit 12 ;;
        esac
    fi
fi
mkdir -p "$gd/cr-impl-family/$(dirname "$branch")" || exit 12
printf '%s\n' "$family" > "$gd/cr-impl-family/$branch" || exit 12
echo "set-impl-family: $branch implemented by '$family'"
