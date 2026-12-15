#!/usr/bin/env bash
# evidence: docs/configuration.md describes the shipped critic panel with no standing claude row (codex hard, CodeRabbit best-effort, the claude floor only when codex ran out or no non-Claude critic answered for a lasting reason, the API lane in the eval only), matching scripts/cr/critics.json.
# not-shown: the api-lane refused alert count itself (claude-api.sh was fixed by an earlier PR; its node --test rows run in the suite, not here)
# not-shown: the rendered docs page and the prose of the rest of docs/configuration.md
set -u

repo="${EVIDENCE_REPO:-$(git rev-parse --show-toplevel)}"
doc="$repo/docs/configuration.md"
crit="$repo/scripts/cr/critics.json"

if ! command -v node >/dev/null 2>&1; then
    echo "EVIDENCE-CLAIM fails: node is missing"
    exit 1
fi

if ! shipped="$(node -e '
const c = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8"));
console.log("panel=" + c.panel.map((r) => r.slug + ":" + r.mode).join(","));
console.log("claude_floor=" + (c.claude_floor ? c.claude_floor.slug : "none"));
console.log("claude_panel_rows=" + c.panel.filter((r) => r.slug === "claude").length);
' "$crit" 2>&1)"; then
    echo "EVIDENCE-CLAIM fails: scripts/cr/critics.json is missing or does not parse: $shipped"
    exit 1
fi
echo "1. scripts/cr/critics.json as shipped"
printf '%s\n' "$shipped" | sed 's/^/   /'
for want in 'claude_panel_rows=0' 'claude_floor=claude' 'panel=codex:hard,coderabbit:best-effort'; do
    if ! grep -qx "$want" <<<"$shipped"; then
        echo "EVIDENCE-CLAIM fails: critics.json does not ship $want"
        exit 1
    fi
done

bad=0
echo "2. docs/configuration.md grep for the old standing-claude wording (each count must be 0)"
# shellcheck disable=SC2016 # the backticks are literal doc text
for pat in 'claude `advisory`' 'absent while the API lane is off' 'the claude API lane$' '"slug": "claude", "drop"'; do
    n="$(grep -c -e "$pat" "$doc")"
    echo "   $n  $pat"
    [ "$n" = 0 ] || bad=1
done
if [ "$bad" = 1 ]; then
    echo "EVIDENCE-CLAIM fails: docs/configuration.md still names a standing claude critic row"
    exit 1
fi

echo "3. docs/configuration.md states the shipped panel (each count must be at least 1)"
for pat in 'no standing claude row' 'claude_floor' 'used only in the eval'; do
    n="$(tr '\n' ' ' <"$doc" | grep -o -e "$pat" | wc -l)"
    echo "   $n  $pat"
    [ "$n" -ge 1 ] || bad=1
done
if [ "$bad" = 1 ]; then
    echo "EVIDENCE-CLAIM fails: docs/configuration.md does not state the codex-first panel"
    exit 1
fi
echo "EVIDENCE-CLAIM holds"
exit 0
