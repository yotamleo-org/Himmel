#!/usr/bin/env bash
# WS5 invariants: greps the branch diff for T12 no-bloat, T13 no-always-on and T14 lane locks; T12/T13 skip a public projection.
# Platform guard: any POSIX bash 3.2+.
# Usage: bash scripts/parity/test-ws5-invariants.sh [--base <ref>]; exit 0 PASS, 1 FAIL.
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
    echo "FAIL: $PUBLIC_PROJECTION_MARKER is present alongside $PRIVATE_ONLY_SIGNAL -- a public-only propagation marker rode back into a private tree. This checkout is treated as private: T12/T13 still run below." >&2
    FAIL=$((FAIL + 1))
    PROPAGATION_SNAPSHOT=0
elif [ -f "$PUBLIC_PROJECTION_MARKER" ] && [ -n "$marker_in_diff" ]; then
    PROPAGATION_SNAPSHOT=1
    SNAPSHOT_REASON="$PUBLIC_PROJECTION_MARKER written by this diff -- propagate-public.sh rewrites it on every snapshot/reship, so this range IS a projection, not a feature branch that merely inherited the marker; T12/T13 assume the diff is PR-authored content, so skipping. T14 still runs (see file header)."
else
    PROPAGATION_SNAPSHOT=0
fi
SHIPPED="$(mktemp "${TMPDIR:-/tmp}/ws5-shipped.XXXXXX")" || { echo "test-ws5-invariants.sh: mktemp failed" >&2; exit 2; }
trap 'rm -f "$SHIPPED"' EXIT

VENDORED_LIST="$(mktemp "${TMPDIR:-/tmp}/ws5-vendored-list.XXXXXX")" || { echo "test-ws5-invariants.sh: mktemp failed" >&2; exit 2; }
REMOVED="$(mktemp "${TMPDIR:-/tmp}/ws5-removed.XXXXXX")" || { echo "test-ws5-invariants.sh: mktemp failed" >&2; exit 2; }
SHIPPED_KIND="$(mktemp "${TMPDIR:-/tmp}/ws5-shipped-kind.XXXXXX")" || { echo "test-ws5-invariants.sh: mktemp failed" >&2; exit 2; }
T13A_BASE="$(mktemp "${TMPDIR:-/tmp}/ws5-t13a-base.XXXXXX")" || { echo "test-ws5-invariants.sh: mktemp failed" >&2; exit 2; }
T13A_HEAD="$(mktemp "${TMPDIR:-/tmp}/ws5-t13a-head.XXXXXX")" || { echo "test-ws5-invariants.sh: mktemp failed" >&2; exit 2; }
trap 'rm -f "$SHIPPED" "$VENDORED_LIST" "$REMOVED" "$SHIPPED_KIND" "$T13A_BASE" "$T13A_HEAD"' EXIT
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
        "marketplace/plugins/himmel-guard/hooks/hooks.json|PreToolUse|operator ruling 2026-10-16 (adapter split option A): guard-only plugin, opt-in, one destructive-command denial hook, no network, no writes"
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
    t13a_compare() {
        node --input-type=module - "$1" "$2" "$3" "$REPO/scripts/himmel/go-phase.mjs" <<'T13A'
import { readFileSync } from 'node:fs';
import { pathToFileURL } from 'node:url';

const [event, baseFile, headFile, lib] = process.argv.slice(-4);
const red = (why) => {
  process.stdout.write(`${why}\n`);
  process.exit(1);
};
try {
  const { unwrap, wrap, entryKey, declaredSeconds, SINGLE, CHAIN, CHAINS } = await import(pathToFileURL(lib).href);
  const read = (text) => {
    const doc = JSON.parse(text);
    if (!doc || typeof doc !== 'object' || Array.isArray(doc)) throw new Error('not a table');
    const hooks = doc.hooks ?? {};
    if (typeof hooks !== 'object' || Array.isArray(hooks)) throw new Error('hooks is not an object');
    const entries = hooks[event] ?? [];
    const list = entries.flatMap((entry) => entry.hooks.map((hook) => ({ matcher: entry.matcher ?? null, hook })));
    const matchers = entries.map((entry) => entry.matcher ?? null);
    const rest = structuredClone(doc);
    if (rest.hooks) delete rest.hooks[event];
    return { list, matchers, elsewhere: JSON.stringify(rest).split(event).length - 1 };
  };
  const headText = readFileSync(headFile, 'utf8');
  const base = read(unwrap(readFileSync(baseFile, 'utf8')));
  const written = read(headText);
  const head = read(unwrap(headText));
  const nameOf = (matcher, command) =>
    String(command).match(SINGLE)?.[1] ?? (CHAIN.test(command) ? CHAINS[`${event} ${matcher}`] : undefined);

  head.list.forEach(({ matcher, hook }, i) => {
    const raw = written.list[i].hook;
    if (raw.command === hook.command) return;
    const name = nameOf(matcher, hook.command);
    if (!name || raw.command !== wrap(event, entryKey(event, name), hook.timeout, hook.command)
      || raw.timeout !== declaredSeconds(event, name, hook.timeout)) red('a wrap the generator would not write');
  });
  if (head.elsewhere > base.elsewhere) red('the event is named outside its table');
  if (head.matchers.some((m) => !base.matchers.includes(m))) red('a new matcher');

  const other = ({ command, timeout, ...fields }) => JSON.stringify(fields);
  const scripts = (command) => String(command).match(/\/scripts\/hooks\/[\w.-]+\.sh"/g) ?? [];
  const within = (some, all) => some.every((s) => some.filter((x) => x === s).length <= all.filter((x) => x === s).length);
  const runner = (command) => SINGLE.test(command) || CHAIN.test(command);
  const unused = [...base.list];
  const take = (entry, fits) => {
    const at = unused.findIndex((b) => b.matcher === entry.matcher && other(b.hook) === other(entry.hook) && fits(b.hook.command, entry.hook.command));
    if (at >= 0) unused.splice(at, 1);
    return at >= 0;
  };
  const changed = head.list.filter((entry) => !take(entry, (from, to) => from === to));
  const added = changed.filter((entry) => !take(entry, (from, to) => runner(from) && runner(to) && within(scripts(to), scripts(from))));
  if (added.length) red('an entry or a check that the base does not have');
} catch (error) {
  red(`a table cannot be read: ${error.message.split('\n')[0]}`);
}
T13A
    }
    t13a_hit=0
    t13a_base="$(git merge-base "$BASE" HEAD)" || { echo "test-ws5-invariants.sh: no merge base with $BASE" >&2; exit 2; }
    while IFS= read -r hf; do
        [ -n "$hf" ] || continue
        git cat-file -e "HEAD:$hf" 2>/dev/null || continue
        git show "HEAD:$hf" > "$T13A_HEAD" || exit 2
        if git cat-file -e "$t13a_base:$hf" 2>/dev/null; then
            git show "$t13a_base:$hf" > "$T13A_BASE" || exit 2
        else
            printf '{}\n' > "$T13A_BASE"
        fi
        for t13a_ev in SessionStart PreToolUse; do
            t13a_allowed "$hf" "$t13a_ev" && continue
            if ! t13a_why="$(t13a_compare "$t13a_ev" "$T13A_BASE" "$T13A_HEAD")"; then
                t13a_hit=1
                echo "FAIL T13(a): new SessionStart/PreToolUse registration in $hf ($t13a_ev): ${t13a_why:-the tables could not be compared}" >&2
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
    echo "PASS T14 locks: no per-token-lane wiring; copilot/cursor deferred."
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
    echo "PASS: WS5 invariants test (T14 locks ran; T12 no-bloat, T13 no-always-on SKIPPED -- propagation snapshot)."
else
    echo "PASS: WS5 invariants test (T12 no-bloat, T13 no-always-on, T14 locks)."
fi
exit 0
