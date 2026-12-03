# shellcheck shell=bash

pr_head_reviewed() {
    local cwd="$1" common_dir="$2" head_sha="$3" harness_common origin_url
    if [ -f "$common_dir/cr-critic-scores.jsonl" ] && jq -ne --arg h "$head_sha" \
        'any(inputs; .kind == "avail" and .status == "ok" and .head == $h)' "$common_dir/cr-critic-scores.jsonl" >/dev/null; then
        return 0
    fi
    harness_common=$(git -C "${BASH_SOURCE[0]%/*}" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || return 1
    [ -r "$harness_common/../scripts/guardrails/himmel-adapters.json" ] || return 1
    origin_url=$(git -C "$cwd" remote get-url origin 2>/dev/null) || return 1
    WT_URL="$origin_url" WT_REG="$harness_common/../scripts/guardrails/himmel-adapters.json" node -e '
            const m = /^(?:https:\/\/(?:[^\/@]+@)?|ssh:\/\/git@|git@)github\.com[:\/]([^\/]+\/[^\/]+?)(?:\.git)?\/?$/.exec(process.env.WT_URL || "");
            if (!m) process.exit(1);
            const want = m[1].toLowerCase();
            const reg = JSON.parse(require("fs").readFileSync(process.env.WT_REG, "utf8"));
            process.exit(Array.isArray(reg) && reg.some((e) => String(e.nwo).toLowerCase() === want) ? 0 : 1);' 2>/dev/null
}
