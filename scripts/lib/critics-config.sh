#!/usr/bin/env bash
# critics-config.sh — the ONE resolver for "which reviewers gate this repo, and
# how hard?". critic-panel.sh (who runs) and review-merge-gate.sh (who must pass)
# both read the effective reviewer set from here, so they cannot disagree.
#
# critics_config_resolve [<cr-dir>]
#   <cr-dir> holds critics.json and may hold a checkout-local overlay
#   (default: <this dir>/../cr); critic-panel.sh passes its own directory.
#   stdout: the effective config as one JSON line:
#             {"review":"no_code_review"|null,"panel":[row,...],
#              "files":{"base":<path>,"local":<path>|null}}
#           every row carries effective `mode` (hard | best-effort | advisory),
#           pre-promotion `configured_mode`, and `required` (boolean), defaults filled in.
#   rc 0 = resolved; rc 2 = config error, `<file>: <why>` on stderr;
#   rc 3 = cannot evaluate (no node found), reason on stderr.
#
# Inputs, in order:
#   CRITICS_JSON          wins outright: read as the whole config, no overlay.
#   CRITICS_BASE_JSON     the base. Default: scripts/handover/critics.json at `main`
#                         in the PRIMARY checkout (`git rev-parse
#                         --git-common-dir` from this file's own directory),
#                         so a branch's own critics.json never decides its own
#                         gate; <cr-dir>/critics.json only outside a git
#                         checkout or where no `main` carries the file.
#   the overlay (critics.local.json, gitignored), first that applies:
#     CRITICS_LOCAL_JSON  when set (a missing file then means no overlay);
#     ${HIMMELCTL_CACHE_DIR:-$HOME/.claude/himmel}/critics.local.json;
#     <cr-dir>/critics.local.json when it exists;
#     the PRIMARY checkout's scripts/cr/critics.local.json, found through
#     `git rev-parse --git-common-dir` from this file's own directory — never
#     a linked worktree's own path, where the gitignored overlay never exists.
#
# Merge is field-wise per slug: a local row's fields override the base row's
# (`{"slug":"coderabbit","mode":"hard"}` keeps provider github-app), a local
# row with "drop":true removes the slug (a config error when the base row is
# "required": true), a local-only slug is appended. A local
# top-level "review" replaces the base's. CR_PROFILE=none resolves to
# review "no_code_review": the explicit opt-out.
#
# Defaults: mode = best-effort for a provider "github-app" row, else hard;
# required = false. Config errors (rc 2): a file that does not parse, a mode
# other than hard / best-effort / advisory, a non-boolean required, a review value
# other than "no_code_review", or precision/floor outside the numeric range 0..1.
# Advisory rows become hard when their precision reaches advisory_precision_floor
# (default 0.60). coderabbit_outside_precision applies only to body findings;
# absent precision preserves their blocking policy. Each error names its file.
#
# Sourceable: functions only, `return` never `exit`. bash 3.2-safe.

_ccfg_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

_CCFG_ABSENT_RE='api lane is OFF|roster has no key_id|HIMMEL_API_KEY_ID is absent|no ANTHROPIC_API_KEY and no key file|has no ANTHROPIC_API_KEY line'

critics_skip_class() {
    if printf '%s' "${1:-}" | grep -qE "$_CCFG_ABSENT_RE"; then echo absent; else echo unavailable; fi
}

_ccfg_node() {
    command -v node 2>/dev/null && return 0
    [ -r "$_ccfg_dir/resolve-node.sh" ] || return 1
    # shellcheck source=scripts/lib/resolve-node.sh
    (. "$_ccfg_dir/resolve-node.sh" && resolve_node)
}

_ccfg_local_path() {
    if [ -n "${CRITICS_LOCAL_JSON+x}" ] && [ -n "$CRITICS_LOCAL_JSON" ]; then
        printf '%s\n' "$CRITICS_LOCAL_JSON"; return 0
    fi
    local cache="${HIMMELCTL_CACHE_DIR:-$HOME/.claude/himmel}/critics.local.json"
    if [ -f "$cache" ]; then printf '%s\n' "$cache"; return 0; fi
    if [ -f "$1/critics.local.json" ]; then printf '%s\n' "$1/critics.local.json"; return 0; fi
    local common
    common=$(git -C "$_ccfg_dir" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || common=""
    case "$common" in
        */.git) printf '%s\n' "${common%/.git}/scripts/cr/critics.local.json" ;;
        *)      printf '%s\n' "$1/critics.local.json" ;;
    esac
}

critics_config_resolve() {
    local node
    node=$(_ccfg_node) || { echo "node not found" >&2; return 3; }
    local crdir="${1:-$_ccfg_dir/../cr}" base local_path common main rel entry packed=1 base_text="" from_main=0
    if [ -n "${CRITICS_JSON:-}" ]; then
        base="$CRITICS_JSON"; local_path=""
    else
        base="${CRITICS_BASE_JSON:-}"
        if [ -z "$base" ]; then
            base="$crdir/../handover/critics.json"
            [ -f "$base" ] || base="$crdir/critics.json"
            common=$(git -C "$_ccfg_dir" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || common=""
            if [ -n "$common" ] && main=$(git --git-dir="$common" rev-parse -q --verify "refs/heads/main^{commit}" 2>/dev/null); then
                for rel in scripts/handover/critics.json scripts/cr/critics.json; do
                    if entry=$(git --git-dir="$common" ls-tree --full-tree "$main" -- "$rel" 2>/dev/null) && [ -z "$entry" ]; then continue; fi
                    if [ -z "$entry" ] || ! base_text=$(git --git-dir="$common" show "$main:$rel" 2>/dev/null); then
                        echo "$rel on main cannot be read" >&2
                        return 2
                    fi
                    base="${common%/.git}/$rel@main"; from_main=1
                    break
                done
            elif [ -n "$common" ]; then
                if [ -e "$common/packed-refs" ]; then
                    packed=0
                    grep -q ' refs/heads/main$' "$common/packed-refs" 2>/dev/null || packed=$?
                fi
                if [ "$packed" != 1 ] || [ -e "$common/refs/heads/main" ]; then
                    echo "the reviewer list on main cannot be read" >&2
                    return 2
                fi
            fi
        fi
        local_path=$(_ccfg_local_path "$crdir")
        [ -f "$local_path" ] || local_path=""
    fi
    local cr_required="" cr_mode="" cr_word=""
    if git rev-parse --git-dir >/dev/null 2>&1; then
        # shellcheck source=scripts/lib/coderabbit-available.sh
        # shellcheck disable=SC1091
        [ ! -f "$_ccfg_dir/coderabbit-available.sh" ] || cr_word="$(. "$_ccfg_dir/coderabbit-available.sh" && cr_chosen "$PWD")"
        case "$cr_word" in
            wait) cr_mode=hard ;;
            best-effort) cr_mode=best-effort ;;
            off) cr_word="" ;;
            *)
                cr_word=""
                cr_required="$(git config --local --bool --get himmel.coderabbitRequired)" || [ "$?" -eq 1 ] || return 2
                [ "$cr_required" != true ] || cr_mode=hard ;;
        esac
    fi
    CCFG_CR_MODE="$cr_mode" CCFG_CR_WORD="$cr_word" CCFG_BASE="$base" CCFG_BASE_FROM_MAIN="$from_main" CCFG_BASE_TEXT="$base_text" \
    CCFG_LOCAL="$local_path" CCFG_OWN_LIST="${CRITICS_JSON:-}${CRITICS_BASE_JSON:-}" CCFG_PROFILE="${CR_PROFILE:-}" "$node" -e '
const fs = require("fs"), e = process.env;
const fail = (file, why) => { process.stderr.write(file + ": " + why + "\n"); process.exit(2); };
const read = (p) => {
    let txt;
    if (p === e.CCFG_BASE && e.CCFG_BASE_FROM_MAIN === "1") txt = e.CCFG_BASE_TEXT;
    else try { txt = fs.readFileSync(p, "utf8"); } catch (_) { fail(p, "cannot be read"); }
    try { return JSON.parse(txt); } catch (_) { fail(p, "does not parse"); }
};
const base = read(e.CCFG_BASE);
const local = e.CCFG_LOCAL ? read(e.CCFG_LOCAL) : null;
const rows = (j, p, field) => {
    if (j === null || typeof j !== "object" || Array.isArray(j)) fail(p, "is not a JSON object");
    if (j[field] === undefined) return [];
    if (!Array.isArray(j[field])) fail(p, field + " is not an array");
    return j[field];
};
const fraction = (v, p, key) => {
    if (typeof v !== "number" || !Number.isFinite(v) || v < 0 || v > 1)
        fail(p, key + " must be a number from 0 to 1");
    return v;
};
const topPrecision = (key, fallback) => {
    const src = local && Object.prototype.hasOwnProperty.call(local, key) ? local : base;
    if (!Object.prototype.hasOwnProperty.call(src, key)) return fallback;
    return fraction(src[key], src === local ? e.CCFG_LOCAL : e.CCFG_BASE, key);
};
rows(base, e.CCFG_BASE, "panel");
if (local) rows(local, e.CCFG_LOCAL, "panel");
const advisory_precision_floor = topPrecision("advisory_precision_floor", 0.60);
const coderabbit_outside_precision = topPrecision("coderabbit_outside_precision", undefined);
function mergeRows(field) {
const bp = rows(base, e.CCFG_BASE, field), lp = local ? rows(local, e.CCFG_LOCAL, field) : [];
const setBy = new Map();   // slug -> field -> file that set it
const note = (slug, r, file) => {
    const m = setBy.get(slug) || {};
    for (const k of Object.keys(r)) m[k] = file;
    setBy.set(slug, m);
};
const seeded = (r) => String(local._generated).startsWith("adopt.sh found no codex CLI") && ((r.slug === "codex" && r.mode === "best-effort") || (r.slug === "claude" && r.mode === "hard" && r.required !== true));
const users = new Set(lp.filter((r) => r && !seeded(r) && (r.mode !== undefined || r.required !== undefined || !bp.some((b) => b && b.slug === r.slug))).map((r) => r.slug));
const out = [], idx = new Map();
for (const r of bp) {
    if (!r || typeof r !== "object" || typeof r.slug !== "string") continue;
    idx.set(r.slug, out.length); out.push(Object.assign({}, r)); note(r.slug, r, e.CCFG_BASE);
}
for (const r of lp) {
    if (!r || typeof r !== "object" || typeof r.slug !== "string") continue;
    if (r.drop === true) {
        if (bp.some((b) => b && b.slug === r.slug && b.required === true))
            fail(e.CCFG_LOCAL, "row " + r.slug + " is required and cannot be dropped");
        if (idx.has(r.slug)) { out[idx.get(r.slug)] = null; idx.delete(r.slug); }
        continue;
    }
    if (idx.has(r.slug)) Object.assign(out[idx.get(r.slug)], r);
    else { idx.set(r.slug, out.length); out.push(Object.assign({}, r)); }
    note(r.slug, r, e.CCFG_LOCAL);
}
return out.filter(Boolean).map((r) => {
    const from = (k) => (setBy.get(r.slug) || {})[k] || e.CCFG_BASE;
    if (r.mode === undefined) r.mode = r.provider === "github-app" ? "best-effort" : "hard";
    else if (r.mode !== "hard" && r.mode !== "best-effort" && r.mode !== "advisory")
        fail(from("mode"), "row " + r.slug + " has mode " + JSON.stringify(r.mode) + " (want hard, best-effort or advisory)");
    r.configured_mode = r.mode;
    r.shipped = !e.CCFG_OWN_LIST && (r.slug === "codex" || r.slug === "claude") && !users.has(r.slug);
    if (r.precision !== undefined) fraction(r.precision, from("precision"), "row " + r.slug + " precision");
    if (r.mode === "advisory" && r.precision !== undefined && r.precision >= advisory_precision_floor)
        r.mode = "hard";
    if (r.required === undefined) r.required = false;
    else if (typeof r.required !== "boolean")
        fail(from("required"), "row " + r.slug + " has required " + JSON.stringify(r.required) + " (want true or false)");
    return r;
});
}
const panel = mergeRows("panel");
if (e.CCFG_CR_WORD && !panel.some((r) => r.slug === "coderabbit")) panel.push({ slug: "coderabbit", provider: "github-app", required: false, shipped: false });
if (e.CCFG_CR_MODE) for (const r of panel) if (r.slug === "coderabbit") r.mode = r.configured_mode = e.CCFG_CR_MODE;
const standby = mergeRows("standby");
let review = null, reviewFile = e.CCFG_BASE;
if (local && Object.prototype.hasOwnProperty.call(local, "review")) { review = local.review; reviewFile = e.CCFG_LOCAL; }
else if (Object.prototype.hasOwnProperty.call(base, "review")) review = base.review;
if (review !== null && review !== "no_code_review")
    fail(reviewFile, "review is " + JSON.stringify(review) + " (the only value is \"no_code_review\")");
if (e.CCFG_PROFILE === "none") review = "no_code_review";
process.stdout.write(JSON.stringify({ review, panel, standby, advisory_precision_floor, coderabbit_outside_precision,
    files: { base: e.CCFG_BASE, local: e.CCFG_LOCAL || null } }) + "\n");
'
}

critics_config_slot() {
    local node config
    node=$(_ccfg_node) || { echo "node not found" >&2; return 3; }
    config=$(critics_config_resolve "${1:-$_ccfg_dir/../cr}") || return $?
    "$node" -e '
const { panel, standby } = JSON.parse(process.argv[1]);
for (const row of panel) {
    if (row.mode === "hard" && row.provider !== "github-app") console.log(row.slug + "\thard");
}
for (const row of standby) console.log(row.slug + "\tstandby");
' "$config"
}
