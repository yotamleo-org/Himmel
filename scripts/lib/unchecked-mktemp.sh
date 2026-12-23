#!/usr/bin/env bash
# scripts/lib/unchecked-mktemp.sh -- shared predicate for the unchecked-mktemp
# gate, used by scripts/hooks/check-unchecked-mktemp.sh and its
# suite so the gate and its tests cannot drift.
#
# Platform guard: POSIX bash 3.2+.
# One awk process, no bash-4 constructs (no mapfile, no associative arrays);
# the only consumers are a shell pre-commit hook and a shell suite.
#
# WHY. `T=$(mktemp -d)` with no guard is the single most-repeated defect class
# the CR ledger recorded in the 14 days to 2026-09-07: 10 separate `agreed`
# findings, every one the same shape -- a capture with NO guard at all. When
# mktemp fails the variable is EMPTY, and every path built from it collapses
# to a filesystem-root path -- reviewers named `/repo/.env`, `/bash`, `/bin`
# and `/main` as the concrete targets a failed allocation would then create,
# truncate or delete.
#
# NOT a macOS-portability rule. Whether bare `mktemp -d` (no template) fails
# on macOS was disputed between two CodeRabbit learnings; R1 settled it from
# Apple's shell_cmds source: it fails only on shell_cmds <= 175 (OS X 10.10
# and older) and works from shell_cmds-187 (2015) on
# (<state-repo>/specs/decision/2026-09-22-mktemp-macos-verdict.md). This gate
# does not depend on that: mktemp can fail on any platform (full disk,
# missing or unwritable TMPDIR, read-only mount), and the unchecked capture
# is the defect wherever it runs.
#
# soak: 2026-09-22 (landing) · 0 commits-in-scope · 0 FPs -- himmel-only
# (repo: local), NOT in .pre-commit-hooks.yaml; export only after >= 14 days
# on main, >= 20 merged commits touching *.sh, zero false positives.
#
# unchecked_mktemp_scan <path>
#   Prints one `<lineno>\t<trimmed source line>` record per OFFENDING mktemp
#   assignment in <path>, and returns 0 whether or not it found any -- it is a
#   scan, not a verdict, so callers own their own PASS/FAIL wording. A nonzero
#   return means the scan itself could not run.
#
# THE CONTRACT (deliberately simplified -- see below for why): a capture is
# OFFENDING when it has NO guard signal AT ALL. Any ONE of these counts as a
# guard, with no judgement about whether it is a GOOD guard:
#   (a) the assignment line carries a `||` ANYWHERE on it, full stop -- no
#       check on what the right-hand side says or does.
#   (b) the assignment line carries the escape `# mktemp-unchecked-ok: <reason>`.
#   (c) a test construct referencing the variable -- `[ ... ]`, `[[ ... ]]`, or
#       `test ...` (this also covers the variable being an if/while/until
#       condition, since that condition is itself one of these constructs) --
#       either in the REMAINDER of the assignment line (everything after the
#       mktemp command substitution closes, e.g. `T=$(mktemp -d); [ -n "$T" ]`)
#       or in one of the next 3 non-blank lines.
#   (d) `${VAR:?...}` -- the COLON form ONLY -- in that same same-line-remainder-
#       or-next-3-lines window. `${VAR?...}` (no colon) does NOT count: it
#       aborts only when VAR is UNSET, but a failed mktemp leaves VAR
#       set-but-EMPTY, so it never fires on the failure this gate exists to
#       catch.
#
# EXCEPT: a declaration-prefixed capture (`local`/`export`/`declare`/
# `typeset`/`readonly`) never accepts a same-line `||` as a guard, because the
# declaration builtin's own exit status (always 0) is what `||` sees, never
# mktemp's. This exception is scoped to rule (a) ONLY: a same-line VALUE
# guard -- rule (c)'s test construct or rule (d)'s `${VAR:?...}` -- inspects
# the variable's actual value, not the builtin's exit status, so it guards a
# declaration-prefixed line correctly regardless of the declaration in front
# of it (round-4 fix). An earlier version of this predicate rejected `local
# T=$(mktemp -d); : "${T:?x}"` for the same reason it rejects `local
# T=$(mktemp -d) || exit 1`, which conflated the two -- `${VAR:?...}` never
# consults an exit status at all, so the declaration builtin masking mktemp's
# is irrelevant to it. Rules (b)-(d) already applied normally from the NEXT
# 3 lines onward for every assignment; this fix makes the SAME-line window
# consistent with that for (c)/(d), while rule (a) keeps its exception. The
# remedy for a same-line `||` on a declaration-prefixed line stays: split the
# declaration from the assignment: `local VAR; VAR=$(mktemp -d) || exit 1`.
#
# Lines inside a heredoc BODY are skipped entirely -- never scanned as a
# candidate assignment, never counted toward the guard window of a real
# assignment above or below them -- but ONLY when BOTH of these hold
# (round-4 fix, closing a fail-open hole in the prior version):
#   (a) the delimiter is QUOTED -- `<<'WORD'`/`<<"WORD"`, or the `<<-'WORD'`/
#       `<<-"WORD"` dash forms. An UNQUOTED `<<WORD` heredoc performs
#       expansion and command substitution, so `T=$(mktemp -d)` written
#       inside one genuinely EXECUTES and must still be scanned like any
#       other line.
#   (b) a matching terminator line actually exists LATER in the file. If none
#       is found, the opener is ordinary code and nothing is skipped.
# The prior version skipped on the opener alone, regardless of quoting or
# whether a terminator ever appeared, so ordinary logging such as
# `echo "<<EOF"` could hide every later unchecked capture until (or unless) a
# line happened to read exactly `EOF` -- a SILENT MISS in a gate documented
# fail-closed. (a)+(b) together shrink that hole to "a quoted-delimiter
# opener embedded in a string AND a matching lone terminator later in the
# same file", which is a shape that does not occur outside a deliberate
# heredoc fixture.
#
# MEASUREMENT: across every tracked *.sh in this repo, a heredoc-embedded
# mktemp capture is rare -- essentially only this gate's own suite (which
# builds heredoc fixtures on purpose) and scripts/lint/test-shell-lint.sh.
# That is what makes (a)+(b) a narrow, cheap rule rather than a parser: the
# real shape worth protecting is "literal fixture text in a quoted heredoc",
# not general heredoc bodies, and general shell quote-state tracking is
# deliberately out of scope -- two review rounds were already lost to
# unbounded lexing (see above); this stays bounded.
#
# A shell fixture written inline as a heredoc (a fixture in this repo's own
# test suites, say) is text a consuming script writes to disk, not a
# statement this file ever executes -- flagging it is a false positive with
# no real escape, since `# mktemp-unchecked-ok:` written inside a quoted
# heredoc body would corrupt the fixture's content. An opener token appearing
# after a `#` on the same line is ignored (it is commentary, not a real
# heredoc).
#
# WHY THIS IS SIMPLER THAN IT USED TO BE. An earlier version of this predicate
# tried to classify guard QUALITY: an allowlist of "terminating verbs"
# (exit/return/fail/die/continue/break, plus scanning into a same-line
# `{ ...; }` block) for rule (a), and a "consequential test" requirement
# (chained with `||`/`&&`, or the condition of an if/while/until) for rule
# (c). Two review rounds later, every tightening had bought one hole and sold
# another -- including a false POSITIVE the tightening itself introduced: the
# house multiline form
#     scratch_dir="$(mktemp -d "${TMPDIR:-/tmp}/x.XXXXXX")" || {
#         echo "FAIL..." >&2
#         exit 1
#     }
# was REJECTED, because only the assignment line was searched for a
# terminating verb and that line's RHS is just `{` -- this gate flagged its
# own sibling files. All 10 measured CR-ledger recurrences were the BARE
# shape -- a capture with no guard whatsoever; none were "wrote a guard that
# doesn't really guard". So classifying guard quality is not where this
# gate's value is, and it is where every review round kept going. Rule (a)
# alone (any `||`, no matter what it does) makes the multiline case above
# pass for free, with no multiline block-parsing needed at all.
#
# ACCEPTED, DOCUMENTED false negatives under this contract (deliberate --
# do not "fix" these by re-adding quality checks; that is the loop above):
#   * `T=$(mktemp -d) || echo failed`   -- a `||` that does not terminate.
#   * `[ -n "$T" ] || echo failed`      -- a following test that does not
#     terminate.
#
# `if ! G=$(mktemp -d); then` is not an assignment statement by this pattern
# and is never flagged -- it is already guarded by its own condition.
#
# NOT a guard, deliberately: `T=$(mktemp -d); trap 'rm -rf "$T"' EXIT`. That is
# the hazard, not the cure -- an empty $T makes the trap itself the destructive
# operation.
#
# Three known gaps, deliberately left open:
#   1. A commented-out guard is not a guard. A next-line
#      `# [ -d "$T" ] || exit 1` used to satisfy rules (c)/(d) because the
#      window scan matched the test-construct pattern inside the comment
#      text. Comment-only lines are now ignored by the window scan exactly
#      like blank lines -- neither a guard nor consumed budget.
#   2. A split declaration -- `local T; T=$(mktemp -d)` -- used to be
#      invisible to the scan: the candidate regex is anchored at the start
#      of the line, and this shape puts the assignment after a `;`, not at
#      the start. A bare `VARNAME;`-then-`;` declaration prefix (local/
#      export/typeset/readonly/declare, with or without an option) is now
#      stripped before matching, so the assignment statement that follows is
#      scanned like ordinary code. That statement carries no declaration
#      builtin of its OWN, so unlike rule (a)'s exception it is NOT
#      exit-status-masked: a same-line `||` on it guards correctly.
#   3. Command-name boundary: `mktemp_metadata` / `mktemp_wrapper` are not
#      mktemp -- the old pattern matched "mktemp" as a bare substring with
#      no trailing boundary, so any command merely starting with those six
#      letters was scanned as a real mktemp capture (a fail-safe false
#      positive). A token boundary (non-identifier char, or end of string)
#      is now required immediately after "mktemp".
#
# Three more gaps an independent adversarial review found (plus a pre-existing
# Suggestion):
#   1. Rule (c) window regression: the N333 comment-skip fix let the window
#      scan reach PAST a comment to a real code line that merely MENTIONS
#      the variable inside `[ ... ]` without actually testing it -- e.g.
#      `[ "$out" = "$tmp/bin/node.exe" ]` tests `$out`, not `$tmp`; `$tmp` is
#      just a fragment of the string being compared. The variable reference
#      must now be a COMPLETE, standalone token in the test -- immediately
#      followed by a quote or a non-identifier, non-path character (not `/`
#      or `.`, which mean it is concatenated into a longer string) -- for
#      rule (c) to count it as a guard. This is a narrower fix than requiring
#      a specific test operator (`-n`/`-d`/...): it also still accepts the
#      common bare-truthiness idiom `[ "$T" ]`, which the old AND new rule
#      both treat as a guard with no judgement about quality (see the
#      CONTRACT above).
#   2. A guard written into a trailing `#...` comment on the same line was
#      still accepted -- `T=$(mktemp) # || exit 1`, `# [ -d "$T" ]`,
#      `# ${T:?}` -- because rules (a)/(c)/(d) scanned the raw line text,
#      comment included. A trailing comment is now stripped before those
#      three rules run (rule (b)'s escape comment is exempt: it lives in a
#      comment on purpose, so it still scans the raw line). The stripper
#      tracks single- and double-quote state so a `#` inside a string is
#      left alone, and treats `$#` and `${#name}` (positional-count /
#      length-of-parameter syntax) as ordinary code, never a comment start.
#      It does not track backslash-escaped quotes inside a double-quoted
#      string (`\"`) -- unbounded shell lexing is out of scope per the file
#      header; that shape does not occur in this repo.
#   3. Boundary class: the command-name boundary after "mktemp" (N333 item 3)
#      missed `<`/`>` (redirects: `mktemp</dev/null`), a line-continuing `\`
#      (backslash-newline), and a trailing `\r` (CRLF input, including a
#      multi-line `$(mktemp ...)` whose closing paren is on the next line).
#      Rather than keep growing an allow-list of boundary characters, the
#      boundary is the COMPLEMENT of the characters a command name can
#      itself contain (`[A-Za-z0-9_./-]`) or end-of-string -- which covers
#      every character above, with nothing new to enumerate by hand. CRLF is
#      handled once, globally, by stripping a trailing `\r` off every input
#      line before any scanning -- so heredoc-terminator matching, variable
#      matching and boundary matching all see the same text a plain LF file
#      would produce.
#      A bare `'` is deliberately NOT in the boundary class: shell word
#      concatenation means `mktemp'-d'` lexes as the single word `mktemp-d`
#      (the quotes are removed, nothing separates them), a distinct command
#      name, not `mktemp` followed by a `-d` argument -- so it must not
#      flag (reversing an earlier ruling on this branch that
#      four straight critic-panel rounds disputed). A quote preceded by
#      whitespace is unaffected: the whitespace itself is already outside
#      `[A-Za-z0-9_./-]`, so `mktemp '-d'` (a real, separate, quoted
#      argument) still flags correctly.
#   4. Suggestion (kept in scope; did not grow the predicate materially):
#      multi-variable and chained declarations -- `local T U; T=$(mktemp)`,
#      `local T; local U; T=$(mktemp)`, `local -- T; T=$(mktemp)`,
#      `local T && T=$(mktemp)` -- are now recognised. The split-declaration
#      stripper (N333 item 2) now: accepts one-or-more space-separated
#      names before the separator, accepts a bare `--` (end-of-options)
#      option token as well as `-x`-style options, accepts `&&` as an
#      alternative to `;`, and loops (strips repeatedly) so a CHAIN of
#      declarations is fully peeled before the assignment is scanned.
#
# Further gaps, deferred from that slice and now closed:
#   1. Rule (c) counts the var as tested only when it is a WHOLE operand --
#      its own shell word, `"$T"` / `"${T...}"` or a bare `$T` -- never when
#      it is glued into a larger compared string (`"$T-suffix"`,
#      `"prefix$T"`, `"a ${T}"`), where the other operand is what is tested.
#      Not a full tokenizer: the `.*` before the word still lets a whole-
#      operand mention in a LATER command on the same line count, as before.
#   2. `$(...)#` is one shell word, so the comment stripper no longer treats
#      a `#` right after a command substitution `)` as a comment start; after
#      a subshell or group `)` it still is.
#   3. The word-concatenation ruling (item 3 above) now covers every
#      quoting spelling: `mktemp"-d"` and `mktemp\ -d` each lex as one word
#      that is not mktemp, so neither flags. A `\` at END of line is a line
#      continuation, not an escape, so `mktemp\` followed by a newline still
#      flags. An EMPTY quote pair (`mktemp"" -d`, `mktemp'' -d`) adds nothing
#      to the word and still flags.
#
# Sourced, never executed. Sets no shell options of its own.

unchecked_mktemp_scan() {
    local path="$1"
    [ -f "$path" ] || return 1
    awk '
    BEGIN {
        sq = sprintf("%c", 39)
    }
    {
        l = $0
        sub(/\r$/, "", l)
        line[NR] = l
    }
    function heredoc_word(s,    p, rest, c, word, hashpos) {
        p = index(s, "<<")
        if (p == 0) return ""
        if (substr(s, p + 2, 1) == "<") return ""
        hashpos = index(s, "#")
        if (hashpos > 0 && hashpos < p) return ""
        rest = substr(s, p + 2)
        HEREDOC_DASH = 0
        if (substr(rest, 1, 1) == "-") { HEREDOC_DASH = 1; rest = substr(rest, 2) }
        while (substr(rest, 1, 1) == " " || substr(rest, 1, 1) == "\t")
            rest = substr(rest, 2)
        HEREDOC_QUOTED = 0
        if (substr(rest, 1, 1) == sq || substr(rest, 1, 1) == "\"") {
            HEREDOC_QUOTED = 1
            rest = substr(rest, 2)
        }
        word = ""
        while (1) {
            c = substr(rest, 1, 1)
            if (c ~ /^[A-Za-z0-9_]$/) { word = word c; rest = substr(rest, 2) }
            else break
        }
        return word
    }
    function remainder_after_capture(s,    p, depth, i, n, c) {
        p = index(s, "$(")
        if (p == 0) return ""
        depth = 1
        i = p + 2
        n = length(s)
        while (i <= n && depth > 0) {
            c = substr(s, i, 1)
            if (c == "(") depth++
            else if (c == ")") depth--
            i++
        }
        if (depth != 0) return ""
        return substr(s, i)
    }
    function strip_comment(s,    i, n, c, prev, prev2, insq, indq, stk, cmdsub_close) {
        n = length(s)
        stk = ""
        cmdsub_close = 0
        for (i = 1; i <= n; i++) {
            c = substr(s, i, 1)
            if (insq) {
                if (c == sq) insq = 0
                continue
            }
            if (indq) {
                if (c == "\\" && i < n) { i++; continue }
                if (c == "\"") indq = 0
                continue
            }
            if (c == "\\" && i < n) { i++; continue }
            if (c == sq) { insq = 1; continue }
            if (c == "\"") { indq = 1; continue }
            if (c == "(") {
                stk = stk ((i > 1 && substr(s, i - 1, 1) == "$") ? "1" : "0")
                continue
            }
            if (c == ")") {
                cmdsub_close = (substr(stk, length(stk), 1) == "1")
                if (stk != "") stk = substr(stk, 1, length(stk) - 1)
                continue
            }
            if (c == "#") {
                prev = (i > 1) ? substr(s, i - 1, 1) : ""
                prev2 = (i > 2) ? substr(s, i - 2, 1) : ""
                if (prev == "$") continue
                if (prev == "{" && prev2 == "$") continue
                if (prev != "" && prev !~ /[ \t;&|()]/) continue
                if (prev == ")" && cmdsub_close) continue
                return substr(s, 1, i - 1)
            }
        }
        return s
    }
    function mask_quoted(s, ref,    i, j, k, n, c, ck, out, body, closed) {
        n = length(s)
        out = ""
        for (i = 1; i <= n; i++) {
            c = substr(s, i, 1)
            if (c == "\\" && i < n) {
                out = out c substr(s, i + 1, 1)
                i++
                continue
            }
            if (c == sq) {
                j = index(substr(s, i + 1), c)
                if (j == 0) return out substr(s, i)
                out = out c c
                i += j
                continue
            }
            if (c == "\"") {
                k = i + 1
                closed = 0
                while (k <= n) {
                    ck = substr(s, k, 1)
                    if (ck == "\\" && k < n) { k += 2; continue }
                    if (ck == "\"") { closed = 1; break }
                    k++
                }
                if (!closed) return out substr(s, i)
                body = substr(s, i + 1, k - i - 1)
                if (body ~ ("^" ref "$")) out = out c body c
                else out = out c c
                i = k
                continue
            }
            out = out c
        }
        return out
    }
    END {
        for (i = 1; i <= NR; i++) skip[i] = 0
        i = 1
        while (i <= NR) {
            w = heredoc_word(line[i])
            if (w != "" && HEREDOC_QUOTED) {
                term_dash = HEREDOC_DASH
                term_idx = 0
                for (j = i + 1; j <= NR; j++) {
                    chk = line[j]
                    if (term_dash) sub(/^\t+/, "", chk)
                    if (chk == w) { term_idx = j; break }
                }
                if (term_idx > 0) {
                    for (k = i + 1; k <= term_idx; k++) skip[k] = 1
                    i = term_idx + 1
                    continue
                }
            }
            i++
        }

        for (i = 1; i <= NR; i++) {
            if (skip[i]) continue
            s = line[i]

            strip_re = "^[ \t]*(local|export|typeset|readonly|declare)([ \t]+(-[a-zA-Z]+|--))*[ \t]+[A-Za-z_][A-Za-z0-9_]*([ \t]+[A-Za-z_][A-Za-z0-9_]*)*[ \t]*(;|&&)[ \t;]*"
            scan_s = s
            while (scan_s ~ strip_re) {
                tmp = scan_s
                sub(strip_re, "", tmp)
                if (tmp == scan_s) break
                scan_s = tmp
            }

            if (scan_s !~ /^[ \t]*((local|export|typeset|readonly|declare)[ \t]+((-[a-zA-Z]+|--)[ \t]+)*)?[A-Za-z_][A-Za-z0-9_]*="?\$\([ \t]*mktemp(""|'\'''\'')*([^A-Za-z0-9_.\/'\''"\\-]|\\$|$)/)
                continue

            is_decl = (scan_s ~ /^[ \t]*(local|export|typeset|declare|readonly)([ \t]+(-[a-zA-Z]+|--))*[ \t]+/)

            code_line = strip_comment(scan_s)

            if (!is_decl && code_line ~ /\|\|/) continue

            if (index(scan_s, "mktemp-unchecked-ok:") > 0) continue

            head = scan_s
            sub(/="?\$\([ \t]*mktemp.*$/, "", head)
            var = head
            sub(/^.*[^A-Za-z0-9_]/, "", var)
            if (var == "") continue

            guarded = 0

            ref_re = "(\\$\\{" var "(\\}|[^A-Za-z0-9_][^{}]*\\})|\\$" var ")"
            test_re = "(\\[\\[?|test)[ \t](.*[ \t(])?(\"" ref_re "\"|" ref_re ")([ \t;&|)]|$)"

            rem = remainder_after_capture(code_line)
            if (rem != "") {
                if (mask_quoted(rem, ref_re) ~ test_re) guarded = 1
                if (!guarded && rem ~ ("\\$\\{" var ":\\?")) guarded = 1
            }

            if (!guarded) {
                seen = 0
                for (j = i + 1; j <= NR && seen < 3; j++) {
                    if (skip[j]) continue
                    t = line[j]
                    if (t ~ /^[ \t]*$/) continue
                    if (t ~ /^[ \t]*#/) continue
                    seen++
                    t_code = strip_comment(t)
                    if (mask_quoted(t_code, ref_re) ~ test_re) { guarded = 1; break }
                    if (t_code ~ ("\\$\\{" var ":\\?")) { guarded = 1; break }
                }
            }
            if (guarded) continue

            trimmed = s
            sub(/^[ \t]+/, "", trimmed)
            printf "%d\t%s\n", i, trimmed
        }
    }
    ' "$path"
}
