#!/usr/bin/env bash
# env-value.sh — the one reader for environment-specific values (repo and owner
# slugs, Pages URLs, image paths, accounts) that must not be literals in scripts.
# See docs/internals/hardcoded-env-values.md.

_env_value_config() {
    local file="$HOME/.himmel/config.json"
    [ ! -L "$file" ] || [ -e "$file" ] || return 2
    [ -f "$file" ] || return 1
    node -e '
        const fs = require("fs");
        const [file, key] = process.argv.slice(1);
        let doc;
        try { doc = JSON.parse(fs.readFileSync(file, "utf8")); } catch { process.exit(2); }
        const vals = doc && typeof doc === "object" ? doc.env_values : undefined;
        if (vals === undefined || vals === null) process.exit(1);
        if (typeof vals !== "object" || Array.isArray(vals)) process.exit(2);
        if (!Object.prototype.hasOwnProperty.call(vals, key)) process.exit(1);
        const v = vals[key];
        if (typeof v !== "string" || v === "" || /[\r\n\0]/.test(v)) process.exit(2);
        process.stdout.write(v + "\n");
    ' "$file" "$1" 2>/dev/null
}

env_value() {
    local key="${1:-}" val rc
    shift || true
    case "$key" in
        ''|*[!A-Za-z0-9_]*) return 1 ;;
    esac
    val=$(_env_value_config "$key"); rc=$?
    case "$rc" in
        0) printf '%s\n' "$val"; return 0 ;;
        1) ;;
        *) return 1 ;;
    esac
    [ "$#" -gt 0 ] || return 1
    val=$("$@" 2>/dev/null; rc=$?; printf x; exit "$rc") || return 1
    val=${val%x}
    val=${val%$'\n'}
    case "$val" in ''|*[[:cntrl:]]*) return 1 ;; esac
    printf '%s\n' "$val"
}
