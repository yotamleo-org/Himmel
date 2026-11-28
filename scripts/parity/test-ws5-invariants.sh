#!/usr/bin/env bash
# WS5 Task 5 invariants test. Assertion-only: greps the
# integrated WS5 branch diff (git diff <base>...HEAD) for the four locks that
# make lane parity durable without growing always-on surface or root-doctrine
# bloat.
#
#   T12 no-bloat     -- root CLAUDE.md does not grow on net (add-del <=1);
#                       pure churn (net 0) or shrinkage passes. (A net-growth
#                       cap, not a symmetric per-side one: the per-side form
#                       failed ordinary rewordings, add=2 del=2, and even pure
#                       deletions, neither of which is the rule-block bloat
#                       this check exists to catch.)
#   T13 no-always-on -- no new SessionStart/PreToolUse hook registration in
#                       .claude/settings.json or any */hooks.json (except an
#                       explicit path+event allowlist at T13(a) below,
#                       VENDORED.md does NOT exempt a hook), and no
#                       unbounded-loop / background-service / JS-timer marker
#                       in the SHIPPED source the diff adds (test fixtures are
#                       excluded: a harness loop is not runtime surface; a
#                       VENDORED.md tree is excluded too: it is
#                       upstream content this repo mirrors, not himmel's own
#                       surface -- see the corpus loop below). The daemon
#                       marker skips prose -- *.md and comment lines --
#                       and adds service-creation shapes (rules at
#                       T13(b) below). A lexical read-only-lookup
#                       carve-out (pgrep / `pkill -0` / `ps ... | grep`) was
#                       tried and removed after adversarial review proved a
#                       Critical bypass (a shell function or alias shadowing
#                       one of those names); the ONLY exemption now is a
#                       trailing same-line `# t13b-ok: <reason>` -- exact
#                       spacing, a non-trivial reason -- for that one line,
#                       T13(b) only (rules at T13(b) below).
#   T14 locks        -- no per-token-lane wiring in shipped source; the
#                       gemini/copilot/cursor index rows stay deferred.
#                       (The former T14(a) claude-codex-launcher prohibition
#                       was retired 2026-07-13.)
#
# Public propagation-snapshot guard: T12/T13 assume
# $BASE...HEAD is a normal feature-branch diff -- what one PR authored. A
# public re-baseline (propagate-public.sh's `snapshot`/`reship` modes) breaks
# that assumption: it re-projects the ENTIRE private tree onto the public
# repo's main in one commit, so hundreds of scripts the private repo has
# carried for months read as brand-new relative to PUBLIC's own git history.
# T14 is untouched by this (T14(c) reads a doc directly, not diff-scoped) and
# keeps running -- and keeps failing -- on every diff, snapshot or not; only
# T12/T13 are SKIPPED (never silently, always with a named reason), so a
# snapshot that genuinely breaks T14 still fails the suite. Two EARLIER
# revisions of this guard inferred "is this a snapshot" from added-file volume
# and, later, volume PLUS scripts/lib/public-clone-paths.sh's absence -- both
# were heuristics, and a critic panel found a hole in each. The guard now
# checks one thing: whether propagate-public.sh itself wrote
# `.himmel-public-projection` into this tree (see the check right after BASE
# resolves, below, and propagate-public.sh's snapshot_core/reship for the
# write side). No inference, no threshold.
#
# Platform guard: any POSIX bash 3.2+.
# Pure git + grep over the branch diff.
#
# Usage:
#   bash scripts/parity/test-ws5-invariants.sh [--base <ref>]
#     --base <ref>   diff base (defaults to origin/main); HEAD is the tip.
#
# Exit codes: 0 = PASS, 1 = FAIL.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$SCRIPT_DIR/../.." && pwd)"
BASE="origin/main"

while [ $# -gt 0 ]; do
    case "$1" in
        --base)
            if [ $# -lt 2 ]; then
                echo "FAIL: --base requires a ref argument" >&2
                exit 1
            fi
            BASE="$2"
            shift 2
            ;;
        *)
            echo "FAIL: unknown argument: $1" >&2
            exit 1
            ;;
    esac
done

cd "$REPO" || { echo "FAIL: cannot cd to repo root $REPO" >&2; exit 1; }

if ! git rev-parse --verify --quiet "$BASE" >/dev/null; then
    if [ "$BASE" = "origin/main" ] && git rev-parse --verify --quiet main >/dev/null; then
        echo "note: origin/main does not resolve; falling back to local main"
        BASE=main
    elif [ "$BASE" = "origin/main" ]; then
        echo "SKIP: no resolvable diff base (origin/main and main both absent -- shallow CI checkout?); nothing to scope"
        exit 0
    else
        echo "FAIL: diff base ref does not resolve: $BASE" >&2
        exit 1
    fi
fi

PUBLIC_PROJECTION_MARKER=".himmel-public-projection"
PRIVATE_ONLY_SIGNAL="scripts/propagate-public.sh"
FAIL=0
marker_in_diff="$(git diff --name-only "$BASE...HEAD" -- "$PUBLIC_PROJECTION_MARKER" 2>/dev/null)"
if [ -f "$PUBLIC_PROJECTION_MARKER" ] && [ -f "$PRIVATE_ONLY_SIGNAL" ]; then
    echo "FAIL: $PUBLIC_PROJECTION_MARKER is present alongside $PRIVATE_ONLY_SIGNAL -- a public-only propagation marker rode back into a private tree (HIMMEL-2642). This checkout is treated as private: T12/T13 still run below." >&2
    FAIL=$((FAIL + 1))
    PROPAGATION_SNAPSHOT=0
elif [ -f "$PUBLIC_PROJECTION_MARKER" ] && [ -n "$marker_in_diff" ]; then
    PROPAGATION_SNAPSHOT=1
    SNAPSHOT_REASON="$PUBLIC_PROJECTION_MARKER written by this diff -- propagate-public.sh rewrites it on every snapshot/reship, so this range IS a projection (HIMMEL-2642), not a feature branch that merely inherited the marker; T12/T13 assume the diff is PR-authored content, so skipping. T14 still runs (see file header)."
else
    PROPAGATION_SNAPSHOT=0
fi
SHIPPED="$(mktemp "${TMPDIR:-/tmp}/ws5-shipped.XXXXXX")" || { echo "test-ws5-invariants.sh: mktemp failed" >&2; exit 2; }
trap 'rm -f "$SHIPPED"' EXIT

VENDORED_LIST="$(mktemp "${TMPDIR:-/tmp}/ws5-vendored-list.XXXXXX")" || { echo "test-ws5-invariants.sh: mktemp failed" >&2; exit 2; }
REMOVED="$(mktemp "${TMPDIR:-/tmp}/ws5-removed.XXXXXX")" || { echo "test-ws5-invariants.sh: mktemp failed" >&2; exit 2; }
SHIPPED_KIND="$(mktemp "${TMPDIR:-/tmp}/ws5-shipped-kind.XXXXXX")" || { echo "test-ws5-invariants.sh: mktemp failed" >&2; exit 2; }
trap 'rm -f "$SHIPPED" "$VENDORED_LIST" "$REMOVED" "$SHIPPED_KIND"' EXIT
while IFS= read -r f; do
    [ -n "$f" ] || continue
    base="${f##*/}"
    case "$base" in test-* | *.tsv | *.test.ts | *.test.js | *.test.mjs | *.test.cjs) continue ;;
    esac
    d="$REPO/$(dirname "$f")"
    vendored_root=""
    while :; do
        if [ -f "$d/VENDORED.md" ]; then
            vendored_root="$d/VENDORED.md"
            break
        fi
        [ "$d" = "$REPO" ] && break
        d="$(dirname "$d")"
    done
    if [ -n "$vendored_root" ]; then
        vendored_dir="${vendored_root%/VENDORED.md}"
        while IFS= read -r rel; do
            [ -n "$rel" ] || continue
            case "$REPO/$f" in
            "$vendored_dir/$rel" | "$vendored_dir/$rel"/*) vendored_root="" ;;
            esac
        done < <(sed -n 's/^local=\([^[:space:]]*\).*/\1/p' "$vendored_root")
    fi
    if [ -n "$vendored_root" ]; then
        echo "test-ws5-invariants: skipping $f: vendored per $vendored_root" >&2
        echo "$f" >> "$VENDORED_LIST"
    fi
done < <(git diff "$BASE...HEAD" --name-only)

git diff "$BASE...HEAD" | awk -v vendored_file="$VENDORED_LIST" -v removed_file="$REMOVED" -v kind_file="$SHIPPED_KIND" '
    BEGIN {
        while ((getline line < vendored_file) > 0) vendored[line] = 1
        close(vendored_file)
    }
    /^\+\+\+ / {
        f = $0
        sub(/^\+\+\+ [ab]\//, "", f)
        n = split(f, parts, "/")
        base = parts[n]
        skip = (base ~ /^test-/) || (base ~ /\.tsv$/) \
            || (base ~ /\.test\.(ts|js|mjs|cjs)$/) || (f in vendored) \
            || (f ~ /^scripts\/eval\/review-panel\/fixtures\//)
        kind = (tolower(base) ~ /\.md$/) ? "md" : ((tolower(base) ~ /\.(sh|bash)$/) ? "sh" : ((tolower(base) ~ /\.(js|ts|mjs|cjs)$/) ? "js" : "code"))
        next
    }
    skip { next }
    /^\+/ { print; print kind > kind_file }
    /^-/ && !/^--- / { print > removed_file }
' > "$SHIPPED"

if [ "$PROPAGATION_SNAPSHOT" -eq 1 ]; then
    echo "SKIP T12 no-bloat: $SNAPSHOT_REASON"
else
    # shellcheck source=/dev/null
    . "$SCRIPT_DIR/t12-no-bloat-lib.sh"
    claude_ns="$(git diff "$BASE...HEAD" --numstat -- CLAUDE.md | head -n 1)"
    claude_add=0
    claude_del=0
    if [ -n "$claude_ns" ]; then
        claude_add="$(printf '%s' "$claude_ns" | awk '{print $1}')"
        claude_del="$(printf '%s' "$claude_ns" | awk '{print $2}')"
        case "$claude_add" in '' | *[!0-9]*) claude_add=0 ;; esac
        case "$claude_del" in '' | *[!0-9]*) claude_del=0 ;; esac
    fi
    if ! t12_verdict "$claude_add" "$claude_del"; then
        FAIL=$((FAIL + 1))
    fi
fi

if [ "$PROPAGATION_SNAPSHOT" -eq 1 ]; then
    echo "SKIP T13 no-always-on: $SNAPSHOT_REASON"
else
    t13a_allow=(
        "marketplace/plugins/i-have-adhd/hooks/hooks.json|SessionStart|HIMMEL-5239 operator always-on ruling 2026-10-11: flag-gated, prints SKILL.md, no network, no writes"
        "marketplace/plugins/himmel-guard/hooks/hooks.json|PreToolUse|HIMMEL-5960 operator ruling 2026-10-16 (adapter split option A): guard-only plugin, opt-in, one destructive-command denial hook, no network, no writes"
        ".agents/hooks.json|PreToolUse|operator ruling 2026-11-23 (decision 1249): Antigravity single-spec guard adapter, no network"
        ".agents/hooks.json|SessionStart|operator ruling 2026-11-23 (decision 1249): Antigravity integrity and primary baseline session start, no network"
    )
    t13a_allowed() {
        local e
        for e in "${t13a_allow[@]}"; do
            case "$e" in "$1|$2|"*) return 0 ;; esac
        done
        return 1
    }
    t13a_hit=0
    while IFS= read -r hf; do
        [ -n "$hf" ] || continue
        for t13a_ev in SessionStart PreToolUse; do
            if git diff "$BASE...HEAD" -- "$hf" | grep '^+' | grep -v '^+++' \
                | grep -E "$t13a_ev" >/dev/null; then
                if ! t13a_allowed "$hf" "$t13a_ev"; then
                    t13a_hit=1
                    echo "FAIL T13(a): new SessionStart/PreToolUse registration in $hf ($t13a_ev)" >&2
                fi
            fi
        done
    done < <(git diff "$BASE...HEAD" --name-only \
        | grep -E '(^|/)hooks\.json$|^\.claude/settings\.json$' || true)

    t13b_hit=0
    t13b_count="$(awk -v removed_file="$REMOVED" -v kind_file="$SHIPPED_KIND" -v sq="'" '
        function trim(x) { sub(/^[ \t]+/, "", x); sub(/[ \t\r]+$/, "", x); return x }
        function is_word_start(t, i, esc_pos,   prev) {
            if (i <= 1) return 1
            prev = substr(t, i - 1, 1)
            if (prev != " " && prev != "\t") return 0
            return (i - 1 != esc_pos) ? 1 : 0
        }
        # double quote or backtick (`x="$(echo " # t13b-ok: R")"; ..`
        # word boundary, so `foo\ # t13b-ok: R` does not read the `#` as a
        function js_regex_opens(t, i,    j, p, w, d) {
            j = i - 1
            while (j >= 1 && (substr(t, j, 1) == " " || substr(t, j, 1) == "\t")) j--
            if (j < 1) return 1
            p = substr(t, j, 1)
            if (p == ")") {
                d = 0
                for (; j >= 1; j--) {
                    if (substr(t, j, 1) == ")") d++
                    else if (substr(t, j, 1) == "(" && --d == 0) break
                }
                j--
                while (j >= 1 && (substr(t, j, 1) == " " || substr(t, j, 1) == "\t")) j--
                w = ""
                while (j >= 1 && substr(t, j, 1) ~ /[A-Za-z0-9_$]/) { w = substr(t, j, 1) w; j-- }
                return (w ~ /^(if|while|for|with)$/ && !js_after_dot(t, j)) ? 1 : 0
            }
            if (p == "]") return 0
            if (p == "\"" || p == sq || p == "`") return 0
            if (p == "/" && j == re_end - 1) return 0
            if ((p == "+" || p == "-") && j > 1 && substr(t, j - 1, 1) == p) return 0
            if (p !~ /[A-Za-z0-9_$]/) return 1
            w = ""
            while (j >= 1 && substr(t, j, 1) ~ /[A-Za-z0-9_$]/) { w = substr(t, j, 1) w; j-- }
            return (w ~ /^(return|typeof|instanceof|in|of|new|delete|void|throw|case|do|else|yield|await)$/ && !js_after_dot(t, j)) ? 1 : 0
        }
        function js_after_dot(t, j) {
            while (j >= 1 && (substr(t, j, 1) == " " || substr(t, j, 1) == "\t")) j--
            return (j >= 1 && substr(t, j, 1) == "." && (j < 2 || substr(t, j - 1, 1) != ".")) ? 1 : 0
        }
        function js_regex_end(t, i, n,    c, incls) {
            incls = 0; i++
            while (i <= n) {
                c = substr(t, i, 1)
                if (c == "\\") { i += 2; continue }
                if (incls) { if (c == "]") incls = 0; i++; continue }
                if (c == "[") { incls = 1; i++; continue }
                if (c == "/") {
                    i++
                    while (i <= n && substr(t, i, 1) ~ /[a-z]/) i++
                    return i
                }
                i++
            }
            return 0
        }
        function find_marker_start(t, kind,    n, i, ch, two, cand, sp, top, esc_pos, MAXDEPTH, stype, sdepth) {
            n = length(t)
            MAXDEPTH = 20
            sp = 0; esc_pos = 0; i = 1; re_end = 0
            while (i <= n) {
                ch = substr(t, i, 1)
                two = substr(t, i, 2)
                top = (sp > 0) ? stype[sp] : ""
                if (top == "blk") {
                    if (two == "*/") { sp--; i += 2 } else { i++ }
                    continue
                }
                if (top == "sq") {
                    if (ch == sq) sp--
                    i++
                    continue
                }
                if (top == "ansi") {
                    if (ch == "\\") { i += 2; continue }
                    if (ch == sq) sp--
                    i++
                    continue
                }
                if (top == "dq") {
                    if (ch == "\\") { i += 2; continue }
                    if (ch == "\"") { sp--; i++; continue }
                    if (ch == "`") {
                        sp++; if (sp > MAXDEPTH) return 0
                        stype[sp] = "bt"; i++; continue
                    }
                    if (two == "${" || two == "$(") {
                        sp++; if (sp > MAXDEPTH) return 0
                        stype[sp] = "subst"; sdepth[sp] = 1; i += 2; continue
                    }
                    i++
                    continue
                }
                if (top == "bt") {
                    if (ch == "\\") { i += 2; continue }
                    if (ch == "`") { sp--; i++; continue }
                    if (kind != "js" && two == "$" sq) {
                        sp++; if (sp > MAXDEPTH) return 0
                        stype[sp] = "ansi"; i += 2; continue
                    }
                    if (ch == sq) {
                        sp++; if (sp > MAXDEPTH) return 0
                        stype[sp] = "sq"; i++; continue
                    }
                    if (ch == "\"") {
                        sp++; if (sp > MAXDEPTH) return 0
                        stype[sp] = "dq"; i++; continue
                    }
                    if (two == "${" || two == "$(") {
                        sp++; if (sp > MAXDEPTH) return 0
                        stype[sp] = "subst"; sdepth[sp] = 1; i += 2; continue
                    }
                    i++
                    continue
                }
                if (top == "subst") {
                    if (ch == "\\") { i += 2; continue }
                    if (kind != "js" && two == "$" sq) {
                        sp++; if (sp > MAXDEPTH) return 0
                        stype[sp] = "ansi"; i += 2; continue
                    }
                    if (kind == "js" && ch == "/" && two != "//" && two != "/*" && js_regex_opens(t, i)) {
                        i = js_regex_end(t, i, n); if (i == 0) return 0
                        re_end = i; continue
                    }
                    if (ch == sq) {
                        sp++; if (sp > MAXDEPTH) return 0
                        stype[sp] = "sq"; i++; continue
                    }
                    if (ch == "\"") {
                        sp++; if (sp > MAXDEPTH) return 0
                        stype[sp] = "dq"; i++; continue
                    }
                    if (ch == "`") {
                        sp++; if (sp > MAXDEPTH) return 0
                        stype[sp] = "bt"; i++; continue
                    }
                    if (two == "${" || two == "$(") {
                        sp++; if (sp > MAXDEPTH) return 0
                        stype[sp] = "subst"; sdepth[sp] = 1; i += 2; continue
                    }
                    if (ch == "(" || ch == "{") { sdepth[sp]++; i++; continue }
                    if (ch == ")" || ch == "}") {
                        sdepth[sp]--
                        if (sdepth[sp] <= 0) sp--
                        i++
                        continue
                    }
                    i++
                    continue
                }
                if (ch == "\\") { esc_pos = i + 1; i += 2; continue }
                if (kind != "js" && two == "$" sq) { sp++; stype[sp] = "ansi"; i += 2; continue }
                if (ch == sq) { sp++; stype[sp] = "sq"; i++; continue }
                if (ch == "\"") { sp++; stype[sp] = "dq"; i++; continue }
                if (ch == "`") { sp++; stype[sp] = "bt"; i++; continue }
                if (two == "${" || two == "$(") { sp++; stype[sp] = "subst"; sdepth[sp] = 1; i += 2; continue }
                if (two == "/*") { sp++; stype[sp] = "blk"; i += 2; continue }
                if (kind == "js" && ch == "/" && two != "//" && js_regex_opens(t, i)) {
                    i = js_regex_end(t, i, n); if (i == 0) return 0
                    re_end = i; continue
                }
                if ((kind == "sh" || kind == "code") && ch == "#" && is_word_start(t, i, esc_pos)) {
                    cand = substr(t, i, 11)
                    return (cand == "# t13b-ok: ") ? i : 0
                }
                if ((kind == "js" || kind == "code") && two == "//") {
                    cand = substr(t, i, 12)
                    return (cand == "// t13b-ok: ") ? i : 0
                }
                i++
            }
            return 0
        }
        BEGIN {
            while ((getline line < removed_file) > 0) removed[trim(substr(line, 2))]++
            close(removed_file)
        }
        {
            if ((getline kind < kind_file) <= 0) kind = "code"
            t = trim(substr($0, 2))
            lt = tolower(t)
            hit = (lt ~ /while[ \t]+true|setinterval/)
            code = lt
            while (code ~ /^\/\*.*\*\/|^<!--.*-->/) {
                if (substr(code, 1, 2) == "/*") code = trim(substr(code, index(code, "*/") + 2))
                else code = trim(substr(code, index(code, "-->") + 3))
            }
            for (t13b_pass = 1; t13b_pass <= 2; t13b_pass++) {
                if (!match(code, /(^|[^a-z0-9_-])systemctl[ \t]+(--user[ \t]+)?daemon-reload[ \t]*/))
                    break
                t13b_vstart = RSTART; t13b_vend = RSTART + RLENGTH
                t13b_tail = substr(code, t13b_vend)
                if (match(t13b_tail, /^(([0-9]?>&[0-9-]+|[0-9]?>[ \t]*[^ \t;&|)#]+)[ \t]*)*($|[;&|)#])/))
                    code = substr(code, 1, t13b_vstart - 1) " " substr(code, t13b_vend)
                else
                    break
            }
            code = trim(code)
            daemon_hit = (code ~ /daemon/)
            service_hit = code ~ /(^|[^a-z0-9_-])nohup[ \t].*(^|[^&<>])&([ \t]*($|[);"\047])|[ \t]+[^&> \t])|systemctl[^|;&]*[ \t]enable([ \t]|$)|launchctl[ \t]+(load|bootstrap)([ \t]|$)/
            if (!hit && (kind == "code" || kind == "sh" || kind == "js") && code != "" && code !~ /^(#|\/\/|\/\*|\*([ \t]|$)|<!--)/ &&
                (daemon_hit || service_hit))
                hit = 1
            # A trailing `# t13b-ok: <reason>` on THIS
            # (`# t13b-ok: ` / `// t13b-ok: `, one space each side -- #1094),
            # so `#t13b-ok:`, `#  t13b-ok:` and `# t13b-ok:x` all still fail
            # padding), with no second `# t13b-ok: ` / `// t13b-ok: ` nested
            marker_at = 0
            mp = find_marker_start(t, kind)
            if (mp > 0) marker_at = mp + ((substr(t, mp, 1) == "#") ? 11 : 12)
            if (marker_at > 0) {
                reason = trim(substr(t, marker_at))
                if (length(reason) >= 8 && reason ~ /[A-Za-z][A-Za-z][A-Za-z]/ &&
                    reason !~ /# t13b-ok: / && reason !~ /\/\/ t13b-ok: /) hit = 0
            }
            if (hit) {
                if (removed[t] > 0) removed[t]--
                else hits++
            }
        }
        END { print hits + 0 }
    ' "$SHIPPED")" || t13b_count=1
    if [ "$t13b_count" != "0" ]; then
        t13b_hit=1
        echo "FAIL T13(b): unbounded-loop / background-service / JS-timer marker in shipped source." >&2
    fi

    if [ "$t13a_hit" -eq 0 ] && [ "$t13b_hit" -eq 0 ]; then
        echo "PASS T13 no-always-on: no new hook registration; no loop/service/timer in shipped source."
    else
        FAIL=$((FAIL + 1))
    fi
fi

t14b_hit=0
if grep -Ei 'token-lane' "$SHIPPED" >/dev/null; then
    t14b_hit=1
    echo "FAIL T14(b): per-token-lane wiring in shipped source." >&2
fi

t14c_hit=0
PARITY_DOC="docs/internals/lane-parity.md"
if [ ! -f "$PARITY_DOC" ]; then
    t14c_hit=1
    echo "FAIL T14(c): lane-parity index doc missing ($PARITY_DOC)." >&2
else
    bad_rows="$(grep -Ei '^\|.*copilot|^\|.*cursor' "$PARITY_DOC" \
        | grep -Eiv 'deferred' || true)"
    if [ -n "$bad_rows" ]; then
        t14c_hit=1
        echo "FAIL T14(c): copilot/cursor row(s) not deferred:" >&2
        printf '%s\n' "$bad_rows" >&2
    fi
    if ! grep -Eiq '^\|.*(copilot|cursor).*deferred' "$PARITY_DOC"; then
        t14c_hit=1
        echo "FAIL T14(c): no deferred copilot/cursor row in $PARITY_DOC." >&2
    fi
fi

if [ "$t14b_hit" -eq 0 ] && [ "$t14c_hit" -eq 0 ]; then
    echo "PASS T14 locks: no per-token-lane wiring; copilot/cursor deferred. (T14(a) claude-codex lock retired, HIMMEL-979.)"
else
    FAIL=$((FAIL + 1))
fi

if [ "$FAIL" -ne 0 ]; then
    if [ "$PROPAGATION_SNAPSHOT" -eq 1 ]; then
        echo "FAIL: WS5 invariants test failed ($FAIL section(s)) -- T12/T13 skipped (propagation snapshot), T14 ran and failed." >&2
    else
        echo "FAIL: WS5 invariants test failed ($FAIL section(s))." >&2
    fi
    exit 1
fi
if [ "$PROPAGATION_SNAPSHOT" -eq 1 ]; then
    echo "PASS: WS5 invariants test (T14 locks ran; T12 no-bloat, T13 no-always-on SKIPPED -- propagation snapshot, HIMMEL-2642)."
else
    echo "PASS: WS5 invariants test (T12 no-bloat, T13 no-always-on, T14 locks)."
fi
exit 0
