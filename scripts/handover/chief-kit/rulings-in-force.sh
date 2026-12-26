#!/usr/bin/env bash
# rulings-in-force.sh — the ledger of operator rulings in force, and the index
# `chief.sh next` renders from it into the successor's `## Current direction`.
#
#   rulings-in-force.sh record --bucket <dir> --id <N> --status <in-force|superseded-by <M>|done>
#                              [--date <YYYY-MM-DD>] [--line <one line>] [--path <file>] [--topic <word>]
#                              [--kind <rule|disposition>] [--tickets <KEY,KEY>] [--replaces <id,id>]
#                              [--inbox <file>]
#   rulings-in-force.sh render --bucket <dir> [--recent <days>]   (a Current direction block on stdin)
#   rulings-in-force.sh check --bucket <dir> [--before <file>]    (a rendered block on stdin)
#   rulings-in-force.sh find --bucket <dir> <id or word>
#   rulings-in-force.sh find --bucket <dir> --ticket <KEY>
#   rulings-in-force.sh dispose new --bucket <dir> --key <KEY> --label <label> --words-file <file>
#   rulings-in-force.sh dispose --bucket <dir> --ref <ref> --line <one line>
#   rulings-in-force.sh dispose --bucket <dir> --repost <ref>
#   rulings-in-force.sh ref-key <ref>
#   rulings-in-force.sh next-id --bucket <dir>
#   rulings-in-force.sh report --bucket <dir>
#   rulings-in-force.sh workarounds --bucket <dir>
#   rulings-in-force.sh renumber --bucket <dir> --id <N> --file <verbatim-decision-N-*.txt> --date <YYYY-MM-DD>
#                                --line <one line> [--kind <rule|disposition>] [--tickets <KEY,KEY>]
#   rulings-in-force.sh closed-keys --bucket <dir> [--mirror <dir>]
#   rulings-in-force.sh kinds --bucket <dir> --propose
#   rulings-in-force.sh kinds --bucket <dir> --apply <table>
#
# kinds --propose: prints a tab-separated table, one line per ruling in force with no kind:
# id, proposed kind, tickets (comma-separated, `-` for none), reason, the whole ledger line.
# A leading `Operator`, `Operator <MM-DD>`, `Operator <shift>` or `Chief` and its colon are
# stripped before matching, and so is a leading copy of the ruling's own id (and its colon). It proposes
# disposition, with the keys of the line its verbatim file names, when the line names a key
# and its topic is signing, rounds or a ticket key, or its first token is a key its verbatim
# file names, or it opens with signed, round, past the cap, GO, yes, approved, placed or
# bypass; a first token that is a bare number counts only as a KEY-<that number> its verbatim
# file names in full. Otherwise, and for an id specs/standing-rules.sources.md cites (its
# Decisions column or a `decision N` phrase; a range of at most 50 counts every number in it, a
# wider one its two ends), it proposes rule. A sources path that exists and cannot be read,
# a dangling link included, exits 3.
# kinds --apply: the chief edits any kind or tickets and puts `# confirmed-by: <chief session>`
# first. Refused (exit 1, nothing written): no such first line, a line not of the five fields,
# an id with no ledger row or listed twice, a ledger line that no longer matches the table's,
# a ruling no longer in force or given a kind since the proposal,
# a bad kind or key, disposition with no tickets or for an id the sources file cites, and a
# ticket the row's verbatim file names neither as its key nor as its bare number. Else it prints
# `kinds: <r> rule, <d> disposition`, then appends, under the ledger lock, one row per id: its
# newest row with that kind and tickets. record refuses disposition for a cited id the same way.
# A bare number names a ticket for record, kinds --propose and kinds --apply alike only when it
# is not the ruling's own id and has three digits or more (a one- or two-digit number, such as
# an option number `1:` or `1 yes 2 yes`, names a ticket only as its full key).
#
# next-id: takes the next decision number, one more than the highest id held by a ledger row or
# a specs/decisions/verbatim-decision-<id>-*.txt file (1 in a bucket with neither), and
# reserves it with a placeholder row (status done, line "reserved by next-id; no ruling recorded yet", no verbatim file
# yet) before printing it, all under the lock <dir>/specs/decisions/rulings-in-force.jsonl.lock,
# so two sessions never take one number. Every session that writes a decision file takes its
# number here and then writes the file and `record`s it; the first `record` replaces the
# placeholder. record takes the same lock. render, check and find read a placeholder as absent, so
# a ruling whose number was taken and never recorded is never dropped or counted done.
#
# <dir> is the bucket directory holding specs/ (the chief doc's directory). The ledger is
# <dir>/specs/decisions/rulings-in-force.jsonl, append-only, one JSON row per record:
# id, date, line, status, path (the verbatim file, relative to <dir>), and the optional topic,
# kind (rule: binds beyond named tickets; disposition: an approval or placement for named
# tickets; absent: unclassified), tickets (a list of one or more KEY-<n> keys, required
# when the kind is disposition) and replaces (a list of one or more earlier ids this ruling
# retires). The newest row of an id is its state, so superseding or
# finishing a ruling is one more `record`. A decision file is named
# verbatim-decision-<n>-<rest>.txt, <n> decimal with no leading zero, and <n> is matched exactly.
#
# record: the first row of an id needs --date, --line and --path; a later row carries any
# of the three, and the topic, kind, tickets and replaces, it omits from the id's newest row. A topic is one word of
# letters, digits, dots, dashes and underscores. The path must be a readable, non-empty
# file under <dir>/specs/decisions/. Refused (exit 1): a bad id, date, status, kind or ticket key, a
# replaces id that is not a number below the ruling's own, a line
# that is empty or more than one line, a missing verbatim file, kind disposition with no tickets,
# a ticket the verbatim file names neither as its key nor as its bare number, an id that a ledger row already
# holds with a different path, and the first row of an id when another
# verbatim-decision-<id>-*.txt file exists under a different path (the two paths are named; a
# file that differs only by a -copied suffix is the same ruling). Superseding by a decision
# with no ledger row yet is recorded with a warning. Exit 3, before anything is read or written: a
# read-back of an operator reply is owed on the chief inbox (--inbox, else HIMMEL_CHIEF_INBOX, else
# CHIEF_NAME's bridge inbox; reply-readback.sh gate), or that inbox cannot be resolved.
#
# renumber: gives a ruling filed under a number another file already holds a number of its
# own, under the ledger lock. --file names the verbatim-decision-<id>-<rest>.txt under
# specs/decisions/ to move; refused (exit 1) when it is missing, is not a file of <id>, is the
# file the ledger row of <id> holds, was renumbered before, or <id> has fewer than two files
# not yet renumbered. record then treats a renumbered file as gone from <id> and refuses it as
# --path for <id>; record, find and report exit 3 on an unreadable or malformed renumbered.jsonl.
# It takes <N> as next-id does, writes verbatim-decision-<N>-<rest>.txt (one line `Renumbered
# <today>: filed as decision <id> (<path>, sha256 <hex>, unchanged); its number is now <N>.`, a
# blank line, then the old file's bytes) with the old file's modification time, appends
# {from, file, sha256, to, date} to specs/decisions/renumbered.jsonl and records <N> in force
# with --date, --line, --kind and --tickets, checked as record checks them. The old file is
# never touched, so a record that pinned its path and hash still resolves.
#
# report: prints one line per problem, then `report: <k> problems`, and nothing on a clean
# bucket; exit 0 (it never refuses), 3 on a malformed ledger row or a bad renumbered.jsonl. CLASH <n> <path> ... for a number two files share or a
# file whose number has a leading zero (RENUMBERED <n> to <N> instead once renumber moved the
# second file away); UNRECORDED <n> <path> for a verbatim decision file, not renumbered, of no ledger row whose
# date (in its name as YYYY-MM-DD, operator-MM-DD or chief-MM-DD, else its UTC modification day) falls in the
# 7 days up to today; UNDISPOSED <ref> for a verbatim-disposition-<ref>.txt file with no store row,
# except a Question file (it opens `Question: `) whose answer paragraph is not written yet;
# UNPOSTED <ref> for a store row with no posted row; NOFILE <ref> <path> for a store row whose
# verbatim file is gone; DUPLICATE <ref> for a ref with a second record row (the first one is
# read); NOMINATE <n> by <M> for a ruling in force after the retire pass whose
# number a later ruling M's line names after `supersedes|replaces|overrides|reverses decision`
# (a list may follow, `decisions 5, 6 and 7`), read as a clause: a `never`, `not`, `no longer`,
# `cannot` or `n't` anywhere earlier in its clause (back to a `.;:!?` or a spaced dash) cancels
# it, and `not only`, `not just` or `not merely` is no negation. The chief records the
# replacement (`record --id <M> --replaces <n>` or `--status 'superseded-by <M>'` on n) if it is real.
#
# workarounds: read-only; lists each ruling in force (after the retire pass) whose line names a
# workaround, one line each, `<id> FIX <KEY|field> <line>` or `<id> NOFIX <line>`, then
# `workarounds: <k> flagged, <m> without a fix ticket`; nothing when none is flagged; exit 0.
# A line is flagged when it holds workaround, for now, instead of fix(ing), stopgap, temporary,
# band-aid, suspend(s/ed) ... a check, gate, guard or hook, turn(s) a check, gate, guard or hook
# off, or until ... fix, fixed, fixes, repair or patch. A fix is linked by a ticket key in the line
# (FIX <KEY>, the first one) or by a `fix:` field in it with text after it (FIX field: the recorded
# reason, such as `fix: none, <why>`). report names a flagged ruling with no fix, dated in the 7 days
# up to today, as WORKAROUND <id>; the chief files the code fix or records the `fix:` reason.
#
# One-ticket dispositions take no decision number. A ref is <KEY>-<YYYY-MM-DD>-<label>[-<k>] (the
# one ticket, the UTC date, letters and digits, a counter from 2); ref-key prints a ref's key, or
# nothing and exit 1 for a non-ref. Its file is specs/decisions/verbatim-disposition-<ref>.txt; the
# store is specs/decisions/dispositions.jsonl, append-only: {ref, line, path}, then {ref, posted}
# once it is on the ticket (exit 3 on a malformed row). dispose new writes the file with O_EXCL,
# taking today and the next free k itself: one line `Disposition <ref>: operator, <date>, on
# <KEY>.`, a blank line, `Verbatim:`, then the words file byte for byte; it prints the ref.
# dispose --ref records a file already written, under specs/decisions/dispositions.jsonl.lock held
# only to check and append: refused (exit 1) for a non-ref, a ref with no readable file, a file
# whose first line does not name the key, or a ref already in the store. After the lock is
# released it posts one comment on the key, `Operator disposition <date> <label>: <line>` and the
# verbatim path, with node <HIMMEL_REPO>/scripts/jira/dist/index.js comment, then appends the
# posted row; a failed post keeps the store row, prints `dispose --repost <ref>` and exits 6.
# dispose --repost posts a store row not posted yet, once.
#
# closed-keys: rewrites <dir>/specs/decisions/closed-keys.txt atomically with every ticket a
# disposition row or a store row binds whose Jira mirror file <mirror>/<KEY>.md says `statusCategory: "Done"`
# in its front matter (a key with no mirror file is not closed). --mirror defaults to
# jira_mirror_dir (scripts/lib/jira-project.sh). No mirror directory leaves the file as it
# was, with a warning, exit 0. A bucket with no ledger reads only the store.
#
# retire pass (render, check, find and report read it, the ledger is never rewritten): a ruling
# whose ledger status is in-force is read as superseded-by <M> when a later ruling M in force
# lists it in its replaces field, and as done when its kind is disposition and every key in its
# tickets is in <dir>/specs/decisions/closed-keys.txt (one key a line, `#` starts a comment; no
# file, no key retires). A rule or unclassified ruling never retires by key, and no wording
# retires a ruling (report NOMINATEs it). Its verbatim file and ledger row stay.
#
# The index holds rules only: a ruling in force of kind rule or unclassified. A disposition in
# force is never a row or in a fold; the head counts it and `find --ticket` reaches it.
#
# topic fold: rules in force that carry the same topic (set with `record --topic`; a ticket
# key never makes a topic, since rulings of different scope share a key) and number two or more
# are one line under a `Standing rules:` head, before the dated heads:
#   <topic>: <reading of the newest ruling> (rulings <id>, <id>, ...)     ids newest first
# A rule with no topic, or alone on its topic, keeps its dated row. A standing-rule reading is
# cut at 100 bytes, not at the shared cap, so fold only rules that say one thing.
#
# At most 40 lines: the index paragraph is the head, then the Standing rules head and the folds,
# newest fold first, while they fit, then the dated rows newest first (by date, then id), each
# with its head, while they fit; the first that does not fit ends the list. With render --recent
# <days> (`chief.sh next` passes 7) only rules dated within <days> days of today are rows (today
# is the UTC date; RULINGS_IN_FORCE_TODAY=YYYY-MM-DD pins it, a test seam); a fold is listed
# whatever its age. A rule in force that is no row and in no listed fold is named nowhere in the
# block: the head counts it as <O>, and `find` reaches it. Its ledger row and verbatim file stay.
# To read an old rule in the block, fold it: `record --id <N> --status in-force --topic <word>`
# on its newest row, one word shared by the two or more rules that say one thing.
#
# render: prints the block with the rulings in force as one index paragraph right after its
# `Full original text` pointer line:
#   Rulings in force (<N>; left out: <D> done, <S> superseded, <P> dispositions (find --ticket),
#     <O> rules older than <days> days or past the line cap (find); year <YYYY> unless a head shows one):
#                                      (one line; `<O> rules past the line cap (find)` with no
#                                      --recent; N counts every ruling in force, P the dispositions)
#   <MM-DD> <SHIFT>[ copied]:          one head per verbatim shift, newest date first, then
#   <id> <reading>                     shift letters descending, plain before copied; rows by id
#   Other verbatim paths:              descending. A ruling whose path is not
#   <id> <YYYY-MM-DD> <reading> (verbatim <short id>)   verbatim-decision-<id>-operator-<MM-DD>-<SHIFT>[-copied].txt
# for its own id and date is an Other row, its short id the part of the path between
# verbatim-decision- and .txt (the whole path when it has another shape). A head shows the
# full date when its year is not the year the index head names (the newest ruling in force).
# A reading is the start of the ruling's ledger line, with no ellipsis: the whole line when it
# is at most the cap, else its first cap bytes, backed off to the last space only when the
# byte at the cap is not a space and the back-off keeps at least half, then stripped of
# trailing `,;: `; when that leaves fewer than six whole words the reading runs to the end of
# the sixth word, or is the whole line when it is shorter. The cap is one for every group row: the largest value, searched upward
# from 16 and bounded by the longest line in force and by 100 bytes a line, at which the index
# paragraph fits CHIEF_DIRECTION_BUDGET_BYTES (default 12000) less a fixed 6000-byte reserve
# for everything outside it, never below 16. It depends only on the ledger, the budget and the
# two constants, so blocks that differ outside the index render the same paragraph. When the
# outside part passes the reserve the cap is not recomputed against those bytes: that would
# move every reading with each line written outside the index. Over the budget, or with the
# paragraph past the budget less the reserve, the render still prints and warns on stderr.
#
# The rest of the block is kept, less each ruling line whose OWN decision numbers all have a
# ledger row, with the lines directly under it (superseded and done rulings leave the block;
# their files and the companion files stay), and less the earlier index; blank runs after
# the index collapse to one. A ruling's own numbers are the ones in the head of its full
# text in the companion files (before and inside its parenthesis, or a `, decision N` list
# right after a parenthesis with none), never the numbers its reading cites. An OPERATOR line
# with no full text in the companions owns its one head number only when it names that
# number's ledgered verbatim path and that file is named for the line's own date and shift
# (OPERATOR 11-07 UJ and ...-11-07-UJ.txt); a CHIEF line never does. A line matches its full
# text by its who-and-date, its listed numbers and the start of its reading, and a line that
# matches none, or more than one with different numbers, has no own number. Never drops what
# it cannot find: with no ledger, or no pointer line, the block is printed unchanged; a ruling
# line with no own number (an unnumbered ruling, one citing others, a range over 50 numbers
# or a reversed one), or with one the ledger lacks, is kept as it is. A ruling line whose head
# names `disposition <ref>` with the ref in dispositions.jsonl, and no decision number the ledger
# lacks, leaves the same way.
# Index text carried anywhere in the block leaves too, with or without a trailing ` …`: a fold
# line whose id list, cut or whole, is all ledgered ids and whose reading starts a ledger line
# of its first id; a row `<id> <reading>` whose reading
# starts a ledger line of its id; and a `<topic>: <text>` line with no id list whose topic a
# ledger row carries and whose text starts a ledger line of that topic. Any other line is kept.
# An earlier index paragraph starts at a line beginning `Rulings in force (` and ends at the
# next blank line. Inside it only the index lines are dropped: the heads, and a row whose
# reading (less a trailing ellipsis) starts some ledger line of its id. A row whose id has no
# ledger row is kept after the new index as `<its head without the colon> <row>`; every other
# line is kept. An earlier `IN FORCE <id>, ` row is dropped wherever it sits once its id is
# ledgered. Exit 3, printing nothing, on a ledger row that is not JSON or lacks a field.
#
# Before printing, render checks its own output as `check --before <its input>` does, with no
# NOFILE and no budget problem, plus CHANGED <line no> where the output outside the pointer
# line and the index differs from the input less what the render drops. On any problem it
# prints nothing, writes the problems to stderr and exits 4; `chief.sh next` then carries the
# block as it was. A verbatim file that is gone is a stderr NOFILE warning only.
# RULINGS_IN_FORCE_FAULT (drop-row:<id> or lose-line:<line prefix>), read only when set, is a
# test seam: it removes that row or line just before the self-check, and render then exits 4
# printing nothing whether or not anything was removed, so the seam can only fail closed.
#
# check: parses every index paragraph of the block on stdin, so a ruling named in two of
# them is TWICE (a leading `## Current direction` line is
# skipped, in the --before file too) and prints one line per problem: EXTRA <id> (not a rule
# in force), TWICE <id>, DATE <id> <shown> <ledger>, PATH <id> <derived> <ledger>, READING <id>
# (not a prefix of the ledger line), NOFILE <id> <path>, COUNT <in-force|done|superseded|dispositions>
# <shown> <ledger>, COUNT older <O shown> <rules in force the block does not name> (check reads
# no date and recomputes no selection), MISSING <id> for each unnamed rule when no head parses,
# GRAMMAR <line no>, TOPIC <id> <topic> (a folded id whose topic is not the line's), and with --before, LOST <first 60 bytes> for each line of an OPERATOR or
# CHIEF line's unit (the line and the lines directly under it) whose own numbers are not all
# in the ledger and that the block no longer holds. Then
# `check: <ok|FAIL> in-force=<n> named=<m> bytes=<b> budget=<B>`. Exit 0 clean, 1 on a
# problem, 5 clean but over budget, 3 on an unreadable ledger row, 2 on usage or no ledger.
#
# find: prints each ruling whose id is <id or word> or whose ledger line holds the word (any
# case), newest row per id, newest id first, as `<id> <date> <status> <line> (verbatim
# <path>)`. A number with no ruling row of its own then gets one more line, even when other
# rows' lines hold it: `<n>: reserved <date>, no ruling recorded` for a next-id placeholder,
# `<n>: not indexed, status unknown (verbatim <path> ...)` for a number with a verbatim file,
# else `<n>: not indexed, status unknown`; a word with no hit prints `<word>: not indexed,
# status unknown`. A number
# renumber moved a file from also prints `<n>: <file> is now decision <N>`. find --ticket <KEY>
# prints what binds KEY, newest first: each disposition ledger row whose tickets hold KEY (as find
# prints a row), each store row of KEY as `<ref> <date> <in-force|done> <line> (verbatim <path>)`,
# done when KEY is in closed-keys.txt, and each tg-<update> GO answer for KEY in
# release/*/operator.jsonl as `tg-<n> <date> GO <answer> <from version> (<file> <row id>)`; else
# `<KEY>: no disposition recorded`, exit 1. A tg- row reads as a GO only in the shape go-answer.ts
# writes: keys exactly [KEY], op remove, a go object with exactly its seven fields of their
# types (update the number in tg-<n>, request_sha256 64-hex) and answer move-out, and a 64-hex
# mac and prev; a row of any other shape is skipped. A store row whose verbatim file is gone is not
# printed; stderr says NOFILE <ref> <path>. Exit 0 with a
# match, 1 with none, 2 on usage or no ledger, 3 on a malformed ledger row or a bad renumbered.jsonl.
#
# Platform guard: bash 3.2+ and python3; same scope as chief.sh.
set -uo pipefail

usage() { sed -n '2,23p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 2; }

[ "$#" -ge 1 ] || usage
verb="$1"; shift
inbox="" bucket="" id="" status="" date="" line="" path="" before="" word="" topic="" recent="" kind="" tickets="" file="" replaces="" mirror="" key="" label="" words="" ref="" repost="" ticket="" propose="" kapply=""
while [ "$#" -gt 0 ]; do
    case "$1" in
        --propose) propose=1; shift ;;
        --inbox|--bucket|--id|--status|--date|--line|--path|--before|--topic|--recent|--kind|--tickets|--file|--replaces|--mirror|--key|--label|--words-file|--ref|--repost|--ticket|--apply)
            [ "$#" -ge 2 ] || usage
            case "$1" in
                --apply) kapply="$2" ;;
                --inbox) [ -n "$2" ] || usage; inbox="$2" ;;
                --replaces) replaces="$2" ;;
                --key) key="$2" ;;
                --label) label="$2" ;;
                --words-file) words="$2" ;;
                --ref) ref="$2" ;;
                --repost) repost="$2" ;;
                --ticket) ticket="$2" ;;
                --mirror) mirror="$2" ;;
                --kind) kind="$2" ;;
                --tickets) tickets="$2" ;;
                --file) file="$2" ;;
                --bucket) bucket="$2" ;;
                --id) id="$2" ;;
                --status) status="$2" ;;
                --date) date="$2" ;;
                --line) line="$2" ;;
                --path) path="$2" ;;
                --before) before="$2" ;;
                --topic) topic="$2" ;;
                --recent) recent="$2" ;;
            esac
            shift 2 ;;
        -*) usage ;;
        *) { [ -z "$word" ] && { [ "$verb" = find ] || [ "$verb" = ref-key ] || { [ "$verb" = dispose ] && [ "$1" = new ]; }; }; } || usage; word="$1"; shift ;;
    esac
done
[ "$verb" = ref-key ] || { [ -n "$bucket" ] && [ -d "$bucket" ]; } || { echo "rulings-in-force: --bucket <dir> must name an existing directory" >&2; exit 2; }
case "$verb" in
    record|render|check|next-id|report|renumber|closed-keys|dispose|workarounds) ;;
    kinds) { [ -n "$propose" ] && [ -z "$kapply" ]; } || { [ -z "$propose" ] && [ -r "$kapply" ] && [ -f "$kapply" ]; } || { echo "rulings-in-force: kinds takes --propose, or --apply <a readable table>" >&2; exit 2; } ;;
    find) { [ -n "$word" ] && [ -z "$ticket" ]; } || { [ -z "$word" ] && [ -n "$ticket" ]; } || usage ;;
    ref-key) [ -n "$word" ] || usage ;;
    *) usage ;;
esac
[ -z "$inbox" ] || [ "$verb" = record ] || { echo "rulings-in-force: --inbox needs record" >&2; exit 2; }
[ -z "$kind$tickets" ] || [ "$verb" = record ] || [ "$verb" = renumber ] || { echo "rulings-in-force: --kind and --tickets need record or renumber" >&2; exit 2; }
[ -z "$file" ] || [ "$verb" = renumber ] || { echo "rulings-in-force: --file needs renumber" >&2; exit 2; }
[ -z "$replaces" ] || [ "$verb" = record ] || { echo "rulings-in-force: --replaces needs record" >&2; exit 2; }
[ -z "$mirror" ] || [ "$verb" = closed-keys ] || { echo "rulings-in-force: --mirror needs closed-keys" >&2; exit 2; }
[ -z "$key$label$words$ref$repost" ] || [ "$verb" = dispose ] || { echo "rulings-in-force: --key, --label, --words-file, --ref and --repost need dispose" >&2; exit 2; }
[ -z "$ticket" ] || [ "$verb" = find ] || { echo "rulings-in-force: --ticket needs find" >&2; exit 2; }
[ -z "$propose$kapply" ] || [ "$verb" = kinds ] || { echo "rulings-in-force: --propose and --apply need kinds" >&2; exit 2; }
if [ "$verb" = closed-keys ] && [ -z "$mirror" ]; then
    # shellcheck source=../../lib/jira-project.sh
    . "$(cd "$(dirname "$0")/../../lib" && pwd)/jira-project.sh"
    mirror="$(jira_mirror_dir)"
fi
[ -z "$recent" ] || { [ "$verb" = render ] && case "$recent" in *[!0-9]*|0*) false ;; *) true ;; esac; } || { echo "rulings-in-force: --recent <days> needs render and a whole number of days, 1 or more" >&2; exit 2; }
[ -z "$before" ] || { [ "$verb" = check ] && [ -r "$before" ]; } || { echo "rulings-in-force: --before <file> needs check and a readable file" >&2; exit 2; }

if [ "$verb" = record ]; then
    bash "$(dirname "$0")/reply-readback.sh" gate ${inbox:+--inbox "$inbox"} || exit 3
fi

exec python3 -I -c '
import datetime, fcntl, glob, hashlib, json, os, re, subprocess, sys, tempfile, time
verb, bucket, rid, status, date, line, path, budget, before, word, topic, recent, kind, tickets, vfile, replaces, mirror, dkey, dlabel, dwords, dref, drepost, dticket, propose, kapply = sys.argv[1:26]
budget = int(budget)
RESERVE, FLOOR, WIDTH = 6000, 16, 100
LEDGER = "specs/decisions/rulings-in-force.jsonl"
CLOSED = "specs/decisions/closed-keys.txt"
MOVED = "specs/decisions/renumbered.jsonl"
TOPIC = r"[A-Za-z0-9._-]+"
KEY = r"[A-Z][A-Z0-9]+-[0-9]+"
KINDS = ("rule", "disposition")
ledger = os.path.join(bucket, LEDGER)
decisions = os.path.join(bucket, "specs", "decisions")

def die(msg, rc=1):
    sys.stderr.write("rulings-in-force: %s\n" % msg)
    sys.exit(rc)

def load(reserved=False):
    rows, hist = {}, {}
    if not os.path.exists(ledger):
        return None, None
    with open(ledger, encoding="utf-8") as f:
        for k, raw in enumerate(f, 1):
            if not raw.strip():
                continue
            try:
                r = json.loads(raw)
                ok = (type(r["id"]) is int and r["id"] >= 0 and re.fullmatch(r"[0-9]{4}-[0-9]{2}-[0-9]{2}", r["date"])
                      and r["line"].strip() and "\n" not in r["line"] and r["path"].strip()
                      and re.fullmatch(r"in-force|done|superseded-by [0-9]+", r["status"])
                      and (r.get("topic") is None or re.fullmatch(TOPIC, r["topic"]))
                      and ("kind" not in r or r["kind"] in KINDS)
                      and ("tickets" not in r or (type(r["tickets"]) is list and r["tickets"]
                           and all(type(t) is str and re.fullmatch(KEY, t) for t in r["tickets"])))
                      and (r.get("kind") != "disposition" or r.get("tickets"))
                      and ("replaces" not in r or (type(r["replaces"]) is list and r["replaces"]
                           and all(type(x) is int and 0 <= x < r["id"] for x in r["replaces"])))
                      and ("reserved" not in r or r["reserved"] is True))
            except (ValueError, KeyError, TypeError, AttributeError):
                ok = False
            if not ok:
                die("%s line %d is not a whole ledger row (id, date, line, status, path); repair it" % (LEDGER, k), 3)
            if r.get("reserved") and not reserved:
                continue
            rows[r["id"]] = r
            hist.setdefault(r["id"], set()).add(r["line"])
    return rows, hist

RESERVED = "reserved by next-id; no ruling recorded yet"

def append(row):
    os.makedirs(os.path.dirname(ledger), exist_ok=True)
    with os.fdopen(os.open(ledger, os.O_WRONLY | os.O_APPEND | os.O_CREAT, 0o644), "wb") as f:
        f.write((json.dumps(row, ensure_ascii=False) + "\n").encode())

def take_lock():
    os.makedirs(os.path.dirname(ledger), exist_ok=True)
    fd = os.open(ledger + ".lock", os.O_RDWR | os.O_CREAT, 0o644)
    fcntl.flock(fd, fcntl.LOCK_EX)
    return fd

def names():
    return sorted(os.listdir(decisions)) if os.path.isdir(decisions) else []

def verbatim_files(n):
    return ["specs/decisions/" + f for f in names() if re.fullmatch(r"verbatim-decision-%d-.*\.txt" % n, f)]

def same_ruling(a, b):
    return re.sub(r"(-copied)?\.txt$", "", os.path.normpath(a)) == re.sub(r"(-copied)?\.txt$", "", os.path.normpath(b))

def today():
    t = os.environ.get("RULINGS_IN_FORCE_TODAY") or datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%d")
    if not re.fullmatch(r"[0-9]{4}-[0-9]{2}-[0-9]{2}", t):
        die("RULINGS_IN_FORCE_TODAY must be YYYY-MM-DD", 2)
    return t

def next_number(known):
    ids = set(known)
    for f in names():
        m = re.fullmatch(r"verbatim-decision-([0-9]+)-.*\.txt", f)
        if m:
            ids.add(int(m.group(1)))
    return max(ids, default=0) + 1

def moves():
    out = []
    try:
        with open(os.path.join(bucket, MOVED), encoding="utf-8") as f:
            text = f.read()
    except FileNotFoundError:
        return out
    except (OSError, ValueError) as e:
        die("%s cannot be read (%s); repair it" % (MOVED, e), 3)
    for k, raw in enumerate(text.split("\n"), 1):
        if not raw.strip():
            continue
        try:
            r = json.loads(raw)
            ok = (type(r["from"]) is int and type(r["to"]) is int and r["to"] > 0 and r["to"] != r["from"] and type(r["file"]) is str
                  and re.fullmatch(r"verbatim-decision-%d-[^/]+\.txt" % r["from"], r["file"])
                  and re.fullmatch(r"[0-9a-f]{64}", r["sha256"]) and re.fullmatch(r"[0-9]{4}-[0-9]{2}-[0-9]{2}", r["date"]))
        except (ValueError, KeyError, TypeError):
            ok = False
        if not ok:
            die("%s line %d is not a whole renumber row (from, file, sha256, to, date); repair it" % (MOVED, k), 3)
        out.append(r)
    return out

def moved_off(n):
    return {"specs/decisions/" + r["file"]: r["to"] for r in moves() if r["from"] == n}

def names_ticket(full, key, own=None):
    text = open(full, encoding="utf-8", errors="replace").read()
    edge = r"(?![A-Za-z0-9_]|[.-][A-Za-z0-9_])"
    if re.search(r"(?<![A-Za-z0-9._-])%s%s" % (re.escape(key), edge), text):
        return True
    n = key.rsplit("-", 1)[1]
    if len(n) < 3 or (own is not None and n == str(own)):
        return False
    return bool(re.search(r"(?<![A-Za-z0-9._-])%s%s" % (n, edge), text))

SOURCES = "specs/standing-rules.sources.md"

def spans(s):
    out = set()
    for m in re.finditer(r"([0-9]+)(?:\s*(?:to|-|–)\s*([0-9]+))?", re.sub(KEY, " ", s), re.I):
        a, b = sorted((int(m.group(1)), int(m.group(2) or m.group(1))))
        out |= set(range(a, b + 1)) if b - a <= 50 else {a, b}
    return out

def cited():
    src = os.path.join(bucket, SOURCES)
    try:
        os.lstat(src)
    except FileNotFoundError:
        return set()
    except OSError as e:
        die("%s cannot be read (%s); repair it" % (SOURCES, e), 3)
    try:
        text = open(src, encoding="utf-8", errors="replace").read()
    except OSError as e:
        die("%s cannot be read (%s); repair it" % (SOURCES, e), 3)
    out, col = set(), None
    for l in text.split("\n"):
        cells = [c.strip() for c in l.strip().strip("|").split("|")] if l.lstrip().startswith("|") else None
        if cells is None:
            col = None
        elif "Decisions" in cells:
            col = cells.index("Decisions")
        elif col is not None and col < len(cells):
            out |= spans(cells[col])
    for m in re.finditer(r"\bdecisions?\s+([0-9]+(?:\s*(?:,\s*and|,|and|to|-|–)\s*[0-9]+)*)", text, re.I):
        out |= spans(m.group(1))
    return out

def classify(prev, full, n=None):
    k = kind or prev.get("kind", "")
    ts = [t.strip() for t in tickets.split(",")] if tickets else prev.get("tickets") or []
    if k and k not in KINDS:
        die("--kind must be rule or disposition")
    if any(not re.fullmatch(KEY, t) for t in ts):
        die("--tickets must be ticket keys (KEY-<n>), comma-separated")
    if k == "disposition" and not ts:
        die("--kind disposition needs --tickets, the tickets it binds")
    if k == "disposition" and n in cited():
        die("decision %d is a source of a standing rule in %s; it stays a rule" % (n, SOURCES))
    unnamed = [t for t in ts if not names_ticket(full, t, n)]
    if unnamed:
        die("the verbatim file %s names neither the key nor the number of %s" % (os.path.relpath(full, bucket), ", ".join(unnamed)))
    return k, ts

def first_fields(d, l):
    if not re.fullmatch(r"[0-9]{4}-[0-9]{2}-[0-9]{2}", d):
        die("--date must be YYYY-MM-DD (needed on the first row of a ruling)")
    if not l.strip() or "\n" in l or "\r" in l:
        die("--line must be one non-empty line (needed on the first row of a ruling)")

def with_kind(row, k, ts):
    if k:
        row["kind"] = k
    if ts:
        row["tickets"] = ts
    return row

def closed_keys():
    try:
        with open(os.path.join(bucket, CLOSED), encoding="utf-8") as f:
            return {l.split("#")[0].strip() for l in f} - {""}
    except OSError:
        return set()

VERB = re.compile(r"\b(?:supersedes|replaces|overrides|reverses)\s+decisions?\s+([0-9]+(?:\s*(?:,\s*and|,|and)\s*(?:decisions?\s+)?[0-9]+)*)", re.I)
NEGATION = re.compile(r"\b(?:never|not|no longer|cannot)\b|n\x27t\b", re.I)

def nominations(rs):
    out = []
    for m_id in sorted(rs):
        l = rs[m_id]["line"]
        for m in VERB.finditer(l):
            clause = re.split(r"[.;:!?](?=\s|$)|\s[-–—]\s", l[:m.start()])[-1]
            if NEGATION.search(re.sub(r"\bnot\s+(?:only|just|merely)\b", "", clause, flags=re.I)):
                continue
            out += [(int(k), m_id) for k in re.findall(r"[0-9]+", m.group(1)) if int(k) < m_id and int(k) in rs]
    return sorted(set(out))

def retire(rs):
    closed = closed_keys()
    by = {}
    for m_id in sorted(rs):
        if rs[m_id]["status"] == "in-force":
            for n in rs[m_id].get("replaces", []):
                by[n] = m_id
    for n, r in rs.items():
        if r["status"] != "in-force":
            continue
        if n in by:
            r["status"] = "superseded-by %d" % by[n]
        elif r.get("kind") == "disposition" and set(r["tickets"]) <= closed:
            r["status"] = "done"

REF = re.compile(r"([A-Z][A-Z0-9]+-[0-9]+)-([0-9]{4}-[0-9]{2}-[0-9]{2})-([A-Za-z0-9]+)(?:-([0-9]+))?")
STORE = "specs/decisions/dispositions.jsonl"
TG_GO = {"answer", "update", "message_id", "ts", "asked", "code", "request_sha256"}

def ref_key(r):
    m = REF.fullmatch(r)
    return m.group(1) if m else None

def dfile(r):
    return "specs/decisions/verbatim-disposition-%s.txt" % r

def store():
    got, posted, dups = {}, {}, []
    try:
        with open(os.path.join(bucket, STORE), encoding="utf-8") as f:
            text = f.read()
    except FileNotFoundError:
        return got, posted, dups
    except (OSError, ValueError) as e:
        die("%s cannot be read (%s); repair it" % (STORE, e), 3)
    for k, raw in enumerate(text.split("\n"), 1):
        if not raw.strip():
            continue
        try:
            r = json.loads(raw)
            ok = (type(r["ref"]) is str and ref_key(r["ref"]) is not None
                  and ((set(r) == {"ref", "line", "path"} and type(r["line"]) is str and r["line"].strip() and r["path"] == dfile(r["ref"]))
                       or (set(r) == {"ref", "posted"} and type(r["posted"]) is str)))
        except (ValueError, KeyError, TypeError, AttributeError):
            ok = False
        if not ok:
            die("%s line %d is not a whole disposition row (ref, line, path; or ref, posted); repair it" % (STORE, k), 3)
        if "posted" in r:
            posted[r["ref"]] = r["posted"]
        elif r["ref"] in got:
            dups.append(r["ref"])
        else:
            got[r["ref"]] = r
    return got, posted, dups

def store_lock():
    os.makedirs(decisions, exist_ok=True)
    fd = os.open(os.path.join(bucket, STORE) + ".lock", os.O_RDWR | os.O_CREAT, 0o644)
    fcntl.flock(fd, fcntl.LOCK_EX)
    return fd

def append_store(row):
    with os.fdopen(os.open(os.path.join(bucket, STORE), os.O_WRONLY | os.O_APPEND | os.O_CREAT, 0o644), "wb") as f:
        f.write((json.dumps(row, ensure_ascii=False) + "\n").encode())

def post(r, l):
    key, m = ref_key(r), REF.fullmatch(r)
    repo = os.environ.get("HIMMEL_REPO", "")
    fd, tmp = tempfile.mkstemp(prefix="dispose-", suffix=".md")
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        f.write("Operator disposition %s %s: %s\nVerbatim: %s\n" % (m.group(2), m.group(3), l, dfile(r)))
    try:
        sent = bool(repo) and subprocess.run(["node", os.path.join(repo, "scripts", "jira", "dist", "index.js"), "comment", key, "--comment-file", tmp],
                                             env=dict(os.environ, JIRA_PROJECT_KEY=key.rsplit("-", 1)[0]), stdout=subprocess.DEVNULL).returncode == 0
    except OSError:
        sent = False
    finally:
        os.unlink(tmp)
    if not sent:
        sys.stderr.write("rulings-in-force: the comment on %s did not post%s; the store row is kept. Post it with: rulings-in-force.sh dispose --repost %s --bucket <bucket>\n"
                         % (key, "" if repo else " (HIMMEL_REPO is not set)", r))
        sys.exit(6)
    fd = store_lock()
    append_store({"ref": r, "posted": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")})
    os.close(fd)

if verb == "ref-key":
    k = ref_key(word)
    if k:
        print(k)
    sys.exit(0 if k else 1)

if verb == "dispose" and word == "new":
    if not re.fullmatch(KEY, dkey):
        die("--key must be a ticket key (KEY-<n>)")
    if not re.fullmatch(r"[A-Za-z0-9]+", dlabel):
        die("--label must be letters and digits (the shift, or t3)")
    try:
        data = open(dwords, "rb").read()
    except OSError:
        die("--words-file must name a readable file holding the words of the operator")
    if not data.strip():
        die("--words-file is empty")
    day = today()
    os.makedirs(decisions, exist_ok=True)
    for k in range(1, 1000):
        r = "%s-%s-%s" % (dkey, day, dlabel) + ("-%d" % k if k > 1 else "")
        try:
            fd = os.open(os.path.join(bucket, dfile(r)), os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o644)
            break
        except FileExistsError:
            continue
    else:
        die("%s has 999 dispositions under label %s today; use another label" % (dkey, dlabel))
    with os.fdopen(fd, "wb") as f:
        f.write(("Disposition %s: operator, %s, on %s.\n\nVerbatim:\n" % (r, day, dkey)).encode())
        f.write(data)
    print(r)
    sys.exit(0)

if verb == "dispose":
    if drepost:
        if dref or line or word:
            die("--repost takes the ref alone")
        fd = store_lock()
        got, posted, _ = store()
        os.close(fd)
        if drepost not in got:
            die("%s has no store row; record it with dispose --ref %s --line <line>" % (drepost, drepost))
        if drepost in posted:
            die("%s was posted at %s" % (drepost, posted[drepost]))
        post(drepost, got[drepost]["line"])
        print("posted: %s on %s" % (drepost, ref_key(drepost)))
        sys.exit(0)
    if word or not ref_key(dref):
        die("dispose takes new --key <KEY> --label <l> --words-file <f>, --ref <KEY>-<YYYY-MM-DD>-<label>[-<k>] --line <l>, or --repost <ref>")
    if not line.strip() or "\n" in line or "\r" in line:
        die("--line must be one non-empty line")
    key = ref_key(dref)
    fd = store_lock()
    try:
        first = open(os.path.join(bucket, dfile(dref)), encoding="utf-8", errors="replace").readline()
    except OSError:
        die("%s is not a readable file; write it with dispose new" % dfile(dref))
    if not re.search(r"(?<![A-Za-z0-9._-])%s(?![A-Za-z0-9_]|[.-][A-Za-z0-9_])" % re.escape(key), first):
        die("the first line of %s does not name %s" % (dfile(dref), key))
    if dref in store()[0]:
        die("%s is already recorded" % dref)
    append_store({"ref": dref, "line": line.strip(), "path": dfile(dref)})
    os.close(fd)
    post(dref, line.strip())
    print("disposed: %s, posted on %s" % (dref, key))
    sys.exit(0)

if verb == "closed-keys":
    rs = load()[0] or {}
    if not os.path.isdir(mirror):
        sys.stderr.write("rulings-in-force: warning: no Jira mirror at %s; %s left as it was\n" % (mirror, CLOSED))
        sys.exit(0)
    keys = sorted({t for r in rs.values() if r.get("kind") == "disposition" for t in r["tickets"]} | {ref_key(r) for r in store()[0]})
    def done(key):
        try:
            text = open(os.path.join(mirror, key + ".md"), encoding="utf-8", errors="replace").read()
        except OSError:
            return False
        head = re.match(r"---\n(.*?\n)---(?:\n|$)", text, re.S)
        return bool(head and re.search(r"^statusCategory:\s*\"Done\"\s*$", head.group(1), re.M))
    shut = [k for k in keys if done(k)]
    target = os.path.join(bucket, CLOSED)
    tmp = "%s.tmp.%d" % (target, os.getpid())
    with open(tmp, "w", encoding="utf-8") as f:
        f.write("# written by rulings-in-force.sh closed-keys from the Jira mirror: the Done tickets dispositions bind\n")
        f.write("".join(k + "\n" for k in shut))
    os.replace(tmp, target)
    print("closed-keys: %d of %d disposition keys Done, written to %s" % (len(shut), len(keys), CLOSED))
    sys.exit(0)

if verb == "next-id":
    lock = take_lock()
    n = next_number(load(True)[0] or {})
    append({"id": n, "date": today(), "line": RESERVED, "status": "done",
            "path": "specs/decisions/verbatim-decision-%d-reserved.txt" % n, "reserved": True, "taken": time.time_ns() // 1000000})
    print(n)
    sys.exit(0)

if verb == "renumber":
    if not re.fullmatch(r"[1-9][0-9]*", rid):
        die("--id must be a decision number")
    n = int(rid)
    name = vfile[len("specs/decisions/"):] if vfile.startswith("specs/decisions/") else vfile
    fm = re.fullmatch(r"verbatim-decision-%d-(.+\.txt)" % n, name)
    if not fm or "/" in name:
        die("--file must name a verbatim-decision-%d-*.txt file of decision %d under specs/decisions/" % (n, n))
    rel, full = "specs/decisions/" + name, os.path.join(decisions, name)
    lock = take_lock()
    known = load(True)[0] or {}
    if not os.path.isfile(full) or os.path.islink(full):
        die("%s is not a file" % rel)
    gone = moved_off(n)
    if rel in gone:
        die("%s was already renumbered to decision %d" % (rel, gone[rel]))
    if len([f for f in verbatim_files(n) if f not in gone]) < 2:
        die("decision %d has one verbatim file left on it; renumber moves a ruling off a number two files share" % n)
    held = known.get(n, {})
    if held and not held.get("reserved") and os.path.normpath(held["path"]) == rel:
        die("%s is the file the ledger row of decision %d holds; renumber the other file" % (rel, n))
    first_fields(date, line)
    k, ts = classify({}, full)
    to = next_number(known)
    data = open(full, "rb").read()
    sha = hashlib.sha256(data).hexdigest()
    day = today()
    nrel = "specs/decisions/verbatim-decision-%d-%s" % (to, fm.group(1))
    st = os.stat(full)
    with os.fdopen(os.open(os.path.join(bucket, nrel), os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o644), "wb") as f:
        f.write(("Renumbered %s: filed as decision %d (%s, sha256 %s, unchanged); its number is now %d.\n\n" % (day, n, rel, sha, to)).encode())
        f.write(data)
    os.utime(os.path.join(bucket, nrel), ns=(st.st_atime_ns, st.st_mtime_ns))
    with os.fdopen(os.open(os.path.join(bucket, MOVED), os.O_WRONLY | os.O_APPEND | os.O_CREAT, 0o644), "wb") as f:
        f.write((json.dumps({"from": n, "file": name, "sha256": sha, "to": to, "date": day}) + "\n").encode())
    append(with_kind({"id": to, "date": date, "line": line.strip(), "status": "in-force", "path": nrel}, k, ts))
    print("renumbered: %d %s is now decision %d" % (n, rel, to))
    sys.exit(0)

if verb == "record":
    if not re.fullmatch(r"[0-9]+", rid):
        die("--id must be a decision number")
    m = re.fullmatch(r"in-force|done|superseded-by ([0-9]+)", status)
    if not m or (m.group(1) and int(m.group(1)) == int(rid)):
        die("--status must be in-force, done or superseded-by <another decision number>")
    lock = take_lock()
    known = load(True)[0] or {}
    prev = known.get(int(rid), {})
    held = prev if prev and not prev.get("reserved") else {}
    if held and path and os.path.normpath(path) != os.path.normpath(held["path"]):
        die("decision %s is already held by %s; --path %s names another file" % (rid, held["path"], path))
    if prev.get("reserved"):
        prev = {}
    if m.group(1) and (int(m.group(1)) not in known or known[int(m.group(1))].get("reserved")):
        sys.stderr.write("rulings-in-force: warning: decision %s has no ledger row yet; record it too\n" % m.group(1))
    date = date or prev.get("date", "")
    line = line or prev.get("line", "")
    path = path or prev.get("path", "")
    topic = topic or prev.get("topic", "")
    if topic and not re.fullmatch(TOPIC, topic):
        die("--topic must be one word of letters, digits, dots, dashes and underscores")
    first_fields(date, line)
    full = os.path.realpath(os.path.join(bucket, path)) if path else ""
    top = os.path.realpath(decisions) + os.sep
    if not path or os.path.isabs(path) or not full.startswith(top) or not os.path.isfile(full) or os.path.getsize(full) == 0:
        die("--path must name the ruling verbatim file, non-empty, under specs/decisions/ in the bucket (got %r)" % path)
    k, ts = classify(prev, full, int(rid))
    gone = moved_off(int(rid))
    if os.path.normpath(path) in gone:
        die("%s was renumbered to decision %d; record it there" % (path, gone[os.path.normpath(path)]))
    if not held:
        for other in verbatim_files(int(rid)):
            if other not in gone and not same_ruling(other, path):
                die("decision %s is already in use: %s exists, and --path names %s" % (rid, other, path))
    if replaces and not re.fullmatch(r" *[0-9]+ *(, *[0-9]+ *)*", replaces):
        die("--replaces must be decision numbers, comma-separated")
    reps = sorted({int(x) for x in replaces.split(",")}) if replaces else prev.get("replaces", [])
    if any(x >= int(rid) for x in reps):
        die("--replaces must name earlier decisions, each below %s" % rid)
    row = {"id": int(rid), "date": date, "line": line.strip(), "status": status, "path": path}
    if topic:
        row["topic"] = topic
    row = with_kind(row, k, ts)
    if reps:
        row["replaces"] = reps
    append(row)
    print("recorded: %d %s" % (row["id"], status))
    sys.exit(0)

LEAD = re.compile(r"(?:Operator(?: [0-9]{2}-[0-9]{2})?(?: [A-Z]{1,3})?|Chief):\s*")
APPROVAL = re.compile(r"(?:signed|round|past the cap|go|yes|approved|placed|bypass)\b", re.I)

def kind_of(n, r, cites):
    l = LEAD.sub("", r["line"], count=1) if LEAD.match(r["line"]) else r["line"]
    l = re.sub(r"^%d(?:[:;,.]\s*|\s+)" % n, "", l)
    full = os.path.join(bucket, r["path"])
    if n in cites:
        return "rule", [], "cited by " + SOURCES
    if not os.path.isfile(full):
        return "rule", [], "no verbatim file to name a ticket"
    keys = list(dict.fromkeys(re.findall(r"(?<![A-Za-z0-9._-])" + KEY + r"(?![A-Za-z0-9_]|[.-][A-Za-z0-9_])", l)))
    first = (l.split() or [""])[0].rstrip(",;:.")
    bare = None
    if re.fullmatch(r"[0-9]+", first):
        m = re.search(r"(?<![A-Za-z0-9._-])([A-Z][A-Z0-9]+-%s)(?![A-Za-z0-9_]|[.-][A-Za-z0-9_])" % first, open(full, encoding="utf-8", errors="replace").read())
        bare = m.group(1) if m else None
        keys = ([bare] if bare else []) + [k for k in keys if k != bare]
    if not keys:
        return "rule", [], "names no ticket key"
    named = [k for k in keys if names_ticket(full, k, n)]
    if not named:
        return "rule", [], "its verbatim file names none of " + ", ".join(keys)
    t = r.get("topic") or ""
    if t in ("signing", "rounds") or re.fullmatch(KEY, t):
        return "disposition", named, "topic " + t
    if bare:
        return "disposition", named, "opens with %s, read as %s" % (first, bare)
    if re.fullmatch(KEY, first) and first in named:
        return "disposition", named, "opens with a ticket key"
    a = APPROVAL.match(l)
    if a:
        return "disposition", named, "opens with an approval (%s)" % a.group(0)
    return "rule", [], "names a key but opens with no approval"

if verb == "kinds" and propose:
    rs = load()[0] or {}
    retire(rs)
    cites = cited()
    print("# id\tkind\ttickets\treason\tline   (kinds --propose; put # confirmed-by: <chief session> first, change any kind or tickets, then kinds --apply <table>)")
    for n in sorted(rs):
        r = rs[n]
        if r["status"] == "in-force" and "kind" not in r:
            k, ts, why = kind_of(n, r, cites)
            print("%d\t%s\t%s\t%s\t%s" % (n, k, ",".join(ts) or "-", why, r["line"]))
    sys.exit(0)

if verb == "kinds":
    lock = take_lock()
    raw = load()[0] or {}
    now = load()[0] or {}
    retire(now)
    cites = cited()
    text = open(kapply, encoding="utf-8", errors="replace").read().split("\n")
    who = re.fullmatch(r"# confirmed-by: ([A-Za-z0-9._-]+)", text[0].strip())
    if not who:
        die("the table must open with a line # confirmed-by: <chief session>; nothing applied")
    errs, out, seen = [], [], set()
    for k, l in enumerate(text[1:], 2):
        if not l.strip() or l.startswith("#"):
            continue
        f = l.split("\t", 4)
        if len(f) != 5 or not re.fullmatch(r"[0-9]+", f[0]):
            errs.append("line %d is not id, kind, tickets, reason and line, tab-separated" % k); continue
        n, r = int(f[0]), raw.get(int(f[0]))
        if not r or r.get("reserved"):
            errs.append("line %d: %d has no ledger row" % (k, n)); continue
        if n in seen:
            errs.append("line %d: %d is listed twice" % (k, n)); continue
        seen.add(n)
        if f[4] != r["line"]:
            errs.append("line %d: the line of %d no longer matches its ledger row; propose again" % (k, n)); continue
        if now[n]["status"] != "in-force" or "kind" in r:
            errs.append("line %d: %d is %s since the proposal; propose again" % (k, n, "already of kind " + r["kind"] if "kind" in r else now[n]["status"])); continue
        ts = [] if f[2].strip() in ("", "-") else [t.strip() for t in f[2].split(",")]
        if f[1] not in KINDS or any(not re.fullmatch(KEY, t) for t in ts):
            errs.append("line %d: %d needs kind rule or disposition and tickets as KEY-<n> keys" % (k, n)); continue
        if f[1] == "disposition" and not ts:
            errs.append("line %d: disposition %d names no ticket" % (k, n)); continue
        if f[1] == "disposition" and n in cites:
            errs.append("line %d: decision %d is a source of a standing rule in %s; it stays a rule" % (k, n, SOURCES)); continue
        full = os.path.join(bucket, r["path"])
        unnamed = [t for t in ts if not os.path.isfile(full) or not names_ticket(full, t, n)]
        if unnamed:
            errs.append("line %d: the verbatim file %s names neither the key nor the number of %s" % (k, r["path"], ", ".join(unnamed))); continue
        out.append(with_kind({x: v for x, v in r.items() if x not in ("kind", "tickets")}, f[1], ts))
    if errs:
        for e in errs:
            sys.stderr.write("rulings-in-force: %s\n" % e)
        die("%d problem%s in the table; nothing applied" % (len(errs), "" if len(errs) == 1 else "s"))
    print("kinds: %d rule, %d disposition" % (sum(1 for r in out if r["kind"] == "rule"), sum(1 for r in out if r["kind"] == "disposition")))
    for r in out:
        append(r)
    print("kinds: appended %d rows (confirmed by %s)" % (len(out), who.group(1)))
    sys.exit(0)

WORKAROUND = re.compile(r"\bwork-?arounds?\b|\bfor now\b|\binstead of fix\w*|\bstop-?gap\b|\btemporar(?:y|ily)\b|\bband-?aid\b"
                        r"|\bsuspend\w*\b[^.;]{0,40}\b(?:check|gate|guard|hook)\b|\bturn\w* (?:the )?[\w-]+ (?:check|gate|guard|hook) off\b"
                        r"|\buntil\b[^.;]{0,60}\b(?:fix|fixed|fixes|repair\w*|patch\w*)\b", re.I)

def workarounds(rs):
    out = []
    for n in sorted(rs):
        r = rs[n]
        if r["status"] != "in-force" or not WORKAROUND.search(r["line"]):
            continue
        k = re.search(r"\b" + KEY + r"\b", r["line"])
        out.append((n, k.group(0) if k else "field" if re.search(r"\bfix:\s*\S", r["line"], re.I) else None, r["line"]))
    return out

if verb == "workarounds":
    rs = load()[0] or {}
    retire(rs)
    flagged = workarounds(rs)
    for n, fix, l in flagged:
        print("%d %s %s" % (n, "FIX " + fix if fix else "NOFIX", l))
    if flagged:
        print("workarounds: %d flagged, %d without a fix ticket" % (len(flagged), sum(1 for f in flagged if f[1] is None)))
    sys.exit(0)

def file_day(name):
    m = re.search(r"(?<![0-9])([0-9]{4})-([0-9]{2})-([0-9]{2})(?![0-9])", name)
    o = re.search(r"-(?:operator|chief)-([0-9]{2})-([0-9]{2})(?![0-9])", name)
    try:
        if m:
            return datetime.date(*map(int, m.groups())).isoformat()
        if o:
            now = datetime.date.fromisoformat(today())
            d = datetime.date(now.year, *map(int, o.groups()))
            return (d if d <= now else d.replace(year=now.year - 1)).isoformat()
    except ValueError:
        pass
    return datetime.datetime.fromtimestamp(os.stat(os.path.join(decisions, name)).st_mtime, datetime.timezone.utc).date().isoformat()

if verb == "report":
    known = load(True)[0] or {}
    held = {n for n, r in known.items() if not r.get("reserved")}
    moved = {}
    for r in moves():
        moved.setdefault(r["from"], []).append(r)
    by_n = {}
    for f in names():
        m = re.fullmatch(r"verbatim-decision-([0-9]+)-.*\.txt", f)
        if m:
            by_n.setdefault(int(m.group(1)), []).append((m.group(1), f))
    out, since = [], (datetime.date.fromisoformat(today()) - datetime.timedelta(days=7)).isoformat()
    for n in sorted(by_n):
        fs = by_n[n]
        if len(fs) < 2 and fs[0][0] == str(n):
            continue
        left = [f for s, f in fs if f not in {r["file"] for r in moved.get(n, [])}]
        if moved.get(n) and len(left) == 1 and all(s == str(n) for s, f in fs):
            out.append("RENUMBERED %d to %s" % (n, ", ".join(str(r["to"]) for r in moved[n])))
        else:
            out.append("CLASH %d %s" % (n, " ".join("specs/decisions/" + f for s, f in fs)))
    for n in sorted(by_n):
        if n not in held:
            out += ["UNRECORDED %d specs/decisions/%s" % (n, f) for s, f in by_n[n]
                    if f not in {r["file"] for r in moved.get(n, [])} and since <= file_day(f) <= today()]
    rs = {n: r for n, r in known.items() if not r.get("reserved")}
    retire(rs)
    out += ["NOMINATE %d by %d" % (n, m) for n, m in nominations(rs) if rs[n]["status"] == "in-force"]
    out += ["WORKAROUND %d" % n for n, fix, l in workarounds(rs) if fix is None and since <= rs[n]["date"] <= today()]
    got, posted, dups = store()
    def waiting(f):
        text = open(os.path.join(decisions, f), encoding="utf-8", errors="replace").read()
        return text.startswith("Question: ") and len([p for p in re.split(r"\n[ \t]*\n", text) if p.strip()]) < 2
    for f in names():
        m = re.fullmatch(r"verbatim-disposition-(.+)\.txt", f)
        if m and ref_key(m.group(1)) and m.group(1) not in got and not waiting(f):
            out.append("UNDISPOSED %s" % m.group(1))
    out += ["UNPOSTED %s" % r for r in sorted(got) if r not in posted]
    out += ["NOFILE %s %s" % (r, got[r]["path"]) for r in sorted(got) if not os.path.isfile(os.path.join(bucket, got[r]["path"]))]
    out += ["DUPLICATE %s" % r for r in sorted(set(dups))]
    for l in out:
        print(l)
    if out:
        print("report: %d problem%s" % (len(out), "" if len(out) == 1 else "s"))
    sys.exit(0)

rows, hist = load()

def cutoff(days):
    now = os.environ.get("RULINGS_IN_FORCE_TODAY") or datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%d")
    if not re.fullmatch(r"[0-9]{4}-[0-9]{2}-[0-9]{2}", now):
        die("RULINGS_IN_FORCE_TODAY must be YYYY-MM-DD", 2)
    return (datetime.date.fromisoformat(now) - datetime.timedelta(days=days)).isoformat()

def topic_of(r):
    return r.get("topic")

if rows is not None:
    retire(rows)
if verb == "find":
    if dticket:
        if not re.fullmatch(KEY, dticket):
            die("--ticket must be a ticket key (KEY-<n>)", 2)
        closed, hits = closed_keys(), []
        for n, r in (rows or {}).items():
            if r.get("kind") == "disposition" and dticket in r["tickets"]:
                hits.append((r["date"], "%d %s %s %s (verbatim %s)" % (n, r["date"], r["status"], r["line"], r["path"])))
        for d_ref, r in store()[0].items():
            if ref_key(d_ref) == dticket and not os.path.isfile(os.path.join(bucket, r["path"])):
                sys.stderr.write("NOFILE %s %s\n" % (d_ref, r["path"]))
            elif ref_key(d_ref) == dticket:
                d = REF.fullmatch(d_ref).group(2)
                hits.append((d, "%s %s %s %s (verbatim %s)" % (d_ref, d, "done" if dticket in closed else "in-force", r["line"], r["path"])))
        for op in sorted(glob.glob(os.path.join(bucket, "release", "*", "operator.jsonl"))):
            for raw in open(op, encoding="utf-8", errors="replace"):
                try:
                    o = json.loads(raw)
                    g = o.get("go")
                    if (o.get("kind") == "decision" and re.fullmatch(r"tg-[0-9]+", str(o.get("decision", ""))) and o.get("keys") == [dticket]
                            and o.get("op") == "remove" and type(g) is dict and set(g) == TG_GO and g["answer"] == "move-out"
                            and type(g["update"]) is int and o["decision"] == "tg-%d" % g["update"] and type(g["message_id"]) is int
                            and all(type(g[f]) is str and g[f] for f in ("ts", "asked", "code"))
                            and all(type(x) is str and re.fullmatch(r"[0-9a-f]{64}", x) for x in (g["request_sha256"], o.get("mac"), o.get("prev")))):
                        hits.append((o["ts"][:10], "%s %s GO %s %s (%s %s)" % (o["decision"], o["ts"][:10], o["go"]["answer"], o["from_v"], os.path.relpath(op, bucket), o["id"])))
                except (ValueError, KeyError, TypeError, AttributeError):
                    continue
        for d, h in sorted(hits, key=lambda x: x[0], reverse=True):
            print(h)
        if not hits:
            print("%s: no disposition recorded" % dticket)
        sys.exit(0 if hits else 1)
    if rows is None:
        die("no ledger at %s under %s" % (LEDGER, bucket), 2)
    hits = [n for n in sorted(rows, reverse=True) if str(n) == word or word.lower() in rows[n]["line"].lower()]
    for n in hits:
        r = rows[n]
        print("%d %s %s %s (verbatim %s)" % (n, r["date"], r["status"], r["line"], r["path"]))
    num = int(word) if re.fullmatch(r"[0-9]+", word) else None
    if num is not None and num not in rows:
        mark = (load(True)[0] or {}).get(num, {})
        files = verbatim_files(num)
        if mark.get("reserved"):
            print("%d: reserved %s, no ruling recorded" % (num, mark["date"]))
        elif files:
            print("%d: not indexed, status unknown (verbatim %s)" % (num, " ".join(files)))
        else:
            print("%s: not indexed, status unknown" % word)
    elif not hits:
        print("%s: not indexed, status unknown" % word)
    for r in moves():
        if r["from"] == num:
            print("%d: %s is now decision %d" % (num, r["file"], r["to"]))
    sys.exit(0 if hits else 1)

NOTE = re.compile(r"^Full original text")
PARA = "Rulings in force ("
OLD_ROW = re.compile(r"^IN FORCE ([0-9]+), ")
G_HEAD = re.compile(r"^Rulings in force \(([0-9]+); left out: ([0-9]+) done, ([0-9]+) superseded, ([0-9]+) dispositions \(find --ticket\), ([0-9]+) rules (?:older than [0-9]+ days or )?past the line cap \(find\); year ([0-9]{4}) unless a head shows one\):$")
LINES = 40
G_GROUP = re.compile(r"^([0-9]{2}-[0-9]{2}|[0-9]{4}-[0-9]{2}-[0-9]{2}) ([A-Z]{2})( copied)?:$")
G_ROW = re.compile(r"^([0-9]+) (\S.*)$")
OTHERS = "Other verbatim paths:"
STANDING = "Standing rules:"
OLDER = "Older in force: "
G_FOLD = re.compile(r"^(" + TOPIC + r"): (.+) \(rulings ([0-9]+(?:, [0-9]+)+)\)$")
CUT_FOLD = re.compile(r"^(" + TOPIC + r"): (.+) \(rulings ([0-9]+(?:, [0-9]+)*)(?:\)| …)$")
CUT_TOPIC = re.compile(r"^(" + TOPIC + r"): (.+?)(?: …)?$")
DISPO_HEAD = re.compile(r"\bdisposition (" + REF.pattern + r")(?![A-Za-z0-9-])")
G_OTHER = re.compile(r"^([0-9]+) ([0-9]{4}-[0-9]{2}-[0-9]{2}) (.+) \(verbatim ([^ ()]+)\)$")
SHIFT = re.compile(r"specs/decisions/verbatim-decision-([0-9]+)-operator-([0-9]{2}-[0-9]{2})-([A-Z]{2})(-copied)?\.txt")
VID = re.compile(r"specs/decisions/verbatim-decision-(.+)\.txt")
HEAD = re.compile(r"^(?:OPERATOR|CHIEF)(?:[^:(]|(?<=\d):(?=\d))*(?:, decisions? \d[\d, ]*)?(?: \((?:carry|standing|not marked binding)\))?: ")
LISTP = re.compile(r"\bdecisions?\s+(\d+(?:\s*(?:,\s*and|,|and|to|-|–)\s*\d+)*)", re.I)
RAW = re.compile(r"^((?:OPERATOR|CHIEF)[^(]*?) \(([^()]*(?:\{[^{}]*\}[^()]*)*)\)[.:]?\s*(.*)$")
AFTER = re.compile(r"^, (decisions? [0-9][0-9, andto–-]*?) \(")

def numbers(head):
    out = []
    for m in LISTP.finditer(head):
        toks, i = re.findall(r"\d+|to|-|–", m.group(1)), 0
        while i < len(toks):
            if toks[i].isdigit():
                if i + 2 < len(toks) and toks[i + 1] in ("to", "-", "–") and toks[i + 2].isdigit():
                    if not 0 <= int(toks[i + 2]) - int(toks[i]) <= 50:
                        return None
                    out += range(int(toks[i]), int(toks[i + 2]) + 1); i += 3; continue
                out.append(int(toks[i]))
            i += 1
    return out

def companions(note_line):
    paths = re.findall(r"specs/decisions/chief-direction-[A-Za-z0-9._-]+\.md", note_line)
    units = []
    for rel in paths:
        try:
            text = open(os.path.join(bucket, rel), encoding="utf-8").read()
        except OSError:
            continue
        for blk in text.split("\n\n"):
            us = [b.strip() for b in blk.split("\n") if b.strip() and not b.startswith("# Current direction, full text")]
            m = RAW.match(us[0]) if us else None
            a, b = (numbers(m.group(1)), numbers(m.group(2))) if m else (None, None)
            after = AFTER.match(m.group(3)) if m else None
            c = numbers(after.group(1)) if after else []
            if a is not None and b is not None and c is not None:
                units.append((m.group(1), a + b + c, " / ".join(us)))
    return paths, units

def own_numbers(l, h, units):
    probe = l[h.end():].rstrip()
    probe = (probe[:-2] if probe.endswith(" …") else probe)[:24].rstrip()
    cited = set(numbers(h.group(0)) or [])
    own = {tuple(n) for who, n, text in units
           if l.startswith(who) and l[len(who):len(who) + 1] in (",", ":", " ") and set(n) <= cited and probe and probe in text}
    shift = re.match(r"OPERATOR ([0-9]{2}-[0-9]{2}) ([A-Z]{2})[ ,:]", l)
    if not own and shift and len(cited) == 1:
        n = next(iter(cited))
        p = rows[n]["path"] if n in rows else ""
        return [n] if p in l and p.endswith("-%s-%s.txt" % shift.groups()) else []
    return list(own.pop()) if len(own) == 1 else []

def plan(src):
    note_at = next((i for i, l in enumerate(src) if NOTE.match(l)), None)
    paths, units = companions(src[note_at]) if note_at is not None else ([], [])
    inpara, label, i = set(), {}, 0
    while i < len(src):
        if not src[i].startswith(PARA):
            i += 1; continue
        cur = None
        while i < len(src) and src[i].strip():
            inpara.add(i)
            g = G_GROUP.match(src[i])
            cur = src[i][:-1] if g or src[i] in (OTHERS, STANDING) else cur
            label[i] = cur
            i += 1
    def headed(j):
        l = src[j]
        return (l.startswith(("OPERATOR ", "CHIEF ", "IN FORCE ", ">", PARA)) or bool(NOTE.match(l)) or bool(G_GROUP.match(l))
                or l in (OTHERS, STANDING) or (j in inpara and bool(G_ROW.match(l) or G_FOLD.match(l))))
    def reads(n, t):
        t = t.rstrip()
        t = t[:-1].rstrip() if t.endswith("…") else t
        return bool(t) and any(x.startswith(t) for x in hist.get(n, ()))
    topics = {}
    for n, r in rows.items():
        if topic_of(r):
            topics.setdefault(topic_of(r), []).append(n)
    def index_text(l):
        f = CUT_FOLD.match(l)
        if f:
            ids = [int(x) for x in f.group(3).split(", ")]
            return all(n in hist for n in ids) and reads(ids[0], f.group(2))
        m = G_ROW.match(l)
        if m:
            o = G_OTHER.match(l)
            return reads(int(m.group(1)), o.group(3) if o else m.group(2))
        c = CUT_TOPIC.match(l)
        return bool(c) and any(reads(n, c.group(2)) for n in topics.get(c.group(1), []))
    disposed = store()[0]
    drop, rewrite, keep_units, i = set(), {}, [], 0
    while i < len(src):
        l = src[i]
        if i == note_at:
            i += 1; continue
        if i in inpara and (l.startswith((PARA, OLDER)) or G_GROUP.match(l) or l in (OTHERS, STANDING)):
            drop.add(i); i += 1; continue
        f = G_FOLD.match(l) if i in inpara and label.get(i) == "Standing rules" else None
        if f:
            ids = [int(x) for x in f.group(3).split(", ")]
            if not all(n in hist for n in ids):
                rewrite[i] = label[i] + " " + l
            elif reads(ids[0], f.group(2)):
                drop.add(i)
            i += 1; continue
        m = G_ROW.match(l) if i in inpara else None
        if m:
            n, o = int(m.group(1)), G_OTHER.match(l)
            if n in hist:
                if reads(n, o.group(3) if o else m.group(2)):
                    drop.add(i)
            elif label.get(i):
                rewrite[i] = label[i] + " " + l
            i += 1; continue
        m = OLD_ROW.match(l)
        if m:
            if int(m.group(1)) in rows: drop.add(i)
            i += 1; continue
        if not l.startswith(("OPERATOR ", "CHIEF ")):
            if index_text(l):
                drop.add(i)
            i += 1; continue
        j = i + 1
        while j < len(src) and src[j].strip() and not headed(j):
            j += 1
        h = HEAD.match(l)
        nums = own_numbers(l, h, units) if h else []
        ref = DISPO_HEAD.search(h.group(0)) if h else None
        cited = numbers(h.group(0)) if ref else None
        if (ref and ref.group(1) in disposed and cited is not None and all(n in rows for n in cited)) or (nums and all(n in rows for n in nums)):
            drop.update(range(i, j))
        else:
            keep_units.append(range(i, j))
        i = j
    return note_at, paths, drop, rewrite, keep_units

def collapse(ls):
    out = []
    for l in ls:
        if l.strip() or (out and out[-1].strip()):
            out.append(l)
    return out

live = sorted(n for n, r in (rows or {}).items() if r["status"] == "in-force")
rules = [n for n in live if rows[n].get("kind") != "disposition"]
year = max((rows[n]["date"] for n in live), default=max((r["date"] for r in (rows or {}).values()), default=time.strftime("%Y")))[:4]

def counts():
    st = [r["status"] for r in rows.values()]
    return len(live), st.count("done"), sum(1 for s in st if s.startswith("superseded-by")), len(live) - len(rules)

def cut(t, cap):
    b = t.encode()
    if len(b) <= cap:
        return t
    c = b[:cap].decode("utf-8", "ignore")
    if b[cap:cap + 1] != b" " and " " in c:
        s = c.rsplit(" ", 1)[0]
        if len(s.encode()) >= cap // 2:
            c = s
    c = c.rstrip(",;: ")
    mid = len(c) < len(t) and not (t[len(c)].isspace() or t[len(c)] in ",;:")
    if len(c.split()) - mid < 6:
        six = re.match(r"\s*(?:\S+\s+){5}\S+", t)
        c = six.group(0).rstrip(",;: ") if six else t
    return c

def problems(blk, before_src, nofile):
    L, off = blk, 0
    if L and L[0] == "## Current direction":
        L, off = L[1:], 1
    out, named, older_head = [], {}, None
    def row(n, shown_date, derived, reading, folded=None):
        named[n] = named.get(n, 0) + 1
        if named[n] > 1:
            return
        if n not in rules:
            out.append("EXTRA %d" % n); return
        r = rows[n]
        if folded is not None and topic_of(r) != folded:
            out.append("TOPIC %d %s" % (n, folded))
        if folded is None and shown_date != r["date"]:
            out.append("DATE %d %s %s" % (n, shown_date, r["date"]))
        if folded is None and derived != r["path"]:
            out.append("PATH %d %s %s" % (n, derived, r["path"]))
        if reading is not None and (not reading or not r["line"].startswith(reading)):
            out.append("READING %d" % n)
    for start in [i for i, l in enumerate(L) if G_HEAD.match(l)]:
        hm = G_HEAD.match(L[start])
        for name, shown, want in zip(("in-force", "done", "superseded", "dispositions"), hm.groups()[:4], counts()):
            if int(shown) != want:
                out.append("COUNT %s %s %d" % (name, shown, want))
        hyear, mode, i = hm.group(6), None, start + 1
        if older_head is None:
            older_head = int(hm.group(5))
        while i < len(L) and L[i].strip():
            l = L[i]
            g, r, o = G_GROUP.match(l), G_ROW.match(l), G_OTHER.match(l)
            if g:
                mode = g
            elif l == OTHERS:
                mode = "other"
            elif l == STANDING:
                mode = "fold"
            elif mode == "fold" and G_FOLD.match(l):
                fm = G_FOLD.match(l)
                ids = [int(x) for x in fm.group(3).split(", ")]
                for k, n in enumerate(ids):
                    row(n, None, None, fm.group(2) if k == 0 else None, fm.group(1))
            elif mode == "other" and o:
                s = o.group(4)
                row(int(o.group(1)), o.group(2), s if "/" in s else "specs/decisions/verbatim-decision-%s.txt" % s, o.group(3))
            elif mode not in (None, "other", "fold") and r:
                d = mode.group(1) if len(mode.group(1)) == 10 else hyear + "-" + mode.group(1)
                row(int(r.group(1)), d, "specs/decisions/verbatim-decision-%s-operator-%s-%s%s.txt" % (r.group(1), d[5:], mode.group(2), "-copied" if mode.group(3) else ""), r.group(2))
            else:
                out.append("GRAMMAR %d" % (i + 1 + off))
            i += 1
    unnamed = [n for n in sorted(rules, reverse=True) if n not in named]
    if older_head is None:
        out += ["MISSING %d" % n for n in unnamed]
    elif older_head != len(unnamed):
        out.append("COUNT older %d %d" % (older_head, len(unnamed)))
    out += ["TWICE %d" % n for n in sorted(named, reverse=True) if named[n] > 1]
    if nofile:
        out += ["NOFILE %d %s" % (n, rows[n]["path"]) for n in sorted(live, reverse=True) if not os.path.isfile(os.path.join(bucket, rows[n]["path"]))]
    if before_src is not None:
        if before_src and before_src[0] == "## Current direction":
            before_src = before_src[1:]
        have = set(L)
        for u in plan(before_src)[4]:
            out += ["LOST %s" % before_src[k].encode()[:60].decode("utf-8", "ignore") for k in u if before_src[k] not in have]
    return out, len(named)

if verb == "check":
    if rows is None:
        die("no ledger at %s under %s" % (LEDGER, bucket), 2)
    text = sys.stdin.read()
    blk = text.split("\n")
    if blk[0] == "## Current direction":
        text = text.split("\n", 1)[1] if "\n" in text else ""
    bsrc = open(before, encoding="utf-8").read().split("\n") if before else None
    probs, named = problems(blk, bsrc, True)
    size = len(text.encode())
    for p in probs:
        print(p)
    print("check: %s in-force=%d named=%d bytes=%d budget=%d" % ("FAIL" if probs else "ok", len(live), named, size, budget))
    sys.exit(1 if probs else 5 if size > budget else 0)

fault = os.environ.get("RULINGS_IN_FORCE_FAULT")
block = sys.stdin.read()
src = block.split("\n")
if rows is None or not any(NOTE.match(l) for l in src):
    if fault is not None:
        die("RULINGS_IN_FORCE_FAULT is set: the render fails closed", 4)
    sys.stdout.write(block)
    sys.exit(0)
note_at, paths, drop, rewrite, keep_units = plan(src)

lead = [rewrite.get(i, l) for i, l in enumerate(src[:note_at]) if i not in drop]
after = [rewrite.get(i, l) for i, l in enumerate(src) if i > note_at and i not in drop]
while after and not after[0].strip(): after.pop(0)
rest = collapse(after)

by_topic = {}
for n in rules:
    t = topic_of(rows[n])
    if t:
        by_topic.setdefault(t, []).append(n)
folds = {t: sorted(ids, reverse=True) for t, ids in by_topic.items() if len(ids) > 1}
any_fold = {n for ids in folds.values() for n in ids}
used, fold_order = 1, []
for t in sorted(folds, key=lambda t: folds[t][0], reverse=True):
    if used + (1 if fold_order else 2) > LINES:
        break
    used += 1 if fold_order else 2
    fold_order.append(t)
folds = {t: folds[t] for t in fold_order}
folded = {n for ids in folds.values() for n in ids}
def group_of(n):
    r = rows[n]
    m = SHIFT.fullmatch(r["path"])
    return (r["date"], m.group(3), bool(m.group(4))) if m and int(m.group(1)) == n and m.group(2) == r["date"][5:] else None
groups, others = {}, []
for n in sorted((n for n in rules if n not in any_fold and (not recent or rows[n]["date"] >= cutoff(int(recent)))),
                key=lambda n: (rows[n]["date"], n), reverse=True):
    k = group_of(n)
    new = (k not in groups) if k else not others
    if used + 1 + new > LINES:
        break
    used += 1 + new
    if k:
        groups.setdefault(k, []).append(n)
    else:
        others.append(n)
shown = [n for ids in groups.values() for n in ids] + others
older = len(rules) - len(folded) - len(shown)
span = "older than %s days or past the line cap" % recent if recent else "past the line cap"
order = sorted(groups, key=lambda k: (k[0], k[1], not k[2]), reverse=True)
def short(n):
    v = VID.fullmatch(rows[n]["path"])
    return v.group(1) if v else rows[n]["path"]
def index(cap):
    out = ["Rulings in force (%d; left out: %d done, %d superseded, %d dispositions (find --ticket), %d rules %s (find); year %s unless a head shows one):" % (counts() + (older, span, year))]
    if folds:
        out.append(STANDING)
        out += ["%s: %s (rulings %s)" % (t, cut(rows[folds[t][0]]["line"], WIDTH), ", ".join(str(n) for n in folds[t])) for t in fold_order]
    for k in order:
        out.append("%s %s%s:" % (k[0][5:] if k[0][:4] == year else k[0], k[1], " copied" if k[2] else ""))
        out += ["%d %s" % (n, cut(rows[n]["line"], cap)) for n in sorted(groups[k], reverse=True)]
    if others:
        out.append(OTHERS)
    for n in others:
        head, tail = "%d %s " % (n, rows[n]["date"]), " (verbatim %s)" % short(n)
        room = WIDTH - len(head.encode()) - len(tail.encode())
        out.append(head + cut(rows[n]["line"], min(cap, max(room, FLOOR))) + tail)
    return out
def size(ls):
    return sum(len(l.encode()) + 1 for l in ls)
gframe = max((len(str(n)) + 1 for k in order for n in groups[k]), default=0)
top = min(max((len(rows[n]["line"].encode()) for n in shown), default=FLOOR), WIDTH - gframe)
cap = FLOOR
while cap < top and size(index(cap + 1)) <= budget - RESERVE:
    cap += 1

left = any(l.startswith(("OPERATOR ", "CHIEF ")) for l in lead + rest)
note = ("Full original text of every ruling, byte for byte, is in %d file%s under the bucket (%s). Rulings in force come first, one line each from the ledger %s under a <MM-DD> <shift> head: before you act on one, read its verbatim file, specs/decisions/verbatim-decision-<id>-operator-<MM-DD>-<shift>.txt (-copied.txt under a head marked copied; under Other verbatim paths, verbatim-decision-<short id>.txt). Each reading is the start of its ledger line, possibly all of it; the whole line: rulings-in-force.sh find --bucket <bucket> <id or word>, or jq -c \x27select(.id == <id>)\x27 %s | tail -n 1." % (len(paths), "" if len(paths) == 1 else "s", " ".join(paths), LEDGER, LEDGER)
    + (" The head counts the rules in force this index does not name, %s: each stays in force. Before you act on a topic, run rulings-in-force.sh find --bucket <bucket> <id or word> on it, then read its verbatim file." % span if older else "")
    + (" A disposition (an approval or placement for named tickets) is never listed here: rulings-in-force.sh find --bucket <bucket> --ticket <KEY> prints what binds a ticket." if counts()[3] else "")
    + (" Under Standing rules, one line folds the rulings on one topic: the reading is the newest ruling\x27s, then the ids it folds, newest first; find each id before you act on it." if folds else "")
    + (" The OPERATOR and CHIEF lines outside that index are rulings the ledger does not hold yet, as one-line readings: READ ALL OF those files in your first turn, in the same batch as this document. Each such line, with the lines directly under it, is BINDING unless it says otherwise; any other line is context, not a ruling." if left else " Every ruling the block held is in that index, counted in its head, or a disposition find --ticket prints; any other line is context, not a ruling."))
out = lead + [note, ""] + index(cap) + [""] + rest

if fault is not None:
    kind, _, arg = fault.partition(":")
    if kind == "drop-row":
        out = [l for l in out if not l.startswith(arg + " ")]
    elif kind == "lose-line":
        hit = next((i for i, l in enumerate(out) if l.startswith(arg)), None)
        if hit is not None:
            del out[hit]
probs = problems(out, src, False)[0]
at = next((i for i, l in enumerate(out) if NOTE.match(l)), None)
end = next((i for i in range((at or 0) + 2, len(out)) if not out[i].strip()), len(out)) if at is not None else None
if at is None or out[:at] != lead:
    probs.append("CHANGED %d" % (next((i for i, (a, b) in enumerate(zip(out, lead)) if a != b), min(len(out), len(lead))) + 1))
elif out[end + 1:] != rest:
    got = out[end + 1:]
    probs.append("CHANGED %d" % (end + 2 + next((i for i, (a, b) in enumerate(zip(got, rest)) if a != b), min(len(got), len(rest)))))
if probs or fault is not None:
    for p in probs:
        sys.stderr.write(p + "\n")
    die("the rendered block failed its self-check%s; printed nothing" % (" (RULINGS_IN_FORCE_FAULT is set)" if fault is not None else ""), 4)
for n in live:
    if not os.path.isfile(os.path.join(bucket, rows[n]["path"])):
        sys.stderr.write("NOFILE %d %s\n" % (n, rows[n]["path"]))
text = "\n".join(out)
if len(text.encode()) > budget:
    sys.stderr.write("rulings-in-force: the block is %d bytes, over its %d-byte budget (reserve %d, reading cap %d)\n" % (len(text.encode()), budget, RESERVE, cap))
if size(index(cap)) > budget - RESERVE:
    sys.stderr.write("rulings-in-force: the index paragraph is %d bytes, over the %d bytes the budget leaves it; no reading is cut below six words\n" % (size(index(cap)), budget - RESERVE))
sys.stdout.write(text)
' "$verb" "$bucket" "$id" "$status" "$date" "$line" "$path" "${CHIEF_DIRECTION_BUDGET_BYTES:-12000}" "$before" "$word" "$topic" "$recent" "$kind" "$tickets" "$file" "$replaces" "$mirror" "$key" "$label" "$words" "$ref" "$repost" "$ticket" "$propose" "$kapply"
