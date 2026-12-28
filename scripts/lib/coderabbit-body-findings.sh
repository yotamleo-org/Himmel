#!/usr/bin/env bash
# coderabbit-body-findings.sh — reads CodeRabbit's REVIEW-BODY findings for a head SHA
#
# WHY THIS EXISTS — S1, the shape the thread gates cannot see:
# review-merge-gate.sh and coderabbit-signal.sh both gate
# on evidence with its own GraphQL/REST identity: unresolved review THREADS,
# and the commit STATUS. Neither of those surfaces sees findings CodeRabbit
# posts only inside the review BODY's collapsible sections — "Outside diff
# range comments" (findings on lines outside the diff hunk, which CodeRabbit
# cannot anchor as an inline thread at all) and "Nitpick comments" (posted
# inline as regular threads in the same PR-review call, but bucketed into a
# lower-severity section rather than surfaced as a blocking thread). A merge
# gate that only counts unresolved threads is blind to outside-diff findings
# by construction — there is no thread for them to unresolve. That gap is
# what this reader closes: it parses the review BODY TEXT itself, the only
# place these findings are recorded.
# - "outside diff range" findings are real, un-actioned
#     defects the thread gate never saw. Callers treat outside>0 as BLOCKING
#     UNLESS every one carries an adjudicated disposition in the CR ledger at
# this exact head (cr_body_outside_findings below lists them
#     per finding; review-ledger-evidence.sh's cr_ledger_outside_dispositioned is
#     the reader). Undispositioned, they still block.
# - "nitpick" findings are lower-severity by CodeRabbit's own
#     classification. Callers treat nitpick>0 as SURFACED / non-blocking
#     (report it, do not deny the merge on it alone).
#
# IDENTITY (same rationale as coderabbit-signal.sh): match the review's
# AUTHOR by `.user.id`, never by login. `coderabbitai` (no `[bot]` suffix) is
# a bare-login match that has nearly missed findings twice before — logins
# are mutable and spoofable, the numeric id is not. `.user.id == 136622811`
# is coderabbitai[bot]; anything else is not CodeRabbit, full stop, even if
# the body text is byte-identical (see the identity test case in the paired
# suite).
#
# EMOJI TOLERANCE: CodeRabbit prefixes each section heading with an emoji
# ("⚠️ Outside diff range comments (2)", "🧹 Nitpick comments (1)") that is
# not guaranteed stable across CodeRabbit releases. The match patterns below
# anchor on the WORD, not the emoji, and tolerate an emoji/whitespace prefix
# in front of it by simply never requiring one.
#
# THE TRI-STATE RC CONTRACT — the whole point of this file existing as a
# reader rather than a one-off grep: CodeRabbit's body format is UNVERSIONED
# prose, not a schema. A wording change ("Outside-diff comments", a renamed
# section, a dropped count) would make the count regex below silently stop
# matching — and a silent 0 reads exactly like "CodeRabbit found nothing",
# which is a false ALLOW on the blocking path. So this reader
# distinguishes two very different kinds of "cannot certify":
#   rc 1 — INFRASTRUCTURE cannot-evaluate: the `gh api` query itself failed,
#     or the payload is not the JSON array shape this endpoint always
#     returns. There is no information here at all — the same fail-closed
#     contract as cr-signal's "paged" state.
#   rc 2 — an ANTI-DRIFT CANARY fired: the query succeeded and the body is
#     right there, but the parser could not make sense of it — POSITIVE
#     evidence of an unparseable finding, not an absence of one. Two
#     independent canaries both land here:
#     1. The chosen head-review body contains the literal phrase (e.g.
#        "Outside diff") but the count regex does NOT match a `(N)` on it ->
#        format drifted out from under the count regex.
#     2. `markers>0` (i.e. CodeRabbit's own `cr-comment:v1:<id>` markers are
#        present in the chosen body) while EVERY section count parsed to 0 ->
#        CodeRabbit said something, this reader parsed nothing: drift, not an
#        empty review.
# Callers must not treat EITHER rc 1 or rc 2 as green — the two-way split
# exists so a caller can apply a different fail posture to "the query broke"
# (rc 1) than to "CodeRabbit said something the parser could not count"
# (rc 2): see check-ci.sh (fails closed on both, identically) and
# review-merge-gate.sh (fails OPEN on rc 1, BLOCKS on rc 2 — spec §4).
#
# WHAT COUNTS AS "AT HEAD": a review's `.commit_id` is the SHA it reviewed.
# outside/nitpick/additional/markers are derived from the LATEST SUBSTANTIVE
# review at the CALLER's head SHA — NOT summed across every head review.
# `head_reviews` still counts ALL bot reviews at the head
# (callers rely on head_reviews==0 meaning "no review at head yet"). Reviews
# at any OTHER commit_id (a prior head, before a force-push or fixup) feed
# only `prior_outside` — enough for a caller to apply the
# addendum A2 "stale head" rule (prior_outside>0 with head_reviews==0 ⇒
# cannot certify — an older head had unaddressed outside-diff findings, but
# no review exists yet at the current head) without this reader making that
# policy call itself.
#
# WHY LATEST-SUBSTANTIVE-WINS — not a sum, and not naive latest-wins.
# The old derivation SUMMED outside/nitpick/additional/markers
# across every review at the head. A sum is monotonically non-decreasing at a
# fixed head SHA, so once a finding enters it a later, cleaner review can never
# clear it — a disproved finding BLOCKS forever unless the head moves. That is
# a false-BLOCK, which this project's Phase 0 exit criterion forbids by name
# alongside false-green. Two measurements settled the shape of the fix:
#   1. Sibling splits do not happen. A census over 60 PRs (16 head-groups with
#      >=2 reviews at one head) found ZERO groups where two reviews at the same
#      head both carry a nonzero section count, and zero where the sum exceeded
#      the max — a synthetic split pushed through the classifier was reported
#      correctly, so the zero is a measurement, not a blind instrument. The
#      sum is therefore never load-bearing: dropping it loses no finding.
#   2. But naive "latest review wins" is UNSAFE. On PR #1583 at head 0b464884
#      the two bot reviews were a substantive one (outside=1) followed by a
#      LATER review with an EMPTY body. A plain latest-wins would read the
#      empty body and report outside=0 — a false-GREEN produced by an empty
#      payload, the worst outcome (a silent 0 reads exactly like "CodeRabbit
# found nothing", a false ALLOW on the blocking path).
# So: SUBSTANTIVE = the body is non-empty after trimming whitespace (a review
# object with no body is skipped). LATEST = greatest `.submitted_at`, ties
# broken by greatest `.id` (both present on every review in this payload).
# outside/nitpick/additional/markers come from that ONE review, and the
# anti-drift canaries below are scoped to it too — a stale drifted body at an
# old-but-same-head review is the identical defect shape and must not block
# forever either. If there are head reviews but NONE is substantive (all empty
# bodies), the counts are reported as 0 with a stderr note (NOT silently
# green); the existing markers>0/all-zero canary still governs. prior_outside
# stays a SUM across non-head commits and is untouched. Zero reviews AT HEAD
# is not an error: it is reported (all head counts 0, rc 0) with a stderr
# note, and left to the caller to combine with prior_outside / cr-signal.
#
# cr_body_findings <owner> <name> <pr-number> <head-sha>
#   stdout (rc 0): one line —
#     outside=<n> nitpick=<n> additional=<n> prior_outside=<n> markers=<n> head_reviews=<n> substantive=<n>
#   `head_reviews` counts EVERY bot review at the head; `substantive` counts
#   only those with a non-empty body. A caller asking "did the review I
#   requested actually arrive?" must read `substantive` — CodeRabbit posts
#   empty review objects on incremental passes, so head_reviews>0 alone is
# satisfied by a review that says nothing.
#   rc 0 = determined (incl. zero head reviews); rc 1 = INFRASTRUCTURE
#   cannot-evaluate (query failure, non-array payload); rc 2 = an anti-drift
#   canary fired (positive evidence of an unparseable finding).
#
# Env:
#   CR_BOT_USER_ID   creator/author id to trust (default 136622811, via
#                    cr_signal_bot_id — shared with coderabbit-signal.sh so every
#                    gate agrees on what "CodeRabbit" means by construction).
#   GH_CMD           gh override (test seam, matches coderabbit-signal.sh / review-merge-gate.sh)
#
# Sourceable from hooks and scripts: uses only `return`, never `exit`; does
# not toggle set -e. Each jq command substitution is set -e-safe with a
# trailing `|| true` inside the subshell, matching review-merge-gate.sh, so a
# `set -e` caller never aborts on a parse failure. bash 3.2-safe (no
# mapfile/assoc arrays).

_cbf_gh() { "${GH_CMD:-gh}" "$@"; }

# shellcheck source=scripts/lib/coderabbit-signal.sh
# shellcheck disable=SC1091  # sourced at runtime; checked standalone by pre-commit
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/coderabbit-signal.sh"

# shellcheck disable=SC2016  # this is a jq program, not a shell variable
_CBF_JQ_DEFS='
def outside_re: "[Oo]utside (?:diff range comments?|the diff) [(]([0-9]+)[)]";
def nitpick_re: "[Nn]itpick comments? [(]([0-9]+)[)]";
def additional_re: "[Aa]dditional comments? [(]([0-9]+)[)]";
def marker_re: "cr-comment:v1:[A-Za-z0-9]+";
def loose_outside_re: "[Oo]utside (?:diff|the diff)";
def loose_nitpick_re: "[Nn]itpick comments?";
def loose_additional_re: "[Aa]dditional comments?";
def sum_matches(re):
  ( [ scan(re) ] | map( (if type=="array" then .[0] else . end) | tonumber ) | add ) // 0;
def count_matches(re):
  ( [ scan(re) ] | length );
def fu_hdr_re: "(?m)^#+[ ]+Follow-up Comments[ ]*$";
def fu_badge_re: "<summary><sub><picture>";
def fu_od_re: "<summary><sub><picture>(?:(?!</picture>)[^\n])*alt=\"Outside diff\"";
def fu_nit_re: "<summary><sub><picture>(?:(?!</picture>)[^\n])*alt=\"Nitpick\"";
def fu_known_n: count_matches(fu_od_re) + count_matches(fu_nit_re);
def sev_of($t): if ($t|test("Critical")) then "crit" elif ($t|test("Major")) then "imp" elif ($t|test("Minor|Trivial")) then "sug" else "imp" end;
def afl_tag_re: "<!-- actionable-findings-layout:";
def afl_v1_re: "<!-- actionable-findings-layout:v1 -->";
def afl_hdr_line_re: "(?m)^[#]+[ ]+Actionable comments[ ]*$";
def afl_hdr_any_re: "(?m)^[#]+[ ]+Actionable comments(?:[^A-Za-z]|$)";
def is_afl: test(afl_tag_re) or test(afl_hdr_any_re);
def afl_sec_re: "^[ ]*(?:<details>[ ]*)?<summary><sub><picture>(?:(?!</picture>)[^\n])*alt=\"(?<sev>Critical|Major|Minor|Trivial|Nitpick|Outside diff)\"(?:(?!</picture>)[^\n])*</picture></sub>[ ]+(?<n>[0-9]+)</summary>[ ]*$";
def afl_footer_re: "^[ ]*(?:---+[ ]*$|<h6>)|Prompt to fix all issues";
def afl_inline_re: "^[ ]*<li><!-- actionable-inline:[0-9a-f]+ -->";
def afl_arch_start_re: "^[ ]*<li><!-- actionable-architecture-row:start -->";
def afl_arch_end_re: "<!-- actionable-architecture-row:end -->[ ]*</li>[ ]*$";
def afl_body_start_re: "^[ ]*<li>[ ]*<div>[ ]*<strong>(?<t>.*?)</strong>[ ]*</div>";
def afl_loc_re: "<div><code>(?<f>[^<]+)</code>,[ ]*lines?[ ]*<code>(?<l>[0-9]+(?:(?:[-\u2013]|&ndash;|&#8211;|&#[xX]2013;)[0-9]+)?)</code>";
def afl_item_marker_re: "<!-- cr-comment:v1:[A-Za-z0-9]+ -->";
def afl_unesc:
  gsub("&apos;|&#0*39;|&#[xX]0*27;"; "\u0027")
  | gsub("&quot;|&#0*34;|&#[xX]0*22;"; "\"")
  | gsub("&gt;|&#0*62;|&#[xX]0*3[eE];"; ">")
  | gsub("&lt;|&#0*60;|&#[xX]0*3[cC];"; "<")
  | gsub("&amp;|&#0*38;|&#[xX]0*26;"; "&");
def afl_clean_title:
  gsub("<[^>]+>"; "") | afl_unesc | gsub("\\s+"; " ") | sub("^ "; "") | sub(" $"; "");
def afl_flat_hdr_re: "^\\*\\*(?<n>[0-9]+) actionable comments? inline\\*\\*(?<rest>.*)$";
def afl_flat_badge_re: "<sub><picture>(?:(?!</picture>)[^\n])*alt=\"(?<s>[A-Za-z ]+)\"(?:(?!</picture>)[^\n])*</picture></sub>[ ]+(?<c>[0-9]+)";
def afl_flat_sec_re: "^###[ ]+(?<t>.+?)[ ]+[(](?<n>[0-9]+)[)][ ]*$";
def afl_flat_inline_re: "^[ ]*<!-- actionable-inline:[0-9a-f]+ -->[ ]*$";
def afl_flat_arch_start_re: "^[ ]*<!-- actionable-architecture-row:start -->[ ]*$";
def afl_flat_arch_end_re: "^[ ]*<!-- actionable-architecture-row:end -->[ ]*$";
def afl_flat_sev_ok: . == "Critical" or . == "Major" or . == "Minor" or . == "Trivial";
def afl_is_flat: test("(?m)^\\*\\*[0-9]+ actionable comments? inline\\*\\*") and (test("(?m)^[ ]*(?:<details>[ ]*)?<summary><sub><picture>") | not);
def afl_flat_parse:
  def close_sec:
    (if .sec != null and (.sec.got != .sec.want) then .drift = true else . end)
    | (if .row != null then .drift = true else . end)
    | .sec = null | .row = null;
  count_matches(marker_re) as $markers
  | (reduce (split("\n")[]) as $l (
      {done: false, drift: false, hdr: null, inline: 0, arch: 0, sec: null, row: null};
      if .done then .
      elif .row != null then
        if ($l | test(afl_flat_arch_end_re)) then
          (if (.row.badge // "" | afl_flat_sev_ok | not) then .drift = true else . end)
          | .sec.got += 1 | .arch += 1 | .row = null
        elif ($l | test(afl_flat_arch_start_re) or test(afl_flat_sec_re) or test(afl_flat_inline_re) or test(afl_footer_re)) then
          .drift = true | .row = null
        elif ($l | test("<sub><picture>")) then
          (if .row.badge != null then .drift = true else . end)
          | .row.badge = (($l | capture("alt=\"(?<s>[^\"]*)\"").s) // "")
        else . end
      elif ($l | test(afl_footer_re)) then
        close_sec | .done = true
      elif ($l | test(afl_flat_hdr_re)) then
        ($l | capture(afl_flat_hdr_re)) as $m
        | ([ $m.rest | scan(afl_flat_badge_re) ]) as $b
        | (if .hdr != null
              or ($m.rest | gsub(afl_flat_badge_re; "") | test("^[ ·]*$") | not)
              or ($b | map(.[0] | afl_flat_sev_ok | not) | any)
              or (($b | map(.[1] | tonumber) | add // 0) != ($m.n | tonumber))
           then .drift = true else . end)
        | .hdr = {n: ($m.n | tonumber), sev: ($b | map({key: .[0], value: (.[1] | tonumber)}) | from_entries)}
      elif ($l | test(afl_flat_inline_re)) then
        .inline += 1
      elif ($l | test(afl_flat_sec_re)) then
        close_sec
        | ($l | capture(afl_flat_sec_re)) as $m
        | if $m.t == "Architecture review" then .sec = {want: ($m.n | tonumber), got: 0} else .drift = true end
      elif ($l | test(afl_flat_arch_start_re)) then
        if .sec == null then .drift = true else .row = {badge: null} end
      elif ($l | test("\\S") | not) then .
      elif ($l | test("^<!-- (?:coderabbit-ai-generated|actionable-findings-layout):v1 -->[ ]*$")) then .
      else .drift = true end
    ) | close_sec) as $r
  | {
      active: true, outside: 0, nitpick: 0, hdr: 0, items: [],
      flat: true, inline: $r.inline, arch: $r.arch, sev: ($r.hdr.sev // {}),
      drift: ($r.drift or ($r.hdr == null) or ($r.hdr.n != $r.inline) or ($markers != 0))
    };
def afl_parse:
  if (is_afl | not) then {active: false, outside: 0, nitpick: 0, hdr: 0, items: [], drift: false}
  elif afl_is_flat then afl_flat_parse
  else
    def close_sec:
      if .sec != null then
        (if (.sec.saw_ol | not) or (.sec.got != .sec.want) or .in_ol or (.item != null) then .drift = true else . end)
        | .sec = null | .in_ol = false | .item = null
      elif .in_ol or (.item != null) then
        .drift = true | .in_ol = false | .item = null
      else . end;
    def finish_body:
      .sec.got += 1
      | (if .sec.sev == "Nitpick" then
           if (.item.title | length) > 0 then .nitpick += 1 else .drift = true end
         else
           .outside += 1
           | if (.item.title | length) > 0 and .item.file != null and (.item.file | test("\\S")) and .item.line != null and (.item.line | length) > 0 then
               .items += [{file: .item.file, line: .item.line, sev: sev_of(.sec.sev), title: .item.title}]
             else
               .drift = true
             end
         end)
      | .item = null;
    def step_body($l; $opening):
      (if .item.pre then
         if ($l | test("</pre>")) then .item.pre = false else . end
       elif ($l | test("^[ ]*```[^`]*$")) then
         .item.fence = (.item.fence | not)
       elif .item.fence then .
       else
         (if ($l | test("<summary><sub><picture>")) then .drift = true else . end)
         | (if .item.file == null and ($l | test(afl_loc_re)) then
              ($l | capture(afl_loc_re)) as $m
              | .item.file = ($m.f | afl_unesc)
              | .item.line = ($m.l | gsub("\u2013|&ndash;|&#8211;|&#[xX]2013;"; "-"))
            else . end)
         | if .item.depth == 0 and .item.det == 0 and ($l | test("^[ ]*</ol>")) then
             .drift = true | .item = null | .in_ol = false
           else
             (.item.depth + ($l | count_matches("<(?:ul|ol)(?:[ >]|$)")) - ($l | count_matches("</(?:ul|ol)>"))) as $d
             | (.item.det + ($l | count_matches("<details(?:[ >]|$)")) - ($l | count_matches("</details>"))) as $dt
             | (if $d < 0 then .drift = true | .item.depth = 0 else .item.depth = $d end)
             | (if $dt < 0 then .drift = true | .item.det = 0 | .item = null | .in_ol = false else .item.det = $dt end)
             | if .item != null then
                 (if ($l | test("<pre[ >]")) and (($l | test("</pre>")) | not) then .item.pre = true else . end)
                 | (if .item.depth == 0 and .item.det == 0 and ($l | test(afl_item_marker_re)) then .item.marked = true else . end)
                 | if .item.depth == 0 and .item.det == 0 then
                     if .item.marked and ($l | test("</li>[ ]*$")) then finish_body
                     elif ($l | test("</li>[ ]*$")) or (($opening | not) and ($l | test("^[ ]*<li>"))) then .drift = true | .item = null
                     else . end
                   elif .item.depth == 0 and ($l | test("<!-- cr-comment:v1:[A-Za-z0-9]+ -->[ ]*</li>[ ]*$")) then
                     .drift = true | .item = null
                   else . end
               else . end
           end
       end);
    count_matches(marker_re) as $markers
    | (reduce (split("\n")[]) as $l (
        {
          done: false,
          drift: ((test(afl_tag_re) and (test(afl_v1_re) | not)) or (test(afl_hdr_any_re) and (test(afl_hdr_line_re) | not))),
          secs: 0,
          sec: null,
          in_ol: false,
          item: null,
          outside: 0,
          nitpick: 0,
          items: []
        };
        if .done then .
        elif .item != null then
          if .item.kind == "inline" then
            (if ($l | test("<summary><sub><picture>")) then .drift = true else . end)
            | if ($l | test("</li>[ ]*$")) then .sec.got += 1 | .item = null
              elif ($l | test("^[ ]*(?:<li>|</ol>|</details>)")) then .drift = true | .item = null
              else . end
          elif .item.kind == "arch" then
            (if ($l | test("<summary><sub><picture>")) then .drift = true else . end)
            | if ($l | test(afl_arch_end_re)) then .sec.got += 1 | .item = null
              elif ($l | test("</li>[ ]*$|^[ ]*(?:<li>|</ol>|</details>)")) then .drift = true | .item = null
              else . end
          else
            step_body($l; false)
          end
        elif ($l | test(afl_footer_re)) then
          close_sec | .done = true
        elif ($l | test("<summary>")) then
          close_sec
          | if ($l | test(afl_sec_re)) then
              ($l | capture(afl_sec_re)) as $m
              | .secs += 1 | .sec = {sev: $m.sev, want: ($m.n | tonumber), got: 0, saw_ol: false}
            else
              .drift = true
            end
        elif ($l | test("^[ ]*</details>[ ]*$")) then
          close_sec
        elif .sec != null and (.in_ol | not) and ($l | test("^[ ]*(?:<dl>[ ]*<dd>[ ]*)?<ol>[ ]*$")) then
          if .sec.saw_ol then .drift = true else .in_ol = true | .sec.saw_ol = true end
        elif .in_ol and ($l | test("^[ ]*</ol>(?:[ ]*</dd>[ ]*</dl>)?[ ]*$")) then
          .in_ol = false
        elif .in_ol and ($l | test(afl_inline_re)) then
          (if .sec.sev == "Outside diff" then .drift = true else . end)
          | if ($l | test("</li>[ ]*$")) then .sec.got += 1 else .item = {kind: "inline"} end
        elif .in_ol and ($l | test(afl_arch_start_re)) then
          (if .sec.sev == "Outside diff" then .drift = true else . end)
          | if ($l | test(afl_arch_end_re)) then .sec.got += 1 else .item = {kind: "arch"} end
        elif .in_ol and ($l | test("^[ ]*<li>[ ]*<div>[ ]*<strong>")) then
          if ($l | test(afl_body_start_re)) then
            .item = {kind: "body", title: ($l | capture(afl_body_start_re).t | afl_clean_title), file: null, line: null, depth: 0, det: 0, marked: false, fence: false, pre: false}
            | step_body($l; true)
          else
            .drift = true
          end
        elif .in_ol and ($l | test("\\S")) then
          .drift = true
        elif (.in_ol | not) and ($l | test("^[ ]*<li>")) then
          .drift = true
        else . end
      ) | close_sec) as $r
    | {
        active: true,
        outside: $r.outside,
        nitpick: $r.nitpick,
        hdr: $r.outside,
        items: $r.items,
        drift: ($r.drift or ($r.secs == 0) or ($markers != ($r.outside + $r.nitpick)) or ($r.outside != ($r.items | length)))
      }
  end;
def afl_drift: is_afl and afl_parse.drift;
def fu_drift:
  (is_afl | not) and test(fu_hdr_re) and (
    fu_known_n == 0
    or count_matches(fu_badge_re) != fu_known_n
    or count_matches(marker_re) != fu_known_n
    or test(outside_re) or test(nitpick_re) or test(additional_re)
    or ( count_matches(fu_od_re) == 0 and test(loose_outside_re) )
  );
def sev_w: "Critical|Major|Minor|Trivial";
def sev_hdr_re: "</picture> (" + sev_w + ") comments? [(]([0-9]+)[)]</summary>";
def sev_ent_re: "(?m)^`(?<l>[0-9]+(?:-[0-9]+)?)`: [*][*]<picture>(?:(?!</picture>)[^\n])*</picture> (?<s>" + sev_w + ")[*][*]";
def sev_hdrs: reduce ( [ scan(sev_hdr_re) ] | .[] ) as $p ({}; .[$p[0]] += ($p[1] | tonumber));
def other_sec_re: "</picture> (?:" + outside_re + "|" + nitpick_re + "|" + additional_re + ")</summary>";
def add_sec_re: "</picture> " + additional_re + "</summary>";
def unv_re: "^<picture>(?:(?!</picture>)[^\n])*</picture> [*][*]Unverified finding[*][*][ ]*$";
def sev_ents:
  def flush: (if .p != null and ((.p.add and .p.unv) | not) then .m[.p.s] += 1 else . end) | .p = null;
  reduce ( split("\n")[] ) as $l ({on:false, add:false, m:{}, p:null};
    if ($l | test(sev_hdr_re)) then flush | .on = true | .add = false
    elif ($l | test(other_sec_re)) then flush | .on = false | .add = ($l | test(add_sec_re))
    elif ($l | test(sev_ent_re)) then flush
        | ($l | capture(sev_ent_re).s) as $s
        | if .on then .m[$s] += 1 else .p = {s: $s, add: .add, unv: false, first: true} end
    elif (.p != null and .p.first and ($l | test("\\S"))) then
        .p.first = false | .p.unv = ($l | test(unv_re))
    else . end ) | flush | .m;
def sev_n: sev_hdrs | add // 0;
def outside_n: sum_matches(outside_re) + count_matches(fu_od_re);
def nitpick_n: if is_afl then afl_parse.nitpick else sum_matches(nitpick_re) + ( if test(fu_hdr_re) then count_matches(fu_nit_re) else 0 end ) end;
def outside_all: if is_afl then afl_parse.outside else outside_n + sev_n end;
def sev_drift:
  (is_afl | not) and (sev_hdrs | length) > 0 and (
    sev_hdrs != sev_ents
    or count_matches(marker_re) != (outside_all + nitpick_n + sum_matches(additional_re))
  );
def prior_n: outside_all as $n | if $n == 0 and (fu_drift or sev_drift or afl_drift) then 1 else $n end;
def has_content: test("\\S");
def norm:
  if is_afl then .
  else
    gsub("(?<h>comments?): (?<n>[0-9]+)(?![0-9A-Za-z.])";"\(.h) (\(.n))")
    | gsub("<summary>(?<f>[^<\\n]+): (?<n>[0-9]+)</summary>"; "<summary>\(.f) (\(.n))</summary>")
  end;
'

# shellcheck disable=SC2016  # this is a jq program, not a shell variable
_CBF_JQ_SELECT='
( [ .[] | select(.user.id == $uid) ] ) as $bot
| ( [ $bot[] | select(.commit_id == $head) ] ) as $headr
| ( [ $bot[] | select(.commit_id != $head) ] ) as $priorr
| ( [ $headr[] | select((.body // "") | has_content) ] ) as $sub
| ( $sub | sort_by(.submitted_at, .id) | .[-1] | (.body // "") | norm ) as $chosen
'

# shellcheck disable=SC2016  # this is a jq program, not a shell variable
_CBF_JQ_COUNTS='
| ( [ $priorr[] | (.body // "" | norm) ] ) as $pb
| ( $chosen | afl_parse ) as $afl
| {
    outside:       ( if $afl.active then $afl.outside else ($chosen | outside_all) end ),
    nitpick:       ( if $afl.active then $afl.nitpick else ($chosen | nitpick_n) end ),
    additional:    ( if $afl.active then 0 else ($chosen | sum_matches(additional_re)) end ),
    prior_outside: ( [ $pb[] | prior_n ]      | add // 0 ),
    markers:       ( $chosen | count_matches(marker_re) ),
    outside_drift:    ( if $afl.active then $afl.drift else ($chosen | fu_drift or ((test(loose_outside_re) and (test(outside_re)|not)) and (count_matches(fu_od_re) == 0)) or sev_drift) end ),
    nitpick_drift:    ( if $afl.active then false else ($chosen | (test(loose_nitpick_re)    and (test(nitpick_re)|not))) end ),
    additional_drift: ( if $afl.active then false else ($chosen | (test(loose_additional_re) and (test(additional_re)|not))) end ),
    head_count:  ($headr | length),
    substantive: ($sub | length)
  }
'
_CBF_JQ_PROGRAM="$_CBF_JQ_DEFS$_CBF_JQ_SELECT$_CBF_JQ_COUNTS"

# shellcheck disable=SC2016  # this is a jq program, not a shell variable
_CBF_JQ_OUTSIDE='
| if ($chosen | is_afl) then
    ( $chosen | afl_parse | { hdr: .hdr, items: .items, drift: .drift } )
  else
    def stripq: sub("^(?:>[ ]?)+"; "") | sub("^[ ]+"; "");
    def hdr_re: "Outside (?:diff range comments?|the diff) [(](?<n>[0-9]+)[)]";
    ( $chosen | split("\n") | map(stripq) ) as $L
    | reduce $L[] as $l ({on:false, hdr:0, file:null, cur:null, items:[]};
        if ($l | test(hdr_re)) then
            .on = true | .hdr += ($l | capture(hdr_re).n | tonumber) | .file = null | .cur = null
        elif (.on and ( ($l | test("comments? [(][0-9]+[)]")) or ($l | test("Prompt (?:for all|to fix) review comments")) or ($l | test("^---+[ ]*$")) )) then
            .on = false | .cur = null
        elif (.on | not) then .
        elif ($l | test("^<summary>[^<]*comments")) then .
        elif ($l | test("^<summary>[^<]+ [(][0-9]+[)]</summary>")) then
            .file = ($l | capture("^<summary>(?<f>[^<]+) [(][0-9]+[)]</summary>").f)
        elif ($l | test("^`[^`]+:[0-9]+(?:-[0-9]+)?`[ ]*$")) then
            ($l | capture("^`(?<f>[^`]+):(?<l>[0-9]+(?:-[0-9]+)?)`[ ]*$")) as $m
            | .cur = {file: $m.f, line: $m.l, sev: null}
        elif ($l | test("^`[0-9]+(?:-[0-9]+)?`:[ ]*_")) then
            ($l | capture("^`(?<l>[0-9]+(?:-[0-9]+)?)`:[ ]*(?<rest>.*)$")) as $m
            | .cur = {file: .file, line: $m.l, sev: (($m.rest | capture("[|][ ]*_(?<s>[^_]+)_") // {s: ""}).s)}
        elif (.cur != null and .cur.sev == null and ($l | test("^_[^|]*_[ ]*[|][ ]*_[^_]+_"))) then
            .cur.sev = ($l | capture("^_[^|]*_[ ]*[|][ ]*_(?<s>[^_]+)_").s)
        elif (.cur != null and ($l | test("^\\*\\*.+\\*\\*[ ]*$"))) then
            .items += [ .cur + {title: ($l | capture("^\\*\\*(?<t>.+)\\*\\*[ ]*$").t | gsub("\\s+"; " ") | sub("^ "; "") | sub(" $"; ""))} ] | .cur = null
        else . end )
    | { hdr: .hdr, items: [ .items[] | select(.file != null) | {file, line, sev: sev_of(.sev // ""), title} ] } as $old
    | ( reduce $L[] as $l ({hdr:0, cur:null, items:[]};
        if ($l | test(fu_od_re)) then
            .hdr += 1 | .cur = {file: null, line: null, sev: null, title: null}
        elif ($l | test(fu_nit_re)) then
            .cur = null
        elif (.cur != null and .cur.line == null and ($l | test("^`[0-9]+(?:-[0-9]+)?`:"))) then
            .cur.line = ($l | capture("^`(?<l>[0-9]+(?:-[0-9]+)?)`:").l)
            | .cur.sev = (($l | capture("(?<s>Critical|Major|Minor|Trivial)\\*\\*") // {s: ""}).s)
        elif (.cur != null and .cur.line != null and .cur.title == null and ($l | test("^\\*\\*[^*<].*\\*\\*[ ]*$"))) then
            .cur.title = ($l | capture("^\\*\\*(?<t>.+)\\*\\*[ ]*$").t | gsub("\\s+"; " ") | sub("^ "; "") | sub(" $"; ""))
        elif (.cur != null and .cur.title != null and ($l | test("\\]\\(https://[^)/]+/[^)/]+/[^)/]+/blob/[^)/]+/[^)#]+#L"))) then
            .items += [ .cur + {file: ($l | capture("/blob/[^/)]+/(?<f>[^)#]+)#L").f)} ] | .cur = null
        elif (.cur != null and ($l | test("cr-comment:v1:[A-Za-z0-9]+|^---+[ ]*$"))) then
            .cur = null
        else . end ) ) as $fu
    | ( reduce range(($L | length) - 1; -1; -1) as $i ({st:false, out:[]};
        .out[$i] = .st
        | if ($L[$i] | test("comments? [(][0-9]+[)]|Prompt (?:for all|to fix) review comments")) then .st = false
          elif ($L[$i] | test("^<summary>[^<]+ [(][0-9]+[)]</summary>") or test(sev_ent_re)) then .st = true
          else . end ) | .out ) as $more
    | ( reduce ($L | to_entries[]) as {key: $i, value: $l} ({on:false, hdr:0, file:null, cur:null, items:[]};
        if ($l | test(sev_hdr_re)) then
            .on = true | .hdr += ($l | [ scan(sev_hdr_re) ] | .[0][1] | tonumber) | .file = null | .cur = null
        elif (.on and ($l | test(other_sec_re))) then
            .on = false | .cur = null
        elif (.on and ($l | test("^---+[ ]*$")) and ($more[$i] | not)) then
            .on = false | .cur = null
        elif (.on | not) then .
        elif ($l | test("^<summary>[^<]+ [(][0-9]+[)]</summary>")) then
            .file = ($l | capture("^<summary>(?<f>[^<]+) [(][0-9]+[)]</summary>").f)
        elif ($l | test(sev_ent_re)) then
            ($l | capture(sev_ent_re)) as $m
            | .cur = {file: .file, line: $m.l, sev: $m.s}
        elif (.cur != null and ($l | test("^\\*\\*[^*<].*\\*\\*[ ]*$"))) then
            .items += [ .cur + {title: ($l | capture("^\\*\\*(?<t>.+)\\*\\*[ ]*$").t | gsub("\\s+"; " ") | sub("^ "; "") | sub(" $"; ""))} ] | .cur = null
        else . end ) ) as $sv
    | { hdr: ($old.hdr + $fu.hdr + $sv.hdr),
        items: ($old.items + [ ($fu.items + $sv.items)[] | {file, line, sev: sev_of(.sev // ""), title} ]),
        drift: ($chosen | fu_drift or sev_drift) }
  end
'

# shellcheck disable=SC2016  # this is a jq program, not a shell variable
_CBF_JQ_PRIOR_HEADS='
| ( [ $priorr[] | select((.body // "") | has_content) ]
    | group_by(.commit_id)
    | map( sort_by(.submitted_at, .id) | .[-1] )
    | map( select((.body // "" | norm) | prior_n > 0) )
    | sort_by(.submitted_at, .id)
    | map(.commit_id) ) as $heads
| $heads[]
'

_cbf_reviews_json() {
    local owner="$1" name="$2" num="$3"
    local raw json
    raw=$(_cbf_gh api "repos/$owner/$name/pulls/$num/reviews" --paginate 2>/dev/null) || { [ $? -eq 75 ] && return 75; return 1; }
    json=$(printf '%s' "$raw" | jq -s 'add // []' 2>/dev/null) || return 1

    local kind
    kind=$(printf '%s' "$json" | jq -r 'if type=="array" then "array" else empty end' 2>/dev/null || true)
    [ "$kind" = "array" ] || return 1

    printf '%s' "$json"
}

cr_body_findings() {
    local owner="$1" name="$2" num="$3" head="$4"
    local uid
    uid=$(cr_signal_bot_id)

    if [ -z "$owner" ] || [ -z "$name" ] || [ -z "$num" ] || [ -z "$head" ]; then return 1; fi
    case "$uid" in ''|*[!0-9]*) return 1 ;; esac
    case "$num" in ''|*[!0-9]*) return 1 ;; esac

    local json
    json=$(_cbf_reviews_json "$owner" "$name" "$num") || return $?

    local result
    result=$(printf '%s' "$json" | jq -c --argjson uid "$uid" --arg head "$head" \
        "$_CBF_JQ_PROGRAM" 2>/dev/null || true)
    [ -n "$result" ] || return 1

    local line outside nitpick additional prior_outside markers head_count substantive outside_drift nitpick_drift additional_drift
    line=$(printf '%s' "$result" | jq -r \
        '[.outside,.nitpick,.additional,.prior_outside,.markers,.head_count,.substantive,(.outside_drift|tostring),(.nitpick_drift|tostring),(.additional_drift|tostring)] | @tsv' \
        2>/dev/null || true)
    [ -n "$line" ] || return 1
    IFS=$'\t' read -r outside nitpick additional prior_outside markers head_count substantive outside_drift nitpick_drift additional_drift <<<"$line"

    case "$outside$nitpick$additional$prior_outside$markers$head_count$substantive" in
        *[!0-9]*|'') return 1 ;;
    esac

    if [ "$outside_drift" = "true" ] || [ "$nitpick_drift" = "true" ] || [ "$additional_drift" = "true" ]; then
        return 2
    fi
    if [ "$markers" -gt 0 ] && [ "$outside" -eq 0 ] && [ "$nitpick" -eq 0 ] && [ "$additional" -eq 0 ]; then
        return 2
    fi

    if [ "$head_count" -eq 0 ]; then
        echo "cr-body-findings: no CodeRabbit review at head $head for PR #$num (owner=$owner name=$name)" >&2
    elif [ "$substantive" -eq 0 ]; then
        echo "cr-body-findings: $head_count CodeRabbit review(s) at head $head but none carried a substantive body (all empty) for PR #$num (owner=$owner name=$name)" >&2
    fi

    printf 'outside=%s nitpick=%s additional=%s prior_outside=%s markers=%s head_reviews=%s substantive=%s\n' \
        "$outside" "$nitpick" "$additional" "$prior_outside" "$markers" "$head_count" "$substantive"
    return 0
}

_cbf_sha256_12() {
    local h
    if command -v sha256sum >/dev/null 2>&1; then h=$(sha256sum) || return 1
    elif command -v shasum >/dev/null 2>&1; then h=$(shasum -a 256) || return 1
    elif command -v openssl >/dev/null 2>&1; then h=$(openssl dgst -sha256 -r) || return 1
    else return 1
    fi
    [ -n "$h" ] || return 1
    h=${h%% *}
    printf '%s' "${h:0:12}"
}

cr_body_outside_findings() {
    local owner="$1" name="$2" num="$3" head="$4"
    local uid
    uid=$(cr_signal_bot_id)

    if [ -z "$owner" ] || [ -z "$name" ] || [ -z "$num" ] || [ -z "$head" ]; then return 1; fi
    case "$uid" in ''|*[!0-9]*) return 1 ;; esac
    case "$num" in ''|*[!0-9]*) return 1 ;; esac

    local json
    json=$(_cbf_reviews_json "$owner" "$name" "$num") || return 1

    local result
    result=$(printf '%s' "$json" | jq -c --argjson uid "$uid" --arg head "$head" \
        "$_CBF_JQ_DEFS$_CBF_JQ_SELECT$_CBF_JQ_OUTSIDE" 2>/dev/null || true)
    [ -n "$result" ] || return 1

    local hdr n rows drift
    hdr=$(printf '%s' "$result" | jq -r '.hdr' 2>/dev/null || true)
    n=$(printf '%s' "$result" | jq -r '.items | length' 2>/dev/null || true)
    drift=$(printf '%s' "$result" | jq -r '.drift' 2>/dev/null || true)
    case "$hdr$n" in ''|*[!0-9]*) return 1 ;; esac
    if [ "$drift" = "true" ]; then
        echo "cr-body-findings: a Follow-up Comments section has no parseable finding, an unknown badge, or a finding marker count that differs from its badges, for PR #$num at head $head (format drift)" >&2
        return 2
    fi
    if [ "$hdr" -ne "$n" ]; then
        echo "cr-body-findings: outside-diff header says $hdr finding(s) but $n parsed out for PR #$num at head $head (format drift)" >&2
        return 2
    fi
    [ "$n" -gt 0 ] || return 0

    rows=$(printf '%s' "$result" | jq -r '.items[] | [.file, .line, .sev, .title] | join("\u001f")' 2>/dev/null || true)
    [ -n "$rows" ] || return 1
    local file line sev title id
    while IFS=$'\037' read -r file line sev title; do
        id=$(printf '%s\037%s\037%s' "$file" "$line" "$title" | _cbf_sha256_12) || return 1
        [ -n "$id" ] || return 1
        printf 'cr-od-%s\t%s\t%s\t%s\t%s\n' "$id" "$sev" "$file" "$line" "$title"
    done <<<"$rows"
    return 0
}

cr_body_prior_outside_heads() {
    local owner="$1" name="$2" num="$3" head="$4"
    local uid
    uid=$(cr_signal_bot_id)

    if [ -z "$owner" ] || [ -z "$name" ] || [ -z "$num" ] || [ -z "$head" ]; then return 1; fi
    case "$uid" in ''|*[!0-9]*) return 1 ;; esac
    case "$num" in ''|*[!0-9]*) return 1 ;; esac

    local json
    json=$(_cbf_reviews_json "$owner" "$name" "$num") || return 1

    printf '%s' "$json" | jq -r --argjson uid "$uid" --arg head "$head" \
        "$_CBF_JQ_DEFS$_CBF_JQ_SELECT$_CBF_JQ_PRIOR_HEADS" 2>/dev/null || return 1
}
