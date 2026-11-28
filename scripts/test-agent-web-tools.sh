#!/usr/bin/env bash
set -u
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root" || exit 1
fails=0
checked=0

r1_status() {
    local f="$1" tools has_fetch=0 has_search=0
    case "$f" in
        .claude/agents/closure-writer.md|.claude/agents/closure-critic.md) echo exempt; return ;;
    esac
    tools="$(awk 'NR == 1 { if ($0 != "---") exit; next } /^---$/ { exit } /^tools:/ { n++; t = $0 } END { if (n == 1) print t; else if (n > 1) print "MULTI" }' "$f")"
    [ -n "$tools" ] || { echo none; return; }
    case ", $tools," in *", WebFetch,"*) has_fetch=1 ;; esac
    case ", $tools," in *", WebSearch,"*) has_search=1 ;; esac
    if [ "$has_fetch" -eq 1 ] && [ "$has_search" -eq 1 ]; then echo ok; else echo "fail [$tools]"; fi
}

while IFS= read -r f; do
    [ -n "$f" ] || continue
    status="$(r1_status "$f")"
    case "$status" in
        exempt) echo "ok - R1 $f is a pinned closure helper, exempt by exact path" ;;
        none) echo "ok - $f has no tools: line (inherits every tool)" ;;
        ok) checked=$((checked + 1)); echo "ok - R1 $f names WebFetch and WebSearch" ;;
        *) checked=$((checked + 1)); echo "FAIL - R1 $f tools line lacks WebFetch and WebSearch: ${status#fail }"; fails=$((fails + 1)) ;;
    esac
done < <(git ls-files '.claude/agents/*.md' 'marketplace/plugins/*/agents/*.md')

if [ "$checked" -eq 0 ]; then
    echo "FAIL - R1 no agent file with a tools: line was found"
    fails=$((fails + 1))
fi

fx="$(mktemp -d "${TMPDIR:-/tmp}/agent-web-tools.XXXXXX")" || exit 1
trap 'rm -rf "$fx"' EXIT
mkdir -p "$fx/agents" || exit 1
printf -- '---\nname: other\ntools: Read, Bash\n---\n' > "$fx/agents/other.md"
printf -- '---\nname: closure-writer\ntools: Read, Edit\n---\n' > "$fx/agents/closure-writer.md"
printf -- '---\nname: closure-critic-extra\ntools: Read, Bash, Write\n---\n' > "$fx/agents/closure-critic-extra.md"
printf -- '---\nname: both\ntools: Read, WebFetch, WebSearch\n---\n' > "$fx/agents/both.md"

expect_status() {
    local label="$1" want="$2" file="$3" got
    got="$(r1_status "$file")"
    case "$got" in
        "$want"*) echo "ok - control: $label" ;;
        *) echo "FAIL - control: $label (got: $got)"; fails=$((fails + 1)) ;;
    esac
}
expect_status "another agent missing WebFetch and WebSearch still fails R1" fail "$fx/agents/other.md"
expect_status "a closure-writer.md at any other path is not exempt" fail "$fx/agents/closure-writer.md"
expect_status "a name that only starts with closure-critic is not exempt" fail "$fx/agents/closure-critic-extra.md"
expect_status "an agent naming both web tools passes R1" ok "$fx/agents/both.md"
expect_status "the pinned closure-writer path is exempt" exempt ".claude/agents/closure-writer.md"
expect_status "the pinned closure-critic path is exempt" exempt ".claude/agents/closure-critic.md"

if [ "$fails" -ne 0 ]; then
    echo "$fails failed"
    exit 1
fi
echo "all passed ($checked agent files)"
