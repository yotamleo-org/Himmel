#!/usr/bin/env bash
# cr_merge_gate <pr-selector> [<owner/repo>]
# rc 0 allows, rc 2 blocks with the reason on stdout. On rc 3 the selector
# did not resolve. Retry a guessed selector once with the current branch before allowing.

if type -P jq >/dev/null 2>&1; then jq() { HOME=/dev/null command jq "$@"; }; fi
_cmg_degrade() { echo "cr-merge-gate: degraded ($*) - failing open" >&2; }

_crg_gh() { GH_CMD='' _crs_gh "$@"; }

_cmg_prior_outside_block() {
    local heads ph out msg="" rc=0
    heads=$(cr_body_prior_outside_heads "$owner" "$name" "$num" "$head") || heads=""
    if [ -z "$heads" ]; then
        echo "BLOCK: could not resolve which prior heads carry CodeRabbit's outside-diff findings on PR #$num — cannot check for a disposition; re-run."
        return 2
    fi
    while IFS= read -r ph; do
        [ -n "$ph" ] || continue
        if ! out=$(_cmg_outside_block "$ph" ""); then
            rc=2
            msg="${msg:+$msg
}$out"
        fi
    done <<<"$heads"
    [ "$rc" -eq 0 ] || echo "$msg"
    return "$rc"
}

_cmg_outside_block() {
    local gate_head="$1" expected="$2"
    local od_rows od_rc od_id od_file od_line od_n=0 od_ok=0 od_list="" extra="" prefix=""
    od_rows=$(cr_body_outside_findings "$owner" "$name" "$num" "$gate_head")
    od_rc=$?
    case "$od_rc" in
        0) ;;
        2)
            echo "BLOCK: CodeRabbit's review body on head $gate_head of PR #$num lists outside-diff findings the parser cannot fully read (format drift, cannot count) — check the PR body manually, or bypass with CR_MERGE_GATE_OK=1."
            return 2 ;;
        *)
            echo "BLOCK: CodeRabbit's review body reports outside-diff-range finding(s) on head $gate_head of PR #$num but the per-finding read failed — cannot check for a disposition; re-run."
            return 2 ;;
    esac
    if [ "$gate_head" != "$head" ]; then
        extra='   (or: --verdict fixed --reason "fixed in <sha>")'
    fi
    while IFS=$'\t' read -r od_id _ od_file od_line _; do
        [ -n "$od_id" ] || continue
        od_n=$((od_n + 1))
        if [ "$gate_head" != "$head" ]; then
            if cr_ledger_outside_dispositioned "$gate_head" "$od_id" "$od_file" "$od_line" "$head"; then
                od_ok=$((od_ok + 1))
            else
                od_list="$od_list [$od_id $od_file:$od_line]"
            fi
        else
            if cr_ledger_outside_dispositioned "$gate_head" "$od_id" "$od_file" "$od_line"; then
                od_ok=$((od_ok + 1))
            else
                od_list="$od_list [$od_id $od_file:$od_line]"
            fi
        fi
    done <<<"$od_rows"
    if [ -n "$expected" ] && [ "$od_n" -ne "$expected" ]; then
        echo "BLOCK: CodeRabbit's review body on head $gate_head of PR #$num counts $expected outside-diff finding(s) but $od_n parsed out (format drift, cannot count) — check the PR body manually, or bypass with CR_MERGE_GATE_OK=1."
        return 2
    fi
    if [ "$od_ok" -lt "$od_n" ]; then
        if printf '%s' "$cfg" | jq -e '.coderabbit_outside_precision != null and (.coderabbit_outside_precision < .advisory_precision_floor)' >/dev/null 2>&1; then
            echo "NOTE: coderabbit-outside (advisory) reports $((od_n - od_ok)) undispositioned outside-diff finding(s) on head $gate_head of PR #$num:$od_list — precision is below advisory_precision_floor, not gating." >&2
            return 0
        fi
        if [ "$gate_head" != "$head" ]; then
            prefix="head $head of PR #$num carries no CodeRabbit review (best effort: nothing waits or re-triggers); a prior review, at head $gate_head, "
        else
            prefix="CodeRabbit's review body "
        fi
        echo "BLOCK: ${prefix}reports $od_n outside-diff-range finding(s) on head $gate_head of PR #$num, $((od_n - od_ok)) not dispositioned:$od_list — these carry no thread to resolve. Fix them, or record an explicit disposition at head $gate_head (ledger-append.sh finding --branch <pr-branch> --model coderabbit-outside --verdict deferred --deferred-to <TICKET> --fu-class <escape|hardening|polish> --reason <why>; check-ci.sh prints the full recipe), or --verdict fixed --reason \"fixed in <sha>\"; or bypass with CR_MERGE_GATE_OK=1 in the launching shell if already adjudicated.$extra"
        return 2
    fi
    echo "ALLOW: PR #$num — CodeRabbit's review body reports outside-diff dispositioned=$od_ok (each has an explicit ledger disposition at head $gate_head)." >&2
    return 0
}

# shellcheck source=scripts/lib/coderabbit-signal.sh
# shellcheck disable=SC1091  # sourced at runtime; checked standalone by pre-commit
_cmg_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
{ [ -r "$_cmg_dir/coderabbit-signal.sh" ] && . "$_cmg_dir/coderabbit-signal.sh"; } || return 1

# shellcheck source=scripts/lib/coderabbit-body-findings.sh
# shellcheck disable=SC1091  # sourced at runtime; checked standalone by pre-commit
{ [ -r "$_cmg_dir/coderabbit-body-findings.sh" ] && . "$_cmg_dir/coderabbit-body-findings.sh"; } || return 1

# shellcheck source=scripts/lib/coderabbit-available.sh
# shellcheck disable=SC1091  # sourced at runtime; checked standalone by pre-commit
{ [ -r "$_cmg_dir/coderabbit-available.sh" ] && . "$_cmg_dir/coderabbit-available.sh"; } || return 1

# shellcheck source=scripts/lib/review-ledger-evidence.sh
# shellcheck disable=SC1091  # sourced at runtime; checked standalone by pre-commit
{ [ -r "$_cmg_dir/review-ledger-evidence.sh" ] && . "$_cmg_dir/review-ledger-evidence.sh"; } || return 1

# shellcheck source=scripts/lib/nwo.sh
# shellcheck disable=SC1091  # sourced at runtime; checked standalone by pre-commit
{ [ -r "$_cmg_dir/nwo.sh" ] && . "$_cmg_dir/nwo.sh"; } || return 1

# shellcheck source=scripts/lib/critics-config.sh
# shellcheck disable=SC1091  # sourced at runtime; checked standalone by pre-commit
{ [ -r "$_cmg_dir/critics-config.sh" ] && . "$_cmg_dir/critics-config.sh"; } || return 1

_crg_critic_states() {
    local head="$1" common node
    shift
    node=$(_ccfg_node) || { printf 'degraded\tnode not found\n'; return 0; }
    common=$(git rev-parse --git-common-dir 2>/dev/null) || { printf 'degraded\tnot in a git repository\n'; return 0; }
    RG_LEDGER="$common/cr-critic-scores.jsonl" RG_HEAD="$head" RG_SLUGS="$*" RG_CARRY="${_CRG_CARRY:-}" RG_OWN_GO="${_CRG_OWN_GO:-}" \
    RG_ABSENT_RE="$_CCFG_ABSENT_RE" RG_FAMILY="${_CRG_FAM:-}" RG_SLOT="${_CRG_FAM_SLOT:-}" RG_MF="$_cmg_dir/model-family.cjs" \
    RG_WRITER_BRANCH="${_CRG_WRITER_BRANCH:-}" RG_WRITER_RECORD="$common/cr-impl-family/${_CRG_WRITER_BRANCH:-}" \
    RG_REQUIRE_CROSS="${_CRG_REQUIRE_CROSS:-1}" RG_FLOOR_READ="${_CRG_FLOOR_READ:-0}" RG_FALLBACK="${_CRG_FALLBACK:-}" \
    RG_EMPTY_PANEL="${_CRG_EMPTY_PANEL:-0}" RG_AMEND="$_CR_LEDGER_AMEND_AUTH" "$node" -e '
const fs = require("fs"), cp = require("child_process"), e = process.env;
const authorFamilies = e.RG_FAMILY ? e.RG_FAMILY.split(",").filter(Boolean) : null;
const slotSlugs = (e.RG_SLOT || "").split(" ").filter(Boolean);
let familyOf = null;
if (authorFamilies) {
    try { familyOf = require(e.RG_MF).familyOf; }
    catch (_) { process.stdout.write("degraded\tmodel-family.cjs cannot be loaded\n"); process.exit(0); }
}
const isCrossFamilyAnswer = (o) => {
    const f = familyOf(o.responding_model);
    return f !== null && !authorFamilies.includes(f);
};
const SKIPPED = authorFamilies ? ["tier-excluded", "keep-one-skipped", "pair-reserve", "same-family-skipped", "standby-skipped"] : ["tier-excluded", "keep-one-skipped", "pair-reserve"];
let txt;
try { txt = fs.readFileSync(e.RG_LEDGER, "utf8"); }
catch (err) {
    if (e.RG_WRITER_BRANCH && err.code === "ENOENT") txt = "";
    else { process.stdout.write("degraded\tno readable critic ledger at " + e.RG_LEDGER + "\n"); process.exit(0); }
}
const HEX = /^[0-9a-f]{7,40}$/;
const cache = new Map();
const resolve = (h) => {
    if (!cache.has(h)) {
        let full = null;
        try {
            full = cp.execFileSync("git", ["rev-parse", "--verify", "--quiet", h + "^{commit}"],
                { encoding: "utf8", stdio: ["ignore", "pipe", "ignore"] }).trim();
        } catch (_) { full = null; }
        cache.set(h, full || null);
    }
    return cache.get(h);
};
const atHead = (o, head) => {
    const h = String(o.head || "");
    if (h === head) return true;
    if (!HEX.test(h) || !head.startsWith(h)) return false;
    return resolve(h) === head;
};
const mayBeAt = (o, head) => atHead(o, head) || (HEX.test(String(o.head || "")) && head.startsWith(o.head) && resolve(o.head) === null);
const SEP = String.fromCharCode(31), lines = txt.split("\n").filter(Boolean);
const amends = new Map();
let counted = lines, broken = false;
try { counted = require(e.RG_AMEND).filterLines(lines); } catch (_) { counted = []; broken = true; }
for (const l of counted) {
    let a;
    try { a = JSON.parse(l); } catch (_) { continue; }
    if (!a || a.kind !== "amend" || !a.set || typeof a.set !== "object") continue;
    const k = [a.target_head, a.finding_id, a.artifact || "diff", a.perspective || "off"].join(SEP);
    amends.set(k, Object.assign({}, amends.get(k) || {}, a.set));
}
const recs = [];
let malformed = 0;
for (const l of lines) {
    let o;
    try { o = JSON.parse(l); } catch (_) { malformed++; continue; }
    if (!o || typeof o !== "object") { malformed++; continue; }
    if (o.kind === "amend") continue;
    if (o.kind === "finding") {
        const k = [o.head, o.finding_id, o.artifact || "diff", o.perspective || "off"].join(SEP);
        if (amends.has(k)) o = Object.assign({}, o, amends.get(k));
    }
    recs.push(o);
}
const ofPrCheck = (slug) => slug === "reader" || slug === "judge";
if (e.RG_WRITER_BRANCH) {
    const rows = recs.filter((o) => !ofPrCheck(String(o.model || "").trim()));
    if (malformed > 0) {
        process.stdout.write("degraded\t" + malformed + " malformed critic ledger line(s)\n");
        process.exit(0);
    }
    const CARRIED = /trivial-descendant of reviewed head ([0-9a-f]{7,40})/;
    const at = (o, h) => {
        const x = String(o.head || "");
        return x === h || (/^[0-9a-f]{7,40}$/.test(x) && h.startsWith(x) && resolve(x) === h);
    };
    const atTip = rows.filter((o) => (o.kind === "finding" || o.kind === "avail") && at(o, e.RG_HEAD));
    const row = atTip.map((o) => String(o.detail || "").match(CARRIED)).find(Boolean);
    const own = atTip.some((o) => !CARRIED.test(String(o.detail || "")));
    const carry = row && e.RG_OWN_GO ? row[1] : (own ? "" : e.RG_CARRY);
    const heads = [e.RG_HEAD].concat(carry ? [resolve(carry) || carry] : []);
    const avail = [];
    for (const head of [...heads].reverse()) for (const o of rows) if (o.kind === "avail" && at(o, head)) avail.push(o);
    let w;
    try {
        w = require(e.RG_MF).writerReview({ rows, branch: e.RG_WRITER_BRANCH, head: e.RG_HEAD,
            recordFile: e.RG_WRITER_RECORD, avail, floorRead: e.RG_FLOOR_READ === "1",
            fallback: e.RG_FALLBACK === "claude-only", requireCross: e.RG_REQUIRE_CROSS !== "0",
            emptyPanel: e.RG_EMPTY_PANEL === "1" });
    } catch (err) {
        process.stdout.write("degraded\tthe writer record cannot be read: " + String(err.message).replace(/[\t\n]/g, " ") + "\n");
        process.exit(0);
    }
    for (const line of w.broken) process.stdout.write("@broken\t" + line.replace(/[\t\n]/g, " ") + "\n");
    process.stdout.write(["@writer", w.writers.join(","), w.missing.join(","), w.standIn, w.readers.join(","), w.way]
        .map((v) => v.replace(/[\t\n|]/g, " ")).join("\t") + "\n");
    process.exit(0);
}
if (malformed > 0) {
    process.stdout.write("degraded\t" + malformed + " malformed critic ledger line(s)\n");
    process.exit(0);
}
const descends = (anc, tip) => {
    const a = resolve(anc), t = resolve(tip);
    if (!a || !t || a === t) return false;
    try { cp.execFileSync("git", ["merge-base", "--is-ancestor", a, t], { stdio: "ignore" }); return true; }
    catch (_) { return false; }
};
const ABSENT = new RegExp(e.RG_ABSENT_RE);
const CARRY = /trivial-descendant of reviewed head ([0-9a-f]{7,40})/;
const model = (o) => (typeof o.model === "string" ? o.model : "").trim();
const str = (v) => (typeof v === "string" ? v.trim() : "");
const avail = (slug, head) => recs.filter((o) => o.kind === "avail" && model(o) === slug && atHead(o, head));
const own = (rows) => rows.filter((o) => !CARRY.test(String(o.detail || "")));
const rowCarry = recs.filter((o) => o.kind === "avail" && atHead(o, e.RG_HEAD))
    .map((o) => String(o.detail || "").match(CARRY)).find(Boolean);
const ownRound = recs.some((o) => !ofPrCheck(model(o)) && (o.kind === "finding" || (o.kind === "avail" && !CARRY.test(String(o.detail || "")))) && atHead(o, e.RG_HEAD));
const realGo = (o) => o.kind === "judge-go" && o.status === "ok" && o.head === e.RG_HEAD && str(o.branch) && str(o.source) && !str(o.source).includes("/delta-noop-");
const carry = rowCarry && e.RG_OWN_GO ? rowCarry[1] : (ownRound ? "" : e.RG_CARRY);
const out = [];
const carried = carry ? resolve(carry) : null;
if (carried) out.push("@carry\t" + carried);
for (const slug of e.RG_SLUGS.split(" ").filter(Boolean)) {
    let head = e.RG_HEAD;
    let rows = own(avail(slug, head));
    if (rows.length === 0 && carry && !ofPrCheck(slug)) { head = resolve(carry) || carry; rows = own(avail(slug, head)); }
    let state, detail = "";
    const unsettled = recs.filter((o) => o.kind === "finding" && model(o) === slug
        && (mayBeAt(o, head) || mayBeAt(o, e.RG_HEAD))
        && (o.severity === "crit" || o.severity === "imp") && o.verdict !== "disproved"
        && !(o.verdict === "deferred" && /^[A-Z][A-Z0-9]*-[0-9]+$/.test(str(o.deferred_to)) && str(o.reason)));
    const fixedBelow = (o) => o.verdict === "fixed" && head !== e.RG_HEAD && !atHead(o, e.RG_HEAD)
        && HEX.test(String(o.head || "")) && descends(o.head, e.RG_HEAD);
    const open = unsettled.filter((o) => !fixedBelow(o));
    const fixedOnly = unsettled.filter(fixedBelow);
    const ids = (a) => a.map((o) => o.finding_id || "?").join(",");
    const okRows = [];
    for (const o of rows) {
        if (o.status === "ok") okRows.push(o);
        else if (o.status === "unavailable" && o.reason === "record-failed") okRows.length = 0;
    }
    const inSlot = authorFamilies !== null && slotSlugs.includes(slug);
    const acceptedRows = inSlot ? okRows.filter(isCrossFamilyAnswer) : okRows;
    if (open.length) {
        state = "findings-open"; detail = ids(open);
    } else if (fixedOnly.length) {
        state = acceptedRows.length ? "findings-fixed" : "findings-open"; detail = ids(fixedOnly);
    } else if (rows.length === 0) {
        state = "not-yet-run";
    } else if (acceptedRows.length) {
        state = "pass";
    } else if (okRows.length) {
        state = "unavailable"; detail = "not-accepted";
    } else {
        const absent = rows.map((o) => String(o.reason || "").startsWith("critic-skipped")
            ? String(o.detail || "").match(ABSENT) : null).find(Boolean);
        const other = [...rows].reverse().find((o) => !SKIPPED.includes(o.reason));
        if (absent) { state = "absent"; detail = absent[0]; }
        else if (other) { state = "unavailable"; detail = String(other.reason || other.status || "unknown"); }
        else { state = "not-selected"; detail = String(rows[0].reason); }
    }
    out.push([slug, state, detail.replace(/[\t\n]/g, " ")].join("\t"));
    if (ofPrCheck(slug) && state === "pass") {
        const by = str(okRows[okRows.length - 1].responding_model);
        const fam = (name) => { try { return require(e.RG_MF).familyOf(name); } catch (_) { return null; } };
        const pairs = okRows.map((o) => [fam(str(o.responding_model)), fam(str(o.writer_model))]).filter(([a, b]) => a && b);
        const writer = pairs.some(([a, b]) => a !== b) ? "other" : pairs.length ? "same" : "unknown";
        out.push(["@by", slug, by.replace(/[\t\n]/g, " "), fam(by) || "-", writer].join("\t"));
    }
    if (slug === "claude-floor" && rows.length) out.push("@floor-head\t" + head);
    if (inSlot && acceptedRows.length) out.push("@accepted\t" + slug);
}
for (const o of recs) {
    if (realGo(o))
        out.push(["@judge-go", str(o.branch), str(o.source)].map((s) => s.replace(/[\t\n]/g, " ")).join("\t"));
    if (o.kind === "dependabot-go" && o.status === "ok" && o.head === e.RG_HEAD && str(o.branch) && str(o.source))
        out.push(["@dependabot-go", str(o.branch), str(o.source), Number.isInteger(o.pr) ? String(o.pr) : ""].map((s) => s.replace(/[\t\n]/g, " ")).join("\t"));
}
if (broken && !out.some((l) => /\tfindings-(open|fixed)\t/.test(l))) {
    process.stdout.write("degraded\tledger-amend-auth.js cannot be applied\n");
    process.exit(0);
}
process.stdout.write(out.length ? out.join("\n") + "\n" : "");
'
}

_crg_carry_head() {
    local owner="$1" name="$2" num="$3" head="$4" common meta branch base file prior merged
    common=$(git rev-parse --git-common-dir 2>/dev/null) || return 0
    [ -d "$common/cr-review-rounds" ] || return 0
    meta=$(_crg_gh pr view "$num" --repo "$owner/$name" --json headRefName,baseRefOid 2>/dev/null </dev/null) || return 0
    branch=$(printf '%s' "$meta" | jq -r '.headRefName // empty' 2>/dev/null) || return 0
    base=$(printf '%s' "$meta" | jq -r '.baseRefOid // empty' 2>/dev/null) || return 0
    git check-ref-format "refs/heads/$branch" >/dev/null 2>&1 || return 0
    file="$common/cr-review-rounds/$branch.head"
    [ -f "$file" ] && [ ! -L "$file" ] || return 0
    prior=$(sed -n '1p' "$file" 2>/dev/null) || return 0
    grep -Eq '^([0-9a-f]{40}|[0-9a-f]{64})$' <<<"$prior" || return 0
    [ "$prior" != "$head" ] || return 0
    merged=$(bash "$_cmg_dir/../cr/review-round.sh" clean-merge-forward "$prior" "$head" 2>/dev/null </dev/null) || return 0
    git merge-base --is-ancestor "$merged" "$base" 2>/dev/null || return 0
    printf '%s' "$prior"
}

_crg_alert() {
    local common stamp
    common=$(git rev-parse --git-common-dir 2>/dev/null) || common=""
    if [ -n "$common" ]; then
        stamp="$common/cr-reviewer-alerts"
        grep -qxF "$1 $2" "$stamp" 2>/dev/null && return 0
        printf '%s %s\n' "$1" "$2" >> "$stamp" 2>/dev/null || true
    fi
    echo "ALERT: $3" >&2
}

_crg_coderabbit() {
    local owner="$1" name="$2" num="$3" head="$4" threads page cursor="" sent pages=0 cargs answer st_rc=0 st until asked why
    _CRG_CR_STATE=""; _CRG_CR_DETAIL=""; _CRG_CR_HOLD=""; _CRG_CR_DEG=""; _CRG_CR_ASKED=""; _CRG_CR_UNTIL=""
    if [ "$_CRG_CR_MODE" = unset ] && [ "$(_crs_rows "$owner" "$name" "$head" </dev/null)" = "[]" ]; then
        _CRG_CR_STATE=absent; _CRG_CR_DETAIL="nothing from CodeRabbit"
        return 0
    fi
    answer=$(cr_answer "$owner" "$name" "$num" "$head" </dev/null) || st_rc=$?
    if [ "$st_rc" -eq 75 ]; then
        _CRG_CR_PAUSED=1; _CRG_CR_STATE=degraded; _CRG_CR_DETAIL="GitHub reads are paused to save quota"
    else
        IFS='|' read -r st until asked why <<<"$answer"
        _CRG_CR_ASKED="$asked"; _CRG_CR_UNTIL="$until"; _CRG_CR_DETAIL="$why"
        case "$st" in
            reviewed) _CRG_CR_STATE=pass; _CRG_CR_DETAIL="" ;;
            working) _CRG_CR_STATE=in-progress ;;
            limit|down|failed) _CRG_CR_STATE=unavailable ;;
            not-installed) _CRG_CR_STATE=no-answer ;;
            skipped) _CRG_CR_STATE=no-answer; [ -z "$asked" ] || _CRG_CR_STATE=unavailable ;;
            *) _CRG_CR_STATE=degraded; _CRG_CR_DETAIL="${why:-its answer could not be read from GitHub}"; _CRG_CR_DEG="CodeRabbit status query failed" ;;
        esac
    fi

    while [ "$pages" -lt 50 ]; do
        sent="$cursor"
        cargs=()
        [ -z "$cursor" ] || cargs=(-f "endCursor=$cursor")
        # shellcheck disable=SC2016  # GraphQL and jq variables
        if ! threads=$(_crg_gh api graphql \
            -f owner="$owner" -f name="$name" -F number="$num" ${cargs[@]+"${cargs[@]}"} \
            -f query='query($owner:String!,$name:String!,$number:Int!,$endCursor:String){repository(owner:$owner,name:$name){pullRequest(number:$number){reviewThreads(first:100,after:$endCursor){pageInfo{hasNextPage endCursor} nodes{id isResolved path line originalLine comments(first:1){nodes{author{login}}} lastComments:comments(last:5){totalCount nodes{author{__typename login}}}}}}}}' \
            </dev/null 2>/dev/null); then
            [ "$pages" -eq 0 ] || break
            _CRG_CR_DEG="${_CRG_CR_DEG:+$_CRG_CR_DEG; }reviewThreads query failed"
            [ "$_CRG_CR_STATE" = pass ] && { _CRG_CR_STATE=degraded; _CRG_CR_DETAIL="threads query failed"; }
            return 0
        fi
        # shellcheck disable=SC2016  # jq variables
        if ! page=$(printf '%s' "$threads" | jq -er --arg pr "$num" '
            def rabbit: . == "coderabbitai" or . == "coderabbitai[bot]";
            def human: .author.__typename != "Bot" and
                ((.author.login // "") | length > 0 and ((startswith("coderabbitai") or endswith("[bot]")) | not));
            def location: "\((.path // "?") | gsub("[[:cntrl:]]"; "?")):\(.line // .originalLine // "?")";
            .data.repository.pullRequest.reviewThreads
            | [.nodes[]? | select(.isResolved == false and ((.comments.nodes[0].author.login // "") | test("coderabbit"; "i")))
               | location] as $open
            | [.nodes[]? | select(.isResolved and (.comments.nodes[0].author.login | rabbit))
               | .lastComments as $recent
               | if $recent.totalCount > 1 and ($recent.nodes[-1].author.login | rabbit)
                 then "\(location) thread \(.id) (unanswered follow-up)"
                 elif $recent.totalCount > 0 and (any($recent.nodes[]; human) | not)
                 then "\(location) thread \(.id) (no reply from a non-bot in recent comments)"
                 else empty end] as $pending
            | (if .pageInfo.hasNextPage == false then "done" elif .pageInfo.hasNextPage == true then "next \(.pageInfo.endCursor // "")" else "missing" end),
              (if ($open | length) > 0 then "\($open | length) unresolved CodeRabbit review thread(s) on PR #\($pr) [\($open | join(", "))]. Fix + RESOLVE each thread (operator rule 2026-07-12), or bypass with CR_MERGE_GATE_OK=1 in the launching shell if already adjudicated."
               else empty end),
              (if ($pending | length) > 0 then "Resolved CodeRabbit threads on PR #\($pr) need a reply: \($pending | join(", "))."
               else empty end)' 2>/dev/null); then
            [ "$pages" -eq 0 ] || break
            _CRG_CR_DEG="${_CRG_CR_DEG:+$_CRG_CR_DEG; }reviewThreads parse failed"
            [ "$_CRG_CR_STATE" = pass ] && { _CRG_CR_STATE=degraded; _CRG_CR_DETAIL="threads parse failed"; }
            return 0
        fi
        cursor=${page%%$'\n'*}
        if [ "$page" != "$cursor" ]; then
            _CRG_CR_STATE=findings-open; _CRG_CR_DETAIL="review threads"
            _CRG_CR_HOLD=${page#*$'\n'}
            _CRG_CR_HOLD=${_CRG_CR_HOLD//$'\n'/ }
            return 0
        fi
        case "$cursor" in done) return 0 ;; "next "*) cursor=${cursor#next } ;; *) break ;; esac
        [ -n "$cursor" ] && [ "$cursor" != "$sent" ] || break
        pages=$((pages + 1))
    done
    _CRG_CR_STATE=findings-open; _CRG_CR_DETAIL="incomplete threads"
    _CRG_CR_HOLD="PR #$num has more review threads than the gate could read. Check the remaining pages and re-run."
    return 0
}

_crg_rabbit_line() {
    local num="$1" head="$2" says ask=""
    says="CodeRabbit has not reviewed commit $head of PR #$num: $_CRG_CR_DETAIL."
    [ -z "$_CRG_CR_ASKED" ] || ask=" To ask it again: comment '@coderabbitai full review' on the PR."
    case "$_CRG_CR_MODE:$_CRG_CR_STATE" in
        broken:*|*:pass|*:absent|unset:degraded) return 0 ;;
        show:findings-open|unset:findings-open)
            case "$_CRG_CR_HOLD" in *unresolved*) note="${note}NOTE: CodeRabbit: ${_CRG_CR_HOLD%%\]. Fix*}]. It does not hold a merge here (himmel.coderabbit)."$'\n' ;; esac
            return 0 ;;
        show:*|unset:*)
            note="${note}NOTE: $says It does not hold a merge here (himmel.coderabbit)."$'\n'; return 0 ;;
        *:findings-open)
            hold="${hold}HOLD: $_CRG_CR_HOLD"$'\n'; return 0 ;;
        *:in-progress)
            hold="${hold}HOLD: $says Reviews take 22 minutes at most; try again then."$'\n'; return 0 ;;
    esac
    case "$_CRG_CR_STATE:$_CRG_CR_MODE" in
        no-answer:*)
            note="${note}NOTE: $says No answer will come, so the merge goes on without it."$'\n' ;;
        degraded:hold-and-wait)
            hold="${hold}HOLD: $says himmel.coderabbit is hold-and-wait, so the merge waits; try again."$'\n' ;;
        degraded:*) ;;
        *:hold-and-wait)
            if [ -z "$_CRG_CR_UNTIL" ]; then
                hold="${hold}HOLD: $says The merge waits, with no known end (himmel.coderabbit is hold-and-wait).$ask To merge without it: git config --local himmel.coderabbit hold"$'\n'
            elif [[ "$_CRG_CR_UNTIL" > "$(date -u +%Y-%m-%dT%H:%MZ)" ]]; then
                hold="${hold}HOLD: $says The merge waits until then (himmel.coderabbit is hold-and-wait). To merge without it: git config --local himmel.coderabbit hold"$'\n'
            else
                hold="${hold}HOLD: $says That time is over (himmel.coderabbit is hold-and-wait).$ask To merge without it: git config --local himmel.coderabbit hold"$'\n'
            fi
            _crg_alert coderabbit "$head" "$says The merge waits." ;;
        *)
            note="${note}NOTE: $says The merge goes on without it.$ask"$'\n' ;;
    esac
}

_crg_judge_source() {
    local owner="$1" name="$2" num="$3" states="$4" rows pr_branch br src
    rows=$(printf '%s\n' "$states" | awk -F'\t' '$1 == "@judge-go" { print $2 "\t" $3 }')
    [ -n "$rows" ] || return 0
    pr_branch=$(_crg_gh pr view "$num" --repo "$owner/$name" --json headRefName 2>/dev/null </dev/null) || return 0
    pr_branch=$(printf '%s' "$pr_branch" | jq -r '.headRefName // empty' 2>/dev/null) || return 0
    [ -n "$pr_branch" ] || return 0
    while IFS=$'\t' read -r br src; do
        [ "$br" = "$pr_branch" ] && { printf '%s' "$src"; return 0; }
    done <<<"$rows"
    return 0
}

_crg_dependabot_source() {
    local owner="$1" name="$2" num="$3" states="$4" rows pr pr_branch pr_author br src row_pr
    rows=$(printf '%s\n' "$states" | awk -F'\t' '$1 == "@dependabot-go" { print $2 "\t" $3 "\t" $4 }')
    [ -n "$rows" ] || return 0
    pr=$(_crg_gh pr view "$num" --repo "$owner/$name" --json headRefName,author 2>/dev/null </dev/null) || return 0
    pr_author=$(printf '%s' "$pr" | jq -r '.author.login // empty' 2>/dev/null) || return 0
    [ "$pr_author" = app/dependabot ] || return 0
    pr_branch=$(printf '%s' "$pr" | jq -r '.headRefName // empty' 2>/dev/null) || return 0
    [ -n "$pr_branch" ] || return 0
    while IFS=$'\t' read -r br src row_pr; do
        [ "$br" = "$pr_branch" ] && [ "$row_pr" = "$num" ] && { printf '%s' "$src"; return 0; }
    done <<<"$rows"
    return 0
}

_crg_policy() {
    (
        exec 2>/dev/null
        . "$_cmg_dir/load-dotenv.sh" || exit 1
        load_policy --root "$(_load_dotenv_primary_for "$_cmg_dir/../..")" CR_REQUIRE_CROSS_MODEL CR_FLOOR_FALLBACK || exit 1
        req=0
        case "$(printf '%s' "${CR_REQUIRE_CROSS_MODEL:-}" | tr '[:upper:]' '[:lower:]' | tr -d '[:space:]')" in 1|true|on|yes) req=1 ;; esac
        printf '%s|%s' "$req" "$(printf '%s' "${CR_FLOOR_FALLBACK:-}" | tr '[:upper:]' '[:lower:]' | tr -d '[:space:]')"
    )
}

_crg_writer() {
    local owner="$1" name="$2" num="$3" head="$4" mode="$5" common ledger grc=0 branch out line writers missing standin readers way broken=""
    local _CRG_CARRY="" _CRG_WRITER_BRANCH="" _CRG_REQUIRE_CROSS=1 _CRG_FALLBACK="" _CRG_FLOOR_READ=0 _CRG_EMPTY_PANEL="$6"
    local policy states h
    _CRG_WRITER_HOLD=""; _CRG_STANDIN=""
    common=$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || return 0
    ledger="$common/cr-critic-scores.jsonl"
    if [ "$mode" = writer ]; then
        [ -e "$ledger" ] || return 0
        grep -qE '"kind"[[:space:]]*:[[:space:]]*"lineage"' "$ledger" 2>/dev/null || grc=$?
        [ "$grc" -ne 1 ] || return 0
    fi
    branch=$(_crg_gh pr view "$num" --repo "$owner/$name" --json headRefName 2>/dev/null </dev/null) \
        && branch=$(printf '%s' "$branch" | jq -r '.headRefName // empty' 2>/dev/null) || branch=""
    if [ -z "$branch" ] || ! git check-ref-format "refs/heads/$branch" >/dev/null 2>&1; then
        _CRG_WRITER_HOLD="HOLD: the writer record for head $head of PR #$num cannot be checked (its branch cannot be read) - repair the GitHub read and re-run."
        return 0
    fi
    _CRG_CARRY=$(_crg_carry_head "$owner" "$name" "$num" "$head")
    policy=$(_crg_policy) || policy="1|"
    _CRG_REQUIRE_CROSS=${policy%%|*}
    _CRG_FALLBACK=${policy#*|}
    if grep -q '"claude-floor"' "$ledger" 2>/dev/null; then
        states=$(_crg_critic_states "$head" claude-floor) || states=""
        if printf '%s\n' "$states" | awk -F'\t' '$1 == "claude-floor" && $2 == "pass" { f = 1 } END { exit !f }'; then
            h=$(printf '%s\n' "$states" | awk -F'\t' '$1 == "@floor-head" { print $2; exit }')
            bash "$_cmg_dir/../cr/floor-provenance.sh" --git-dir "$common" --head "$h" --family claude >/dev/null 2>&1 </dev/null && _CRG_FLOOR_READ=1
        fi
    fi
    _CRG_WRITER_BRANCH="$branch"
    out=$(_crg_critic_states "$head") || out=$'degraded\tledger reader failed'
    case "$out" in
        degraded$'\t'*|'')
            _CRG_WRITER_HOLD="HOLD: the writer record for head $head of PR #$num cannot be checked (${out#degraded$'\t'}) - repair the CR ledger and re-run."
            return 0 ;;
    esac
    while IFS= read -r line; do
        case "$line" in
            "@broken"$'\t'*) broken="${line#*$'\t'}" ;;
            "@writer"$'\t'*) IFS='|' read -r _ writers missing standin readers way <<<"${line//$'\t'/|}" ;;
        esac
    done <<<"$out"
    _CRG_STANDIN="${standin:-}"
    [ "$mode" = writer ] || return 0
    if [ -n "$broken" ]; then
        _CRG_WRITER_HOLD="HOLD: the writer record of PR #$num does not verify or names no known family ($broken) - record the writer again with set-impl-family.sh or --void it, then re-run."
    elif [ -n "${missing:-}" ]; then
        _CRG_WRITER_HOLD="HOLD: writer family '$missing' is recorded for PR #$num (recorded writers: $writers; readers at head $head: ${readers:-none}) and no reader of another family answered - $way."
    fi
    [ -n "${writers:-}" ] || _CRG_STANDIN=""
    return 0
}

_crg_family() {
    local owner="$1" name="$2" num="$3" head="$4" key rc=0 branch common default state node slot
    _CRG_FAM=""; _CRG_FAM_SLOT=""; _CRG_FAM_HOLD=""; _CRG_UNSET=0
    key="$(
        exec 2>/dev/null
        [ -e "$_cmg_dir/load-dotenv.sh" ] || exit 5
        . "$_cmg_dir/load-dotenv.sh" || exit 3
        declare -F load_policy >/dev/null 2>&1 || exit 3
        load_policy --root "$(_load_dotenv_primary_for "$_cmg_dir/../..")" CR_IMPL_FAMILY_SINCE 2>/dev/null || exit 4
        if [ "${CR_IMPL_FAMILY_SINCE+set}" = set ]; then printf '%s.' "$CR_IMPL_FAMILY_SINCE"; fi
    )" || rc=$?
    case "$rc" in
        0) ;;
        5) _CRG_UNSET=1; return 0 ;;
        4) _CRG_FAM_HOLD="CR_IMPL_FAMILY_SINCE cannot be read (~/.himmel/config.json or .env unreadable)"; return 0 ;;
        *) _CRG_FAM_HOLD="CR_IMPL_FAMILY_SINCE cannot be read (load-dotenv.sh or its load_policy cannot be loaded)"; return 0 ;;
    esac
    [ -n "$key" ] || { _CRG_UNSET=1; return 0; }
    node=$(_ccfg_node) || { _CRG_FAM_HOLD="node not found, so the review-family mode cannot be read"; return 0; }
    branch=$(_crg_gh pr view "$num" --repo "$owner/$name" --json headRefName 2>/dev/null </dev/null) \
        && branch=$(printf '%s' "$branch" | jq -r '.headRefName // empty' 2>/dev/null) || branch=""
    [ -n "$branch" ] || { _CRG_FAM_HOLD="the branch of PR #$num cannot be read"; return 0; }
    common=$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || { _CRG_FAM_HOLD="not in a git repository"; return 0; }
    default=$(BASH_ENV='' bash -c '. "$1" && default_branch "$2"' _ "$_cmg_dir/../guardrails/lib.sh" "$PWD" 2>/dev/null) || default=""
    state=$(FM_LIB="$_cmg_dir/model-family.cjs" FM_KEY="$key" FM_DEFAULT="$default" FM_TIP="$head" FM_BRANCH="$branch" \
        FM_LEDGER="$common/cr-critic-scores.jsonl" FM_RECORD="$common/cr-impl-family/$branch" "$node" -e '
      const fs = require("fs"), e = process.env;
      try {
        const mf = require(e.FM_LIB);
        let txt = "";
        try { txt = fs.readFileSync(e.FM_LEDGER, "utf8"); } catch (err) { if (err.code !== "ENOENT") throw err; }
        const rows = txt.split("\n").filter(Boolean).map((l) => { try { return JSON.parse(l); } catch { return null; } });
        const cut = mf.mode({ key: e.FM_KEY.slice(0, -1), defaultBranch: e.FM_DEFAULT, tip: e.FM_TIP, branch: e.FM_BRANCH, rows });
        if (cut.mode === "legacy") { console.log("legacy"); process.exit(0); }
        if (cut.mode !== "family") { console.log("hold\t" + cut.reason); process.exit(0); }
        const a = mf.authors(rows, e.FM_BRANCH, e.FM_RECORD);
        if (a.unverified) console.log("hold\timpl-family-unverified");
        else if (a.unknown.length) console.log("hold\timpl-family-unknown source=" + a.unknown[0]);
        else if (!a.ready) console.log("hold\tno-impl-family");
        else console.log("family\t" + a.families.join(","));
      } catch (err) { console.log("hold\tfamily-module"); }' 2>/dev/null) || state="hold	family-module"
    case "$state" in
        legacy) ;;
        family*)
            _CRG_PAIR_BRANCH="$branch"; _CRG_PAIR_DEFAULT="$default"; _CRG_PAIR_AUTHORS="${state#family	}"
            if slot=$(critics_config_slot 2>/dev/null); then
                _CRG_FAM="${state#family	}"
                _CRG_FAM_SLOT=$(printf '%s\n' "$slot" | cut -f1 | tr '\n' ' ')
            else
                _CRG_FAM_HOLD="the cross-family slot cannot be read (critics_config_slot failed)"
            fi ;;
        *) _CRG_FAM_HOLD="reason=${state#hold	}" ;;
    esac
    return 0
}

_crg_single_floor() {
    local line mode fam common
    _CRG_SF_FAMILY=""
    line=$(bash "$_cmg_dir/../handover/single-family.sh" 2>/dev/null) || return 1
    mode="${line#mode=}"; mode="${mode%% *}"; fam="${line##*family=}"
    [ "$mode" = declared ] || return 1
    common=$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || return 1
    bash "$_cmg_dir/../cr/floor-provenance.sh" --git-dir "$common" --head "$1" --family "$fam" >/dev/null 2>&1 || return 1
    _CRG_SF_FAMILY="$fam"
}

_crg_family_hold() {
    echo "HOLD: review-family mode cannot clear head $2 of PR #$1: $_CRG_FAM_HOLD — stamp the branch (set-impl-family.sh --model <id> --actor chief, --author none, or --void), or repair the read, then re-run."
}

_crg_pair() {
    local head="$1" carried="${2:-}" anchor="" line="" root common origin node pair_js slot_f="" ctx_f="" got="" state why reason fams ask="$1" authors="${_CRG_PAIR_AUTHORS:-}"
    local carry="" carry_scope="" tip_scope
    _CRG_PAIR_NOTE=""; _CRG_PAIR_HOLD=""
    if [ -n "${HIMMEL_REPO:-}" ]; then
        case "$HIMMEL_REPO" in /*) [ -r "$HIMMEL_REPO/scripts/lib/pair-scope.sh" ] && anchor="$HIMMEL_REPO" ;; esac
    elif [ -r "$_cmg_dir/pair-scope.sh" ]; then
        anchor="$_cmg_dir/../.."
    fi
    root=$(git rev-parse --show-toplevel 2>/dev/null) || root="$PWD"
    printf '%s' "$head" | grep -Eq '^[0-9a-f]{40}$' || ask=0000000000000000000000000000000000000000
    _crg_pair_scope_line() {
        line=""
        [ -n "$anchor" ] || return 0
        line=$(bash "$anchor/scripts/lib/pair-scope.sh" --root "$root" --branch "$_CRG_PAIR_BRANCH" --head "$1" --default "$_CRG_PAIR_DEFAULT" 2>/dev/null) || line=""
        case "$line" in *$'\n'*) line="" ;; esac
        printf '%s\n' "$line" | grep -Eq '^(single off|single base=[0-9a-f]{40}|pair (blast|trust) base=[0-9a-f]{40} [^[:cntrl:]]+|pair refused base=([0-9a-f]{40}|none) [^[:cntrl:]]+)$' || line=""
    }
    _crg_pair_scope_line "$ask"
    case "$line" in "single off"|"single base="*) return 0 ;; esac
    common=$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || common=""
    if [ -n "$carried" ] && [ "$ask" = "$head" ] && [[ "$line" =~ ^pair\ (blast|trust)\  ]]; then
        carry="$carried"
        tip_scope="$line"
        _crg_pair_scope_line "$carry"
        carry_scope="$line"
        line="$tip_scope"
    fi
    state=missing; why="anchor-unavailable"; reason="-"; fams="-,-"
    if [ -n "$line" ]; then
        state=incomplete; why="config-error"
        origin=$(git config --get remote.origin.url 2>/dev/null) || origin=""
        node=$(_ccfg_node) || node=""
        pair_js="$anchor/scripts/handover/critic-pair.cjs"
        [ -f "$pair_js" ] || pair_js="$anchor/scripts/cr/critic-pair.cjs"
        slot_f=$(mktemp 2>/dev/null) || slot_f=""
        ctx_f=$(mktemp 2>/dev/null) || ctx_f=""
        if [ -n "$common" ] && [ -n "$node" ] && [ -n "$slot_f" ] && [ -n "$ctx_f" ] \
            && critics_config_resolve "$anchor/scripts/cr" > "$slot_f" 2>/dev/null \
            && "$node" "$pair_js" context --root "$root" --branch "$_CRG_PAIR_BRANCH" --head "$head" \
                --slot-json "$slot_f" --families "$authors" --origin "$origin" --anchor "$anchor" > "$ctx_f" 2>/dev/null; then
            got=$(CR_LEDGER="$common/cr-critic-scores.jsonl" "$node" "$pair_js" state --context "$ctx_f" --scope "$line" --carry "$carry" --carry-scope "$carry_scope" 2>/dev/null |
                "$node" -e 'const j = JSON.parse(require("fs").readFileSync(0, "utf8"));
                  const fam = (m) => (m && m.family) || "-";
                  process.stdout.write([j.state, j.why || "-", j.reason || "-", [fam(j.first), fam(j.second)].sort().join(",")].join(" "));' 2>/dev/null) || got=""
        fi
        [ -z "$slot_f" ] || rm -f "$slot_f"
        [ -z "$ctx_f" ] || rm -f "$ctx_f"
        [ -z "$got" ] || read -r state why reason fams <<<"$got"
    fi
    case "$state" in
        met) _CRG_PAIR_NOTE="NOTE: k=2 met ($fams)"$'\n'; return 0 ;;
        degraded)
            case "$line" in
                "pair refused "*) state=incomplete; why="degrade-on-refused" ;;
                *) _CRG_PAIR_NOTE="NOTE: k=2 degraded ($reason)"$'\n'; return 0 ;;
            esac ;;
    esac
    _CRG_PAIR_HOLD="HOLD: k=2 pair not met at head $head (author ${authors:-none}; state $state: $why) — a guard change needs two reviewers from two families; re-run the panel."$'\n'
    return 0
}

_crg_own_project() {
    local common
    common=$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || return 1
    [ ! -d "$(dirname "$common")/scripts/handover/chief-kit" ] || return 1
    ! git cat-file -e HEAD:scripts/handover/chief-kit 2>/dev/null
}

_crg_review_setting() {
    local prog="$_cmg_dir/../handover/code-review.sh" out rc=0
    _crg_own_project || { printf 'cross-family'; return 0; }
    if [ ! -f "$prog" ]; then
        out=$(git config --local --get himmel.codeReview) || rc=$?
        case "$rc:$out" in
            0:cross-family-only) printf 'cross-family-only' ;;
            0:*|1:*) printf 'cross-family' ;;
            *) printf 'unreadable\tgit cannot read himmel.codeReview' ;;
        esac
        return 0
    fi
    out=$(bash "$prog" setting 2>&1) || rc=$?
    if [ "$rc" -eq 0 ] && [ -n "$out" ]; then printf '%s' "${out##*$'\n'}"; return 0; fi
    out=${out//$'\n'/ }
    printf 'unreadable\t%s' "${out:-code-review.sh gave no answer}"
}

_crg_cross_only() {
    local num="$1" head="$2" states writer policy why
    case "${_CRG_REVIEW:-}" in
        unreadable*)
            printf 'HOLD: cross-family code review: the setting for commit %s of PR #%s cannot be read: %s. Repair it, for example with: git config --local himmel.codeReview cross-family\n' "$head" "$num" "${_CRG_REVIEW#*$'\t'}"
            return 0 ;;
        cross-family-only) ;;
        *) return 0 ;;
    esac
    states=$(_crg_critic_states "$head" reader) || states=""
    writer=$(printf '%s\n' "$states" | awk -F'\t' '$1 == "@by" && $2 == "reader" { print $5; exit }')
    [ "$writer" != other ] || return 0
    policy=$(_crg_policy) || policy="0|"
    [ "${policy%%|*}" = 0 ] || [ "$writer" = same ] || [ "${3:-}" = only-check ] || return 0
    case "$writer" in
        same) why="only a model of the same family as the writer has read it" ;;
        unknown) why="the record does not say which models wrote and read it" ;;
        *) why="nobody has read it" ;;
    esac
    printf 'HOLD: cross-family code review: commit %s of PR #%s needs a reader of another model family than its writer, and %s. To get one: bash scripts/handover/code-review.sh next <model that wrote the change>, then go on as in "Cross-family code review" of the skill lead. To merge without it: git config --local himmel.codeReview cross-family (and switch CR_REQUIRE_CROSS_MODEL off if it is on), or merge the PR yourself on GitHub.\n' "$head" "$num" "$why"
}

_crg_own_review_slugs() {
    [ -z "${_CRG_FAM:-}" ] || return 0
    _crg_own_project || return 0
    printf '%s' "$1" | jq -r '[.panel[] | select(.mode == "hard" and (.slug == "codex" or .slug == "claude")) | .slug + (if .shipped then "" else " " + .slug + "!" end)] | join(" ")' 2>/dev/null
}

_crg_own_review() {
    local states="$1" role policy
    _CRG_OWN_MISSING=""; _CRG_OWN_MUST=0
    _CRG_OWN_FAMS=$(printf '%s\n' "$states" | awk -F'\t' '$1 == "@by" && $3 != "" { printf "%s ", $4 }')
    for role in reader judge; do
        printf '%s\n' "$states" | awk -F'\t' -v s="$role" '$1 == "@by" && $2 == s && $3 != "" { f = 1 } END { exit !f }' \
            || _CRG_OWN_MISSING="${_CRG_OWN_MISSING:+$_CRG_OWN_MISSING and }$role"
    done
    policy=$(_crg_policy) || policy="1|"
    [ "${policy%%|*}" != 0 ] || return 0
    _CRG_OWN_MUST=1
    case "$_CRG_OWN_MISSING:$(printf '%s' "$_CRG_OWN_FAMS" | sed -E 's/(anthropic|-) //g')" in
        :) _CRG_OWN_MISSING="a model that is not Claude, which CR_REQUIRE_CROSS_MODEL asks for" ;;
    esac
}

_crg_eval() {
    local cfg="$1" owner="$2" name="$3" num="$4" head="$5"
    local rows slug mode req prov state detail line crit="" states="" crit_deg=""
    local _CRG_CR_MODE _CRG_CR_STATE="" _CRG_CR_DETAIL="" _CRG_CR_HOLD="" _CRG_CR_DEG="" _CRG_CR_ASKED="" _CRG_CR_UNTIL=""
    _CRG_CR_MODE=$(cr_hold_mode "$PWD")
    local standin=0 empty_panel=0 table="" hard_left=0 floor_hard=0 sf_uncut=0 armed=1 clone_armed="" cr_row=0 hold="" note="" summary="" deg="" disp files jg_src="" jg_checked="" db_src="" db_checked="" _CRG_CR_PAUSED=0
    rows=$(printf '%s' "$cfg" | jq -r '.panel[] | [.slug, .mode, (.required | tostring), (.provider // "-")] | @tsv' 2>/dev/null) \
        || { echo "cr-reviewer-gate: degraded (cannot read the resolved config)" >&2; return 3; }
    while IFS=$'\t' read -r slug mode req prov; do
        [ -n "$slug" ] || continue
        if [ "$prov" = github-app ]; then
            cr_row=1
            [ "$_CRG_CR_MODE:$mode" != hold:hard ] || _CRG_CR_MODE="hold-and-wait"
        else
            crit="$crit $slug"
        fi
    done <<<"$rows"
    local stby="" fam_pass=0 fam_hold="" floor_open=""
    if [ -n "${_CRG_FAM:-}" ]; then
        for slug in $_CRG_FAM_SLOT; do
            case " $crit " in *" $slug "*) ;; *) stby="$stby $slug"; crit="$crit $slug" ;; esac
        done
    fi
    local own_slugs="" own_need="" own_must=0 own_file="" _CRG_OWN_MISSING="" _CRG_OWN_MUST=0 _CRG_OWN_FAMS=""
    own_slugs=$(_crg_own_review_slugs "$cfg")
    [ -z "$own_slugs" ] || crit="$crit reader judge"
    if [ -n "$crit" ]; then
        local _CRG_CARRY="" _CRG_OWN_GO=""
        # shellcheck disable=SC2086  # one word per slug, by construction
        states=$(_crg_critic_states "$head" $crit) || { crit_deg="critic ledger reader failed (rc=$?)"; states=""; }
        jg_src=$(_crg_judge_source "$owner" "$name" "$num" "$states"); jg_checked=1; _CRG_OWN_GO="$jg_src"
        if [ -n "$_CRG_OWN_GO" ]; then
            # shellcheck disable=SC2086  # one word per slug, by construction
            states=$(_crg_critic_states "$head" $crit) || { crit_deg="critic ledger reader failed (rc=$?)"; states=""; }
        fi
        case "$states" in *$'\tnot-yet-run\t'*) _CRG_CARRY=$(_crg_carry_head "$owner" "$name" "$num" "$head") ;; esac
        if [ -n "$_CRG_CARRY" ]; then
            # shellcheck disable=SC2086  # one word per slug, by construction
            states=$(_crg_critic_states "$head" $crit) || { crit_deg="critic ledger reader failed (rc=$?)"; states=""; }
        fi
        case "$states" in degraded$'\t'*) crit_deg=${states#degraded$'\t'}; states="" ;; esac
        if [ -z "$crit_deg" ]; then
            for slug in $crit; do
                printf '%s\n' "$states" | awk -F'\t' -v s="$slug" '$1 == s { f = 1 } END { exit !f }' \
                    || { crit_deg="no ledger state for $slug"; break; }
            done
        fi
    fi
    if [ -n "$own_slugs" ]; then
        _crg_own_review "$states"
        if own_file=$(git rev-parse --path-format=absolute --git-common-dir); then
            own_file="$own_file/cr-critic-scores.jsonl"
        else
            own_slugs=""
        fi
    fi
    [ "$cr_row" -eq 1 ] && [ "$_CRG_CR_MODE" = off ] && armed=0
    if [ -n "${_CRG_PAIR_BRANCH:-}" ]; then
        _crg_pair "$head" "$(printf '%s\n' "$states" | awk -F'\t' '$1 == "@carry" { print $2; exit }')"
        note="$_CRG_PAIR_NOTE"; hold="$_CRG_PAIR_HOLD"
    fi
    hold="$hold$(_crg_cross_only "$num" "$head")"
    [ -z "$hold" ] || hold="${hold%$'\n'}"$'\n'
    local fam_rows="$rows"
    if [ -n "${_CRG_FAM:-}" ] && [ -z "$crit_deg" ]; then
        printf '%s\n' "$states" | awk -F'\t' '$1 == "@accepted" { f = 1 } END { exit !f }' && fam_pass=1
        for slug in $stby; do
            printf '%s\n' "$states" | awk -F'\t' -v s="$slug" '$1 == "@accepted" && $2 == s { f = 1 } END { exit !f }' || continue
            fam_rows="$fam_rows"$'\n'"$slug"$'\t'hard$'\t'false$'\t'standby
        done
    fi
    [ "$(printf '%s' "$cfg" | jq -r '.panel | length' 2>/dev/null)" != 0 ] || empty_panel=1
    if [ "$fam_pass" != 1 ] && [ -z "$crit_deg" ] && [ "${_CRG_FAM:-}" = anthropic ]; then
        _crg_writer "$owner" "$name" "$num" "$head" floor "$empty_panel"
        if [ -n "${_CRG_STANDIN:-}" ]; then
            fam_pass=1; floor_hard=1; standin=1
            note="${note}NOTE: ON THE CLAUDE STAND-IN for head $head of PR #$num (via=claude-floor same_model=1 context_free=1 exhausted=$_CRG_STANDIN) — NOT cross-model review."$'\n'
        fi
    fi
    if [ "$fam_pass" != 1 ] && [ -z "$crit_deg" ] && [ -z "${_CRG_FAM_HOLD:-}" ] && _crg_single_floor "$head"; then
        local fl_states fl_rc=0 fl_row
        fl_states=$(_crg_critic_states "$head" "$_CRG_SF_FAMILY-floor") || fl_rc=$?
        if [ "$fl_rc" -ne 0 ]; then
            floor_open="ledger reader failed (rc=$fl_rc)"
        else
            fl_row=$(printf '%s\n' "$fl_states" | awk -F'\t' -v s="$_CRG_SF_FAMILY-floor" '$1 == "degraded" { print "ledger " $2; exit } $1 == s { print $2 "\t" $3; exit }')
            case "$fl_row" in
                pass$'\t'*) floor_open="" ;;
                "") floor_open="no ledger state for $_CRG_SF_FAMILY-floor" ;;
                "ledger "*) floor_open="$fl_row" ;;
                *) floor_open="floor ledger state ${fl_row%%$'\t'*}: ${fl_row#*$'\t'}" ;;
            esac
        fi
        if [ -n "$floor_open" ]; then
            fam_hold="HOLD: the declared single-family floor review at head $head of PR #$num did not pass in the ledger ($floor_open) - fix or settle any findings, then re-run the floor review."
        else
            fam_pass=1; floor_hard=1
            [ -n "${_CRG_FAM:-}" ] || sf_uncut=1
            note="${note}NOTE: ON THE DECLARED SINGLE-FAMILY FLOOR ($_CRG_SF_FAMILY): a signed context-free ${_CRG_SF_FAMILY} floor review covers head $head of PR #$num — NOT cross-model review; the shared-model blind spot is uncovered."$'\n'
        fi
    fi
    if [ -n "${_CRG_FAM:-}" ] && [ -z "$crit_deg" ]; then
        [ "$fam_pass" = 1 ] || [ -n "$fam_hold" ] || fam_hold="HOLD: no cross-family reviewer passed at head $head (author $_CRG_FAM) — every slot member was skipped, failed or answered from the author's family; a cross-family critic must pass at the head (re-run the panel, or add a standby row of another family)."
    fi

    if [ "${_CRG_UNSET:-0}" = 1 ] && [ "$floor_hard" -eq 0 ]; then
        _crg_writer "$owner" "$name" "$num" "$head" writer "$empty_panel"
        [ -z "$_CRG_WRITER_HOLD" ] || hold="$hold$_CRG_WRITER_HOLD"$'\n'
        if [ -n "${_CRG_STANDIN:-}" ]; then
            floor_hard=1; standin=1
            note="${note}NOTE: ON THE CLAUDE STAND-IN for head $head of PR #$num (via=claude-floor same_model=1 context_free=1 exhausted=$_CRG_STANDIN) — NOT cross-model review."$'\n'
        fi
    fi
    while IFS=$'\t' read -r slug mode req prov; do
        [ -n "$slug" ] || continue
        if [ "$prov" = github-app ]; then
            if [ "$armed" -eq 1 ] && { [ "$_CRG_CR_MODE" != unset ] || [ "$req" != true ]; }; then state=to-read; detail=""
            else state=absent; detail="CodeRabbit app not armed"; fi
        elif [ -n "$crit_deg" ]; then
            state=degraded; detail="$crit_deg"
            if [ "$mode" = hard ] || [ "$req" = true ]; then
                [ -n "$clone_armed" ] || { clone_armed=0; cr_app_configured "$PWD" && clone_armed=1; }
                [ "$clone_armed" -eq 1 ] && state=unreadable
            fi
        else
            line=$(printf '%s\n' "$states" | awk -F'\t' -v s="$slug" '$1 == s { print $2 "\t" $3; exit }')
            state=${line%%$'\t'*}; detail=${line#*$'\t'}
            [ -n "$state" ] || { state=degraded; detail="no ledger state"; }
        fi
        [ "$state" = absent ] && [ "$req" = true ] && state=unavailable
        case " $own_slugs :$state" in
            *" $slug "*":unreadable") [ -e "$own_file" ] || [ -L "$own_file" ] || state=not-yet-run ;;
            *" $slug! "*":degraded") [ -e "$own_file" ] || [ -L "$own_file" ] || state=not-yet-run ;;
            *" $slug "*":degraded") [ -e "$own_file" ] || [ -L "$own_file" ] || [ "$_CRG_OWN_MUST" = 0 ] || state=not-yet-run ;;
        esac
        case " $own_slugs :$state" in
            *" $slug "*:not-yet-run|*" $slug "*:unavailable|*" $slug "*:absent|*" $slug "*:not-selected)
                own_need="$_CRG_OWN_MISSING"; own_must="$_CRG_OWN_MUST"
                case " $own_slugs " in *" $slug! "*)
                    own_must=1
                    case "$own_need:$slug $_CRG_OWN_FAMS" in
                        ?*:*|":codex "*openai*|":claude "*anthropic*) ;;
                        *) own_need="a reading by $slug, which your own reviewer list requires" ;;
                    esac ;;
                esac
                if [ "$own_must" = 0 ]; then
                    case "${_CRG_REVIEW:-}:$own_need" in
                        off:*|cross-family-only:*|unreadable*) own_need="" ;;
                        *:reader*) own_need=reader ;;
                        *) own_need="" ;;
                    esac
                fi
                detail="$own_need"
                if [ -z "$own_need" ]; then state=pass
                elif [ "$own_must" = 1 ]; then state=unreviewed
                else state=review-note; fi ;;
        esac
        if [ "$state" = findings-fixed ] && [ "$prov" != github-app ]; then
            [ -n "$jg_checked" ] || { jg_src=$(_crg_judge_source "$owner" "$name" "$num" "$states"); jg_checked=1; }
            if [ -n "$jg_src" ]; then
                note="${note}NOTE: $slug finding(s) $detail are fixed in a descendant of the reviewed head; signed judge GO ($jg_src) at head $head of PR #$num closes them."$'\n'
                state=pass; detail=""
            else
                state=findings-open
            fi
        fi
        if [ "${_CRG_RELEASE:-0}" = 1 ] && [ "$mode" = hard ] && [ "$prov" != github-app ]; then
            case "$state" in
                not-yet-run|unavailable)
                    [ -n "$jg_checked" ] || { jg_src=$(_crg_judge_source "$owner" "$name" "$num" "$states"); jg_checked=1; }
                    [ -z "$jg_src" ] || { state=judge-go; detail=""; } ;;
            esac
        fi
        if [ "$mode" = hard ] && [ "$prov" != github-app ]; then
            case "$state" in
                not-yet-run|unavailable)
                    [ -n "$db_checked" ] || { db_src=$(_crg_dependabot_source "$owner" "$name" "$num" "$states"); db_checked=1; }
                    [ -z "$db_src" ] || { state=dependabot-go; detail=""; } ;;
            esac
        fi
        if [ "$fam_pass" = 1 ] && [ "$prov" != github-app ]; then
            case " $_CRG_FAM_SLOT " in
                *" $slug "*) case "$state" in unavailable|not-yet-run) state=failed-over; detail="" ;; esac ;;
                *) [ "$sf_uncut" = 1 ] && [ "$mode" = hard ] && case "$state" in unavailable|not-yet-run) state=failed-over; detail="" ;; esac ;;
            esac
        fi
        if [ "$standin" = 1 ] && [ "$mode" = hard ] && [ "$prov" != github-app ] && [ "$state" = unavailable ]; then
            case "$detail" in quota|quota-5h|quota-long|rate-limit) state=failed-over; detail="" ;; esac
        fi
        case "$state" in absent|not-selected|failed-over) ;; *) [ "$mode" = hard ] && hard_left=1 ;; esac
        table="$table$slug"$'\t'"$mode"$'\t'"$prov"$'\t'"$state"$'\t'"$detail"$'\n'
    done <<<"$fam_rows"
    [ -n "$crit_deg" ] && deg="critic ledger: $crit_deg"

    if [ "$hard_left" -eq 0 ] && [ "$floor_hard" -eq 0 ] && [ -z "$fam_hold" ]; then
        files=$(printf '%s' "$cfg" | jq -r '[.files.base, .files.local] | map(select(. != null)) | join(", ")' 2>/dev/null || true)
        echo "cr-reviewer-gate: config error: $files: no hard reviewer in the effective set for head $head of PR #$num (absent and not-selected rows leave it) — make one row \"mode\": \"hard\", or set \"review\": \"no_code_review\" to merge on CI alone (docs/configuration.md)."
        return 2
    fi

    case "$table" in *$'\t'to-read$'\t'*) _crg_coderabbit "$owner" "$name" "$num" "$head" ;; esac
    case "$_CRG_CR_MODE" in
        show|unset) _CRG_CR_PAUSED=0; _CRG_CR_DEG="" ;;
        broken) case "$table" in *$'\t'github-app$'\t'*) hold="${hold}HOLD: CodeRabbit: the setting himmel.coderabbit has a value Himmel does not know, so it cannot tell whether a merge waits for CodeRabbit. Set it: git config --local himmel.coderabbit show (or hold, hold-and-wait, off)."$'\n' ;; esac ;;
    esac
    [ -n "$_CRG_CR_DEG" ] && deg="${deg:+$deg; }$_CRG_CR_DEG"
    [ -z "$fam_hold" ] || hold="$hold$fam_hold"$'\n'

    while IFS=$'\t' read -r slug mode prov state detail; do
        [ -n "$slug" ] || continue
        if [ "$state" = to-read ]; then
            _crg_rabbit_line "$num" "$head"
            summary="${summary:+$summary · }$slug $_CRG_CR_MODE $_CRG_CR_STATE"
            continue
        fi
        disp="$state${detail:+($detail)}"
        case "$state" in
            pass|absent|not-selected|degraded|failed-over) ;;
            judge-go)
                note="${note}NOTE: signed judge GO ($jg_src) at head $head of PR #$num stands in for $slug (hard) at the release — ci:go spends runner minutes and never satisfies a gate; the merge gate still reads $slug itself."$'\n' ;;
            dependabot-go)
                note="${note}NOTE: Dependabot dependency-only PR #$num: signed judge GO ($db_src) at head $head stands in for $slug (hard) — scripts/cr/dependabot-go.sh checked the author, the manifest-only diff and the head."$'\n' ;;
            review-note)
                note="${note}NOTE: no finished /pr-check is recorded for commit $head of PR #$num (missing: $detail) - this does not hold the merge. To have it reviewed first, run /pr-check on this branch."$'\n' ;;
            unreviewed)
                hold="${hold}HOLD: no finished /pr-check is recorded for commit $head of PR #$num (missing: $detail). Run /pr-check on this branch; it works with the models you have and records its result. To merge without a review: merge the PR yourself on GitHub, or set CR_MERGE_GATE_OK=1 in the shell that starts the session."$'\n' ;;
            unreadable)
                hold="${hold}HOLD: $slug ($mode) cannot be read at head $head of PR #$num: $detail — this clone is armed, so a reviewer that cannot be read holds; repair the read (the CR ledger, or the GitHub query) and re-run, or bypass with CR_MERGE_GATE_OK=1."$'\n' ;;
            findings-open)
                if [ "$mode" = advisory ]; then
                    note="${note}NOTE: $slug (advisory) has open finding(s) at head $head of PR #$num: $detail — precision has not reached advisory_precision_floor; findings remain recorded in the CR ledger, not gating."$'\n'
                else
                    hold="${hold}HOLD: $slug has open finding(s) at head $head of PR #$num: $detail — fix them, or record a disposition in the CR ledger (disproved, or deferred to a ticket with a reason)."$'\n'
                fi ;;
            *)
                if [ "$mode" = hard ]; then
                    hold="${hold}HOLD: $slug (hard) is $disp at head $head of PR #$num — a hard reviewer must pass at the head; re-run it, or change its mode in critics.local.json (the configuration page in docs)."$'\n'
                    [ "$state" = unavailable ] && _crg_alert "$slug" "$head" "$slug (hard) is $disp at head $head of PR #$num — it cannot review, so the PR holds until it can or its mode changes."
                else
                    disp="relaxed(${detail:-$state})"
                    note="${note}NOTE: $slug $state${detail:+($detail)} on head $head of PR #$num — best effort, not gating."$'\n'
                fi ;;
        esac
        summary="${summary:+$summary · }$slug $mode $disp"
    done <<<"$table"

    echo "cr-reviewer-gate: PR #$num head $head: $summary" >&2
    printf '%s%s' "$note" "$hold"
    [ -n "$hold" ] && return 1
    [ "$_CRG_CR_PAUSED" -eq 1 ] && return 75
    if [ -n "$deg" ]; then echo "cr-reviewer-gate: degraded ($deg)" >&2; return 3; fi
    return 0
}

cr_reviewer_gate() {
    local num="${1:-}" head="${2:-}" repo="${3:-}" cfg rc=0 owner name _CRG_RELEASE=0
    case "$repo" in --release) _CRG_RELEASE=1; repo="" ;; esac
    [ "${4:-}" = --release ] && _CRG_RELEASE=1
    if [ -z "$num" ] || [ -z "$head" ]; then
        echo "cr-reviewer-gate: degraded (usage: cr_reviewer_gate <pr> <head> [<owner/name>])" >&2; return 3
    fi
    cfg=$(critics_config_resolve 2>/dev/null) || { rc=$?; cfg=$(critics_config_resolve 2>&1 >/dev/null); }
    case "$rc" in
        0) ;;
        2) echo "cr-reviewer-gate: config error: $cfg"; return 2 ;;
        *) echo "cr-reviewer-gate: degraded ($cfg)" >&2; return 3 ;;
    esac
    command -v jq >/dev/null 2>&1 || { echo "cr-reviewer-gate: degraded (jq not on PATH)" >&2; return 3; }
    local _CRG_REVIEW none_hold
    _CRG_REVIEW=$(_crg_review_setting)
    if [ "$(printf '%s' "$cfg" | jq -r '.review // empty' 2>/dev/null || true)" = no_code_review ]; then
        none_hold=$(_crg_cross_only "$num" "$head" only-check)
        [ -z "$none_hold" ] || { printf '%s\n' "$none_hold"; return 1; }
        echo "NOTE: review is no_code_review here (critics.json \"review\", or CR_PROFILE=none) — no reviewer gates head $head of PR #$num; CI alone decides."
        return 0
    fi
    [ -n "$repo" ] || repo=$(_cmg_local_nwo || true)
    case "$repo" in */*/*) repo=${repo#*/} ;; esac
    owner=${repo%%/*}; name=${repo#*/}
    if [ -z "$owner" ] || [ -z "$name" ] || [ "$owner" = "$repo" ]; then
        echo "cr-reviewer-gate: degraded (cannot tell the repo's owner/name)" >&2; return 3
    fi
    local _CRG_FAM="" _CRG_FAM_SLOT="" _CRG_FAM_HOLD="" _CRG_PAIR_BRANCH="" _CRG_PAIR_DEFAULT="" _CRG_PAIR_AUTHORS="" _CRG_UNSET=0 _CRG_WRITER_HOLD=""
    _crg_family "$owner" "$name" "$num" "$head"
    if [ -n "$_CRG_FAM_HOLD" ]; then
        _crg_family_hold "$num" "$head"
        return 1
    fi
    rc=0
    _crg_eval "$cfg" "$owner" "$name" "$num" "$head" || rc=$?
    [ "$rc" -ne 75 ] || { echo "cr-reviewer-gate: degraded (GitHub reads are paused to save quota)" >&2; return 3; }
    return "$rc"
}

cr_merge_gate() {
    [ "${CR_MERGE_GATE_OK:-0}" = "1" ] && return 0

    local sel="${1:-}" repo="${2:-}"

    if [ -n "$repo" ]; then
        local repo_canon local_canon
        if _cmg_canon_nwo "$repo"; then
            repo_canon="$_CMG_CANON"
            local_canon=""
            if _cmg_canon_nwo "$(_cmg_local_nwo || true)"; then local_canon="$_CMG_CANON"; fi
            if [ -n "$local_canon" ]; then
                _cmg_nwo_eq "$repo_canon" "$local_canon" || return 0
            else
                cr_app_configured "$PWD" || return 0
            fi
        fi
    fi
    local cfg cfg_rc=0
    cfg=$(critics_config_resolve 2>/dev/null) || { cfg_rc=$?; cfg=$(critics_config_resolve 2>&1 >/dev/null); }
    case "$cfg_rc" in
        0) ;;
        2) echo "cr-reviewer-gate: config error: $cfg"; return 2 ;;
        *)
            if cr_app_configured "$PWD"; then
                echo "BLOCK: critics config cannot be resolved (rc=$cfg_rc: $cfg) — this clone is armed, so the reviewer gate cannot be skipped; fix node or the resolver and re-run, or bypass with CR_MERGE_GATE_OK=1."
                return 2
            fi
            _cmg_degrade "critics config unreadable: $cfg"; return 0 ;;
    esac
    if [ -z "$sel" ]; then _cmg_degrade "no PR selector"; return 0; fi
    command -v gh >/dev/null 2>&1 || { _cmg_degrade "gh not on PATH"; return 0; }
    command -v jq >/dev/null 2>&1 || { _cmg_degrade "jq not on PATH"; return 0; }
    local _CRG_REVIEW none=0 none_hold
    _CRG_REVIEW=$(_crg_review_setting)
    if [ "$(printf '%s' "$cfg" | jq -r '.review // empty' 2>/dev/null || true)" = no_code_review ]; then
        case "$_CRG_REVIEW" in
            cross-family-only|unreadable*) none=1 ;;
            *) echo "NOTE: review is no_code_review here (critics.json \"review\", or CR_PROFILE=none) — no reviewer gates this merge; CI alone decides." >&2
               return 0 ;;
        esac
    fi

    local meta url num head owner name
    if [ -n "$repo" ]; then
        meta=$(_crg_gh pr view "$sel" --repo "$repo" --json number,headRefOid,url 2>/dev/null) || { _cmg_degrade "gh pr view failed (selector '$sel' unresolvable)"; return 3; }
    else
        meta=$(_crg_gh pr view "$sel" --json number,headRefOid,url 2>/dev/null) || { _cmg_degrade "gh pr view failed (selector '$sel' unresolvable)"; return 3; }
    fi
    num=$(printf '%s' "$meta" | jq -r '.number // empty' 2>/dev/null || true)
    head=$(printf '%s' "$meta" | jq -r '.headRefOid // empty' 2>/dev/null || true)
    url=$(printf '%s' "$meta" | jq -r '.url // empty' 2>/dev/null || true)
    if [ -z "$num" ] || [ -z "$head" ] || [ -z "$url" ]; then _cmg_degrade "pr metadata incomplete"; return 0; fi
    owner=$(printf '%s' "$url" | sed -n 's|^https://[^/]*/\([^/]*\)/.*|\1|p')
    name=$(printf '%s' "$url"  | sed -n 's|^https://[^/]*/[^/]*/\([^/]*\)/.*|\1|p')
    if [ -z "$owner" ] || [ -z "$name" ]; then _cmg_degrade "cannot parse owner/name from $url"; return 0; fi
    if [ "$none" -eq 1 ]; then
        none_hold=$(_crg_cross_only "$num" "$head" only-check)
        [ -n "$none_hold" ] || return 0
        printf '%s\n' "$none_hold" | sed 's/^HOLD: /BLOCK: /'
        return 2
    fi

    local crg_out crg_rc=0 crg_degraded=0 _CRG_RELEASE=0 _CRG_FAM="" _CRG_FAM_SLOT="" _CRG_FAM_HOLD="" _CRG_PAIR_BRANCH="" _CRG_PAIR_DEFAULT="" _CRG_PAIR_AUTHORS="" _CRG_UNSET=0 _CRG_WRITER_HOLD=""
    _crg_family "$owner" "$name" "$num" "$head"
    if [ -n "$_CRG_FAM_HOLD" ]; then
        _crg_family_hold "$num" "$head" | sed 's/^HOLD: /BLOCK: /'
        return 2
    fi
    crg_out=$(_crg_eval "$cfg" "$owner" "$name" "$num" "$head") || crg_rc=$?
    case "$crg_rc" in
        1) printf '%s\n' "$crg_out" | sed 's/^HOLD: /BLOCK: /'; return 2 ;;
        2) printf '%s\n' "$crg_out"; return 2 ;;
        3) crg_degraded=1 ;;
        75)
            [ -z "$crg_out" ] || printf '%s\n' "$crg_out"
            echo "BLOCK: PR #$num head $head: GitHub reads are paused to save quota, CodeRabbit's status was not read — nothing was judged. Retry after the reset, or bypass: CR_MERGE_GATE_OK=1."
            return 2 ;;
    esac
    if [ -n "$crg_out" ]; then
        printf '%s\n' "$crg_out"
        printf '%s\n' "$crg_out" | grep -E '^NOTE: (.* \(advisory\)|no finished /pr-check|CodeRabbit)' >&2 || true
    fi

    local body_mode body_line body_rc outside nitpick prior_outside substantive body_degraded=0 body_nitpick=0 tok
    body_mode=$(cr_hold_mode "$PWD")
    if [ "$body_mode" = show ]; then
        body_rc=skip
        body_line=$(cr_body_findings "$owner" "$name" "$num" "$head") || body_line=""
        outside=0
        for tok in $body_line; do case "$tok" in outside=*) outside=${tok#outside=} ;; esac; done
        case "$outside" in 0|*[!0-9]*) ;; *) echo "NOTE: CodeRabbit's review text on PR #$num names $outside more finding(s) outside the changed lines. It does not hold a merge here (himmel.coderabbit)." >&2 ;; esac
    elif cr_app_configured "$PWD" \
        && printf '%s' "$cfg" | jq -e 'any(.panel[]; .provider == "github-app")' >/dev/null 2>&1; then
        body_line=$(cr_body_findings "$owner" "$name" "$num" "$head")
        body_rc=$?
    else
        body_rc=skip
    fi
    case "$body_rc" in
        skip) ;;
        0)
            outside=""; nitpick=""; prior_outside=""; substantive=""
            for tok in $body_line; do
                case "$tok" in
                    outside=*) outside=${tok#outside=} ;;
                    nitpick=*) nitpick=${tok#nitpick=} ;;
                    prior_outside=*) prior_outside=${tok#prior_outside=} ;;
                    substantive=*) substantive=${tok#substantive=} ;;
                esac
            done
            _body_bad=0
            for _v in "$outside" "$nitpick" "$prior_outside" "$substantive"; do
                case "$_v" in
                    ''|*[!0-9]*) _body_bad=1 ;;
                esac
            done
            if [ "$_body_bad" -eq 1 ]; then
                body_degraded=1
            elif [ "$prior_outside" -gt 0 ] && [ "$substantive" -eq 0 ] && [ "$outside" -eq 0 ]; then
                _cmg_prior_outside_block || return 2
                body_nitpick="$nitpick"
            elif [ "$outside" -gt 0 ]; then
                _cmg_outside_block "$head" "$outside" || return 2
                body_nitpick="$nitpick"
            else
                body_nitpick="$nitpick"
            fi
            ;;
        1)
            body_degraded=1 ;;
        2)
            echo "BLOCK: CodeRabbit's review body on head $head of PR #$num shows a finding the parser cannot count (format drift) — positive evidence of an unparseable finding. Check the PR body manually, or bypass with CR_MERGE_GATE_OK=1."
            return 2 ;;
        75)
            echo "BLOCK: PR #$num head $head: GitHub reads are paused to save quota, CodeRabbit's review body was not read — nothing was judged. Retry after the reset, or bypass with CR_MERGE_GATE_OK=1."
            return 2 ;;
        *)
            body_degraded=1 ;;
    esac

    if [ "$crg_degraded" -eq 1 ] || [ "$body_degraded" -eq 1 ]; then
        [ "$crg_degraded" -eq 1 ] && _cmg_degrade "a reviewer read failed, see cr-reviewer-gate above"
        [ "$body_degraded" -eq 1 ] && _cmg_degrade "cr-body-findings query/parse failed"
        return 0
    fi

    if [ "$body_nitpick" -gt 0 ]; then
        echo "ALLOW: PR #$num — CodeRabbit's review body also reports nitpick=$body_nitpick (non-blocking)." >&2
    fi

    return 0
}
