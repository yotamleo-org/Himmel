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
T13A_BASE="$SHIPPED.t13a-base"
T13A_HEAD="$SHIPPED.t13a-head"
T13A_HEAD2="$SHIPPED.t13a-head2"
T13A_HEAD3="$SHIPPED.t13a-head3"
trap 'rm -f "$SHIPPED" "$VENDORED_LIST" "$T13A_BASE" "$T13A_HEAD" "$T13A_HEAD2" "$T13A_HEAD3"' EXIT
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

git diff "$BASE...HEAD" | awk -v vendored_file="$VENDORED_LIST" '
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
        next
    }
    skip { next }
    /^\+/ { print }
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
    )
    t13a_recorder=(
        ".claude/settings.json|SessionStart|operator ruling 2026-12-31 (decision 3108)"
        ".codex/hooks.json|SessionStart|operator ruling 2026-12-31 (decision 3108)"
        ".agents/hooks.json|SessionStart|operator ruling 2026-12-31 (decision 3108)"
    )
    t13a_script=(
        ".claude/settings.json|PreToolUse|Bash|block-whole-disk-search.sh|operator ruling 2027-01-01 (decision 3119)"
        ".codex/hooks.json|PreToolUse|Bash|block-whole-disk-search.sh|operator ruling 2027-01-01 (decision 3119)"
    )
    t13a_script_for() {
        local row="$1|$2|" e
        for e in "${t13a_script[@]}"; do
            case "$e" in "$row"*) e="${e#"$row"}"; printf '%s' "${e%|*}"; return 0 ;; esac
        done
        printf -
    }
    t13a_listed() {
        local row="$1|$2|" e
        shift 2
        for e in "$@"; do
            case "$e" in "$row"*) return 0 ;; esac
        done
        return 1
    }
    t13a_compare() {
        node --input-type=module - "$1" "$2" "$3" "$REPO/scripts/himmel/go-phase.mjs" "$4" "$5" <<'T13A'
import { readFileSync } from 'node:fs';
import { pathToFileURL } from 'node:url';

const [event, baseFile, headFile, lib, recorder, allowed] = process.argv.slice(-6);
const RECORDER = 'record-hook-integrity.sh';
const red = (why) => {
  process.stdout.write(`${why}\n`);
  process.exit(1);
};
try {
  const { unwrap, wrap, entryKey, declaredSeconds, SINGLE, CHAIN, CHAINS } = await import(pathToFileURL(lib).href);
  const read = (text) => {
    const doc = JSON.parse(text);
    if (!doc || typeof doc !== 'object' || Array.isArray(doc)) throw new Error('not a table');
    const isTable = (value) => value !== null && typeof value === 'object' && !Array.isArray(value);
    const tablesOf = (table) => (Object.hasOwn(table, 'hooks') ? [table.hooks] : Object.values(table).filter(isTable));
    if (!tablesOf(doc).every(isTable)) throw new Error('hooks is not an object');
    const entries = tablesOf(doc).flatMap((hooks) => hooks[event] ?? []);
    const list = entries.flatMap((entry) => (entry.hooks ?? [entry]).map((hook) => ({ matcher: entry.matcher ?? null, hook })));
    const matchers = entries.map((entry) => entry.matcher ?? null);
    const rest = structuredClone(doc);
    for (const hooks of tablesOf(rest)) delete hooks[event];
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
  const START = new RegExp(CHAIN.source.replace('--entry-timeout-s=\\d+', '--lifecycle'));
  // a --lifecycle chain ends 0 whatever its scripts say, so it only ever stands in for another one
  const sameKind = (from, to) => (runner(from) && runner(to)) || (START.test(from) && START.test(to));
  const withoutRecorder = (command) => {
    const [, before, joined] = command.match(/^(.* )([\w.-]+\.sh(?:\+[\w.-]+\.sh)+)$/s) ?? [];
    if (joined) {
      const members = joined.split('+');
      const rest = members.filter((member) => member !== RECORDER);
      return rest.length === members.length - 1 ? before + rest.join('+') : undefined;
    }
    const quoted = ` "$CLAUDE_PROJECT_DIR/scripts/hooks/${RECORDER}"`;
    return START.test(command) && command.split(quoted).length === 3 ? command.replaceAll(quoted, '') : undefined;
  };
  const cut = allowed.lastIndexOf('|');
  const allowedMatcher = allowed.slice(0, cut);
  const allowedName = allowed.slice(cut + 1);
  const withoutAllowed = (matcher, command) => {
    if (cut < 0 || matcher !== allowedMatcher) return undefined;
    const [, before, joined] = command.match(/^(.* )([\w.-]+\.sh(?:\+[\w.-]+\.sh)+)$/s) ?? [];
    if (joined) {
      const members = joined.split('+');
      const rest = members.filter((member) => member !== allowedName);
      return rest.length > 1 && rest.length === members.length - 1 ? before + rest.join('+') : undefined;
    }
    const quoted = ` "$CLAUDE_PROJECT_DIR/scripts/hooks/${allowedName}"`;
    return CHAIN.test(command) && command.split(quoted).length === 3 ? command.replaceAll(quoted, '') : undefined;
  };
  const unused = [...base.list];
  const take = (entry, fits) => {
    const at = unused.findIndex((b) => b.matcher === entry.matcher && other(b.hook) === other(entry.hook) && fits(b.hook.command, entry.hook.command));
    if (at >= 0) unused.splice(at, 1);
    return at >= 0;
  };
  const changed = head.list.filter((entry) => !take(entry, (from, to) => from === to));
  const added = changed.filter((entry) => !take(entry, (from, to) => sameKind(from, to) && within(scripts(to), scripts(from))))
    .filter((entry) => recorder !== 'may-join' || !take(entry, (from, to) => withoutRecorder(to) === from))
    .filter((entry) => !take(entry, (from, to) => withoutAllowed(entry.matcher, to) === from));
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
            t13a_listed "$hf" "$t13a_ev" "${t13a_allow[@]}" && continue
            t13a_join=refused
            t13a_listed "$hf" "$t13a_ev" "${t13a_recorder[@]}" && t13a_join=may-join
            if ! t13a_why="$(t13a_compare "$t13a_ev" "$T13A_BASE" "$T13A_HEAD" "$t13a_join" "$(t13a_script_for "$hf" "$t13a_ev")")"; then
                t13a_hit=1
                echo "FAIL T13(a): new SessionStart/PreToolUse registration in $hf ($t13a_ev): ${t13a_why:-the tables could not be compared}" >&2
            fi
        done
    done < <(git diff "$BASE...HEAD" --name-only \
        | grep -E '(^|/)hooks\.json$|^\.claude/settings\.json$' || true)

    # shellcheck disable=SC2016 # the node program is literal text
    t13a_fixture='
const fs = require("fs");
const [src, out, event, matcher, name, mode, index] = process.argv.slice(1);
const doc = JSON.parse(fs.readFileSync(src, "utf8"));
const quoted = (n) => ` "$CLAUDE_PROJECT_DIR/scripts/hooks/${n}"`;
const member = new RegExp(`\\+${name.replaceAll(".", "\\.")}(?=\\+|$)|(?<= )${name.replaceAll(".", "\\.")}\\+`, "g");
const add = (command, n) => {
  if (/[+ ][\w.-]+\.sh$/.test(command) && / --sandbox /.test(command)) return `${command}+${n}`;
  const first = / --chain /.test(command) && command.match(/ "\$CLAUDE_PROJECT_DIR\/scripts\/hooks\/[\w.-]+\.sh"/);
  return first ? command.replaceAll(first[0], first[0] + quoted(n)) : undefined;
};
const entries = doc.hooks[event];
const hooksOf = (entry) => entry.hooks ?? [entry];
for (const entry of entries) for (const hook of hooksOf(entry)) hook.command = hook.command.replaceAll(quoted(name), "").replace(member, "");
const slots = entries.flatMap((entry) => hooksOf(entry).filter((hook) => add(hook.command, name) !== undefined).map((hook) => ({ entry, hook })));
const own = slots.find(({ entry, hook }) => entry.matcher === matcher && (/ --chain /.test(hook.command) || /\+[\w.-]+\.sh$/.test(hook.command)));
if (mode === "other") {
  const others = slots.filter((slot) => slot !== own);
  if (Number(index) >= others.length) process.exit(4);
  others[Number(index)].hook.command = add(others[Number(index)].hook.command, name);
} else if (mode !== "base") {
  if (!own) process.exit(3);
  own.hook.command = add(own.hook.command, name);
  if (mode === "probe") own.hook.command = add(own.hook.command, "block-t13a-probe.sh");
}
fs.writeFileSync(out, JSON.stringify(doc, null, 2));
'
    t13a_fix() { node -e "$t13a_fixture" "$T13A_HEAD" "$1" "$t13a_ev" "$t13a_matcher" "$t13a_name" "$2" "${3:-0}"; }
    t13a_refused="an entry or a check that the base does not have"
    for e in "${t13a_script[@]}"; do
        hf="${e%%|*}"; e="${e#*|}"; t13a_ev="${e%%|*}"; e="${e#*|}"; t13a_allowed="${e%|*}"
        t13a_name="${t13a_allowed##*|}"; t13a_matcher="${t13a_allowed%|*}"
        git show "HEAD:$hf" > "$T13A_HEAD" || exit 2
        if ! t13a_fix "$T13A_BASE" base || ! t13a_fix "$T13A_HEAD2" head; then
            t13a_hit=1; echo "FAIL T13(a) self-check: $hf has no $t13a_ev $t13a_matcher chain to hold $t13a_name" >&2; continue
        fi
        if ! t13a_why="$(t13a_compare "$t13a_ev" "$T13A_BASE" "$T13A_HEAD2" refused "$t13a_allowed")"; then
            t13a_hit=1; echo "FAIL T13(a) self-check: $t13a_name, the one ruled script, is refused in the $t13a_matcher chain of $hf ($t13a_ev): $t13a_why" >&2
        fi
        t13a_fix "$T13A_HEAD3" probe || exit 2
        t13a_why="$(t13a_compare "$t13a_ev" "$T13A_BASE" "$T13A_HEAD3" refused "$t13a_allowed")"
        if [ "$t13a_why" != "$t13a_refused" ]; then
            t13a_hit=1; echo "FAIL T13(a) self-check: a second new script beside $t13a_name in $hf ($t13a_ev) is not refused as a new check: ${t13a_why:-passed}" >&2
        fi
        t13a_i=0
        while t13a_fix "$T13A_HEAD3" other "$t13a_i"; do
            t13a_why="$(t13a_compare "$t13a_ev" "$T13A_BASE" "$T13A_HEAD3" refused "$t13a_allowed")"
            if [ "$t13a_why" != "$t13a_refused" ]; then
                t13a_hit=1; echo "FAIL T13(a) self-check: $t13a_name added to a $t13a_ev hook other than the $t13a_matcher chain in $hf is not refused: ${t13a_why:-passed}" >&2
            fi
            t13a_i=$((t13a_i + 1))
        done
        if [ "$t13a_i" -eq 0 ]; then
            t13a_hit=1; echo "FAIL T13(a) self-check: $hf has no $t13a_ev hook besides the $t13a_matcher chain to try $t13a_name in" >&2
        fi
    done

    if [ "$t13a_hit" -eq 0 ]; then
        echo "PASS T13 no-always-on: no new hook registration."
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
