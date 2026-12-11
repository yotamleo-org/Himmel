#!/usr/bin/env bash
# ensure-workspace-trust.sh <dir>
#
# Pre-trusts <dir> in ~/.claude.json so an unattended launch there cannot stall.
set -uo pipefail

dir="${1:-}"
if [ -z "$dir" ]; then
    echo "ensure-workspace-trust: usage: ensure-workspace-trust.sh <dir>" >&2
    exit 2
fi
if [ ! -d "$dir" ]; then
    echo "ensure-workspace-trust: not a directory: $dir" >&2
    exit 2
fi
if ! command -v node >/dev/null 2>&1; then
    echo "ensure-workspace-trust: node not on PATH" >&2
    exit 2
fi

abs=$(cd "$dir" && pwd)
if [ -z "$abs" ]; then
    echo "ensure-workspace-trust: could not resolve absolute path for: $dir" >&2
    exit 2
fi
if command -v cygpath >/dev/null 2>&1; then
    key=$(cygpath -m "$abs")
else
    key="$abs"
fi

config="${WORKSPACE_TRUST_CONFIG:-$HOME/.claude.json}"

jitter_ms="${TRUST_WRITE_JITTER_MS:-500}"
if [ "$jitter_ms" -gt 0 ] 2>/dev/null; then
    ms=$(( RANDOM % (jitter_ms + 1) ))
    sleep "$(printf '%d.%03d' "$(( ms / 1000 ))" "$(( ms % 1000 ))")" 2>/dev/null || true
fi

WT_KEY="$key" WT_CONFIG="$config" node -e '
const fs = require("fs");
const p = process.env.WT_CONFIG, key = process.env.WT_KEY;
const pause = process.env.TRUST_WRITE_PAUSE_MARKER;
const MAX_ATTEMPTS = 10;
const tmp = p + ".tmp-trust-" + process.pid;
function readRaw() {
    try {
        return fs.readFileSync(p, "utf8");
    } catch (e) {
        if (e.code === "ENOENT") return null;
        throw e;
    }
}
for (let attempt = 1; attempt <= MAX_ATTEMPTS; attempt++) {
    let raw;
    try {
        raw = readRaw();
    } catch (e) {
        console.error("ensure-workspace-trust: cannot read " + p + ": " + e.message);
        process.exit(3);
    }
    let j = {};
    if (raw !== null) {
        try {
            j = JSON.parse(raw);
        } catch (e) {
            console.error("ensure-workspace-trust: " + p + " is not valid JSON - refusing to overwrite");
            process.exit(3);
        }
        if (typeof j !== "object" || j === null || Array.isArray(j)) {
            console.error("ensure-workspace-trust: " + p + " is not a JSON object - refusing to overwrite");
            process.exit(3);
        }
    }
    if (!j.projects || typeof j.projects !== "object" || Array.isArray(j.projects)) j.projects = {};
    if (!j.projects[key] || typeof j.projects[key] !== "object" || Array.isArray(j.projects[key])) j.projects[key] = {};
    if (j.projects[key].hasTrustDialogAccepted === true) process.exit(0);
    j.projects[key].hasTrustDialogAccepted = true;
    if (pause) {
        fs.writeFileSync(pause + ".reached." + attempt, "");
        const deadline = Date.now() + 30000;
        while (!fs.existsSync(pause + ".go." + attempt) && Date.now() < deadline) {
            Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 10);
        }
    }
    try {
        fs.writeFileSync(tmp, JSON.stringify(j, null, 2));
        if (readRaw() !== raw) {
            fs.unlinkSync(tmp);
            continue;
        }
        fs.renameSync(tmp, p);
        process.exit(0);
    } catch (e) {
        // Fail-open: warn, leave any existing config untouched
        // (the rename is the commit point and never ran), orphan no temp file.
        try { fs.unlinkSync(tmp); } catch (_) {}
        console.error("ensure-workspace-trust: could not write " + p + ": " + e.message);
        process.exit(4);
    }
}
console.error("ensure-workspace-trust: " + p + " changed under each of " + MAX_ATTEMPTS + " attempts - trust entry not written");
process.exit(4);
'
