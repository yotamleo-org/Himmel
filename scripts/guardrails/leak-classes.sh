#!/usr/bin/env bash
# scripts/guardrails/leak-classes.sh — commit-time + CI leak-class gate
#
# WHY: propagate-public.sh's scan_sensitive() only ran at propagation time,
# the moment a private branch was carved out for the public mirror. Development
# now happens on the public repo directly, so a leak has to be caught
# BEFORE it lands — at commit time (pre-commit, --staged) and again on the
# whole tree in public CI (--tree, a backstop for anything that slipped past
# pre-commit: a --no-verify commit, a merge, a stale clone). This script is
# the ONE implementation both callers share.
#
# Platform guard: both callers (the pre-commit hook and the public CI job)
# invoke this as `bash scripts/guardrails/leak-classes.sh`; POSIX bash 3.2+.
#
# Five classes, each ANCHORED so a documentation-range value stays usable
# (mirrors the existing gitleaks convention of anchored regexes to avoid
# false positives on fixture/example data):
#   home-path            /home/<name>/, /Users/<name>/, C:\Users\<name>\,
#                         C:/Users/<name>/, /c/Users/<name>/ — flagged only
#                         when <name> is not a known placeholder (see
#                         ALLOW_HOME_NAMES below), is longer than one
#                         character, and does not start with '.' (a dotdir
#                         segment, e.g. /home/.himmel/, is never a username).
#                         <name> may contain an embedded space (a real
#                         Windows profile name, e.g. "Jane Smith") but never
#                         a leading/trailing one; the match still stops at
#                         the next '/' or '\', so a space only ever extends
#                         within the same path segment. The name-char class is
#                         negated ([^/\space]-style, not an ASCII whitelist),
#                         so a non-ASCII username like
#                         /home/élodie/ is matched too. # leak-allow: home-path doc example
#                         Only '/', '\' and whitespace end a segment/word.
#   mac-address           six hex pairs joined by a SINGLE consistent
#                         separator (all ':' or all '-' — never mixed). The
#                         mixed-separator form used to false-positive on
#                         timestamp ranges like "19:20:28-19:35:52"
#                         (scripts/ci/run-shell-tests.sh); requiring one
#                         consistent separator throughout fixes that at the
#                         anchor instead of allowlisting the file. RFC 7042
#                         doc MACs (00:00:5E:00:53:xx) and the all-zero /
#                         broadcast (ff:ff:ff:ff:ff:ff) forms are allowed.
#   private-lan-ip         RFC 1918 (10/8, 172.16/12, 192.168/16), word-
#                         anchored. RFC 5737 doc ranges (192.0.2.0/24,
#                         198.51.100.0/24, 203.0.113.0/24) and 127.0.0.0/8
#                         never match this pattern in the first place (none
#                         of them starts with 10., 172.16-31., or 192.168.),
#                         so no runtime exception is needed for them — noted
#                         here so a future reader doesn't go looking for one.
#   hostname               reads the LIVE, gitignored $HIMMEL_LEAK_DENYLIST
#                         (default ~/.claude/himmel-leak-denylist.txt) as a
#                         plain-text, one-token-per-line, exact-substring
#                         denylist — the same format seed-leak-denylist.sh
#                         writes. Station-local by construction: when the
#                         denylist file is absent this class is SKIPPED (not
#                         an error) and the script says so on stdout.
#   telegram-bot-token     [0-9]{8,10}:[A-Za-z0-9_-]{35}, copied verbatim
#                         from scan_sensitive() in propagate-public.sh (that
#                         file is being retired — copying
#                         the regex text, not sourcing it).
#
# Same-line allow convention (mirrors gitleaks:allow): a trailing
#   # leak-allow: <class> <reason>          (shell/python/yaml/etc.)
#   // leak-allow: <class> <reason>          (js/ts)
#   <!-- leak-allow: <class> <reason> -->    (markdown/html)
# exempts THAT LINE for THAT CLASS only — the marker text itself is matched
# regardless of comment-prefix style, so any of the three works anywhere.
#
# ALLOW_HOME_NAMES: the handover's base
# list (you, user, <user>, $USER, ${USER}, me, example, <you>, %USERNAME%,
# $env:USERNAME) -- adopter, operator, runner, vagrant, ubuntu and documents
# were confirmed unused against the tracked tree and removed from it --
# plus <me>, <name>, %s — placeholder/format-specifier spellings the same
# docs and printf-built fixtures use for the identical "a name goes here"
# meaning — extended with every placeholder name a repo-wide `/home/<name>/` /
# `/Users/<name>/` survey actually found in tracked test fixtures (confirmed
# NOT the real operator identity — a separate grep for the live station's
# actual $HOME basename came back clean):
#   Human-shaped names (alice, bob, diane, jose, claude, jane, john, ada,
#   somebody, yotamleo, jarrod) are deliberately NOT enumerated: a real
#   adopter whose actual username matches one is common enough that a global
#   exemption would be a genuine false-negative risk. Fixture files that
#   need such a name carry their own same-line `leak-allow: home-path
#   <reason>` marker instead (a `// ` comment in JS/TS sources).
#   leaktestuser, leaker, testop, testuser, test, osboxes, nulleak, name,
#   yourname, wineonlyuser, shouldnotleak, realop, quarantoken, priorleak,
#   posixuser, profileonlyuser, unixonlyuser, fakeuser, myvault, op, ops,
#   otheruser, fakeop
#                        - synthetic names purpose-built by existing test
#                         suites to exercise leak-detection code paths
#                         (several literally spell out what they test, e.g.
#                         "shouldnotleak", "leaktestuser") — allowlisting
#                         them does not weaken this scanner since none is a
#                         real identity, and reads as intended once you see
#                         the name.
#   runneradmin          - the generic account name GitHub Actions' own
#                         windows-latest runner uses, named in a Windows
#                         8.3-short-name-aliasing comment (fixture-repo.ts).
#   fake-sensitive-scriptpath-marker
#                        - a deliberately fake profile-capture test value
#                         (test-capture-operator-profile.sh) whose own name
#                         states it is not a real path segment.
#   ...                  - a literal ellipsis used in docs as an elided
#                         placeholder (docs/setup/new-machine.md).
#   parity, mismatched, plainhome, whoever, msysuser, fixture, runner, other,
#   current-user
#                        - added for the first real --tree run
#                         against this tree's content (the public
#                         CI job): fixture/placeholder names in
#                         ledger-path-parity.test.ts, test-resolve-user-home.sh,
#                         test-pipeline-cadence.sh,
#                         flow-run-ledger.test.ts, test-propagate-public.sh's
#                         RED-control fail-message strings, and doc-comment
#                         examples (environment-gotchas.md, test-leak-classes.sh,
#                         install-engine.js, fixture-repo.ts's "RUNNER~1"
#                         Windows 8.3-short-name reference). None resolves to
#                         this station's real identity.
# A name exactly one character long, or starting with '.', is excluded
# structurally (see above) rather than enumerated — bash 3.2-safe, no
# associative arrays.
# Two narrower refinements to the home-path heuristic:
#   dotted usernames    the name class is `<seg>(\.<seg>)*`, where <seg> is
#                        the existing name-char class -- a '.' joins the
#                        capture ONLY when followed by another name
#                        character, so a real corporate first.last shape
#                        (/home/user.smith/) is captured whole instead of # leak-allow: home-path doc example
#                        stopping at the first dot (which used to let the
#                        leading segment alone satisfy the allowlist and
#                        hide the rest of the identity). A '.' NOT followed
#                        by another name character still ends the capture,
#                        so the regex-wildcard false-positive class #664
#                        fixed stays fixed: /home/.*/, /home/user.*/ and
#                        /home/user./ all still stop before the dot.
#   ellipsis skip        narrowed to fire only when the captured name itself
#                        looks like a Windows 8.3 short name (ends "~<digits>",
#                        the RUNNER~1 shape) -- any other name immediately
#                        followed by a doc-style "..."/"…" is reported like
#                        any other leak, so a genuine leaked path truncated in
#                        tool output is no longer silently dropped. The
#                        documented "<prefix>/<name>/..." doc-elision shape
#                        (e.g. C:/Users/example/...) stays clean the same way
#                        any other allowlisted name does -- home_name_allowed
#                        suppresses it independent of the ellipsis check.
#
# Skips: binary files (grep -I), graphify-out/, and any path prefix listed in
# .leak-classes-ignore at the repo root (absent/empty by default — an escape
# hatch for paths a PARALLEL worker is mid-removal on, not the design). --staged
# reads that file's STAGED content (git index), not the working tree, so an
# unstaged local edit can never suppress a leak in the commit being made.
# --tree reads it off disk, matching what --tree itself scans.
#
# Path-name scanning: the same five detectors above also run
# against a file's PATH itself, via scan_path() (reports at line 0, so a
# finding reads "<file>:0 <class> ..." and a reader knows the name is what
# triggered it, not content) — a leak-shaped hostname, home path, MAC, LAN IP
# or bot token embedded in a filename used to pass both --staged and --tree
# untouched, since the tracked path was only ever used for skip_path()
# exemption checks. --staged calls it once per NEWLY ADDED file (a modified
# file's path already existed in the tree, so --tree already covers it);
# --tree calls it once per tracked path. A same-line `leak-allow:` marker has
# no line to live on for a path hit, so .leak-classes-ignore is the only way
# to exempt one.
set -euo pipefail

usage() {
    echo "usage: $0 --staged | --tree [PATH...] | --files [FILE...]" >&2
    exit 2
}

MODE=""
TREE_PATHS=()
FILES_MODE=0
case "${1:-}" in
    --staged)
        shift
        [ "$#" -eq 0 ] || usage
        MODE=staged
        ;;
    --tree)
        shift
        MODE=tree
        TREE_PATHS=("$@")
        ;;
    --files)
        shift
        MODE=tree
        FILES_MODE=1
        for _f in "$@"; do TREE_PATHS+=(":(literal)$_f"); done
        ;;
    *)
        usage
        ;;
esac

REPO_ROOT=$(git rev-parse --show-toplevel 2>/dev/null) || { echo "leak-classes: not inside a git repo" >&2; exit 2; }
cd "$REPO_ROOT"

if [ "$FILES_MODE" -eq 1 ]; then
    if [ "${#TREE_PATHS[@]}" -eq 0 ]; then
        echo "leak-classes: --files: no files to scan"
        exit 0
    fi
    for _p in "${TREE_PATHS[@]}"; do
        if ! printf '%s\0' "${_p#:(literal)}" | cmp -s - <(git ls-files -z -- "$_p"); then
            echo "leak-classes: --files: not a tracked file: ${_p#:(literal)}" >&2
            exit 2
        fi
    done
fi

HITS=0
MATCHES=()
HOSTNAME_HITS=()

# shellcheck disable=SC2016 # single-quoted on purpose: $user/${user}/$env:username
ALLOW_HOME_NAMES=' you user <user> $user ${user} me <me> example <you> %username% $env:username %s leaktestuser leaker testop testuser test osboxes nulleak name <name> yourname wineonlyuser shouldnotleak realop quarantoken priorleak posixuser profileonlyuser unixonlyuser fakeuser myvault op ops otheruser fakeop runneradmin fake-sensitive-scriptpath-marker ... parity mismatched plainhome whoever msysuser fixture runner other current-user '

home_name_allowed() {
    local name="$1"
    [ "${#name}" -le 1 ] && return 0
    case "$name" in .*) return 0 ;; esac
    local lower
    lower=$(printf '%s' "$name" | tr '[:upper:]' '[:lower:]')
    case "$ALLOW_HOME_NAMES" in
        *" $lower "*) return 0 ;;
    esac
    return 1
}

IGNORE_FILE="$REPO_ROOT/.leak-classes-ignore"
IGNORE_PATTERNS=()
if [ "$MODE" = staged ]; then
    if ignore_staged="$(git show ':.leak-classes-ignore' 2>/dev/null)"; then
        while IFS= read -r pat || [ -n "$pat" ]; do
            pat="${pat%$'\r'}"
            case "$pat" in ""|"#"*) continue ;; esac
            IGNORE_PATTERNS+=("$pat")
        done <<< "$ignore_staged"
    fi
    PREV_IGNORE_PATTERNS=()
    if git rev-parse --verify -q HEAD > /dev/null; then
        if ignore_head="$(git show 'HEAD:.leak-classes-ignore' 2>/dev/null)"; then
            while IFS= read -r pat || [ -n "$pat" ]; do
                pat="${pat%$'\r'}"
                case "$pat" in ""|"#"*) continue ;; esac
                PREV_IGNORE_PATTERNS+=("$pat")
            done <<< "$ignore_head"
        fi
    fi
    REMOVED_IGNORE_PATTERNS=()
    if [ "${#PREV_IGNORE_PATTERNS[@]}" -gt 0 ]; then
        for pat in "${PREV_IGNORE_PATTERNS[@]}"; do
            still_present=0
            if [ "${#IGNORE_PATTERNS[@]}" -gt 0 ]; then
                for cur in "${IGNORE_PATTERNS[@]}"; do
                    [ "$pat" = "$cur" ] && { still_present=1; break; }
                done
            fi
            [ "$still_present" -eq 0 ] && REMOVED_IGNORE_PATTERNS+=("$pat")
        done
    fi
else
    if [ -f "$IGNORE_FILE" ]; then
        if [ ! -r "$IGNORE_FILE" ]; then
            echo "leak-classes: $IGNORE_FILE exists but is not readable" >&2
            exit 2
        fi
        while IFS= read -r pat || [ -n "$pat" ]; do
            pat="${pat%$'\r'}"
            case "$pat" in ""|"#"*) continue ;; esac
            IGNORE_PATTERNS+=("$pat")
        done < "$IGNORE_FILE"
    fi
fi

skip_path() {
    local f="$1" pat
    case "$f" in graphify-out/*) return 0 ;; esac
    if [ "${#IGNORE_PATTERNS[@]}" -gt 0 ]; then
        for pat in "${IGNORE_PATTERNS[@]}"; do
            case "$pat" in
                */) case "$f" in "$pat"*) return 0 ;; esac ;;
                *) [ "$f" = "$pat" ] && return 0 ;;
            esac
        done
    fi
    return 1
}

path_matches_pattern_list() {
    local f="$1"; shift
    local pat
    for pat in "$@"; do
        case "$pat" in
            */) case "$f" in "$pat"*) return 0 ;; esac ;;
            *) [ "$f" = "$pat" ] && return 0 ;;
        esac
    done
    return 1
}

DENYLIST_PATH="${HIMMEL_LEAK_DENYLIST:-$HOME/.claude/himmel-leak-denylist.txt}"
DENYLIST_DISPLAY_PATH="$DENYLIST_PATH"
case "$DENYLIST_DISPLAY_PATH" in
    "$HOME"/*) DENYLIST_DISPLAY_PATH="~${DENYLIST_DISPLAY_PATH#"$HOME"}" ;;
esac
DENYLIST_TOKENS=()
if [ -f "$DENYLIST_PATH" ]; then
    if [ ! -r "$DENYLIST_PATH" ]; then
        echo "leak-classes: $DENYLIST_DISPLAY_PATH exists but is not readable" >&2
        exit 2
    fi
    while IFS= read -r tok || [ -n "$tok" ]; do
        tok="${tok%$'\r'}"
        case "$tok" in ""|"#"*) continue ;; esac
        DENYLIST_TOKENS+=("$tok")
    done < "$DENYLIST_PATH"
else
    echo "leak-classes: hostname class skipped (no denylist at $DENYLIST_DISPLAY_PATH)"
fi

line_allows() {
    local content="$1" class="$2"
    # Boundary after $class (end-of-line or whitespace) so "leak-allow:
    # start with the same prefix (e.g. a typo'd "leak-allow: home-pathology"
    local re="leak-allow:[[:space:]]*${class}([[:space:]]|\$)"
    [[ "$content" =~ $re ]]
}

redact_spans() {
    local content="$1"; shift
    local sep joined
    sep=$(printf '\x1f')
    joined=$(printf '%s\x1f' "$@")
    LEAK_REDACT_C="$content" LEAK_REDACT_M="$joined" LEAK_REDACT_SEP="$sep" awk '
        BEGIN {
            c = ENVIRON["LEAK_REDACT_C"]
            n = split(ENVIRON["LEAK_REDACT_M"], arr, ENVIRON["LEAK_REDACT_SEP"])
            len = length(c)
            for (mi = 1; mi <= n; mi++) {
                m = arr[mi]
                if (m == "") continue
                mlen = length(m)
                pos = 1
                while (pos <= len) {
                    p = index(substr(c, pos), m)
                    if (p == 0) break
                    s = pos + p - 1
                    e = s + mlen - 1
                    for (k = s; k <= e; k++) covered[k] = 1
                    pos = s + 1
                }
            }
            out = ""
            k = 1
            while (k <= len) {
                if (covered[k]) {
                    s = k
                    while (covered[k]) k++
                    e = k - 1
                    spanlen = e - s + 1
                    keep = (spanlen > 4) ? 4 : spanlen - 1
                    if (keep < 0) keep = 0
                    out = out substr(c, s, keep) "…"
                } else {
                    out = out substr(c, k, 1)
                    k++
                }
            }
            print out
        }
    '
}

check_home_path() {
    local content="$1" remaining="$1" whole name
    # shellcheck disable=SC2016 # single-quoted on purpose: this is a regex
    # real Windows profile path like "C:\Users\Jane Smith\Documents" is still caught. # leak-allow: home-path doc example
    # "C:\\Users\\Jane Smith\\Documents" is still caught (a literal double # leak-allow: home-path doc example
    # backslash in the file, not a single one). # leak-allow: home-path doc example
    # "http://home/..." -- "home" as an ordinary hostname label, not a
    local re='(^file://|^|[^A-Za-z0-9_.$/\\-]file://|[^A-Za-z0-9_.$/\\-])(/home/|/Users/|/mnt/[A-Za-z]/[Uu][Ss][Ee][Rr][Ss]/|/[A-Za-z]/[Uu][Ss][Ee][Rr][Ss]/|/[A-Za-z]:/[Uu][Ss][Ee][Rr][Ss]/|[A-Za-z]:/[Uu][Ss][Ee][Rr][Ss]/|[A-Za-z]:\\\\[Uu][Ss][Ee][Rr][Ss]\\\\|[A-Za-z]:\\[Uu][Ss][Ee][Rr][Ss]\\)(([^]/\\[:space:]`"'\'',;:)(.*+?{}|^$[]+( [^]/\\[:space:]`"'\'',;:)(.*+?{}|^$[]+)*)([/\\]|\\\\)|([^]/\\[:space:]`"'\'',;:)(.*+?{}|^$[]+(\.[^]/\\[:space:]`"'\'',;:)(.*+?{}|^$[]+)*)($|[]/\\[:space:]`"'\'',;:)(.*+?{}|^$[]))'
    MATCHES=()
    while [[ "$remaining" =~ $re ]]; do
        whole="${BASH_REMATCH[0]}"
        local prefix="${BASH_REMATCH[2]}"
        if [ -n "${BASH_REMATCH[4]}" ]; then
            name="${BASH_REMATCH[4]}"
            term="${BASH_REMATCH[6]}"
        else
            name="${BASH_REMATCH[7]}"
            term="${BASH_REMATCH[9]}"
        fi
        local rest="${remaining#*"$whole"}"
        local is_8dot3=0
        [[ "$name" =~ ~[0-9]+$ ]] && is_8dot3=1
        local ellipsis_next=0
        [[ "$rest" == $'...'* || "$rest" == $'\xe2\x80\xa6'* ]] && ellipsis_next=1
        if { [ "$ellipsis_next" -eq 0 ] || [ "$is_8dot3" -eq 0 ]; } && ! home_name_allowed "$name"; then
            MATCHES+=("${prefix}${name}${term}")
        fi
        remaining="$rest"
    done
    [ "${#MATCHES[@]}" -gt 0 ]
}

check_mac() {
    local content="$1" remaining whole m lower
    MATCHES=()
    remaining="$content"
    while [[ "$remaining" =~ (^|[^0-9A-Fa-f:-])(([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2})($|[^0-9A-Fa-f:-]) ]]; do
        whole="${BASH_REMATCH[0]}"; m="${BASH_REMATCH[2]}"
        lower=$(printf '%s' "$m" | tr 'A-F' 'a-f')
        case "$lower" in
            00:00:5e:00:53:*|00:00:00:00:00:00|ff:ff:ff:ff:ff:ff) ;;
            *) MATCHES+=("$m") ;;
        esac
        remaining="${remaining#*"$whole"}"
    done
    remaining="$content"
    while [[ "$remaining" =~ (^|[^0-9A-Fa-f:-])(([0-9A-Fa-f]{2}-){5}[0-9A-Fa-f]{2})($|[^0-9A-Fa-f:-]) ]]; do
        whole="${BASH_REMATCH[0]}"; m="${BASH_REMATCH[2]}"
        lower=$(printf '%s' "$m" | tr 'A-F' 'a-f')
        case "$lower" in
            00-00-5e-00-53-*|00-00-00-00-00-00|ff-ff-ff-ff-ff-ff) ;;
            *) MATCHES+=("$m") ;;
        esac
        remaining="${remaining#*"$whole"}"
    done
    [ "${#MATCHES[@]}" -gt 0 ]
}

check_lan_ip() {
    local content="$1" remaining="$1" whole
    local re='(^|[^0-9])(10\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}|172\.(1[6-9]|2[0-9]|3[01])\.[0-9]{1,3}\.[0-9]{1,3}|192\.168\.[0-9]{1,3}\.[0-9]{1,3})($|[^0-9])'
    MATCHES=()
    while [[ "$remaining" =~ $re ]]; do
        whole="${BASH_REMATCH[0]}"
        MATCHES+=("${BASH_REMATCH[2]}")
        remaining="${remaining#*"$whole"}"
    done
    [ "${#MATCHES[@]}" -gt 0 ]
}

check_telegram() {
    local content="$1" remaining="$1" whole
    MATCHES=()
    while [[ "$remaining" =~ ([0-9]{8,10}:[A-Za-z0-9_-]{35}) ]]; do
        whole="${BASH_REMATCH[0]}"
        MATCHES+=("${BASH_REMATCH[1]}")
        remaining="${remaining#*"$whole"}"
    done
    [ "${#MATCHES[@]}" -gt 0 ]
}

check_hostname_hits() {
    local content="$1" tok
    HOSTNAME_HITS=()
    [ "${#DENYLIST_TOKENS[@]}" -gt 0 ] || return 0
    for tok in "${DENYLIST_TOKENS[@]}"; do
        case "$content" in
            *"$tok"*) HOSTNAME_HITS+=("$tok") ;;
        esac
    done
    return 0
}

scan_line() {
    local file="$1" lineno="$2" content="$3"
    local -a hit_classes=() hit_matches=()
    local m

    if check_home_path "$content" && ! line_allows "$content" home-path; then
        for m in "${MATCHES[@]}"; do hit_classes+=("home-path"); hit_matches+=("$m"); done
    fi
    if check_mac "$content" && ! line_allows "$content" mac-address; then
        for m in "${MATCHES[@]}"; do hit_classes+=("mac-address"); hit_matches+=("$m"); done
    fi
    if check_lan_ip "$content" && ! line_allows "$content" private-lan-ip; then
        for m in "${MATCHES[@]}"; do hit_classes+=("private-lan-ip"); hit_matches+=("$m"); done
    fi
    if check_telegram "$content" && ! line_allows "$content" telegram-bot-token; then
        for m in "${MATCHES[@]}"; do hit_classes+=("telegram-bot-token"); hit_matches+=("$m"); done
    fi
    check_hostname_hits "$content"
    if [ "${#HOSTNAME_HITS[@]}" -gt 0 ] && ! line_allows "$content" hostname; then
        local tok
        for tok in "${HOSTNAME_HITS[@]}"; do
            hit_classes+=("hostname"); hit_matches+=("$tok")
        done
    fi

    [ "${#hit_classes[@]}" -eq 0 ] && return 0

    local redacted i
    redacted="$(redact_spans "$content" "${hit_matches[@]}")"
    for i in "${!hit_classes[@]}"; do
        printf '%s %s:%s: %s\n' "${hit_classes[$i]}" "$file" "$lineno" "$redacted"
    done
    HITS=1
}

scan_path() {
    scan_line "$1" 0 "$1"
}

unquote_diff_path() {
    local s="$1"
    local tab=$'\t' nl=$'\n' cr=$'\r' bell=$'\a' bs=$'\b' vt=$'\v' ff=$'\f' esc=$'\x01'
    case "$s" in
        *"$tab") s="${s%"$tab"}" ;;
    esac
    case "$s" in
        \"*\")
            s="${s#\"}"
            s="${s%\"}"
            s="${s//\\\\/$esc}"
            s="${s//\\\"/\"}"
            s="${s//\\t/$tab}"
            s="${s//\\n/$nl}"
            s="${s//\\r/$cr}"
            s="${s//\\a/$bell}"
            s="${s//\\b/$bs}"
            s="${s//\\v/$vt}"
            s="${s//\\f/$ff}"
            s="${s//$esc/\\}"
            ;;
    esac
    printf '%s.' "$s"
}

scan_new_staged_paths() {
    local f
    while IFS= read -r -d '' f; do
        skip_path "$f" && continue
        scan_path "$f"
    done < <(git diff --cached --no-renames --diff-filter=A --name-only -z --)
}

run_staged() {
    local diff_line current_file="" skip_current=0 newline=0 in_hunk=0
    local diff_output
    if ! diff_output="$(git -c core.quotePath=false -c diff.mnemonicPrefix=false -c diff.noprefix=false -c diff.outputIndicatorNew=+ -c diff.outputIndicatorOld=- -c diff.outputIndicatorContext=' ' diff --no-color --no-ext-diff --no-textconv --no-renames --cached --text -U0 --)"; then
        echo "leak-classes: git diff --cached failed" >&2
        exit 2
    fi
    [ -z "$diff_output" ] && return 0
    while IFS= read -r diff_line; do
        case "$diff_line" in
            "diff --git "*)
                in_hunk=0
                ;;
            "+++ "*)
                if [ "$in_hunk" -eq 0 ]; then
                    local f
                    f="$(unquote_diff_path "${diff_line#+++ }")"
                    f="${f%.}"
                    case "$f" in
                        "b/"*) current_file="${f#b/}" ;;
                        "/dev/null") current_file="" ;;
                        *) current_file="$f" ;;
                    esac
                    if [ -n "$current_file" ] && skip_path "$current_file"; then
                        skip_current=1
                    else
                        skip_current=0
                    fi
                else
                    if [ "$skip_current" -eq 0 ] && [ -n "$current_file" ]; then
                        scan_line "$current_file" "$newline" "${diff_line#+}"
                    fi
                    newline=$((newline + 1))
                fi
                ;;
            "@@ "*)
                in_hunk=1
                if [[ "$diff_line" =~ \+([0-9]+) ]]; then
                    newline="${BASH_REMATCH[1]}"
                fi
                ;;
            "+"*)
                if [ "$skip_current" -eq 0 ] && [ -n "$current_file" ]; then
                    scan_line "$current_file" "$newline" "${diff_line#+}"
                fi
                newline=$((newline + 1))
                ;;
            " "*)
                newline=$((newline + 1))
                ;;
            *) ;;
        esac
    done <<< "$diff_output"
    scan_new_staged_paths
    scan_unignored_full
}

scan_unignored_full() {
    [ "${#REMOVED_IGNORE_PATTERNS[@]}" -eq 0 ] && return 0
    local f content lineno line
    while IFS= read -r -d '' f; do
        case "$f" in graphify-out/*) continue ;; esac
        path_matches_pattern_list "$f" "${REMOVED_IGNORE_PATTERNS[@]}" || continue
        skip_path "$f" && continue
        content="$(git show ":$f" 2>/dev/null)" || continue
        lineno=1
        while IFS= read -r line || [ -n "$line" ]; do
            scan_line "$f" "$lineno" "$line"
            lineno=$((lineno + 1))
        done <<< "$content"
    done < <(git ls-files -z --cached --)
}

run_tree() {
    local paths=("$@") f lineno content link_target
    if [ "${#paths[@]}" -gt 0 ]; then
        git ls-files -z -- "${paths[@]}" > /dev/null || { echo "leak-classes: git ls-files failed" >&2; exit 2; }
    else
        git ls-files -z > /dev/null || { echo "leak-classes: git ls-files failed" >&2; exit 2; }
    fi
    while IFS= read -r -d '' f; do
        skip_path "$f" && continue
        scan_path "$f"
        if [ -L "$f" ]; then
            if ! link_target="$(readlink -- "$f")"; then
                echo "leak-classes: $f: cannot read symlink target -- failing closed" >&2
                exit 2
            fi
            scan_line "$f" 1 "$link_target"
            continue
        fi
        if [ ! -e "$f" ] || [ ! -r "$f" ]; then
            echo "leak-classes: $f: tracked but missing or unreadable on disk -- cannot verify it, failing closed" >&2
            exit 2
        fi
        grep -Iq '' -- "$f" 2>/dev/null || continue
        lineno=0
        # shellcheck disable=SC2094 # $f is only read as a string value here (the
        while IFS= read -r content || [ -n "$content" ]; do
            lineno=$((lineno + 1))
            scan_line "$f" "$lineno" "$content"
        done < "$f"
    done < <(if [ "${#paths[@]}" -gt 0 ]; then git ls-files -z -- "${paths[@]}"; else git ls-files -z; fi)
}

if [ "$MODE" = staged ]; then
    run_staged
else
    run_tree ${TREE_PATHS[@]+"${TREE_PATHS[@]}"}
fi

if [ "$HITS" -eq 1 ]; then
    exit 1
fi
exit 0
