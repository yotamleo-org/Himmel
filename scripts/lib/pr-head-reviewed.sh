# shellcheck shell=bash

# shellcheck disable=SC1091
if ! { [ -r "${BASH_SOURCE[0]%/*}/../hooks/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/../hooks/lib/hook-jq.sh"; } 2>/dev/null; then echo "pr-head-reviewed.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi

pr_head_reviewed() {
    local cwd="$1" common_dir="$2" head_sha="$3" harness_common origin_url
    if [ -f "$common_dir/cr-critic-scores.jsonl" ] && HOME=/dev/null jq -ne --arg h "$head_sha" \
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

pr_origin_at_reviewed_head() {
    local cwd="$1" branch="$2" head_sha="$3" ref="refs/heads/$2" advertised
    # shellcheck disable=SC1091
    . "${BASH_SOURCE[0]%/*}/timeout-bin.sh" || return 1
    if ! advertised=$(GIT_TERMINAL_PROMPT=0 ${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" -k 5 20} git -C "$cwd" ls-remote --exit-code --refs -- origin "$ref") \
        || [ "$advertised" != "$head_sha"$'\t'"$ref" ]; then
        echo "Cannot confirm origin branch '$branch' at reviewed head $head_sha. Check the published tip and retry." >&2
        return 1
    fi
}
