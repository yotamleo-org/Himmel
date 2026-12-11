#!/usr/bin/env bash
# Platform guard (posix-bash): pure POSIX bash 3.2+ plus awk/sed/grep.
# Usage: bash scripts/docs/test-plugin-skill-helpers.sh — one `FAIL <skill>: (<rule>) <detail>` line per violation, else `ok`.
# Exit: 0 = every rule held, 1 = at least one FAIL.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
PLUGINS="himmel-gh himmel-jira"

fails=0
fail() { echo "FAIL $1: ($2) $3"; fails=$((fails + 1)); }

GEN_ROWS=$(node -e 'const m=require(process.argv[1]);console.log(m.rows.filter(r=>r.share==="generated").map(r=>r.name).join("\n"))' "$ROOT/scripts/agents-md/skills-manifest.json") || {
    fail all g "cannot read the generated rows of scripts/agents-md/skills-manifest.json"
    GEN_ROWS=""
}

S_HIMMEL=$(cat <<'EOF'
`<himmel>` is the absolute path of the himmel primary checkout: the value of `printenv HIMMEL_REPO`, or, when that prints nothing, the parent folder of `git rev-parse --path-format=absolute --git-common-dir`. Type the path itself into the command, in double quotes. If the first file the block names under `<himmel>` does not exist there, stop and say `HIMMEL_REPO` must name the himmel checkout.
EOF
)
S_RUN=$(cat <<'EOF'
`himmel-run` only shortens the output; when it is not on PATH, run the part after `--` alone.
EOF
)
s_pos_text() {
    cat <<'EOF'
Replace the whole token, its quotes included, with the value in single quotes, writing a `'` inside it as `'\''`; drop a whole `${n:+…}` group when its value is absent; for a long body, use the command's `--body-file` or `--desc-file`.
EOF
}
S_POS=$(s_pos_text)
S_ROOT=$(cat <<'EOF'
Run this from the himmel repository root; if `scripts/guardrails/guard-gh.sh` is not there, stop.
EOF
)
S_DISCOVER=$(cat <<'EOF'
Running the part after `--` alone loses the re-discover that `--then-cmd-json` runs when a field is missing; run `node "<himmel>/plugins/himmel-jira/lib/init-cli.mjs" --discover` by hand then.
EOF
)
V_COMMENTS=$(cat <<'EOF'
Variables the block reads and does not set: `owner` and `name` (set by the `eval` line).
EOF
)
v_pr_text() {
    cat <<'EOF'
Variables the block reads and does not set: `owner` and `name` (set by the `eval` line); `pr_n` (ask in plain text for the PR number if it is not known, and put `pr_n=<number>` as the block's first line).
EOF
}
V_PR=$(v_pr_text)
S_INIT_KEYS=$(cat <<'EOF'
Set `JIRA_EMAIL`, `JIRA_API_TOKEN` and `JIRA_BASE_URL` yourself, in the keyring or in `.env`.
EOF
)
S_INIT_CALL='node "<himmel>/plugins/himmel-jira/lib/init-cli.mjs" --discover'

blocks_of() {
    awk -v start="$2" -v joined="$3" '
        BEGIN { on = (start == ""); fence = 0; nb = 0 }
        !on { if ($0 == start) on = 1; next }
        /^```/ {
            if (fence) { fence = 0; nb++; if (!joined) print "@@BLOCK@@" }
            else fence = 1
            next
        }
        fence { print }
        END { if (joined && nb > 0) print "@@BLOCK@@" }
    ' "$1"
}

has_line() { grep -qxF -- "$2" "$1"; }
has_text() { grep -qF -- "$2" "$1"; }

scanned=0
compared=0
expected=0
blocks=0

for p in $PLUGINS; do
    for skill_file in "$ROOT"/plugins/"$p"/skills/*/SKILL.md; do
        [ -f "$skill_file" ] || continue
        name=$(basename "$(dirname "$skill_file")")
        scanned=$((scanned + 1))
        cmd_file="$ROOT/plugins/$p/commands/$name.md"
        cmd_rel="plugins/$p/commands/$name.md"

        if grep -qE '`/(gh|jira)-' "$skill_file"; then
            fail "$name" a "names a slash command: $(grep -oE '`/(gh|jira)-[a-z-]*' "$skill_file" | sort -u | tr '\n' ' ')"
        fi

        while IFS= read -r named; do
            [ -n "$named" ] || continue
            case "
$GEN_ROWS
" in
                *"
$named
"*) ;;
                *) fail "$name" g "names the $named skill, which is not a generated row of the manifest" ;;
            esac
        done < <(grep -oE 'the (gh|jira)-[a-z0-9-]+ skill' "$skill_file" | awk '{print $2}' | sort -u)

        case "$name" in
            gh-pr-comments) want_vars=$V_COMMENTS ;;
            gh-pr-reply|gh-pr-resolve) want_vars=$V_PR ;;
            *) want_vars="" ;;
        esac
        have_vars=$(grep -c '^Variables the block reads' "$skill_file")
        if [ -z "$want_vars" ]; then
            [ "$have_vars" -eq 0 ] || fail "$name" f "carries a variables line, the table gives it none"
        else
            if [ "$have_vars" -ne 1 ] || ! has_line "$skill_file" "$want_vars"; then
                fail "$name" f "variables line is not the table's line"
            fi
        fi

        if [ ! -f "$cmd_file" ]; then
            fail "$name" b "its command $cmd_rel does not exist"
            continue
        fi

        if [ "$name" = jira-init ]; then
            for key in JIRA_EMAIL JIRA_API_TOKEN JIRA_BASE_URL; do
                has_text "$skill_file" "\`$key\`" || fail "$name" c "does not name $key"
            done
            has_line "$skill_file" "$S_INIT_KEYS" || fail "$name" c "lacks the line that tells the user to set the keys themselves"
            tok_lines=$(grep -c 'JIRA_API_TOKEN' "$skill_file")
            [ "$tok_lines" -eq 1 ] || fail "$name" c "JIRA_API_TOKEN is on $tok_lines lines, the keys sentence is the only one allowed"
            if grep -qE 'AskUserQuestion|--token' "$skill_file"; then
                fail "$name" c "asks for a secret (AskUserQuestion or --token)"
            fi
            has_text "$skill_file" "$S_INIT_CALL" || fail "$name" c "lacks the --discover call"
            has_line "$skill_file" "$S_HIMMEL" || fail "$name" c "lacks the <himmel> sentence"
            continue
        fi

        join=0
        case "$name" in gh-pr-comments|gh-pr-reply|gh-pr-resolve) join=1 ;; esac
        raw_count=$(blocks_of "$cmd_file" "## Your task" 0 | grep -c '^@@BLOCK@@$')
        if [ "$raw_count" -eq 0 ]; then
            fail "$name" d "its command holds no fenced block under '## Your task'"
            continue
        fi
        expected=$((expected + 1))
        cmd_blocks=$(blocks_of "$cmd_file" "## Your task" "$join" | sed -e "s/[$]CLAUDE_PROJECT_DIR/<himmel>/g" -e "s/[$]HIMMEL_REPO/<himmel>/g")
        skill_blocks=$(blocks_of "$skill_file" "" 0)
        if [ -z "$skill_blocks" ]; then
            fail "$name" b "holds no fenced block"
            continue
        fi
        compared=$((compared + 1))
        blocks=$((blocks + raw_count))
        if [ "$cmd_blocks" != "$skill_blocks" ]; then
            fail "$name" b "its block is not its command's block(s) joined in order"
        fi

        if grep -q '<himmel>' <<<"$cmd_blocks"; then
            has_line "$skill_file" "$S_HIMMEL" || fail "$name" e "lacks the <himmel> sentence"
        else
            has_text "$skill_file" 'is the absolute path of the himmel primary checkout' && fail "$name" e "carries the <himmel> sentence but its block holds no <himmel>"
        fi
        if grep -q 'himmel-run' <<<"$cmd_blocks"; then
            has_line "$skill_file" "$S_RUN" || fail "$name" e "lacks the himmel-run sentence"
        else
            has_text "$skill_file" 'only shortens the output' && fail "$name" e "carries the himmel-run sentence but its block runs no himmel-run"
        fi
        has_line "$skill_file" "The rules around the block (what to ask for, what the output means) are in \`$cmd_rel\`: read it before running the block." \
            || fail "$name" e "lacks the command-pointer sentence for $cmd_rel"
        pos_line=$(grep -E '^Positionals: ' "$skill_file")
        if ! grep -qF -- "$S_POS" <<<"$pos_line"; then
            fail "$name" e "lacks a Positionals line that ends with the quoting rule"
        fi
        if [ "$name" = gh-pr-create ]; then
            has_line "$skill_file" "$S_ROOT" || fail "$name" e "lacks the repository-root sentence"
        fi
        if [ "$name" = jira-create ]; then
            has_line "$skill_file" "$S_DISCOVER" || fail "$name" e "lacks the lost re-discover sentence"
        fi
    done
done

echo "scanned=$scanned compared=$compared blocks=$blocks"

if [ "$compared" -eq 0 ] || [ "$compared" -lt "$expected" ]; then
    fail all d "compared $compared of $expected skills whose command has fenced blocks"
fi

if [ "$fails" -eq 0 ]; then
    echo ok
    exit 0
fi
exit 1
