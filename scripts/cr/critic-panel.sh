#!/usr/bin/env bash
# shellcheck shell=bash extended-analysis=false
# scripts/cr/critic-panel.sh — runs the critic panel over a unified diff (stdin or --worktree <path>) and adds its rows to the CR ledger.
# Stdout = merged findings block. Stderr = panel-availability lines. Exit 0 = >=1 responded; 1 = all failed (caller -> claude-only);
# 2 = usage error or mktemp temp-file failure (stderr says which); 3 to 9 and all options: usage() below.
set -uo pipefail

printf 'critic-panel.sh: START pid=%s (liveness beacon)\n' "$$" >&2

_PANEL_STARTED_AT="${CRITIC_PANEL_STARTED_AT:-$(date +%s 2>/dev/null || echo 0)}"

LC_ALL=C
export LC_ALL

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=scripts/lib/prim.sh
. "$SCRIPT_DIR/../lib/prim.sh" || exit 2
CFP="${CRITIC_FIRST_PASS:-$SCRIPT_DIR/critic-first-pass.sh}"
CODEX_DISPATCH="${CRITIC_CODEX_DISPATCH:-$SCRIPT_DIR/../codex/dispatch-codex-exec.sh}"
LEDGER_APPEND="${CRITIC_LEDGER_APPEND:-$SCRIPT_DIR/ledger-append.sh}"
# shellcheck source=scripts/cr/base-resolver.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/base-resolver.sh"

usage() {
    cat >&2 <<'USAGE'
usage: critic-panel.sh [--worktree <path>] [--head <sha>] [--branch <name>] [--pin-ref <ref>] [--base <name>] [--base-sha <sha>] [--check [--all-tiers]]
  stdin                    review the unified diff read from stdin (back-compat)
                           ledger rows are stamped with the CWD repo's HEAD, not the
                           diff's source: pipe a diff from the same repo (or use
                           --worktree), or the stamped head is misleading
  --worktree <path>        review `git -C <path> diff <base>...HEAD` (sanctioned)
                           <base> = CR_BASE_BRANCH env, else the remote's default
                           branch (refs/remotes/origin/HEAD), else main
  --head <sha>             pin the review to the caller's captured SHA (7-64 hex
                           chars; a revision expression is refused): exit 7
                           unless the reviewed checkout is still at it
  --branch <name>          pin the review to the caller's captured BRANCH: exit 7
                           unless the checkout is still on it (a SHA pin alone
                           passes a switch to another branch at the same commit)
  --pin-ref <ref>          review the commit this ref names (e.g. a fetched PR ref)
                           instead of the checkout's HEAD: exit 7 unless the ref
                           resolves to a commit and --head, when given, equals it.
                           The checkout's HEAD and branch are not read; requires
                           --branch, which names the stamped branch
  --base <name>            the caller's captured base REF NAME; wins over
                           CR_BASE_BRANCH and the auto-resolution, so --base-sha
                           is verified against the base the caller actually used
  --base-sha <sha>         pin the DIFF BASE to the caller's captured base SHA
                           (7-64 hex chars): exit 7 unless it is on <base>'s
                           history, so a <base> that only advanced passes; with
                           --pin-ref it must be <base>'s merge base with the ref
  --check [--all-tiers]    probe registry health without reviewing a diff
  --context-file <f>       code beyond the diff, forwarded to every member's
                           critic-first-pass.sh --context-file ("" = none)
exit 2: usage error, or mktemp temp-file failure - check free space in TMPDIR
exit 3: --worktree path is not a git worktree
exit 4: --worktree <base>...HEAD diff is empty, or stdin mode got no piped diff (review refused)
exit 5: git metadata, diff computation, or CR-ledger persistence failed
exit 6: citation-guard id not computable (SHA-256 unavailable or failing) - run refused
exit 7: --head/--branch/--base-sha/--pin-ref pin mismatch - the checkout moved
        since capture, the --base-sha pin is not on the base's history (--pin-ref:
        not its merge base with the ref), or the --pin-ref ref is missing or not
        at --head (review refused)
exit 9: review-family mode: no cross-family critic answered for the branch's
        author, or its lineage is not ready (family-review spec D6)
        any mode: main's reviewer list cannot be read, nothing was dispatched
USAGE
}

_require_sha_pin() {
    case "$2" in
        *[!0-9a-fA-F]*)
            echo "critic-panel.sh: $1 must be a commit SHA, not a revision expression (got: $2)" >&2
            exit 2
            ;;
    esac
    if [ "${#2}" -lt 7 ] || [ "${#2}" -gt 64 ]; then
        echo "critic-panel.sh: $1 must be a 7-64 character commit SHA (got: $2)" >&2
        exit 2
    fi
}

if [ -r "$SCRIPT_DIR/failure-classify.sh" ]; then
    # shellcheck source=scripts/cr/failure-classify.sh
    # shellcheck disable=SC1091
    . "$SCRIPT_DIR/failure-classify.sh"
else
    echo "critic-panel.sh: failure-classify.sh not readable at $SCRIPT_DIR - reason capture disabled, quota-exhaustion check degrades to always-false" >&2
    is_quota_exhaustion() { return 1; }
    classify_failure() { echo "generic-rc-${1:-1}"; }
fi

_MERGED_REG=""
_REG_BASE="${CRITICS_BASE_JSON:-$SCRIPT_DIR/../handover/critics.json}"
if [ -n "${CRITICS_JSON:-}" ]; then
    REG="$CRITICS_JSON"
elif [ -r "$SCRIPT_DIR/../lib/critics-config.sh" ] && . "$SCRIPT_DIR/../lib/critics-config.sh" \
    && _MERGED_REG="$(mktemp -t critics-merged.XXXXXX)"; then
    trap 'rm -f "$_MERGED_REG"' EXIT
    if _reg_err=$(critics_config_resolve "$SCRIPT_DIR" 2>&1 >"$_MERGED_REG"); then
        REG="$_MERGED_REG"
        grep -q '"local":null' "$REG" || echo "critic-panel.sh: merged critics.local.json over critics.json" >&2
    else
        case "$_reg_err" in
            *" on main cannot be read")
                echo "critic-panel.sh: ${_reg_err} - dispatching nothing (exit 9)" >&2
                exit 9 ;;
        esac
        echo "critic-panel.sh: critics config error (${_reg_err}) — using $_REG_BASE" >&2
        rm -f "$_MERGED_REG"; _MERGED_REG=""; REG="$_REG_BASE"
    fi
else
    REG="$_REG_BASE"
fi

if [ -n "${CR_PROFILE:-}" ] && [ "${CR_PROFILE}" != "none" ]; then
    case "$CR_PROFILE" in
        thorough) TIER_FILTER="free,thorough" ;;
        *)        TIER_FILTER="$CR_PROFILE" ;;
    esac
    echo "critic-panel.sh: tiers=$TIER_FILTER (from CR_PROFILE=$CR_PROFILE)" >&2
else
    TIER_FILTER="${CRITIC_PANEL_TIERS:-free}"
fi

ANCHOR_SLUG="codex"
ANCHOR_MODEL="gpt-6.2-sol"
ANCHOR_PROVIDER="openai-codex"

CRITIC_TIMEOUT_SECS="${CRITIC_TIMEOUT_SECS:-240}"
if expr "$CRITIC_TIMEOUT_SECS" : '^[0-9][0-9]*$' > /dev/null 2>&1 && [ "$CRITIC_TIMEOUT_SECS" -gt 0 ]; then
    CRITIC_TIMEOUT_SECS=$((10#$CRITIC_TIMEOUT_SECS))
else
    echo "critic-panel.sh: CRITIC_TIMEOUT_SECS=$CRITIC_TIMEOUT_SECS invalid, using 240" >&2
    CRITIC_TIMEOUT_SECS="240"
fi

CRITIC_KILL_GRACE_SECS=5

CRITIC_PANEL_TOTAL_TIMEOUT_SECS="${CRITIC_PANEL_TOTAL_TIMEOUT_SECS:-900}"
if expr "$CRITIC_PANEL_TOTAL_TIMEOUT_SECS" : '^[0-9][0-9]*$' > /dev/null 2>&1; then
    CRITIC_PANEL_TOTAL_TIMEOUT_SECS=$((10#$CRITIC_PANEL_TOTAL_TIMEOUT_SECS))
else
    echo "critic-panel.sh: CRITIC_PANEL_TOTAL_TIMEOUT_SECS=$CRITIC_PANEL_TOTAL_TIMEOUT_SECS invalid, using 900" >&2
    CRITIC_PANEL_TOTAL_TIMEOUT_SECS="900"
fi
_panel_remaining() {
    [ "$CRITIC_PANEL_TOTAL_TIMEOUT_SECS" -gt 0 ] 2>/dev/null || return 1
    [ "$_PANEL_STARTED_AT" -gt 0 ] 2>/dev/null || return 1
    local _now _left
    _now="$(date +%s 2>/dev/null || echo 0)"
    [ "$_now" -gt 0 ] 2>/dev/null || return 1
    _left=$(( CRITIC_PANEL_TOTAL_TIMEOUT_SECS - (_now - _PANEL_STARTED_AT) ))
    printf '%s\n' "$_left"
}

_panel_deadline_passed() {
    local _left
    _left="$(_panel_remaining)" || return 1
    [ "$_left" -le 0 ]
}

_clamp_to_panel_budget() {
    local _member="$1" _left
    _left="$(_panel_remaining)" || { printf '%s\n' "$_member"; return 0; }
    _left=$(( _left - CRITIC_KILL_GRACE_SECS ))
    if [ "$_left" -lt 1 ]; then _left=1; fi
    if [ "$_left" -lt "$_member" ]; then printf '%s\n' "$_left"; else printf '%s\n' "$_member"; fi
}

_resolve_member_timeout() {
    _rmt_slug="$1"
    _rmt_raw="$2"
    if [ -n "$_rmt_raw" ]; then
        if expr "$_rmt_raw" : '^[0-9][0-9]*$' > /dev/null 2>&1 && [ "$_rmt_raw" -gt 0 ]; then
            echo "$_rmt_raw"
            return
        fi
        echo "critic-panel.sh: row $_rmt_slug timeout_secs=$_rmt_raw invalid, using shared default (${CRITIC_TIMEOUT_SECS}s)" >&2
    fi
    echo "$CRITIC_TIMEOUT_SECS"
}

_PAIR=0
_PM_REC=""
_PM_ATT=1
_PM_DISP=""
_PM_RUN=""
_PM_XARGS=()

_pair_resolve_anchor() {
    _pair_anchor_ok=0
    _pair_own="$(cd "$SCRIPT_DIR/../.." && pwd -P)"
    _pair_anchor=""
    if [ -n "${HIMMEL_REPO:-}" ]; then
        case "$HIMMEL_REPO" in
            /*)
                if [ -f "$HIMMEL_REPO/scripts/lib/pair-scope.sh" ]; then
                    _pair_anchor="$HIMMEL_REPO"
                    _pair_anchor_ok=1
                fi
                ;;
        esac
    elif [ -f "$SCRIPT_DIR/../lib/pair-scope.sh" ]; then
        _pair_anchor="$_pair_own"
        _pair_anchor_ok=1
    fi
    [ -n "$_pair_anchor" ] || _pair_anchor="$_pair_own"
    _PAIR_PY="$_pair_anchor/scripts/cr/critic-pair.cjs"
}

_pair_sha256() {
    local _ps_d
    _ps_d="$(sha256sum "$1" 2>/dev/null | awk '{print $1}')"  # swallow-ok: an empty digest is rejected by the caller
    grep -qE '^[0-9a-f]{64}$' <<< "$_ps_d" || _ps_d="$(shasum -a 256 "$1" 2>/dev/null | awk '{print $1}')"  # swallow-ok: an empty digest is rejected by the caller
    printf '%s' "$_ps_d"
}
IFS= read -r -d '' _PAIR_JS <<'PAIRJS'
const fs = require("fs"), path = require("path"), crypto = require("crypto"), cp = require("child_process");
const e = process.env;
const verb = process.argv[1];
const readJson = (f) => JSON.parse(fs.readFileSync(f, "utf8"));
const readRows = (f) => {
  try {
    return fs.readFileSync(f, "utf8").split("\n").filter(Boolean).map((l) => { try { return JSON.parse(l); } catch (err) { return null; } }).filter(Boolean);
  } catch (err) { return []; }
};
const sha = (t) => crypto.createHash("sha256").update(t, "utf8").digest("hex");
const out = (v) => process.stdout.write(typeof v === "string" ? v : JSON.stringify(v) + "\n");
const ws = (s) => String(s == null ? "" : s).replace(/\s+/g, " ").trim();
const gitEnv = () => Object.fromEntries(Object.entries(process.env).filter(([k]) => !k.startsWith("GIT_")));
const gitShow = (root, head, file) => {
  try {
    return cp.execFileSync("git", ["-C", root, "show", head + ":" + file], { encoding: "utf8", env: gitEnv(), stdio: ["ignore", "pipe", "ignore"] });
  } catch (err) { return null; }
};
const lineNo = (f) => {
  const n = typeof f.line === "number" ? f.line : /^[0-9]+$/.test(String(f.line == null ? "" : f.line)) ? Number(f.line) : NaN;
  return Number.isInteger(n) && n > 0 ? n : null;
};
const verbs = {
  slotdig() {
    const ctx = readJson(e.CTX);
    out(ctx.base_all.map((s) => {
      const r = ctx.base_rows.find((x) => x.slug === s);
      const eq = !ctx.slots[s] || ctx.slots[s].base_equal !== false;
      return s + "\t" + (r && eq ? r.dispatch.sha256 : "-");
    }).join("\n") + "\n");
  },
  rec() {
    const r = readJson(e.REC), a = r.attempts;
    out([a[0].model, a[0].provider, a.length > 1 ? a.slice(1).map((x) => x.model).join(",") : "-", a.length > 1 ? a[1].provider : "-",
      r.fallback_trigger || "-", r.sha256].join("\t") + "\n");
  },
  rowinfo() {
    const P = require(e.PY), b = P.baseRegistry(e.ANCHOR);
    const row = (Array.isArray(b.panel) ? b.panel : []).concat(Array.isArray(b.standby) ? b.standby : []).find((r) => r && r.slug === e.SLUG) || {};
    out([row.perspective || "-", row.timeout_secs || "-"].join("\t") + "\n");
  },
  candslugs() {
    const j = JSON.parse(fs.readFileSync(0, "utf8"));
    out(j.candidates.map((c) => c.slug).join("\n") + "\n");
  },
  decide() {
    const P = require(e.PY);
    const MF = require(path.join(path.dirname(e.PY), "..", "lib", "model-family.cjs"));
    const ctx = readJson(e.CTX), rows = readRows(e.LEDGER), A = JSON.parse(e.A || "[]");
    const floor = e.FLOOR ? JSON.parse(e.FLOOR) : null;
    const member = (m) => (m ? { slug: m.slug, responding_model: m.responding_model, family: MF.familyOf(m.responding_model) } : null);
    let cands;
    try { cands = P.candidates(ctx, A); } catch (err) {
      out({ result: "incomplete", reason: /disabled by the overlay/.test(err.message) ? "pair-row-disabled" : "config-error", why: [err.message],
        first: member(A[0]), second: member(A[1]), floor, candidates: [], paid: {} });
      return;
    }
    const outs = cands.map((c) => {
      const o = P.outcome(c.slug, e.RUN, rows, ctx);
      return { slug: c.slug, family: c.family, dispatch_sha256: c.dispatch_sha256, outcome: o.class, attempts: o.attempts };
    });
    const lasting = outs.every((o) => o.outcome === "lasting");
    let result, reason;
    if (A.length >= 2) { result = "met"; reason = ""; }
    else if (A.length === 1) {
      if (cands.length === 0) { result = "degraded"; reason = "one-family"; }
      else if (lasting) { result = "degraded"; reason = "members-failed"; }
      else { result = "incomplete"; reason = "unfinished"; }
    } else if (floor) {
      if (lasting) { result = "degraded"; reason = "floor-only"; } else { result = "incomplete"; reason = "unfinished"; }
    } else { result = "incomplete"; reason = "none-accepted"; }
    if (e.KIND === "refused" && result === "degraded") { result = "incomplete"; reason = "unfinished"; }
    const paid = {};
    const slugs = new Set(A.map((m) => m.slug).concat(cands.map((c) => c.slug)));
    for (const s of slugs) {
      let rec;
      try { rec = P.dispatch(ctx, s); } catch (err) { continue; }
      let review = 0, refusals = 0;
      for (const o of rows) {
        if (o.kind !== "attempt" || o.status === "stopped" || o.run !== e.RUN || o.model !== s || o.dispatch !== rec.sha256) continue;
        const a = rec.attempts[(Number(o.attempt) || 1) - 1];
        if (a && a.provider === "gemini-api") { review++; if (o.reason === "pair-reserve") refusals++; }
      }
      if (review) paid[s] = { review, verify: 0, refusals };
    }
    out({ result, reason, why: outs.map((o) => o.slug + "=" + o.outcome), first: member(A[0]), second: member(A[1]), floor, candidates: outs, paid });
  },
  splitwrite() {
    const P = require(e.PY);
    const FP = require(path.join(path.dirname(e.PY), "finding-fingerprint.js"));
    const catalog = readJson(e.CATALOG);
    const enriched = readRows(e.ENRICHED);
    const findings = enriched.map((r) => Object.assign({}, r, { slug: r.model, dispositioned: r.verdict !== undefined && r.verdict !== "" }));
    const sp = P.split(findings, e.ACCEPTED.split(",").filter(Boolean), P.escapeClasses(readRows(e.LEDGER), catalog), catalog);
    fs.writeFileSync(e.SPLITOUT, JSON.stringify(sp));
    const lines = sp.advisory.map((f) => JSON.stringify({
      id: sha([e.BRANCH, e.HEAD, f.slug, f.id].join("\u0001")), branch: e.BRANCH, head: e.HEAD, run: e.RUN, slug: f.slug, finding_id: f.id,
      severity: f.severity, file: f.file, line: lineNo(f) === null ? f.line : lineNo(f), text: f.text,
      key: FP.normalizeFileAnchor(f.file) + "\u001f" + FP.normalizeClaim(f.text), class: null }));
    if (lines.length === 0) { out({ withheld: 0, wrote: true }); return; }
    try {
      fs.mkdirSync(path.dirname(e.SIDE), { recursive: true });
      fs.writeFileSync(e.SIDE, lines.join("\n") + "\n", { flag: "a" });
    } catch (err) { out({ withheld: 0, wrote: false, error: String(err.message) }); return; }
    const drop = new Set(sp.advisory.map((f) => f.slug + "\u0001" + f.id));
    const keep = enriched.filter((r) => !drop.has(r.model + "\u0001" + r.id));
    fs.writeFileSync(e.WITHHELD, sp.advisory.map((f) => f.id).join("\n") + "\n");
    fs.writeFileSync(e.ENRICHED + ".new", keep.length ? keep.map((r) => JSON.stringify(r)).join("\n") + "\n" : "");
    fs.renameSync(e.ENRICHED + ".new", e.ENRICHED);
    out({ withheld: sp.advisory.length, wrote: true });
  },
  vprep() {
    const sp = readJson(e.SPLITOUT);
    const members = [e.FIRST, e.SECOND];
    const lines = [];
    for (const raiser of members) {
      const verifier = members.find((m) => m !== raiser);
      const mine = sp.singletons.filter((f) => f.slug === raiser);
      if (mine.length === 0) continue;
      const items = [];
      for (const f of mine) {
        const n = lineNo(f);
        if (typeof f.file !== "string" || f.file === "" || n === null) continue;
        const text = gitShow(e.ROOT, e.HEAD, f.file);
        if (text === null) continue;
        const all = text.split("\n");
        const start = Math.max(1, n - 40), end = Math.min(all.length, n + 40);
        items.push({ id: f.id, file: f.file, line: n, severity: f.severity, text: f.text, excerpt: all.slice(start - 1, end).join("\n"), excerpt_start: start });
      }
      let file = "", digest = "";
      if (items.length) {
        file = path.join(e.DIR, "verify-" + raiser.replace(/[^A-Za-z0-9._-]/g, "_") + ".json");
        fs.writeFileSync(file, JSON.stringify({ findings: items }));
        digest = sha(fs.readFileSync(file, "utf8"));
      }
      lines.push([raiser, verifier, mine.length, items.length, file || "-", digest || "-", items.map((i) => i.id).join(",") || "-"].join("\t"));
    }
    out(lines.length ? lines.join("\n") + "\n" : "");
  },
  vparse() {
    const P = require(e.PY);
    const MF = require(path.join(path.dirname(e.PY), "..", "lib", "model-family.cjs"));
    const sp = readJson(e.SPLITOUT);
    const ids = e.IDS.split(",").filter(Boolean);
    const fam = MF.familyOf(e.RESP);
    const authors = e.AUTHORS.split(",").filter(Boolean);
    if (!fam || authors.includes(fam) || fam === e.RAISER_FAMILY) { out(""); return; }
    const text = fs.existsSync(e.VOUT) ? fs.readFileSync(e.VOUT, "utf8") : "";
    const verdicts = P.parseVerdicts(text, ids);
    const refuted = [];
    for (const id of ids) {
      const v = verdicts[id];
      if (!v || v.verdict !== "refute") continue;
      const f = sp.singletons.find((x) => x.id === id);
      if (!f) continue;
      const headText = gitShow(e.ROOT, e.HEAD, String(v.file).replace(/^\.\//, ""));
      const q = P.quoteOk(headText, f, v), r = P.reasonOk(f, v);
      if (!q.ok || !r.ok) continue;
      refuted.push({ id, reason: ws("pair-verifier run=" + e.RUN + " " + e.VERIFIER + " (" + e.RESP + "): " + v.file + ":" + v.line +
        " sha256=" + sha(ws(v.quote)) + ": " + v.reason) });
    }
    out(refuted.length ? refuted.map((r) => r.id + "\t" + r.reason).join("\n") + "\n" : "");
  },
  jget() {
    const j = readJson(e.FILE);
    const v = e.KEY.split(".").reduce((o, k) => (o === null || o === undefined ? undefined : o[k]), j);
    if (v === undefined || v === null) return;
    out(typeof v === "string" ? v : JSON.stringify(v));
  },
  vfinal() {
    const sides = readRows(e.VSIDES);
    const failed = new Set(fs.existsSync(e.AMENDFAIL) ? fs.readFileSync(e.AMENDFAIL, "utf8").split("\n").filter(Boolean) : []);
    const verify = sides.map((s) => {
      const failedHere = s.refuted_ids.filter((i) => failed.has(i)).length;
      const o = { verifier_slug: s.verifier_slug, responding_model: s.responding_model, input_sha256: s.input_sha256, sent: s.sent,
        refuted: s.refuted_ids.length, kept: s.total - (s.refuted_ids.length - failedHere), amend_failed: failedHere };
      if (s.reason) o.reason = s.reason;
      return o;
    });
    const paid = JSON.parse(e.PAID || "{}");
    for (const s of sides) {
      if (!s.paid) continue;
      const p = paid[s.verifier_slug] || { review: 0, verify: 0, refusals: 0 };
      p.verify += s.paid_calls || 0;
      p.refusals += s.refused ? 1 : 0;
      paid[s.verifier_slug] = p;
    }
    out({ verify, paid });
  },
};
if (!verbs[verb]) { process.stderr.write("critic-panel.sh: unknown pair helper " + verb + "\n"); process.exit(2); }
verbs[verb]();
PAIRJS

_NL=$'\n'
_TAB=$'\t'
_PAIR_A=""
_PAIR_TRIED=""
_PAIR_CFG=""
_PAIR_CFG_WHY=""
_PAIR_INPUTS_BAD=0
_PAIR_SNAP=0
_PAIR_BASE=""
_PAIR_KIND=""
_PAIR_HIT=""
_PAIR_RUN=""
_PAIR_CTX=""
_PAIR_DIFF_SHA=""
_PAIR_CTX_SHA=""
_PAIR_WITHHELD=0
_PAIR_MET=0
_PAIR_FLOOR=""
_PAIR_SPLIT=0

_pair_js() {
    node -e "$_PAIR_JS" "$@"
}

_pair_jget() {
    FILE="$1" KEY="$2" _pair_js jget
}

_pair_a_count() {
    printf '%s' "$_PAIR_A" | grep -c .
}

_pair_a_add() {
    _PAIR_A="${_PAIR_A:+$_PAIR_A$_NL}$1$_TAB$2"
}

_pair_a_arg() {
    printf '%s\n' "$_PAIR_A" | awk -F '\t' 'NF { printf "%s%s=%s", (n++ ? "," : ""), $1, $2 }'
}

_pair_a_json() {
    printf '%s\n' "$_PAIR_A" | tr -d '\\"' | awk -F '\t' 'BEGIN { printf "[" } NF { printf "%s{\"slug\":\"%s\",\"responding_model\":\"%s\"}", (n++ ? "," : ""), $1, $2 } END { printf "]" }'
}

_pair_a_model() {
    printf '%s\n' "$_PAIR_A" | awk -F '\t' -v s="$1" '$1 == s { print $2; exit }'
}

_pair_family_of() {
    node "$SCRIPT_DIR/../lib/model-family.cjs" family "$1" 2>/dev/null
}

_pair_excluded() {
    local _pe_f="$1" _pe_a _pe_m
    if grep -qxF -- "$_pe_f" <<< "$(printf '%s\n' "$_fm_families" | tr ',' '\n')"; then return 0; fi
    while IFS="$_TAB" read -r _pe_a _pe_m; do
        [ -n "$_pe_a" ] || continue
        [ "$(_pair_family_of "$_pe_m")" = "$_pe_f" ] && return 0
    done <<< "$_PAIR_A"
    return 1
}

_pair_slot_digest() {
    awk -F '\t' -v s="$1" '$1 == s && $2 != "-" { print $2; exit }' "$PANEL_SPOOL_DIR/slotdig.tsv" 2>/dev/null
}

_pair_in_base() {
    awk -F '\t' -v s="$1" '$1 == s { f = 1 } END { exit f ? 0 : 1 }' "$PANEL_SPOOL_DIR/slotdig.tsv" 2>/dev/null
}

_pair_tried_add() {
    _PAIR_TRIED="${_PAIR_TRIED:+$_PAIR_TRIED$_NL}$1"
}

_pair_inputs_ok() {
    local _pi_d _pi_c
    [ "$_PAIR_SNAP" = 1 ] || return 0
    _pi_d="$(_pair_sha256 "$PANEL_SPOOL_DIR/input.diff")"
    _pi_c="$(_pair_sha256 "$PANEL_SPOOL_DIR/input.context")"
    grep -qE '^[0-9a-f]{64}$' <<< "$_pi_d" && grep -qE '^[0-9a-f]{64}$' <<< "$_pi_c" \
        && [ "$_pi_d" = "$_PAIR_DIFF_SHA" ] && [ "$_pi_c" = "$_PAIR_CTX_SHA" ]
}

_pair_setup() {
    local _ps_line="" _ps_rest _ps_ctx_src _ps_origin
    _PAIR=0
    _pair_resolve_anchor
    if [ "$_pair_anchor_ok" = 1 ]; then
        _ps_line="$(bash "$_pair_anchor/scripts/lib/pair-scope.sh" --root "$REVIEW_ROOT" --branch "$REVIEW_BRANCH" \
            --head "$REVIEW_HEAD" --default "$_fm_default" 2>/dev/null)" || _ps_line=""
        case "$_ps_line" in *"$_NL"*) _ps_line="" ;; esac
        grep -Eq '^(single off|single base=[0-9a-f]{40}|pair (blast|trust) base=[0-9a-f]{40} [^[:cntrl:]]+|pair refused base=([0-9a-f]{40}|none) [^[:cntrl:]]+)$' <<< "$_ps_line" || _ps_line=""
    fi
    [ -n "$_ps_line" ] || _ps_line="pair refused base=none anchor-unavailable"
    case "$_ps_line" in
        "single off"|"single base="*) return 0 ;;
        "pair refused base="*)
            _PAIR_KIND=refused
            _ps_rest="${_ps_line#pair refused base=}"
            ;;
        "pair blast base="*) _PAIR_KIND=blast; _ps_rest="${_ps_line#pair blast base=}" ;;
        "pair trust base="*) _PAIR_KIND=trust; _ps_rest="${_ps_line#pair trust base=}" ;;
        *) return 0 ;;
    esac
    _PAIR_BASE="${_ps_rest%% *}"
    _PAIR_HIT="${_ps_rest#* }"
    [ "$_PAIR_BASE" != none ] || _PAIR_BASE=""
    _PAIR=1
    _PAIR_RUN="$(od -An -N16 -tx1 /dev/urandom 2>/dev/null | tr -d ' \n')"  # swallow-ok: a short run id falls back to a hash
    grep -qE '^[0-9a-f]{32}$' <<< "$_PAIR_RUN" || _PAIR_RUN="$(printf '%s%s' "$$" "$(date +%s)" | sha256sum | cut -c1-32)"
    _PM_RUN="$_PAIR_RUN"

    _ps_ctx_src="${CTX_ARGS[1]:-}"
    if [ -n "$_PAIR_BASE" ]; then
        if git -C "$REVIEW_ROOT" diff --no-color --no-ext-diff --no-textconv --no-renames --full-index \
            "$_PAIR_BASE" "$REVIEW_HEAD" > "$PANEL_SPOOL_DIR/input.diff" 2>/dev/null && [ -s "$PANEL_SPOOL_DIR/input.diff" ]; then
            if [ -n "$_ps_ctx_src" ]; then
                cp "$_ps_ctx_src" "$PANEL_SPOOL_DIR/input.context" 2>/dev/null || { _PAIR_CFG="config-error"; _PAIR_CFG_WHY="the context file could not be copied"; rm -f "$PANEL_SPOOL_DIR/input.context"; }
            else
                : > "$PANEL_SPOOL_DIR/input.context"
            fi
            _PAIR_DIFF_SHA="$(_pair_sha256 "$PANEL_SPOOL_DIR/input.diff")"
            _PAIR_CTX_SHA="$(_pair_sha256 "$PANEL_SPOOL_DIR/input.context")"
            if [ -z "$_PAIR_CFG" ] && { ! grep -qE '^[0-9a-f]{64}$' <<< "$_PAIR_DIFF_SHA" || ! grep -qE '^[0-9a-f]{64}$' <<< "$_PAIR_CTX_SHA"; }; then
                _PAIR_CFG="config-error"
                _PAIR_CFG_WHY="the review input digest could not be computed"
            fi
            [ -n "$_PAIR_CFG" ] || _PAIR_SNAP=1
            _tmp_orig="$tmp"
            tmp="$PANEL_SPOOL_DIR/input.diff"
            CTX_ARGS=()
            if [ -s "$PANEL_SPOOL_DIR/input.context" ]; then
                CTX_ARGS=(--context-file "$PANEL_SPOOL_DIR/input.context")
            fi
        else
            _PAIR_CFG="config-error"
            _PAIR_CFG_WHY="the pinned review input could not be built"
        fi
    fi

    _PAIR_CTX="$PANEL_SPOOL_DIR/ctx.json"
    declare -F critics_config_resolve >/dev/null 2>&1 || . "$SCRIPT_DIR/../lib/critics-config.sh" 2>/dev/null
    _ps_origin="$(git -C "$REVIEW_ROOT" config --get remote.origin.url 2>/dev/null)" || _ps_origin=""  # swallow-ok: an empty origin fails the context verb closed
    if [ -z "$_PAIR_CFG" ]; then
        if critics_config_resolve "$SCRIPT_DIR" > "$PANEL_SPOOL_DIR/slot.json" 2>/dev/null \
            && node "$_PAIR_PY" context --root "$REVIEW_ROOT" --branch "$REVIEW_BRANCH" --head "$REVIEW_HEAD" \
                --slot-json "$PANEL_SPOOL_DIR/slot.json" --families "$_fm_families" --origin "$_ps_origin" \
                --anchor "$_pair_anchor" > "$_PAIR_CTX" 2> "$PANEL_SPOOL_DIR/ctx.err"; then
            CTX="$_PAIR_CTX" _pair_js slotdig > "$PANEL_SPOOL_DIR/slotdig.tsv" 2>/dev/null || : > "$PANEL_SPOOL_DIR/slotdig.tsv"
        else
            _PAIR_CFG="config-error"
            _PAIR_CFG_WHY="$(head -n 1 "$PANEL_SPOOL_DIR/ctx.err" 2>/dev/null)"  # swallow-ok: the diagnostic is optional detail
        fi
    fi
    return 0
}

_pair_seed() {
    [ "$_PAIR" = 1 ] && [ -z "$_PAIR_CFG" ] || return 0
    _pair_in_base "$1" || return 0
    _pair_a_add "$1" "$2"
}

_pair_loop() {
    local _pl_list _pl_next _pl_s _pl_untried _pl_acc _pl_rec _pl_info _pl_model _pl_prov _pl_chain _pl_fbprov _pl_trig _pl_disp
    local _pl_persp _pl_rtimeout _pl_mt _pl_secs _pl_start _pl_rc _pl_row _pl_status _pl_resp _pl_fam _pl_detail _pl_spool _pl_to
    [ "$_PAIR" = 1 ] && [ -z "$_PAIR_CFG" ] || return 0
    while [ "$(_pair_a_count)" -lt 2 ]; do
        if ! _pair_inputs_ok; then
            _PAIR_INPUTS_BAD=1
            echo "critic-panel.sh: the pinned review input changed during the run; no further pair dispatch" >&2
            break
        fi
        _pl_acc="$(_pair_a_arg)"
        if ! _pl_list="$(node "$_PAIR_PY" candidates --context "$_PAIR_CTX" --accepted "$_pl_acc" 2> "$PANEL_SPOOL_DIR/cand.err" | _pair_js candslugs)" \
            || [ -s "$PANEL_SPOOL_DIR/cand.err" ]; then
            _PAIR_CFG_WHY="$(head -n 1 "$PANEL_SPOOL_DIR/cand.err" 2>/dev/null)"  # swallow-ok: the diagnostic is optional detail
            case "$_PAIR_CFG_WHY" in
                *"disabled by the overlay"*) _PAIR_CFG="pair-row-disabled" ;;
                *) _PAIR_CFG="config-error" ;;
            esac
            echo "critic-panel.sh: $_PAIR_CFG: ${_PAIR_CFG_WHY:-the pair candidates could not be computed}" >&2
            break
        fi
        _pl_next=""
        _pl_untried=0
        while IFS= read -r _pl_s; do
            [ -n "$_pl_s" ] || continue
            if ! grep -qxF -- "$_pl_s" <<< "$_PAIR_TRIED"; then
                [ -n "$_pl_next" ] || _pl_next="$_pl_s"
                _pl_untried=$((_pl_untried + 1))
            fi
        done <<< "$_pl_list"
        [ -n "$_pl_next" ] || break
        _pair_tried_add "$_pl_next"
        _pl_rec="$PANEL_SPOOL_DIR/rec-${_pl_next//\//_}.json"
        if ! node "$_PAIR_PY" dispatch --context "$_PAIR_CTX" --slug "$_pl_next" > "$_pl_rec" 2> "$PANEL_SPOOL_DIR/disp.err"; then
            _PAIR_CFG="config-error"
            _PAIR_CFG_WHY="$(head -n 1 "$PANEL_SPOOL_DIR/disp.err" 2>/dev/null)"  # swallow-ok: the diagnostic is optional detail
            echo "critic-panel.sh: config-error: ${_PAIR_CFG_WHY:-no dispatch record for $_pl_next}" >&2
            break
        fi
        IFS="$_TAB" read -r _pl_model _pl_prov _pl_chain _pl_fbprov _pl_trig _pl_disp <<< "$(REC="$_pl_rec" _pair_js rec)"
        IFS="$_TAB" read -r _pl_persp _pl_rtimeout <<< "$(PY="$_PAIR_PY" ANCHOR="$_pair_anchor" SLUG="$_pl_next" _pair_js rowinfo 2>/dev/null)"  # swallow-ok: empty row info keeps the defaults
        [ "$_pl_chain" = "-" ] && _pl_chain=""
        [ "$_pl_fbprov" = "-" ] && _pl_fbprov=""
        [ "$_pl_trig" = "-" ] && _pl_trig=""
        [ "$_pl_persp" = "-" ] && _pl_persp=""
        [ "$_pl_rtimeout" = "-" ] && _pl_rtimeout=""
        _pl_mt="$(_resolve_member_timeout "$_pl_next" "$_pl_rtimeout")"
        _pl_secs=$(( $(_clamp_to_panel_budget "$((_pl_mt * _pl_untried))") / _pl_untried ))
        if _panel_deadline_passed || { [ "$_pl_secs" -lt "$_pl_mt" ] && [ "$_pl_secs" -lt "$SLOT_MIN_SECS" ]; }; then
            _fm_skip "$_pl_next" standby-skipped deadline
            continue
        fi
        total=$((total + 1))
        rm -f "$PANEL_SPOOL_DIR/avail.${_pl_next//\//_}"
        _pl_start="$(date +%s)"
        _pl_to=()
        [ -z "$_TIMEOUT_BIN" ] || _pl_to=("$_TIMEOUT_BIN" -k "$CRITIC_KILL_GRACE_SECS" "$_pl_secs")
        _pl_out="$(mktemp -t critic-panel-pair.XXXXXX)" || { echo "critic-panel: mktemp failed" >&2; exit 2; }
        _pl_err="$(mktemp -t critic-panel-pair-err.XXXXXX)" || { rm -f "$_pl_out"; echo "critic-panel: mktemp failed" >&2; exit 2; }
        if [ -n "$_pl_persp" ]; then
            CRITIC_MEMBER_BUDGET_SECS="$_pl_secs" ${_pl_to[@]+"${_pl_to[@]}"} bash "$CFP" --model "$_pl_model" --provider "$_pl_prov" --slug "$_pl_next" \
                --dispatch-file "$_pl_rec" --attempt 1 --perspective-file "$SCRIPT_DIR/$_pl_persp" ${CTX_ARGS[@]+"${CTX_ARGS[@]}"} < "$tmp" > "$_pl_out" 2> "$_pl_err"
            _pl_rc=$?
        else
            CRITIC_MEMBER_BUDGET_SECS="$_pl_secs" ${_pl_to[@]+"${_pl_to[@]}"} bash "$CFP" --model "$_pl_model" --provider "$_pl_prov" --slug "$_pl_next" \
                --dispatch-file "$_pl_rec" --attempt 1 ${CTX_ARGS[@]+"${CTX_ARGS[@]}"} < "$tmp" > "$_pl_out" 2> "$_pl_err"
            _pl_rc=$?
        fi
        _PM_REC="$_pl_rec"
        _PM_DISP="$_pl_disp"
        process_member "$_pl_next" "$_pl_out" "$_pl_rc" "$_pl_err" "$_pl_chain" "$_pl_persp" "$_pl_model" "$_pl_fbprov" "$_pl_trig" "$_pl_secs" "$(( $(date +%s) - _pl_start ))"
        _PM_REC=""
        _PM_DISP=""
        rm -f "$_pl_out" "$_pl_err"
        _pl_spool="$PANEL_SPOOL_DIR/avail.${_pl_next//\//_}"
        _pl_row="$(tail -n 1 "$_pl_spool" 2>/dev/null)"  # swallow-ok: an empty row reads as not ok
        _pl_status="$(printf '%s' "$_pl_row" | awk -F '\034' '{print $2}')"
        [ "$_pl_status" = ok ] || continue
        _pl_resp="$(printf '%s' "$_pl_row" | awk -F '\034' '{print $3}')"
        _pl_fam="$(_pair_family_of "$_pl_resp")"
        if [ -n "$_pl_fam" ] && ! _pair_excluded "$_pl_fam"; then
            _pair_a_add "$_pl_next" "$_pl_resp"
            [ -n "$_fm_accepted" ] || _fm_accepted="$_pl_next"
            continue
        fi
        if [ -n "$_pl_fam" ]; then _pl_detail="excluded-family:$_pl_fam"; else _pl_detail="unknown-family"; fi
        echo "panel-availability: $_pl_next unavailable reason=not-accepted ($_pl_detail)" >&2
        grep -vF -- "$_pl_row" "$_pl_spool" > "$_pl_spool.tmp" 2>/dev/null
        mv -f "$_pl_spool.tmp" "$_pl_spool"
        _queue_avail "$_pl_next" unavailable "" not-accepted "$_pl_detail"
        responded=$((responded - 1))
        total=$((total - 1))
    done
}

_pair_floor_capture() {
    local _fc_row _fc_resp
    _PAIR_FLOOR=""
    [ "$_PAIR" = 1 ] && [ -n "${_fl_why:-}" ] || return 0
    _fc_row="$(tail -n 1 "$PANEL_SPOOL_DIR/avail.${_fl_slug//\//_}" 2>/dev/null)"  # swallow-ok: an empty row reads as not ok
    [ "$(printf '%s' "$_fc_row" | awk -F '\034' '{print $2}')" = ok ] || return 0
    _fc_resp="$(printf '%s' "$_fc_row" | awk -F '\034' '{print $3}' | tr -d '\\"')"
    _PAIR_FLOOR="{\"slug\":\"$_fl_slug\",\"responding_model\":\"$_fc_resp\"}"
}

_pair_verify() {
    local _pv_tsv _pv_raiser _pv_ver _pv_total _pv_sent _pv_file _pv_dig _pv_ids
    local _pv_reason _pv_rec _pv_model _pv_prov _pv_paid _pv_refused _pv_calls _pv_left _pv_secs _pv_to _pv_rc _pv_rfam _pv_rmodel _pv_refuted _pv_idj _pv_out
    : > "$PANEL_SPOOL_DIR/vsides.jsonl"
    : > "$PANEL_SPOOL_DIR/amends.tsv"
    _pv_tsv="$(ROOT="$REVIEW_ROOT" HEAD="$REVIEW_HEAD" SPLITOUT="$PANEL_SPOOL_DIR/split.json" FIRST="$_PAIR_FIRST" SECOND="$_PAIR_SECOND" \
        DIR="$PANEL_SPOOL_DIR" _pair_js vprep 2>/dev/null)" || return 0
    while IFS="$_TAB" read -r _pv_raiser _pv_ver _pv_total _pv_sent _pv_file _pv_dig _pv_ids; do
        [ -n "$_pv_raiser" ] || continue
        _pv_reason=""; _pv_model=""; _pv_prov=""; _pv_paid=0; _pv_refused=0; _pv_calls=0; _pv_refuted=""
        _pv_rec="$PANEL_SPOOL_DIR/vrec-${_pv_ver//\//_}.json"
        if ! node "$_PAIR_PY" dispatch --context "$_PAIR_CTX" --slug "$_pv_ver" > "$_pv_rec" 2>/dev/null; then
            _pv_reason="no-dispatch"
            _pv_sent=0
        else
            IFS="$_TAB" read -r _pv_model _pv_prov _ <<< "$(REC="$_pv_rec" _pair_js rec)"
            [ "$_pv_prov" != gemini-api ] || _pv_paid=1
        fi
        if [ -z "$_pv_reason" ] && [ "$_pv_sent" -eq 0 ]; then
            _pv_reason="no-location"
        fi
        if [ -z "$_pv_reason" ]; then
            _pv_left="$(_panel_remaining)" || _pv_left=""
            if [ -n "$_pv_left" ] && [ "$_pv_left" -lt "$SLOT_MIN_SECS" ]; then
                _pv_reason="panel-deadline"
            fi
        fi
        if [ -z "$_pv_reason" ]; then
            _pv_secs="$(_clamp_to_panel_budget "$CRITIC_TIMEOUT_SECS")"
            _pv_to=()
            [ -z "$_TIMEOUT_BIN" ] || _pv_to=("$_TIMEOUT_BIN" -k "$CRITIC_KILL_GRACE_SECS" "$_pv_secs")
            _pv_out="$PANEL_SPOOL_DIR/vout-${_pv_ver//\//_}.txt"
            CRITIC_MEMBER_BUDGET_SECS="$_pv_secs" ${_pv_to[@]+"${_pv_to[@]}"} bash "$CFP" --verify-file "$_pv_file" --dispatch-file "$_pv_rec" --attempt 1 \
                --model "$_pv_model" --provider "$_pv_prov" --slug "$_pv_ver" ${CTX_ARGS[@]+"${CTX_ARGS[@]}"} \
                < /dev/null > "$_pv_out" 2> "$PANEL_SPOOL_DIR/verr-${_pv_ver//\//_}.txt"
            _pv_rc=$?
            [ "$_pv_paid" = 0 ] || _pv_calls=1
            if [ "$_pv_rc" -eq 12 ]; then
                _pv_reason="pair-reserve"
                _pv_refused=1
            elif [ "$_pv_rc" -ne 0 ]; then
                _pv_reason="call-failed"
            else
                _pv_rmodel="$(_pair_a_model "$_pv_raiser")"
                _pv_rfam="$(_pair_family_of "$_pv_rmodel")"
                _pv_refuted="$(PY="$_PAIR_PY" ROOT="$REVIEW_ROOT" HEAD="$REVIEW_HEAD" SPLITOUT="$PANEL_SPOOL_DIR/split.json" IDS="$_pv_ids" \
                    VOUT="$_pv_out" RUN="$_PAIR_RUN" VERIFIER="$_pv_ver" RESP="$_pv_model" RAISER_FAMILY="$_pv_rfam" AUTHORS="$_fm_families" \
                    _pair_js vparse 2>/dev/null)"
                [ -z "$_pv_refuted" ] || printf '%s\n' "$_pv_refuted" >> "$PANEL_SPOOL_DIR/amends.tsv"
            fi
        fi
        _pv_idj="$(printf '%s\n' "$_pv_refuted" | awk -F '\t' 'BEGIN { printf "[" } NF { printf "%s\"%s\"", (n++ ? "," : ""), $1 } END { printf "]" }')"
        printf '{"verifier_slug":"%s","responding_model":"%s","input_sha256":"%s","sent":%s,"total":%s,"refuted_ids":%s,"reason":"%s","paid":%s,"paid_calls":%s,"refused":%s}\n' \
            "$_pv_ver" "$_pv_model" "$([ "$_pv_dig" = - ] && echo '' || echo "$_pv_dig")" "$_pv_sent" "$_pv_total" "$_pv_idj" "$_pv_reason" \
            "$([ "$_pv_paid" = 1 ] && echo true || echo false)" "$_pv_calls" "$([ "$_pv_refused" = 1 ] && echo true || echo false)" \
            >> "$PANEL_SPOOL_DIR/vsides.jsonl"
    done <<< "$_pv_tsv"
}

_pair_split_stage() {
    local _ss_sum _ss_wrote _ss_n _ss_id _ss_common
    _PAIR_MET=0
    [ "$_PAIR" = 1 ] && [ -z "$_PAIR_CFG" ] && [ -n "$_PAIR_BASE" ] && [ "$_PAIR_INPUTS_BAD" = 0 ] && [ "$(_pair_a_count)" -ge 2 ] || return 0
    _pair_inputs_ok || { _PAIR_INPUTS_BAD=1; return 0; }
    _PAIR_MET=1
    [ -s "$PANEL_SPOOL_DIR/.finding-enriched.jsonl" ] || return 0
    _PAIR_FIRST="$(printf '%s\n' "$_PAIR_A" | awk -F '\t' 'NF { print $1; exit }')"
    _PAIR_SECOND="$(printf '%s\n' "$_PAIR_A" | awk -F '\t' 'NF { n++; if (n == 2) { print $1; exit } }')"
    _ss_common="$(git -C "$REVIEW_ROOT" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || _ss_common=""  # swallow-ok: an empty common dir skips the advisory file
    [ -n "$_ss_common" ] || return 0
    if ! _ss_sum="$(PY="$_PAIR_PY" ENRICHED="$PANEL_SPOOL_DIR/.finding-enriched.jsonl" LEDGER="$PANEL_LEDGER" \
        CATALOG="$_pair_anchor/scripts/handover/known-findings.json" ACCEPTED="$_PAIR_FIRST,$_PAIR_SECOND" \
        SIDE="$_ss_common/cr-advisory/$REVIEW_BRANCH.jsonl" BRANCH="$REVIEW_BRANCH" HEAD="$REVIEW_HEAD" RUN="$_PAIR_RUN" \
        SPLITOUT="$PANEL_SPOOL_DIR/split.json" WITHHELD="$PANEL_SPOOL_DIR/withheld.ids" _pair_js splitwrite 2>/dev/null)"; then
        echo "critic-panel.sh: the pair consensus filter could not run; every finding stays on the ledger" >&2
        return 0
    fi
    _PAIR_SPLIT=1
    _ss_wrote="$(printf '%s' "$_ss_sum" | node -e 'process.stdout.write(String(JSON.parse(require("fs").readFileSync(0, "utf8")).wrote))' 2>/dev/null)"  # swallow-ok: an unparsed summary reads as zero
    if [ "$_ss_wrote" != true ]; then
        echo "critic-panel.sh: the advisory side file could not be written; suggestions stay on the ledger as findings" >&2
    else
        _ss_n="$(printf '%s' "$_ss_sum" | node -e 'process.stdout.write(String(JSON.parse(require("fs").readFileSync(0, "utf8")).withheld))' 2>/dev/null)"  # swallow-ok: an unparsed summary reads as zero
        _PAIR_WITHHELD="${_ss_n:-0}"
        if [ -s "$PANEL_SPOOL_DIR/withheld.ids" ]; then
            while IFS= read -r _ss_id; do
                [ -n "$_ss_id" ] || continue
                agg_sug="$(printf '%s\n' "$agg_sug" | grep -vF -- "- [$_ss_id]:")"
            done < "$PANEL_SPOOL_DIR/withheld.ids"
        fi
    fi
    _pair_verify
}

_pair_amends() {
    local _am_id _am_reason
    : > "$PANEL_SPOOL_DIR/amend-fail.ids"
    [ -s "$PANEL_SPOOL_DIR/amends.tsv" ] || return 0
    while IFS="$_TAB" read -r _am_id _am_reason; do
        [ -n "$_am_id" ] || continue
        CR_LEDGER="$PANEL_LEDGER" bash "$LEDGER_APPEND" amend --branch "$REVIEW_BRANCH" --head "$REVIEW_HEAD" --id "$_am_id" \
            --set verdict=disproved --set reason_code=wrong --reason "$_am_reason" </dev/null >/dev/null || printf '%s\n' "$_am_id" >> "$PANEL_SPOOL_DIR/amend-fail.ids"
    done < "$PANEL_SPOOL_DIR/amends.tsv"
}

_pair_finish() {
    local _pf_result="" _pf_reason="" _pf_why="" _pf_dec="$PANEL_SPOOL_DIR/decide.json" _pf_fin="$PANEL_SPOOL_DIR/final.json"
    local _pf_verify="[]" _pf_paid="{}" _pf_first _pf_second _pf_floor _pf_cands
    [ "$_PAIR" = 1 ] || return 0
    _pair_amends
    if [ -z "$_PAIR_BASE" ]; then
        _pf_result=incomplete; _pf_reason=no-base
    elif [ -n "$_PAIR_CFG" ]; then
        _pf_result=incomplete; _pf_reason="$_PAIR_CFG"; _pf_why="$_PAIR_CFG_WHY"
    else
        PY="$_PAIR_PY" CTX="$_PAIR_CTX" LEDGER="$PANEL_LEDGER" RUN="$_PAIR_RUN" A="$(_pair_a_json)" FLOOR="$_PAIR_FLOOR" KIND="$_PAIR_KIND" \
            _pair_js decide > "$_pf_dec" 2>/dev/null || { _pf_result=incomplete; _pf_reason=config-error; }
        if [ -z "$_pf_result" ]; then
            _pf_result="$(_pair_jget "$_pf_dec" result)"
            _pf_reason="$(_pair_jget "$_pf_dec" reason)"
            _pf_why="$(_pair_jget "$_pf_dec" why)"
            if [ "$_PAIR_INPUTS_BAD" = 1 ] || ! _pair_inputs_ok; then
                _pf_result=incomplete; _pf_reason=inputs-changed; _pf_why=""
            fi
            if [ -s "$PANEL_SPOOL_DIR/vsides.jsonl" ] || [ -s "$_pf_dec" ]; then
                VSIDES="$PANEL_SPOOL_DIR/vsides.jsonl" AMENDFAIL="$PANEL_SPOOL_DIR/amend-fail.ids" PAID="$(_pair_jget "$_pf_dec" paid)" \
                    _pair_js vfinal > "$_pf_fin" 2>/dev/null && {
                    _pf_verify="$(_pair_jget "$_pf_fin" verify)"
                    _pf_paid="$(_pair_jget "$_pf_fin" paid)"
                }
            fi
        fi
    fi
    set -- pair --branch "$REVIEW_BRANCH" --head "$REVIEW_HEAD" --run "$_PAIR_RUN" --scope "$_PAIR_KIND" --result "$_pf_result"
    [ -z "$_pf_reason" ] || set -- "$@" --reason "$_pf_reason"
    if [ "$_pf_reason" != no-base ]; then
        [ -z "$_PAIR_HIT" ] || set -- "$@" --hit "$_PAIR_HIT"
        [ -z "$_PAIR_BASE" ] || set -- "$@" --base "$_PAIR_BASE"
        if [ "$_PAIR_SNAP" = 1 ]; then
            set -- "$@" --diff-sha256 "$_PAIR_DIFF_SHA" --context-sha256 "$_PAIR_CTX_SHA"
        fi
        if [ -s "$_PAIR_CTX" ]; then
            set -- "$@" --slot-sha256 "$(_pair_jget "$_PAIR_CTX" slot_sha256)" --authors "$_fm_families"
        fi
        if [ -s "$_pf_dec" ] && [ "$_pf_reason" != config-error ] && [ "$_pf_reason" != pair-row-disabled ]; then
            _pf_first="$(_pair_jget "$_pf_dec" first)"
            _pf_second="$(_pair_jget "$_pf_dec" second)"
            _pf_floor="$(_pair_jget "$_pf_dec" floor)"
            _pf_cands="$(_pair_jget "$_pf_dec" candidates)"
            [ -z "$_pf_first" ] || set -- "$@" --first "$_pf_first"
            [ -z "$_pf_second" ] || set -- "$@" --second "$_pf_second"
            [ -z "$_pf_floor" ] || [ "$_pf_reason" != floor-only ] || set -- "$@" --floor "$_pf_floor"
            [ -z "$_pf_cands" ] || set -- "$@" --candidates "$_pf_cands"
            set -- "$@" --verify "$_pf_verify" --paid-calls "$_pf_paid"
        fi
    fi
    if [ "$_pf_result" = incomplete ]; then
        echo "critic-panel.sh: k=2 pair incomplete (${_pf_reason}${_pf_why:+: $_pf_why}); re-run the panel" >&2
    fi
    if ! CR_LEDGER="$PANEL_LEDGER" bash "$LEDGER_APPEND" "$@" </dev/null; then
        echo "critic-panel.sh: CR-ledger pair append failed; this run is NOT certified" >&2
        exit 5
    fi
}

CRITIC_PARALLEL="${CRITIC_PARALLEL:-0}"
if [ "$CRITIC_PARALLEL" != "0" ] && [ "$CRITIC_PARALLEL" != "1" ]; then
    echo "critic-panel.sh: CRITIC_PARALLEL=$CRITIC_PARALLEL invalid, using 0" >&2
    CRITIC_PARALLEL="0"
fi

_TIMEOUT_BIN="$(command -v timeout 2>/dev/null)" || _TIMEOUT_BIN=""
if [ -z "$_TIMEOUT_BIN" ]; then
    echo "critic-panel.sh: 'timeout' not found — per-member hang protection disabled" >&2
fi

CHECK_MODE="0"
CHECK_ALL_TIERS="0"
WORKTREE=""
CTX_ARGS=()
HEAD_PIN=""
BRANCH_PIN=""
PIN_REF=""
BASE_PIN=""
BASE_REF=""
while [ $# -gt 0 ]; do
    case "$1" in
        --head)
            if [ $# -lt 2 ] || [ -z "$2" ]; then
                echo "critic-panel.sh: --head requires a commit SHA" >&2
                usage
                exit 2
            fi
            _require_sha_pin --head "$2"
            HEAD_PIN="$2"
            shift 2
            ;;
        --base)
            if [ $# -lt 2 ] || [ -z "$2" ]; then
                echo "critic-panel.sh: --base requires a branch name" >&2
                usage
                exit 2
            fi
            case "$2" in
                *[!A-Za-z0-9._/+-]*)
                    echo "critic-panel.sh: --base contains unsupported characters (got: $2)" >&2
                    exit 2
                    ;;
            esac
            BASE_REF="$2"
            shift 2
            ;;
        --base-sha)
            if [ $# -lt 2 ] || [ -z "$2" ]; then
                echo "critic-panel.sh: --base-sha requires a commit SHA" >&2
                usage
                exit 2
            fi
            _require_sha_pin --base-sha "$2"
            BASE_PIN="$2"
            shift 2
            ;;
        --branch)
            if [ $# -lt 2 ] || [ -z "$2" ]; then
                echo "critic-panel.sh: --branch requires a branch name" >&2
                usage
                exit 2
            fi
            case "$2" in
                *[!A-Za-z0-9._/+-]*)
                    echo "critic-panel.sh: --branch contains unsupported characters (got: $2)" >&2
                    exit 2
                    ;;
            esac
            BRANCH_PIN="$2"
            shift 2
            ;;
        --pin-ref)
            if [ $# -lt 2 ] || [ -z "$2" ]; then
                echo "critic-panel.sh: --pin-ref requires a ref name" >&2
                usage
                exit 2
            fi
            case "$2" in
                -*|*[!A-Za-z0-9._/+-]*)
                    echo "critic-panel.sh: --pin-ref must be a plain ref name, not an option or a revision expression (got: $2)" >&2
                    exit 2
                    ;;
            esac
            PIN_REF="$2"
            shift 2
            ;;
        --check)
            CHECK_MODE="1"
            shift
            ;;
        --all-tiers)
            CHECK_ALL_TIERS="1"
            shift
            ;;
        --worktree)
            if [ $# -lt 2 ] || [ -z "$2" ]; then
                echo "critic-panel.sh: --worktree requires a path" >&2
                usage
                exit 2
            fi
            WORKTREE="$2"
            shift 2
            ;;
        --context-file)
            if [ $# -lt 2 ]; then
                echo "critic-panel.sh: --context-file requires a file" >&2
                usage
                exit 2
            fi
            if [ -n "$2" ]; then
                if [ ! -f "$2" ] || [ ! -r "$2" ]; then
                    echo "critic-panel.sh: --context-file '$2' is not a readable file" >&2
                    exit 2
                fi
                CTX_ARGS=(--context-file "$(cd "$(dirname "$2")" && pwd)/$(basename "$2")")
            fi
            shift 2
            ;;
        *)
            echo "critic-panel.sh: unknown option $1" >&2
            usage
            exit 2
            ;;
    esac
done

if [ -n "$PIN_REF" ] && [ -z "$BRANCH_PIN" ]; then
    echo "critic-panel.sh: --pin-ref requires --branch, the branch the pinned commit is stamped under" >&2
    usage
    exit 2
fi

if [ "$CHECK_MODE" = "1" ] && [ -n "$WORKTREE" ]; then
    echo "critic-panel.sh: --worktree cannot be combined with --check" >&2
    usage
    exit 2
fi

if [ "$CHECK_MODE" = "1" ]; then
    check_rows="$(REG="$REG" node -e '
  const fs = require("fs");
  const reg = process.env.REG;
  try {
    const j = JSON.parse(fs.readFileSync(reg, "utf8"));
    const p = (j.panel || []).filter(r => r.slug && r.model);
    if (!p.length) throw new Error("no rows");
    process.stdout.write(p.map(r => r.slug + "\t" + r.model + "\t" + (r.tier || "-") + "\t" + (r.route_provider || r.provider || "-")).join("\n"));
  } catch (e) {
    process.exit(7);
  }
' 2>/dev/null)" || check_rows=""

    if [ -z "${check_rows:-}" ]; then
        echo "critic-panel.sh: registry $REG missing/invalid/empty — anchor-only ($ANCHOR_SLUG)" >&2
        check_rows="${ANCHOR_SLUG}	${ANCHOR_MODEL}	paid	${ANCHOR_PROVIDER}"
    fi

    check_prompt="$(mktemp -t critic-panel-check.XXXXXX)" || {
        [ -n "$_MERGED_REG" ] && rm -f "$_MERGED_REG"
        echo "critic-panel: mktemp failed" >&2
        exit 2
    }
    trap 'rm -f "$check_prompt"; [ -n "$_MERGED_REG" ] && rm -f "$_MERGED_REG"' EXIT
    printf '%s' 'Reply with exactly: ok' > "$check_prompt"

    check_failed="0"
    while IFS="	" read -r slug model tier row_provider; do
        [ -n "$slug" ] || continue
        [ "$row_provider" = "-" ] && row_provider=""
        [ "$tier" = "-" ] && tier=""
        case "$row_provider" in
            openai-codex|claude-api|api|claude-subscription|subscription|gemini-api) _ck_launchable=1 ;;
            *) _ck_launchable=0 ;;
        esac
        if [ "$tier" = "paid" ] && [ "$CHECK_ALL_TIERS" != "1" ] && [ "$_ck_launchable" = 1 ]; then
            echo "row $slug: skipped (paid)"
            continue
        fi
        if ! _ck_model="$(bash "$SCRIPT_DIR/critic-model.sh" "$model")"; then
            echo "row $slug: dead (the model list names no model for $model)"
            check_failed="1"
            continue
        fi
        model="$_ck_model"
        case "$row_provider" in
            openai-codex)
                _ck_ws="$(tmpdir)" || { echo "critic-panel: mktemp failed" >&2; exit 2; }
                CODEX_EXEC_TIMEOUT=120 bash "$CODEX_DISPATCH" --review-scratch "$_ck_ws" --model "$model" "$(cat "$check_prompt")" </dev/null >/dev/null 2>&1
                rc=$?
                rm -rf "$_ck_ws" ;;
            claude-api|api|claude-subscription|subscription|gemini-api)
                _ck_ws="$(tmpdir)" || { echo "critic-panel: mktemp failed" >&2; exit 2; }
                printf 'diff --git a/x b/x\n--- a/x\n+++ b/x\n@@ -1 +1 @@\n-a\n+b\n' \
                    | CR_LEDGER="$_ck_ws/ledger.jsonl" CRITIC_MEMBER_BUDGET_SECS=120 bash "$CFP" --model "$model" --slug "$slug" --provider "$row_provider" >/dev/null 2>&1
                rc=$?
                rm -rf "$_ck_ws"
                [ "$rc" -ne 4 ] || rc=0
                if [ "$rc" -eq 5 ]; then
                    echo "row $slug: skipped (its launcher declined, exit 5)"
                    continue
                fi ;;
            github-app)
                echo "row $slug: skipped (GitHub app, nothing to launch)"
                continue ;;
            *)
                echo "row $slug: dead (no launcher for provider '${row_provider:-none}')"
                check_failed="1"
                continue ;;
        esac
        if [ "$rc" -eq 0 ]; then
            echo "row $slug: ok"
        else
            echo "row $slug: dead (rc=$rc)"
            check_failed="1"
        fi
    done << CHECKROWSEOF
$check_rows
CHECKROWSEOF

    [ -r "$SCRIPT_DIR/../lib/coderabbit-available.sh" ] && . "$SCRIPT_DIR/../lib/coderabbit-available.sh"
    _eff=""
    while IFS="	" read -r slug mode required provider; do
        [ -n "$slug" ] || continue
        why=""
        case "$provider" in
            github-app)
                if ! command -v cr_app_configured >/dev/null 2>&1 || ! cr_app_configured "$PWD"; then
                    why="CodeRabbit app not armed"
                fi ;;
            claude-api)
                [ "${HIMMEL_API_LANE:-}" = "on" ] || why="api lane is OFF" ;;
        esac
        if [ -z "$why" ]; then state="selected"
        elif [ "$required" = "true" ]; then state="unavailable($why)"
        else state="absent($why)"; fi
        echo "reviewer $slug: mode=$mode required=$required state=$state"
        case "$state" in absent*) ;; *) _eff="$_eff $slug" ;; esac
    done << REVIEWERSEOF
$(REG="$REG" node -e '
  try {
    const j = JSON.parse(require("fs").readFileSync(process.env.REG, "utf8"));
    const p = (Array.isArray(j.panel) ? j.panel : []).filter(r => r && typeof r.slug === "string");
    process.stdout.write(p.map(r => [r.slug,
      r.mode || (r.provider === "github-app" ? "best-effort" : "hard"),
      r.required === true ? "true" : "false",
      r.route_provider === "claude-api" ? "claude-api" : (r.provider || "-")].join("\t")).join("\n"));
  } catch (e) { process.exit(7); }
' 2>/dev/null)
REVIEWERSEOF
    echo "effective reviewers:$_eff"

    rm -f "$check_prompt"
    [ -n "$_MERGED_REG" ] && rm -f "$_MERGED_REG"
    trap - EXIT
    [ "$check_failed" -eq 0 ] || exit 1
    exit 0
fi

_verify_head_pin() {
    if [ -n "$BRANCH_PIN" ] && [ -z "$PIN_REF" ]; then
        if [ -z "$1" ]; then
            echo "critic-panel.sh: REFUSING --branch $BRANCH_PIN — no git worktree here to verify the pin against" >&2
            exit 7
        fi
        _live_branch="$(git -C "$1" rev-parse --abbrev-ref HEAD 2>/dev/null)" || _live_branch=""
        if [ "$_live_branch" != "$BRANCH_PIN" ]; then
            echo "critic-panel.sh: REFUSING — $1 is on branch ${_live_branch:-<unresolvable>} but the review was pinned to $BRANCH_PIN; a switch to another branch (even one sitting at the same commit) means this review would be stamped for a branch it did not come from. Re-run /pr-check from step 1." >&2
            exit 7
        fi
    fi
    [ -n "$HEAD_PIN" ] || return 0
    if [ -z "$1" ]; then
        echo "critic-panel.sh: REFUSING --head $HEAD_PIN — no git worktree here to verify the pin against" >&2
        exit 7
    fi
    _pin="$(git -C "$1" rev-parse --verify --quiet "$HEAD_PIN^{commit}" 2>/dev/null)" || _pin=""
    if [ -z "$_pin" ]; then
        echo "critic-panel.sh: REFUSING --head $HEAD_PIN — not a commit in $1" >&2
        exit 7
    fi
    if [ "$_pin" != "$2" ] && [ -n "$PIN_REF" ]; then
        echo "critic-panel.sh: REFUSING — --pin-ref $PIN_REF names ${2:-<unresolvable>} but the review was pinned to --head $_pin; the ref is not the commit the caller captured, so this review would be stamped against a SHA it never covered." >&2
        exit 7
    fi
    if [ "$_pin" != "$2" ]; then
        echo "critic-panel.sh: REFUSING — $1 is at ${2:-<unresolvable>} but the review was pinned to $_pin; the checkout moved since the caller captured its inputs, so this review would be stamped against a SHA it never covered. Re-run /pr-check from step 1." >&2
        exit 7
    fi
}

_resolve_pin_ref_head() {
    if [ -z "$1" ]; then
        echo "critic-panel.sh: REFUSING --pin-ref $PIN_REF — no git worktree here to resolve the ref in" >&2
        exit 7
    fi
    _head="$(git -C "$1" rev-parse --verify --quiet "$PIN_REF^{commit}")" || { echo "critic-panel.sh: REFUSING --pin-ref $PIN_REF — not a commit in $1" >&2; exit 7; }
}

_resolve_base_ref() {
    _rb="${BASE_REF:-${CR_BASE_BRANCH:-}}"
    if [ -z "$_rb" ]; then
        _oh="$(git -C "$1" symbolic-ref refs/remotes/origin/HEAD 2>/dev/null)" || _oh=""
        case "$_oh" in
            refs/remotes/origin/*) _rb="${_oh#refs/remotes/origin/}" ;;
        esac
        [ -n "$_rb" ] || _rb="main"
    fi
    cr_resolve_base_ref "$1" "$_rb"
}

_verify_base_pin() {
    [ -n "$BASE_PIN" ] || return 0
    if [ -z "$1" ]; then
        echo "critic-panel.sh: REFUSING --base-sha $BASE_PIN — no git worktree here to verify the pin against" >&2
        exit 7
    fi
    _bpin="$(git -C "$1" rev-parse --verify --quiet "$BASE_PIN^{commit}" 2>/dev/null)" || _bpin=""
    if [ -z "$_bpin" ]; then
        echo "critic-panel.sh: REFUSING --base-sha $BASE_PIN — not a commit in $1" >&2
        exit 7
    fi
    _base_ref="$(_resolve_base_ref "$1")"
    if [ -n "$PIN_REF" ]; then
        _blive="$(git -C "$1" merge-base "$_base_ref" "$PIN_REF")" || _blive=""
        if [ "$_blive" != "$_bpin" ]; then
            echo "critic-panel.sh: REFUSING — the merge base of $_base_ref with $PIN_REF is at ${_blive:-<unresolvable>} but the review was pinned to base $_bpin; the base branch moved since the caller captured its inputs, so the reviewed diff is not the one the caller computed. Re-run /pr-check from step 1." >&2
            exit 7
        fi
    elif ! git -C "$1" merge-base --is-ancestor "$_bpin" "$_base_ref" 2>/dev/null; then
        _blive="$(git -C "$1" rev-parse --verify --quiet "$_base_ref^{commit}" 2>/dev/null)" || _blive=""
        echo "critic-panel.sh: REFUSING — the review was pinned to base $_bpin, which is not on the history of $_base_ref (at ${_blive:-<unresolvable>}). Re-run /pr-check from step 1." >&2
        exit 7
    fi
}

_fork_upstream_base() {
    command -v jq >/dev/null 2>&1 || return 0
    _fk_reg="${HIMMEL_REPO:-$SCRIPT_DIR/../..}/scripts/guardrails/himmel-adapters.json"
    [ -r "$_fk_reg" ] || return 0
    _fk_url="$(git -C "$1" remote get-url origin 2>/dev/null)" || return 0  # swallow-ok: fork detection is best effort; a failure keeps the normal base...head review
    _fk_nwo="$(printf '%s\n' "$_fk_url" | sed -nE 's#.*github\.com[:/]([^/]+/[^/]+)$#\1#p' | sed 's#\.git$##')"
    [ -n "$_fk_nwo" ] || return 0
    _fk_up="$(jq -r --arg n "$_fk_nwo" '.[] | select((.nwo | ascii_downcase) == ($n | ascii_downcase)) | .upstream // empty' "$_fk_reg" 2>/dev/null)"  # swallow-ok: fork detection is best effort; a failure keeps the normal base...head review
    [ -n "$_fk_up" ] || return 0
    _fk_upl="$(printf '%s' "$_fk_up" | tr '[:upper:]' '[:lower:]')"
    _fk_remote=""
    for _r in $(git -C "$1" remote); do
        case "$(git -C "$1" remote get-url "$_r" 2>/dev/null | tr '[:upper:]' '[:lower:]')" in  # swallow-ok: fork detection is best effort; a failure keeps the normal base...head review
            *"/$_fk_upl"|*"/$_fk_upl.git"|*":$_fk_upl"|*":$_fk_upl.git") _fk_remote="$_r"; break ;;
        esac
    done
    [ -n "$_fk_remote" ] || return 0
    _fk_bmb="$(git -C "$1" merge-base "$2" "$3" 2>/dev/null)" || return 0  # swallow-ok: fork detection is best effort; a failure keeps the normal base...head review
    _ref="$(git -C "$1" symbolic-ref -q "refs/remotes/$_fk_remote/HEAD")" || return 0  # swallow-ok: no upstream default known keeps the normal base...head review
    _mb="$(git -C "$1" merge-base "$_ref" "$3" 2>/dev/null)" || return 0  # swallow-ok: fork detection is best effort; a failure keeps the normal base...head review
    [ "$_mb" != "$_fk_bmb" ] || return 0
    git -C "$1" merge-base --is-ancestor "$_fk_bmb" "$_mb" 2>/dev/null || return 0
    _fk_n="$(git -C "$1" rev-list --count "$_fk_bmb..$_mb" 2>/dev/null)" || return 0  # swallow-ok: fork detection is best effort; a failure keeps the normal base...head review
    echo "critic-panel.sh: fork PR — reviewing only our authored delta; $_fk_n upstream-authored commit(s) excluded (${_ref#refs/remotes/})" >&2
    printf '%s\n' "$_mb"
}

if [ -n "$WORKTREE" ]; then
    _inside="$(git -C "$WORKTREE" rev-parse --is-inside-work-tree 2>/dev/null)" || _inside=""
    if [ "$_inside" != "true" ]; then
        echo "critic-panel.sh: --worktree path is not a git worktree: $WORKTREE" >&2
        exit 3
    fi
    REVIEW_ROOT="$(git -C "$WORKTREE" rev-parse --show-toplevel 2>/dev/null)" || REVIEW_ROOT=""
    if [ -z "$REVIEW_ROOT" ]; then
        echo "critic-panel.sh: cannot resolve worktree root for: $WORKTREE" >&2
        exit 3
    fi
    _base="$(_resolve_base_ref "$REVIEW_ROOT")"
    if [ -n "$PIN_REF" ]; then
        _resolve_pin_ref_head "$REVIEW_ROOT"
    else
        _head="$(git -C "$REVIEW_ROOT" rev-parse HEAD 2>/dev/null)" || _head=""
    fi
    _verify_head_pin "$REVIEW_ROOT" "$_head"
    _verify_base_pin "$REVIEW_ROOT"
    _range="${BASE_PIN:-$_base}...$_head"
    _fork_mb="$(_fork_upstream_base "$REVIEW_ROOT" "${BASE_PIN:-$_base}" "$_head")"
    _range_label="$_base...HEAD"
    if [ -n "$_fork_mb" ]; then
        _range="$_fork_mb..$_head"
        _range_label="$_range"
    fi
    diff_in="$(git -C "$REVIEW_ROOT" diff "$_range")"
    _diff_rc=$?
    if [ "$_diff_rc" -ne 0 ]; then
        echo "critic-panel.sh: git diff $_range_label failed in $REVIEW_ROOT (rc=$_diff_rc)" >&2
        exit 5
    fi
    if [ -z "$diff_in" ]; then
        echo "critic-panel.sh: REFUSING empty --worktree diff (git -C $REVIEW_ROOT diff $_range_label produced no output)" >&2
        exit 4
    fi
else
    diff_in="$(cat)"
    if [ -z "$diff_in" ]; then
        echo "critic-panel.sh: REFUSING empty stdin diff (no diff was piped in)" >&2
        exit 4
    fi
    REVIEW_ROOT="$(git rev-parse --show-toplevel 2>/dev/null)" || REVIEW_ROOT=""
    _head=""
    if [ -n "$PIN_REF" ]; then
        _resolve_pin_ref_head "$REVIEW_ROOT"
    elif [ -n "$REVIEW_ROOT" ]; then
        _head="$(git -C "$REVIEW_ROOT" rev-parse HEAD 2>/dev/null)" || _head=""
    fi
    _verify_head_pin "$REVIEW_ROOT" "$_head"
    _verify_base_pin "$REVIEW_ROOT"
    if [ -z "$REVIEW_ROOT" ]; then
        echo "critic-panel.sh: stdin review outside a git worktree — CR-ledger self-append skipped" >&2
        _SKIP_LEDGER=1
        REVIEW_HEAD=""
        REVIEW_BRANCH=""
    fi
fi

if [ "${_SKIP_LEDGER:-0}" != "1" ]; then
    REVIEW_HEAD="$_head"
    if [ -n "$BRANCH_PIN" ]; then
        REVIEW_BRANCH="$BRANCH_PIN"
    else
        REVIEW_BRANCH="$(git -C "$REVIEW_ROOT" rev-parse --abbrev-ref HEAD 2>/dev/null)" || REVIEW_BRANCH=""
    fi
    if [ -z "$REVIEW_HEAD" ] || [ -z "$REVIEW_BRANCH" ]; then
        echo "critic-panel.sh: cannot resolve reviewed head/branch in $REVIEW_ROOT" >&2
        exit 5
    fi
    if [ -n "${CR_LEDGER:-}" ]; then
        PANEL_LEDGER="$CR_LEDGER"
    else
        _common_dir="$(git -C "$REVIEW_ROOT" rev-parse --git-common-dir 2>/dev/null)" || _common_dir=""
        if [ -z "$_common_dir" ]; then
            echo "critic-panel.sh: cannot resolve git common dir for ledger in $REVIEW_ROOT" >&2
            exit 5
        fi
        case "$_common_dir" in
            /*) PANEL_LEDGER="$_common_dir/cr-critic-scores.jsonl" ;;
            *) PANEL_LEDGER="$REVIEW_ROOT/$_common_dir/cr-critic-scores.jsonl" ;;
        esac
    fi
    if [ ! -r "$LEDGER_APPEND" ]; then
        echo "critic-panel.sh: ledger append helper is not readable: $LEDGER_APPEND" >&2
        exit 5
    fi
    export REVIEW_ROOT CR_TARGET_HEAD="$REVIEW_HEAD" CR_TARGET_BRANCH="$REVIEW_BRANCH" CR_LEDGER="$PANEL_LEDGER"
    if [ -z "${CR_TARGET_PR:-}" ]; then
        CR_TARGET_PR="$(gh pr list --state open --head "$REVIEW_BRANCH" --json number --jq '.[0].number' 2>/dev/null || true)"  # swallow-ok: no PR (or no gh) leaves the key empty
    fi
    export CR_TARGET_PR
fi

case ",$TIER_FILTER," in
    *,paid,*)
        _tg_verdict="nontrivial"; _tg_reason="gate-unavailable"
        if [ -r "$SCRIPT_DIR/triviality-gate.sh" ]; then
            # shellcheck source=scripts/cr/triviality-gate.sh
            # shellcheck disable=SC1091
            . "$SCRIPT_DIR/triviality-gate.sh"
            set +e
            _tg_result="$(classify_triviality "$diff_in")"
            _tg_rc=$?
            if [ "$_tg_rc" -eq 0 ] && [ -n "$_tg_result" ]; then
                _tg_verdict="${_tg_result%%$'\t'*}"
                _tg_reason="${_tg_result#*$'\t'}"
            else
                echo "critic-panel.sh: triviality gate failed (rc=$_tg_rc) - paid tier kept" >&2
            fi
        else
            echo "critic-panel.sh: triviality-gate.sh not readable at $SCRIPT_DIR - gate skipped, paid tier kept" >&2
        fi
        if [ "$_tg_verdict" = "trivial" ]; then
            _new_filter=""
            _tg_ifs="$IFS"; IFS=','
            for _t in $TIER_FILTER; do
                [ "$_t" = "paid" ] && continue
                if [ -n "$_new_filter" ]; then _new_filter="$_new_filter,$_t"; else _new_filter="$_t"; fi
            done
            IFS="$_tg_ifs"
            if [ -z "$_new_filter" ]; then
                _tg_keep_one=1
                echo "critic-panel.sh: triviality-gate verdict=trivial ($_tg_reason) would have stripped the ONLY requested tier (paid), and a claude-only run leaves clear-cr-marker no responder row - keeping exactly ONE external critic so a trivial diff stays shippable. One cheap call by design; CR_TRIVIALITY_OVERRIDE=full runs the whole panel." >&2
            else
                TIER_FILTER="$_new_filter"
                echo "critic-panel.sh: triviality-gate verdict=trivial ($_tg_reason) - paid tier skipped (CR_TRIVIALITY_OVERRIDE=full to force)" >&2
            fi
        fi
        ;;
esac

rows="$(REG="$REG" TIER_FILTER="$TIER_FILTER" node -e '
  const fs = require("fs");
  const reg  = process.env.REG;
  const tiers = (process.env.TIER_FILTER || "free").split(",").map(t => t.trim());
  try {
    const j = JSON.parse(fs.readFileSync(reg, "utf8"));
    // A non-array panel, or a null/non-object row, must be IGNORED rather
    // than throw: "usable" means exactly the rows we can act on, so one
    // malformed row should not condemn an otherwise-fine registry to rc=7.
    // (No backticks in this comment: shellcheck reads them as SC2016
    // command-substitution-in-single-quotes inside the node -e block.)
    // "usable" must require a non-empty tier too, not just slug+model: the
    // rc=8 exit below MEANS "the registry is fine, you asked for a tier nobody
    // has". A tier-less row can never match ANY filter, so counting it as
    // usable would report a MALFORMED registry (every row missing tier) as
    // rc=8 "no tier match" instead of rc=7 "invalid" — undermining the very
    // distinction this split exists to draw.
    const panel = Array.isArray(j.panel) ? j.panel : [];
    const nonEmptyStr = (v) => typeof v === "string" && v.trim().length > 0;
    const usable = panel.filter(r =>
      r && typeof r === "object" &&
      nonEmptyStr(r.slug) && nonEmptyStr(r.model) && nonEmptyStr(r.tier)
    );
    const p = usable.filter(r => tiers.includes(r.tier));
    // Distinct exits so the caller can tell "registry broken" (7) from
    // "registry fine, but no row matches the requested tier" (8) — collapsing
    // both into one "missing/invalid/empty" message sent a run
    // hunting a registry that was present and valid all along.
    if (!p.length) process.exit(usable.length ? 8 : 7);
    // "-" placeholder for empty middle fields: tab is IFS WHITESPACE in the
    // bash readers, so consecutive tabs collapse and a non-empty 4th field
    // would shift LEFT into the perspective slot (the field-shift bug).
    // Field 4 = the fallback CHAIN: the ordered "fallback_models"
    // array, comma-joined; a legacy "fallback_model" string is a 1-element chain
    // for back-compat; "-" when empty. Model names never contain a comma or tab.
    // Field 5 = ROUTE_PROVIDER: OPT-IN per row. When set, it is the
    // explicit --provider handed to critic-first-pass.sh for the primary
    // dispatch, so a model id cannot fall to a default provider. Deliberately
    // a SEPARATE key from the descriptive "provider" metadata. Fallback-chain
    // members are not given it.
    // Field 6 = FALLBACK_TRIGGER: OPT-IN per row. "any" widens
    // the process_member retry condition to ANY non-zero rc/timeout instead
    // of requiring a quota-exhaustion signature match — for a same-tier
    // candidate chain (e.g. all OpenRouter free models) any failure on one
    // candidate is reason enough to try the next. "-" (unset) keeps the
    // exhaustion-only default for every other row.
    // Field 8 = TIMEOUT_SECS: OPT-IN per row. Overrides the
    // shared CRITIC_TIMEOUT_SECS wall-clock budget for THIS member only
    // (e.g. glm needs more headroom than codex on a large diff). "-" (unset)
    // -> the shared default; bash validates positivity (see
    // _resolve_member_timeout), same as CRITIC_TIMEOUT_SECS itself.
    process.stdout.write(p.map(r => {
      let chain = Array.isArray(r.fallback_models) ? r.fallback_models
                : (r.fallback_model ? [r.fallback_model] : []);
      chain = chain.filter(m => typeof m === "string" && m.length);
      const fb = chain.length ? chain.join(",") : "-";
      return r.slug + "\t" + r.model + "\t" + (r.perspective || "-") + "\t" + fb + "\t" + (r.route_provider || "-") + "\t" + (r.fallback_trigger || "-") + "\t" + (r.fallback_provider || "-") + "\t" + (r.timeout_secs || "-");
    }).join("\n"));
  } catch (e) {
    process.exit(7);
  }
' 2>/dev/null)" || rows_rc=$?

_tier_excluded_raw=""
if [ -n "${rows:-}" ]; then
    _tier_excluded_raw="$(REG="$REG" TIER_FILTER="$TIER_FILTER" node -e '
      const fs = require("fs");
      const reg = process.env.REG;
      const tiers = (process.env.TIER_FILTER || "free").split(",").map(t => t.trim());
      try {
        const j = JSON.parse(fs.readFileSync(reg, "utf8"));
        const panel = Array.isArray(j.panel) ? j.panel : [];
        const nonEmptyStr = (v) => typeof v === "string" && v.trim().length > 0;
        const usable = panel.filter(r => r && typeof r === "object" &&
            nonEmptyStr(r.slug) && nonEmptyStr(r.model) && nonEmptyStr(r.tier));
        const excluded = usable.filter(r => !tiers.includes(r.tier));
        process.stdout.write(excluded.map(r => r.slug + "\t" + r.tier).join("\n"));
      } catch (e) { /* fail-open: no exclusion list */ }
    ' 2>/dev/null)"
fi

if [ -z "${rows:-}" ]; then
    case "${rows_rc:-0}" in
        8)
            echo "critic-panel.sh: no critics in $REG match tier(s) '$TIER_FILTER' — falling back to the PAID anchor ($ANCHOR_SLUG/$ANCHOR_MODEL), which SPENDS the OpenAI bank (CR_PROFILE=none for claude-only)" >&2
            ;;
        7)
            echo "critic-panel.sh: registry $REG missing/invalid/empty — anchor-only ($ANCHOR_SLUG)" >&2
            ;;
        *)
            echo "critic-panel.sh: registry $REG parse failed unexpectedly (rc=${rows_rc:-0}) — anchor-only ($ANCHOR_SLUG)" >&2
            ;;
    esac
    rows="${ANCHOR_SLUG}	${ANCHOR_MODEL}	-	-	${ANCHOR_PROVIDER}	-	-	-"
fi

_FM=0
_fm_plan=""
_fm_slot_rows=""
_fm_families=""
if [ "${_SKIP_LEDGER:-0}" != "1" ]; then
    _fm_key="$(
        exec 2>/dev/null
        . "$SCRIPT_DIR/../lib/load-dotenv.sh" || exit 3
        declare -F load_policy >/dev/null 2>&1 || exit 3
        load_policy --root "$(_load_dotenv_primary_for "$SCRIPT_DIR/../..")" CR_IMPL_FAMILY_SINCE 2>/dev/null || exit 4
        if [ "${CR_IMPL_FAMILY_SINCE+set}" = set ]; then printf '%s.' "$CR_IMPL_FAMILY_SINCE"; fi
    )"
    case "$?" in
        0) ;;
        4) echo "critic-panel.sh: could not load CR_IMPL_FAMILY_SINCE (~/.himmel/config.json or .env unreadable) - dispatching nothing (exit 9)" >&2; exit 9 ;;
        *) _fm_key="" ;;
    esac
    if [ -n "$_fm_key" ]; then
        _fm_default="$(BASH_ENV='' bash -c '. "$1" && default_branch "$2"' _ "$SCRIPT_DIR/../guardrails/lib.sh" "$REVIEW_ROOT")" || _fm_default=""
        _fm_state="$(cd "$REVIEW_ROOT" && FM_LIB="$SCRIPT_DIR/../lib/model-family.cjs" FM_KEY="$_fm_key" FM_DEFAULT="$_fm_default" \
            FM_TIP="$REVIEW_HEAD" FM_BRANCH="$REVIEW_BRANCH" FM_LEDGER="$PANEL_LEDGER" \
            FM_RECORD="$(git -C "$REVIEW_ROOT" rev-parse --path-format=absolute --git-common-dir)/cr-impl-family/$REVIEW_BRANCH" LINES="$SCRIPT_DIR/ledger-lines.js" node -e '
          const fs = require("fs"), e = process.env;
          try {
            const mf = require(e.FM_LIB);
            let lines = [], pick = (file) => fs.readFileSync(file, "utf8").split("\n").filter(Boolean);
            try { pick = require(e.LINES); } catch (err) { if (err.code !== "MODULE_NOT_FOUND") throw err; }
            try { lines = pick(e.FM_LEDGER, { values: [e.FM_BRANCH] }); } catch (err) { if (err.code !== "ENOENT") throw err; }
            const rows = lines.map((l) => { try { return JSON.parse(l); } catch { return null; } });
            const cut = mf.mode({ key: e.FM_KEY.slice(0, -1), defaultBranch: e.FM_DEFAULT, tip: e.FM_TIP, branch: e.FM_BRANCH, rows });
            if (cut.mode === "legacy") { console.log("legacy"); process.exit(0); }
            if (cut.mode !== "family") { console.log("refuse\t" + cut.reason); process.exit(0); }
            const a = mf.authors(rows, e.FM_BRANCH, e.FM_RECORD);
            if (a.unverified) console.log("refuse\timpl-family-unverified");
            else if (a.unknown.length) console.log("refuse\timpl-family-unknown source=" + a.unknown[0]);
            else if (!a.ready) console.log("refuse\tno-impl-family");
            else console.log("family\t" + a.families.join(","));
          } catch (err) { console.log("refuse\tfamily-module"); }' 2>/dev/null)" || _fm_state="refuse	family-module"
        case "$_fm_state" in
            legacy) ;;
            family*)
                _fm_families="${_fm_state#family	}"
                declare -F critics_config_slot >/dev/null 2>&1 || . "$SCRIPT_DIR/../lib/critics-config.sh" 2>/dev/null
                if ! _fm_slot="$(critics_config_slot "$SCRIPT_DIR")"; then
                    echo "critic-panel.sh: review-family mode for $REVIEW_BRANCH: reason=slot-unreadable (critics_config_slot failed) - dispatching nothing (exit 9)" >&2
                    exit 9
                fi
                _pair_resolve_anchor
                _fm_plan="$(FM_LIB="$SCRIPT_DIR/../lib/model-family.cjs" FM_REG="$REG" FM_SLOT="$_fm_slot" FM_LEDGER="$PANEL_LEDGER" \
                    FM_PAIR="$_PAIR_PY" FM_ANCHOR="$_pair_anchor" FM_BRANCH="$REVIEW_BRANCH" FM_FAMILIES="$_fm_families" LINES="$SCRIPT_DIR/ledger-lines.js" node -e '
                  const fs = require("fs"), e = process.env, mf = require(e.FM_LIB);
                  const pairOnly = new Set();
                  try {
                    const P = require(e.FM_PAIR), b = P.baseRegistry(e.FM_ANCHOR);
                    if (b.standby !== undefined && !Array.isArray(b.standby)) throw new Error("standby must be an array");
                    for (const r of (b.standby || [])) {
                      if (r && typeof r.slug === "string" && !P.roles(r, b).includes("standby")) pairOnly.add(r.slug);
                    }
                  } catch (err) {
                    fs.writeSync(1, String(err.message)); process.exit(3);
                  }
                  const reg = JSON.parse(fs.readFileSync(e.FM_REG, "utf8"));
                  const list = (k) => (Array.isArray(reg[k]) ? reg[k] : []);
                  const fams = e.FM_FAMILIES.split(",").filter(Boolean);
                  const slot = e.FM_SLOT.split("\n").filter(Boolean).map((l) => l.split("\t"));
                  const slugs = slot.map((s) => s[0]);
                  let sticky = "";
                  try {
                    let pick = (file) => fs.readFileSync(file, "utf8").split("\n").filter(Boolean);
                    try { pick = require(e.LINES); } catch (err) { if (err.code !== "MODULE_NOT_FOUND") throw err; }
                    for (const l of pick(e.FM_LEDGER, { values: [e.FM_BRANCH] })) {
                      let r; try { r = JSON.parse(l); } catch { continue; }
                      if (r && r.branch === e.FM_BRANCH && mf.accepted(r, fams, slugs)) sticky = r.model;
                    }
                  } catch (err) { if (err.code !== "ENOENT") throw err; }
                  const d = (v) => (v === undefined || v === null || v === "" ? "-" : String(v));
                  const out = [];
                  for (const tier of ["hard", "standby"]) {
                    const names = slot.filter((s) => s[1] === tier).map((s) => s[0]);
                    const order = names.includes(sticky) ? [sticky].concat(names.filter((n) => n !== sticky)) : names;
                    for (const slug of order) {
                      if (tier === "standby" && pairOnly.has(slug)) continue;
                      const r = list(tier === "hard" ? "panel" : "standby").find((x) => x && x.slug === slug) || {};
                      const chain = (Array.isArray(r.fallback_models) ? r.fallback_models : (r.fallback_model ? [r.fallback_model] : []))
                        .filter((m) => typeof m === "string" && m.length);
                      const fam = mf.familyOf(r.model);
                      out.push([slug, tier, d(r.model), d(r.perspective), chain.length ? chain.join(",") : "-", d(r.route_provider),
                        d(r.fallback_trigger), d(r.fallback_provider), d(r.timeout_secs), d(r.origin_nwo),
                        fam !== null && fams.includes(fam) ? fam : "-"].join("\t"));
                    }
                  }
                  process.stdout.write(out.join("\n"));' 2>/dev/null)" || {
                    if [ "$?" = 3 ]; then
                        echo "critic-panel.sh: review-family mode for $REVIEW_BRANCH: reason=registry-unreadable (the base registry of reviewers could not be used through $_PAIR_PY: $_fm_plan) - dispatching nothing (exit 9)" >&2
                        exit 9
                    fi
                    echo "critic-panel.sh: review-family mode for $REVIEW_BRANCH: reason=slot-unreadable (the slot rows could not be read from $REG) - dispatching nothing (exit 9)" >&2
                    exit 9
                }
                _FM=1
                _fm_slugs="$(printf '%s\n' "$_fm_plan" | cut -f1)"
                _fm_slot_rows="$(printf '%s\n' "$_fm_plan" | awk -F '\t' 'NF { print $1 "\t" $3 "\t" $4 "\t" $5 "\t" $6 "\t" $7 "\t" $8 "\t" $9 }')"
                _fm_strip() {
                    while IFS= read -r _fs_l; do
                        [ -n "$_fs_l" ] || continue
                        grep -qxF -- "${_fs_l%%	*}" <<< "$_fm_slugs" || printf '%s\n' "$_fs_l"
                    done
                }
                rows="$(printf '%s\n' "$rows" | _fm_strip)"
                _tier_excluded_raw="$(printf '%s\n' "$_tier_excluded_raw" | _fm_strip)"
                echo "critic-panel.sh: review-family mode for $REVIEW_BRANCH: author $_fm_families; slot $(printf '%s\n' "$_fm_plan" | awk -F '\t' 'NF { printf "%s%s(%s)", (n++ ? " " : ""), $1, $2 }')" >&2
                ;;
            *)
                echo "critic-panel.sh: no cross-family review for $REVIEW_BRANCH: reason=${_fm_state#refuse	} - dispatching nothing (exit 9)" >&2
                exit 9
                ;;
        esac
    fi
fi

if [ "${_tg_keep_one:-0}" = "1" ]; then
    _tg_all_rows="$rows"
    rows="$(printf '%s\n' "$rows" | head -1)"
    _tg_dropped=$(( $(printf '%s\n' "$_tg_all_rows" | grep -c .) - 1 ))
    if [ "${_tg_dropped:-0}" -gt 0 ]; then
        echo "critic-panel.sh: trivial-diff cheap path - panel capped to 1 critic (${_tg_dropped} other paid member(s) skipped)" >&2
        _keepone_dropped_raw="$(printf '%s\n' "$_tg_all_rows" | tail -n +2)"
    fi
fi

tmp="$(mktemp -t critic-panel.XXXXXX)" || {
    echo "critic-panel: mktemp failed" >&2
    exit 2
}
_seq_out=""
_seq_err=""
outdir=""
PANEL_SPOOL_DIR="$(tmpdir)" || {
    rm -f "$tmp"
    echo "critic-panel: mktemp failed" >&2
    exit 2
}
trap 'rm -f "$tmp"; [ -n "${_tmp_orig:-}" ] && rm -f "$_tmp_orig"; [ -n "$_seq_out" ] && rm -f "$_seq_out"; [ -n "${_seq_err:-}" ] && rm -f "$_seq_err"; [ -n "$outdir" ] && rm -rf "$outdir"; [ -n "${PANEL_SPOOL_DIR:-}" ] && rm -rf "$PANEL_SPOOL_DIR"; [ -n "$_MERGED_REG" ] && rm -f "$_MERGED_REG"' EXIT
printf '%s' "$diff_in" > "$tmp"
_tmp_orig=""
if [ "$_FM" = 1 ]; then _pair_setup; fi

total=0
responded=0
global_id=0

agg_crit=""
agg_imp=""
agg_sug=""
agg_reraise=""
agg_drop=""
agg_drop_blocking=""
_PFS=$'\034'

_queue_avail() {
    printf '%s\034%s\034%s\034%s\034%s\034%s\n' "$1" "$2" "${3:-}" "${4:-}" "${5:-}" "${6:-}" \
        >> "$PANEL_SPOOL_DIR/avail.${1//\//_}"
}

_member_effort() {
    SLUG="$1" REG="$REG" node -e '
      try {
        const j = JSON.parse(require("fs").readFileSync(process.env.REG, "utf8"));
        const levels = ["none", "minimal", "low", "medium", "high", "xhigh", "max", "ultra"];
        const r = (Array.isArray(j.panel) ? j.panel : []).find(x => x && x.slug === process.env.SLUG);
        if (r && levels.includes(r.effort)) process.stdout.write(r.effort);
      } catch (e) {}' 2>/dev/null
}

if [ -n "$_tier_excluded_raw" ]; then
    printf '%s\n' "$_tier_excluded_raw" | while IFS=$'\t' read -r _te_slug _te_tier; do
        [ -n "$_te_slug" ] || continue
        echo "panel-availability: $_te_slug unavailable (tier=$_te_tier not in filter($TIER_FILTER)) reason=tier-excluded" >&2
        _queue_avail "$_te_slug" unavailable "" tier-excluded "tier=$_te_tier not in filter($TIER_FILTER)"
    done
fi
if [ -n "${_keepone_dropped_raw:-}" ]; then
    printf '%s\n' "$_keepone_dropped_raw" | while IFS=$'\t' read -r _ko_slug _ko_rest; do
        [ -n "$_ko_slug" ] || continue
        echo "panel-availability: $_ko_slug unavailable (trivial-diff keep-one cap) reason=keep-one-skipped" >&2
        _queue_avail "$_ko_slug" unavailable "" keep-one-skipped "cheapest external critic kept instead"
    done
fi

_queue_finding() {
    printf '%s\034%s\034%s\034%s\034%s\034%s\n' "$1" "$2" "${3:-}" "${4:-}" "${5:-}" "${6:-}" \
        >> "$PANEL_SPOOL_DIR/finding.${1//\//_}"
}

_queue_attempt() {
    printf '%s\034%s\034%s\034%s\034%s\034%s\034%s\034%s\034%s\n' "$1" "$2" "$3" "$4" "$5" "${6:-}" "${7:-}" "${8:-}" "${9:-}" \
        >> "$PANEL_SPOOL_DIR/attempt.${1//\//_}"
}

_pm_attempt() {
    if [ "$_PAIR" = 1 ]; then
        _queue_attempt "$_pm_slug" "$1" "$2" "$3" "$4" "$5" "$_PM_RUN" "$_PM_DISP" "$6"
    else
        _queue_attempt "$_pm_slug" "$1" "$2" "$3" "$4" "$5"
    fi
}

_append_panel_ledger() {
    _apl_failed=0
    _apl_findings_failed=0
    _apl_have_findings=0
    [ -s "$PANEL_SPOOL_DIR/.finding-enriched.jsonl" ] && _apl_have_findings=1
    for _apl_spool in "$PANEL_SPOOL_DIR"/finding.*; do
        if [ -f "$_apl_spool" ]; then _apl_have_findings=1; fi
    done
    if [ "$_apl_have_findings" -eq 1 ]; then
        _apl_batch_file="$PANEL_SPOOL_DIR/.finding-batch.jsonl"
        : > "$_apl_batch_file"
        if [ -s "$PANEL_SPOOL_DIR/.finding-enriched.jsonl" ]; then
            cp "$PANEL_SPOOL_DIR/.finding-enriched.jsonl" "$_apl_batch_file" || { _apl_failed=1; _apl_findings_failed=1; }
        fi
        if { for _apl_spool in "$PANEL_SPOOL_DIR"/finding.*; do
                 if [ -f "$_apl_spool" ]; then cat "$_apl_spool"; fi
             done; } | REVIEW_BRANCH="$REVIEW_BRANCH" REVIEW_HEAD="$REVIEW_HEAD" CR_REVIEW_ROUND="${CR_REVIEW_ROUND:-}" node -e '
            const e=process.env;
            const lines=require("fs").readFileSync(0,"utf8").split("\n").filter(Boolean);
            const out=[];
            for (const line of lines) {
              const parts=line.split(String.fromCharCode(28));
              const [model,id,severity,file,ln]=parts;
              // text: the panel bullet is field 6, LAST, so it
              // may contain a literal \x1c byte — rejoin any split remainder
              // rather than reading parts[5] alone (mirrors the bullet
              // being a byte-exact remainder throughout this file).
              const text=parts.slice(5).join(String.fromCharCode(28));
              if(!id) continue;
              const row={branch:e.REVIEW_BRANCH,head:e.REVIEW_HEAD,
                model,id,severity,file,line:ln,verdict:""};
              if(/^[1-9][0-9]*$/.test(e.CR_REVIEW_ROUND||"")) row.round=Number(e.CR_REVIEW_ROUND);
              if(text) row.text=text;
              out.push(JSON.stringify(row));
            }
            process.stdout.write(out.length?out.join("\n")+"\n":"");
        ' >> "$_apl_batch_file"; then
            if [ -s "$_apl_batch_file" ]; then
                CR_LEDGER="$PANEL_LEDGER" bash "$LEDGER_APPEND" finding --batch-file "$_apl_batch_file" || { _apl_failed=1; _apl_findings_failed=1; }
            fi
        else
            _apl_failed=1; _apl_findings_failed=1
        fi
    fi

    for _apl_spool in "$PANEL_SPOOL_DIR"/avail.*; do
        [ -f "$_apl_spool" ] || continue
        while IFS=$'\034' read -r _apl_model _apl_status _apl_responding _apl_reason _apl_detail _apl_effort; do
            [ -n "$_apl_model" ] || continue
            if [ "$_apl_findings_failed" -eq 1 ] && [ "$_apl_status" = "ok" ]; then
                _apl_status="unavailable"; _apl_responding=""
                _apl_reason="record-failed"
                _apl_detail="finding rows could not be recorded on the CR ledger; this run is not certified"
            fi
            set -- avail --branch "$REVIEW_BRANCH" --head "$REVIEW_HEAD" \
                --model "$_apl_model" --status "$_apl_status"
            [ -n "$_apl_responding" ] && set -- "$@" --responding-model "$_apl_responding"
            [ -n "$_apl_reason" ] && set -- "$@" --reason "$_apl_reason"
            [ -n "$_apl_detail" ] && set -- "$@" --detail "$_apl_detail"
            [ -n "$_apl_effort" ] && set -- "$@" --effort "$_apl_effort"
            CR_LEDGER="$PANEL_LEDGER" bash "$LEDGER_APPEND" "$@" </dev/null || _apl_failed=1
        done < "$_apl_spool"
    done

    for _apl_spool in "$PANEL_SPOOL_DIR"/attempt.*; do
        [ -f "$_apl_spool" ] || continue
        while IFS=$'\034' read -r _apl_model _apl_responding _apl_attempt _apl_outcome _apl_duration _apl_detail _apl_run _apl_disp _apl_reason; do
            [ -n "$_apl_model" ] || continue
            set -- attempt --branch "$REVIEW_BRANCH" --head "$REVIEW_HEAD" \
                --model "$_apl_model" --status "$_apl_outcome"
            [ -n "$_apl_responding" ] && set -- "$@" --responding-model "$_apl_responding"
            [ -n "$_apl_attempt" ] && set -- "$@" --attempt "$_apl_attempt"
            [ -n "$_apl_duration" ] && set -- "$@" --duration-secs "$_apl_duration"
            [ -n "$_apl_detail" ] && set -- "$@" --detail "$_apl_detail"
            [ -n "$_apl_run" ] && set -- "$@" --run "$_apl_run"
            [ -n "$_apl_disp" ] && set -- "$@" --dispatch "$_apl_disp"
            [ -n "$_apl_reason" ] && set -- "$@" --reason "$_apl_reason"
            CR_LEDGER="$PANEL_LEDGER" bash "$LEDGER_APPEND" "$@" </dev/null || _apl_failed=1
        done < "$_apl_spool"
    done

    [ "$_apl_failed" -eq 0 ]
}

_emit_unavailable_critics() {
    _uc_spool=""
    for _uc_spool in "$PANEL_SPOOL_DIR"/avail.*; do
        [ -f "$_uc_spool" ] || continue
        while IFS=$'\034' read -r _uc_slug _uc_status _uc_resp _uc_reason _uc_detail; do
            [ -n "$_uc_slug" ] || continue
            [ "$_uc_status" = "unavailable" ] || continue
            _uc_line="- $_uc_slug: unavailable"
            [ -n "$_uc_reason" ] && _uc_line="$_uc_line reason=$_uc_reason"
            [ -n "$_uc_detail" ] && _uc_line="$_uc_line ($_uc_detail)"
            printf '%s\n' "$_uc_line"
        done < "$_uc_spool"
    done
}

_is_quota_exhaustion() {
    is_quota_exhaustion "$@"
}

_run_cfp_member() {
    _rm_model="$1"; _rm_slug="$2"; _rm_persp="${3:-}"; _rm_out="$4"; _rm_err="${5:-/dev/null}"; _rm_provider="${6:-}"
    _rm_to="${_RM_TIMEOUT_SECS:-$CRITIC_TIMEOUT_SECS}"
    if [ -n "$_rm_persp" ]; then
        if [ -n "$_TIMEOUT_BIN" ]; then
            CRITIC_MEMBER_BUDGET_SECS="$_rm_to" "$_TIMEOUT_BIN" -k "$CRITIC_KILL_GRACE_SECS" "$_rm_to" bash "$CFP" \
                --model "$_rm_model" --provider "$_rm_provider" --slug "$_rm_slug" ${_PM_XARGS[@]+"${_PM_XARGS[@]}"} \
                --perspective-file "$SCRIPT_DIR/$_rm_persp" ${CTX_ARGS[@]+"${CTX_ARGS[@]}"} \
                < "$tmp" > "$_rm_out" 2>"$_rm_err"
            _rm_rc=$?
        else
            CRITIC_MEMBER_BUDGET_SECS="$_rm_to" bash "$CFP" --model "$_rm_model" --provider "$_rm_provider" --slug "$_rm_slug" ${_PM_XARGS[@]+"${_PM_XARGS[@]}"} \
                --perspective-file "$SCRIPT_DIR/$_rm_persp" ${CTX_ARGS[@]+"${CTX_ARGS[@]}"} \
                < "$tmp" > "$_rm_out" 2>"$_rm_err"
            _rm_rc=$?
        fi
    else
        if [ -n "$_TIMEOUT_BIN" ]; then
            CRITIC_MEMBER_BUDGET_SECS="$_rm_to" "$_TIMEOUT_BIN" -k "$CRITIC_KILL_GRACE_SECS" "$_rm_to" bash "$CFP" \
                --model "$_rm_model" --provider "$_rm_provider" --slug "$_rm_slug" ${_PM_XARGS[@]+"${_PM_XARGS[@]}"} ${CTX_ARGS[@]+"${CTX_ARGS[@]}"} \
                < "$tmp" > "$_rm_out" 2>"$_rm_err"
            _rm_rc=$?
        else
            CRITIC_MEMBER_BUDGET_SECS="$_rm_to" bash "$CFP" --model "$_rm_model" --provider "$_rm_provider" --slug "$_rm_slug" ${_PM_XARGS[@]+"${_PM_XARGS[@]}"} ${CTX_ARGS[@]+"${CTX_ARGS[@]}"} \
                < "$tmp" > "$_rm_out" 2>"$_rm_err"
            _rm_rc=$?
        fi
    fi
}

_rc_completed() { [ "$1" -eq 0 ] || [ "$1" -eq 4 ]; }

_pm_err_line() {
    _pel_line=""
    if [ -n "${1:-}" ] && type first_signal_line >/dev/null 2>&1; then
        _pel_line="$(first_signal_line "$1")"
    fi
    [ -n "$_pel_line" ] || _pel_line="$(tail -n 1 "$1" 2>/dev/null)"
    printf '%s' "$_pel_line"
}

_pm_redact_detail() {
    printf '%s' "$1" | tr -d '[:cntrl:]' | sed -E \
        -e 's/[0-9]{8,10}:[A-Za-z0-9_-]{35}/[REDACTED]/g' \
        -e 's/(Bearer|bearer) [A-Za-z0-9._-]{16,}/\1 [REDACTED]/g' \
        -e 's/sk-[A-Za-z0-9][A-Za-z0-9_-]{15,}/[REDACTED]/g' \
        -e 's/AKIA[0-9A-Z]{16}/[REDACTED]/g' \
        -e 's/([Aa][Pp][Ii][_-]?[Kk]ey|[Tt]oken|[Ss]ecret)[[:space:]]*[:=][[:space:]]*[A-Za-z0-9._-]{12,}/\1=[REDACTED]/g' \
        | cut -c1-160
}

_pm_attempt_reason_of() {
    local _ar_out="$1" _ar_rc="$2" _ar_of="$3" _ar_ef="$4" _ar_why=""
    case "$_ar_out" in
        timeout) printf '%s' timeout ;;
        error)
            if [ -n "$_PM_REC" ] && [ "$_ar_rc" -eq 12 ]; then
                printf '%s' pair-reserve
            else
                _ar_why="$(classify_failure "$_ar_rc" "$_ar_of" "$_ar_ef" 2>/dev/null)"  # swallow-ok: an empty class falls back to generic-rc
                printf '%s' "${_ar_why:-generic-rc-$_ar_rc}"
            fi
            ;;
    esac
}

process_member() {
    _pm_slug="$1"
    _pm_out_file="$2"
    _pm_rc="$3"
    _pm_err_file="${4:-}"
    _pm_fallback="${5:-}"
    _pm_perspective="${6:-}"
    _pm_model="${7:-}"
    _pm_fb_provider="${8:-}"
    _pm_trigger="${9:-}"
    _pm_timeout="${10:-$CRITIC_TIMEOUT_SECS}"
    _pm_duration="${11:-}"
    if _rc_completed "$_pm_rc"; then _pm_rc=0; fi
    if [ -n "$_pm_model" ]; then
        _pm_avail="panel-availability: $_pm_slug ok responding-model($_pm_model)"
    else
        _pm_avail="panel-availability: $_pm_slug ok"
    fi
    _pm_responding_model="$_pm_model"
    _fb_out=""
    _fb_err=""

    if [ "$_pm_rc" -eq 5 ]; then
        _pm_detail="$(_pm_redact_detail "$(_pm_err_line "$_pm_err_file")")"
        [ -n "$_pm_detail" ] || _pm_detail="critic SKIPPED (rc=5, no stderr captured)"
        echo "panel-availability: $_pm_slug unavailable (rc=5) reason=critic-skipped${_pm_detail:+: $_pm_detail}" >&2
        _queue_avail "$_pm_slug" unavailable "" critic-skipped "$_pm_detail"
        _pm_attempt "$_pm_model" 1 skipped "" "rc=5: $_pm_detail" critic-skipped
        return
    fi

    _pm_is_timeout=0
    if [ "$_pm_rc" -eq 124 ] || [ "$_pm_rc" -eq 137 ]; then
        _pm_is_timeout=1
    fi

    if [ -n "$_pm_duration" ]; then
        _pm_attempt_outcome="error"
        [ "$_pm_rc" -eq 0 ] && _pm_attempt_outcome="ok"
        [ "$_pm_is_timeout" -eq 1 ] && _pm_attempt_outcome="timeout"
        _pm_attempt_detail="rc=$_pm_rc"
        if [ "$_pm_rc" -ne 0 ] && [ -n "$_pm_err_file" ] && [ -s "$_pm_err_file" ]; then
            _pm_attempt_snip="$(_pm_redact_detail "$(_pm_err_line "$_pm_err_file")")"
            [ -n "$_pm_attempt_snip" ] && _pm_attempt_detail="rc=$_pm_rc: $_pm_attempt_snip"
        fi
        _pm_attempt_reason=""
        if [ "$_PAIR" = 1 ]; then
            _pm_attempt_reason="$(_pm_attempt_reason_of "$_pm_attempt_outcome" "$_pm_rc" "$_pm_out_file" "$_pm_err_file")"
        fi
        _pm_attempt "$_pm_model" 1 "$_pm_attempt_outcome" "$_pm_duration" "$_pm_attempt_detail" "$_pm_attempt_reason"
    fi

    _pm_exhaustion_match=0
    if [ -n "$_pm_fallback" ] && [ "$_pm_rc" -ne 0 ] && [ "$_pm_is_timeout" -eq 0 ] && _is_quota_exhaustion "$_pm_out_file" "$_pm_err_file"; then
        _pm_exhaustion_match=1
    fi
    _pm_do_fallback=0
    if [ -n "$_pm_fallback" ] && [ "$_pm_rc" -ne 0 ]; then
        if [ "$_pm_exhaustion_match" -eq 1 ] || [ "$_pm_trigger" = "any" ]; then
            _pm_do_fallback=1
        fi
    fi
    if [ -n "$_PM_REC" ] && [ "$_pm_rc" -eq 12 ]; then _pm_do_fallback=0; fi

    if [ "$_pm_is_timeout" -eq 1 ] && [ "$_pm_do_fallback" -eq 0 ]; then
        _pm_timeout_detail=""
        [ -n "$_pm_duration" ] && _pm_timeout_detail="timed out after ${_pm_duration}s"
        echo "panel-availability: $_pm_slug unavailable (timeout ${_pm_timeout}s) reason=timeout" >&2
        _queue_avail "$_pm_slug" unavailable "" timeout "$_pm_timeout_detail"
        return
    fi
    if [ "$_pm_rc" -ne 0 ]; then
        if [ "$_pm_do_fallback" -eq 1 ]; then
            _fb_success=0
            _fb_old_ifs="$IFS"; IFS=','
            _fb_deadline=$((SECONDS + _pm_timeout))
            _fb_attempt_num=1
            _fb_last_duration=""
            for _fb_model in $_pm_fallback; do
                [ -n "$_fb_model" ] || continue
                _fb_attempt_num=$((_fb_attempt_num + 1))
                if _panel_deadline_passed; then
                    echo "panel-availability: $_pm_slug fallback-chain stopped — total panel deadline reached reason=panel-deadline" >&2
                    [ "$_PAIR" != 1 ] || _pm_attempt "$_fb_model" "$_fb_attempt_num" stopped "" "fallback chain stopped before this attempt" panel-deadline
                    break
                fi
                _fb_remaining=$_pm_timeout
                [ "$_fb_attempt_num" -eq 2 ] || _fb_remaining=$((_fb_deadline - SECONDS))
                if [ "$_fb_remaining" -le 0 ]; then
                    echo "panel-availability: $_pm_slug fallback-chain budget exhausted (${_pm_timeout}s) — remaining candidates skipped" >&2
                    [ "$_PAIR" != 1 ] || _pm_attempt "$_fb_model" "$_fb_attempt_num" stopped "" "fallback chain stopped before this attempt" fallback-budget
                    break
                fi
                _fb_remaining="$(_clamp_to_panel_budget "$_fb_remaining")"
                _RM_TIMEOUT_SECS="$_fb_remaining"
                _fb_out="$(mktemp -t critic-panel-fb.XXXXXX)" || {
                    echo "critic-panel: mktemp failed" >&2
                    exit 2
                }
                _fb_err="$(mktemp -t critic-panel-fb-err.XXXXXX)" || {
                    rm -f "$_fb_out"
                    echo "critic-panel: mktemp failed" >&2
                    exit 2
                }
                _fb_start="$(date +%s)"
                if [ -n "$_PM_REC" ]; then _PM_XARGS=(--dispatch-file "$_PM_REC" --attempt "$_fb_attempt_num"); fi
                _run_cfp_member "$_fb_model" "$_pm_slug" "$_pm_perspective" "$_fb_out" "$_fb_err" "$_pm_fb_provider"
                _PM_XARGS=()
                _fb_rc=$_rm_rc
                _fb_last_duration="$(( $(date +%s) - _fb_start ))"
                _fb_attempt_outcome="error"
                _rc_completed "$_fb_rc" && _fb_attempt_outcome="ok"
                { [ "$_fb_rc" -eq 124 ] || [ "$_fb_rc" -eq 137 ]; } && _fb_attempt_outcome="timeout"
                _fb_attempt_detail="rc=$_fb_rc"
                if ! _rc_completed "$_fb_rc" && [ -s "$_fb_err" ]; then
                    _fb_attempt_snip="$(_pm_redact_detail "$(_pm_err_line "$_fb_err")")"
                    [ -n "$_fb_attempt_snip" ] && _fb_attempt_detail="rc=$_fb_rc: $_fb_attempt_snip"
                fi
                _fb_attempt_reason=""
                if [ "$_PAIR" = 1 ]; then
                    _fb_attempt_reason="$(_pm_attempt_reason_of "$_fb_attempt_outcome" "$_fb_rc" "$_fb_out" "$_fb_err")"
                fi
                _pm_attempt "$_fb_model" "$_fb_attempt_num" "$_fb_attempt_outcome" "$_fb_last_duration" "$_fb_attempt_detail" "$_fb_attempt_reason"
                if _rc_completed "$_fb_rc"; then
                    if [ "$_pm_exhaustion_match" -eq 1 ]; then
                        echo "WARN critic-panel: $_pm_slug quota-exhausted - fell back to $_fb_model" >&2
                    else
                        echo "WARN critic-panel: $_pm_slug failed (rc=$_pm_rc) - fell back to $_fb_model" >&2
                    fi
                    _pm_avail="panel-availability: $_pm_slug fallback($_fb_model)"
                    _pm_responding_model="$_fb_model"
                    _pm_out_file="$_fb_out"
                    _fb_success=1
                    break
                fi
                _fb_snip="$(_pm_redact_detail "$(_pm_err_line "$_fb_err")")"
                echo "panel-availability: $_pm_slug fallback-failed($_fb_model) (rc=$_fb_rc)${_fb_snip:+: $_fb_snip}" >&2
                rm -f "$_fb_out" "$_fb_err"
            done
            IFS="$_fb_old_ifs"
            unset _RM_TIMEOUT_SECS
            if [ "$_fb_success" -ne 1 ]; then
                _pm_reason="$(classify_failure "$_pm_rc" "$_pm_out_file" "$_pm_err_file" 2>/dev/null)"
                [ -n "$_pm_reason" ] || _pm_reason="generic-rc-$_pm_rc"
                _pm_exhausted_detail="fallback-chain exhausted"
                [ -n "$_fb_last_duration" ] && _pm_exhausted_detail="$_pm_exhausted_detail (last attempt ${_fb_last_duration}s)"
                _pm_exhausted_snip="$(_pm_redact_detail "$(_pm_err_line "$_pm_err_file")")"
                [ -n "$_pm_exhausted_snip" ] && _pm_exhausted_detail="$_pm_exhausted_detail: $_pm_exhausted_snip"
                if [ "$_pm_is_timeout" -eq 1 ]; then
                    echo "panel-availability: $_pm_slug unavailable (timeout ${_pm_timeout}s) reason=$_pm_reason detail=$_pm_exhausted_detail" >&2
                else
                    echo "panel-availability: $_pm_slug unavailable (rc=$_pm_rc) reason=$_pm_reason detail=$_pm_exhausted_detail" >&2
                fi
                _queue_avail "$_pm_slug" unavailable "" "$_pm_reason" "$_pm_exhausted_detail"
                return
            fi
        else
            _pm_reason="$(classify_failure "$_pm_rc" "$_pm_out_file" "$_pm_err_file" 2>/dev/null)"
            [ -n "$_pm_reason" ] || _pm_reason="generic-rc-$_pm_rc"
            if [ -n "$_PM_REC" ] && [ "$_pm_rc" -eq 12 ]; then _pm_reason="pair-reserve"; fi
            _pm_detail="$(_pm_redact_detail "$(_pm_err_line "$_pm_err_file")")"
            echo "panel-availability: $_pm_slug unavailable (rc=$_pm_rc) reason=$_pm_reason${_pm_detail:+: $_pm_detail}" >&2
            _queue_avail "$_pm_slug" unavailable "" "$_pm_reason" "$_pm_detail"
            return
        fi
    fi
    echo "$_pm_avail" >&2
    _pm_effort=""
    [ "$_pm_responding_model" = "$_pm_model" ] && _pm_effort="$(_member_effort "$_pm_slug")"
    _queue_avail "$_pm_slug" ok "$_pm_responding_model" "" "" "$_pm_effort"
    responded=$((responded + 1))

    _pm_member_out="$(cat "$_pm_out_file")"
    [ -n "$_fb_out" ] && rm -f "$_fb_out" "$_fb_err"
    member_parsed="$(printf '%s\n' "$_pm_member_out" | awk -v base="$global_id" -v slug="$_pm_slug" '
        BEGIN { sec = 0; max_id = base }
        /^## Critical Issues \([0-9]+ found\)/ { sec = 1; next }
        /^## Important Issues \([0-9]+ found\)/ { sec = 2; next }
        /^## Suggestions \([0-9]+ found\)/ { sec = 3; next }
        /^## Dropped Citations \([0-9]+ dropped\)/ { sec = 4; next }
        /^- / {
            if (sec >= 1 && sec <= 3) {
                max_id++
                b = $0
                id = slug "-" max_id
                if (b ~ /^- \[[^]]*\]:/) {
                    sub(/^- \[[^]]*\]:/, "- [" id "]:", b)
                } else {
                    sub(/^- /, "- [" id "]: ", b)
                }
                loc = b
                sub(/^.*\[/, "", loc)
                sub(/\]$/, "", loc)
                file = ""
                line = ""
                if (b ~ /\]$/ && loc ~ /:[0-9]+$/) {
                    file = loc
                    sub(/:[^:]*$/, "", file)
                    line = loc
                    sub(/^.*:/, "", line)
                }
                gsub("\034", " ", file)
                print sec "\034" id "\034" file "\034" line "\034" b
            } else if (sec == 4) {
                blk = 1
                if (index($0, "- " slug " / Suggestions: ") == 1) blk = 0
                print sec "\034" blk "\034" $0
            }
            next
        }
    ')"

    max_used="$(printf '%s\n' "$member_parsed" | awk -F "$_PFS" '
        $1 ~ /^[123]$/ { n=$2; sub(/^.*-/,"",n); n=n+0; if (n>mx) mx=n }
        END { if (mx>0) print mx }' 2>/dev/null)"
    if [ -n "$max_used" ] && [ "$max_used" -gt "$global_id" ] 2>/dev/null; then
        global_id=$max_used
    fi

    while IFS="$_PFS" read -r _pf_sec _pf_id _pf_file _pf_line _pf_bullet; do
        [ -n "$_pf_id" ] || continue
        case "$_pf_sec" in
            1) _pf_severity="crit" ;;
            2) _pf_severity="imp" ;;
            3) _pf_severity="sug" ;;
            *) continue ;;
        esac
        _queue_finding "$_pm_slug" "$_pf_id" "$_pf_severity" "$_pf_file" "$_pf_line" "$_pf_bullet"
    done << PARSEDFINDINGSEOF
$member_parsed
PARSEDFINDINGSEOF

    crit_bullets="$(printf '%s\n' "$member_parsed" | awk -F "$_PFS" '$1=="1"{print substr($0, length($1)+length($2)+length($3)+length($4)+5)}')"
    imp_bullets="$(printf '%s\n' "$member_parsed" | awk -F "$_PFS" '$1=="2"{print substr($0, length($1)+length($2)+length($3)+length($4)+5)}')"
    sug_bullets="$(printf '%s\n' "$member_parsed" | awk -F "$_PFS" '$1=="3"{print substr($0, length($1)+length($2)+length($3)+length($4)+5)}')"
    drop_bullets="$(printf '%s\n' "$member_parsed" | awk -F "$_PFS" '$1=="4"{print substr($0, length($1)+length($2)+3)}')"
    drop_blocking_bullets="$(printf '%s\n' "$member_parsed" | awk -F "$_PFS" '$1=="4" && $2=="1"{print substr($0, length($1)+length($2)+3)}')"

    if [ -n "$crit_bullets" ]; then
        if [ -n "$agg_crit" ]; then
            agg_crit="$(printf '%s\n%s' "$agg_crit" "$crit_bullets")"
        else
            agg_crit="$crit_bullets"
        fi
    fi
    if [ -n "$imp_bullets" ]; then
        if [ -n "$agg_imp" ]; then
            agg_imp="$(printf '%s\n%s' "$agg_imp" "$imp_bullets")"
        else
            agg_imp="$imp_bullets"
        fi
    fi
    if [ -n "$sug_bullets" ]; then
        if [ -n "$agg_sug" ]; then
            agg_sug="$(printf '%s\n%s' "$agg_sug" "$sug_bullets")"
        else
            agg_sug="$sug_bullets"
        fi
    fi
    if [ -n "$drop_bullets" ]; then
        if [ -n "$agg_drop" ]; then
            agg_drop="$(printf '%s\n%s' "$agg_drop" "$drop_bullets")"
        else
            agg_drop="$drop_bullets"
        fi
    fi
    if [ -n "$drop_blocking_bullets" ]; then
        if [ -n "$agg_drop_blocking" ]; then
            agg_drop_blocking="$(printf '%s\n%s' "$agg_drop_blocking" "$drop_blocking_bullets")"
        else
            agg_drop_blocking="$drop_blocking_bullets"
        fi
    fi
}

if [ "${HIMMEL_API_LANE:-}" != on ] && [ -n "$rows" ]; then
    _lane_off_slugs="$(REG="$REG" node -e '
      try { const p = JSON.parse(require("fs").readFileSync(process.env.REG, "utf8")).panel || [];
        process.stdout.write(p.filter(r => r && typeof r.slug === "string" && !r.drop
          && ["claude-api", "api"].some(p => r.route_provider === p || r.provider === p)).map(r => r.slug).join("\n")); } catch (e) {}' 2>/dev/null)" || _lane_off_slugs=""
    if [ -n "$_lane_off_slugs" ]; then
        _kept_rows=""
        while IFS= read -r _lo_row; do
            [ -n "$_lo_row" ] || continue
            _lo_slug="${_lo_row%%	*}"
            if grep -qxF -- "$_lo_slug" <<< "$_lane_off_slugs"; then
                echo "panel-availability: $_lo_slug unavailable (not launched) reason=critic-skipped: claude critic SKIPPED (api lane is OFF (set HIMMEL_API_LANE=on))" >&2
                _queue_avail "$_lo_slug" unavailable "" critic-skipped "claude critic SKIPPED (api lane is OFF (set HIMMEL_API_LANE=on)), not launched"
                continue
            fi
            _kept_rows="${_kept_rows:+$_kept_rows
}$_lo_row"
        done << LANEOFFROWSEOF
$rows
LANEOFFROWSEOF
        rows="$_kept_rows"
    fi
fi

if grep -qE '^[^	]+	(haiku|sonnet|opus|fable)	' <<< "$rows"; then
    _named_rows=""
    while IFS="	" read -r _nr_slug _nr_model _nr_rest; do
        [ -n "$_nr_slug" ] || continue
        if ! _nr_exact="$(bash "$SCRIPT_DIR/critic-model.sh" "$_nr_model")"; then
            echo "panel-availability: $_nr_slug unavailable (not launched) reason=critic-skipped: the model list names no model for $_nr_model" >&2
            _queue_avail "$_nr_slug" unavailable "" critic-skipped "the model list names no model for $_nr_model"
            continue
        fi
        _named_rows="${_named_rows:+$_named_rows
}$_nr_slug	$_nr_exact	$_nr_rest"
    done << NAMEDROWSEOF
$rows
NAMEDROWSEOF
    rows="$_named_rows"
fi

_avail_reason_class() {
    case "$1" in
        keep-one-skipped|tier-excluded|same-family-skipped|standby-skipped|not-accepted) echo skip ;;
        timeout|rate-limit|panel-deadline) echo transient ;;
        *) echo lasting ;;
    esac
}

_fm_origin_ok() {
    local _fo_url _fo_nwo
    _fo_url="$(git -C "${WORKTREE:-.}" config --get remote.origin.url)" || return 1
    _fo_nwo="$(FO_URL="$_fo_url" node -e '
      const m = /^(?:https:\/\/(?:[^\/@]+@)?|ssh:\/\/git@|git@)github\.com[:\/]([^\/]+\/[^\/]+?)(?:\.git)?\/?$/.exec(process.env.FO_URL || "");
      if (!m) process.exit(1);
      process.stdout.write(m[1].toLowerCase());' 2>/dev/null)" || return 1
    [ -n "$_fo_nwo" ] && [ "$_fo_nwo" = "$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')" ]
}

_fm_skip() {
    echo "panel-availability: $1 unavailable (not started) reason=$2${3:+ detail=$3}" >&2
    _queue_avail "$1" unavailable "" "$2" "${3:-}"
}

_fm_accepted=""
_fm_transient=""
_fm_origin_refused=0
_fm_total=0
SLOT_MIN_SECS=30
if [ "$_FM" = 1 ]; then
    _fm_out="$(mktemp -t critic-panel-slot.XXXXXX)" || { echo "critic-panel: mktemp failed" >&2; exit 2; }
    _fm_err="$(mktemp -t critic-panel-slot-err.XXXXXX)" || { rm -f "$_fm_out"; echo "critic-panel: mktemp failed" >&2; exit 2; }
    _fm_left_hard="$(printf '%s\n' "$_fm_plan" | awk -F '\t' '$2 == "hard" && $11 == "-"' | grep -c .)"
    _fm_left_standby="$(printf '%s\n' "$_fm_plan" | awk -F '\t' '$2 == "standby" && $11 == "-"' | grep -c .)"
    _fm_hard_transient=0
    while IFS="	" read -r slug tier model perspective fallback_chain row_provider fallback_trigger fb_provider row_timeout origin_nwo same_fam; do
        [ -n "$slug" ] || continue
        if [ -n "$_fm_accepted" ]; then
            _fm_skip "$slug" standby-skipped
            continue
        fi
        if [ "$same_fam" != "-" ]; then
            _fm_skip "$slug" same-family-skipped "model $model is $same_fam, in the author set"
            continue
        fi
        if [ "$tier" = hard ]; then _fm_n="$_fm_left_hard"; _fm_left_hard=$((_fm_left_hard - 1))
        else _fm_n="$_fm_left_standby"; _fm_left_standby=$((_fm_left_standby - 1)); fi
        if [ "$tier" = standby ] && [ "$_fm_hard_transient" = 1 ]; then
            _fm_skip "$slug" standby-skipped
            continue
        fi
        if [ "$tier" = standby ] && [ "$origin_nwo" != "-" ] && ! _fm_origin_ok "$origin_nwo"; then
            _fm_skip "$slug" standby-skipped origin
            _fm_origin_refused=1
            continue
        fi
        if ! model="$(bash "$SCRIPT_DIR/critic-model.sh" "$model")"; then
            _fm_skip "$slug" critic-skipped "the model list names no model for it"
            continue
        fi
        [ "$model" = "-" ] && model=""
        [ "$perspective" = "-" ] && perspective=""
        [ "$fallback_chain" = "-" ] && fallback_chain=""
        [ "$row_provider" = "-" ] && row_provider=""
        [ "$fallback_trigger" = "-" ] && fallback_trigger=""
        [ "$fb_provider" = "-" ] && fb_provider=""
        [ "$row_timeout" = "-" ] && row_timeout=""
        member_timeout="$(_resolve_member_timeout "$slug" "$row_timeout")"
        [ "$_fm_n" -ge 1 ] || _fm_n=1
        _fm_secs=$(( $(_clamp_to_panel_budget "$((member_timeout * _fm_n))") / _fm_n ))
        if _panel_deadline_passed || { [ "$_fm_secs" -lt "$member_timeout" ] && [ "$_fm_secs" -lt "$SLOT_MIN_SECS" ]; }; then
            _fm_skip "$slug" standby-skipped deadline
            _fm_transient="${_fm_transient:+$_fm_transient, }$slug deadline"
            [ "$tier" = hard ] && _fm_hard_transient=1
            continue
        fi
        _fm_total=$((_fm_total + 1))
        _fm_start="$(date +%s)"
        if [ -n "$perspective" ]; then
            if [ -n "$_TIMEOUT_BIN" ]; then
                CRITIC_MEMBER_BUDGET_SECS="$_fm_secs" "$_TIMEOUT_BIN" -k "$CRITIC_KILL_GRACE_SECS" "$_fm_secs" bash "$CFP" --model "$model" --provider "$row_provider" --slug "$slug" --perspective-file "$SCRIPT_DIR/$perspective" ${CTX_ARGS[@]+"${CTX_ARGS[@]}"} < "$tmp" > "$_fm_out" 2>"$_fm_err"
                rc=$?
            else
                CRITIC_MEMBER_BUDGET_SECS="$_fm_secs" bash "$CFP" --model "$model" --provider "$row_provider" --slug "$slug" --perspective-file "$SCRIPT_DIR/$perspective" ${CTX_ARGS[@]+"${CTX_ARGS[@]}"} < "$tmp" > "$_fm_out" 2>"$_fm_err"
                rc=$?
            fi
        else
            if [ -n "$_TIMEOUT_BIN" ]; then
                CRITIC_MEMBER_BUDGET_SECS="$_fm_secs" "$_TIMEOUT_BIN" -k "$CRITIC_KILL_GRACE_SECS" "$_fm_secs" bash "$CFP" --model "$model" --provider "$row_provider" --slug "$slug" ${CTX_ARGS[@]+"${CTX_ARGS[@]}"} < "$tmp" > "$_fm_out" 2>"$_fm_err"
                rc=$?
            else
                CRITIC_MEMBER_BUDGET_SECS="$_fm_secs" bash "$CFP" --model "$model" --provider "$row_provider" --slug "$slug" ${CTX_ARGS[@]+"${CTX_ARGS[@]}"} < "$tmp" > "$_fm_out" 2>"$_fm_err"
                rc=$?
            fi
        fi
        if [ "$_PAIR" = 1 ]; then _PM_DISP="$(_pair_slot_digest "$slug")"; fi
        process_member "$slug" "$_fm_out" "$rc" "$_fm_err" "$fallback_chain" "$perspective" "$model" "$fb_provider" "$fallback_trigger" "$_fm_secs" "$(( $(date +%s) - _fm_start ))"
        if [ -n "$_PM_DISP" ]; then _pair_tried_add "$slug"; fi
        _PM_DISP=""
        _fm_spool="$PANEL_SPOOL_DIR/avail.${slug//\//_}"
        _fm_row="$(tail -n 1 "$_fm_spool")"
        _fm_status="$(printf '%s' "$_fm_row" | awk -F '\034' '{print $2}')"
        _fm_reason="$(printf '%s' "$_fm_row" | awk -F '\034' '{print $4}')"
        if [ "$_fm_status" = ok ]; then
            _fm_resp="$(printf '%s' "$_fm_row" | awk -F '\034' '{print $3}')"
            _fm_resp_fam="$(node "$SCRIPT_DIR/../lib/model-family.cjs" family "$_fm_resp")" || _fm_resp_fam=""
            if [ -n "$_fm_resp_fam" ] && ! grep -qxF -- "$_fm_resp_fam" <<< "$(printf '%s\n' "$_fm_families" | tr ',' '\n')"; then
                _fm_accepted="$slug"
                _pair_seed "$slug" "$_fm_resp"
                continue
            fi
            _fm_detail="responding model ${_fm_resp:-unknown} is ${_fm_resp_fam:-of no known family}"
            [ -z "$_fm_resp_fam" ] || _fm_detail="$_fm_detail, in the author set"
            echo "panel-availability: $slug unavailable reason=not-accepted ($_fm_detail)" >&2
            grep -vF -- "$_fm_row" "$_fm_spool" > "$_fm_spool.tmp" 2>/dev/null
            mv -f "$_fm_spool.tmp" "$_fm_spool"
            _queue_avail "$slug" unavailable "" not-accepted "$_fm_detail"
            responded=$((responded - 1))
            _fm_total=$((_fm_total - 1))
            continue
        fi
        if [ "$(_avail_reason_class "$_fm_reason")" = transient ]; then
            _fm_transient="${_fm_transient:+$_fm_transient, }$slug $_fm_reason"
            [ "$tier" = hard ] && _fm_hard_transient=1
        fi
    done << FMPLANEOF
$_fm_plan
FMPLANEOF
    rm -f "$_fm_out" "$_fm_err"
fi

if [ "$CRITIC_PARALLEL" = "0" ]; then
    _seq_out="$(mktemp -t critic-panel-seq.XXXXXX)" || {
        echo "critic-panel: mktemp failed" >&2
        exit 2
    }
    _seq_err="$(mktemp -t critic-panel-seq-err.XXXXXX)" || {
        echo "critic-panel: mktemp failed" >&2
        exit 2
    }

    while IFS="	" read -r slug model perspective fallback_chain row_provider fallback_trigger fb_provider row_timeout; do
        [ -n "$slug" ] || continue
        if _panel_deadline_passed; then
            echo "critic-panel.sh: TOTAL panel deadline ${CRITIC_PANEL_TOTAL_TIMEOUT_SECS}s exceeded after ${total} member(s) — skipping the rest (raise CRITIC_PANEL_TOTAL_TIMEOUT_SECS)" >&2
            echo "panel-availability: $slug unavailable (panel-deadline) reason=panel-deadline" >&2
            _queue_avail "$slug" unavailable "" panel-deadline ""
            while IFS="	" read -r _s _rest; do
                [ -n "$_s" ] || continue
                echo "panel-availability: $_s unavailable (panel-deadline) reason=panel-deadline" >&2
                _queue_avail "$_s" unavailable "" panel-deadline ""
            done
            break
        fi
        [ "$perspective" = "-" ] && perspective=""
        [ "$fallback_chain" = "-" ] && fallback_chain=""
        [ "$row_provider" = "-" ] && row_provider=""
        [ "$fallback_trigger" = "-" ] && fallback_trigger=""
        [ "$fb_provider" = "-" ] && fb_provider=""
        [ "$row_timeout" = "-" ] && row_timeout=""
        total=$((total + 1))

        member_timeout="$(_resolve_member_timeout "$slug" "$row_timeout")"
        member_timeout="$(_clamp_to_panel_budget "$member_timeout")"

        _seq_start="$(date +%s)"
        if [ -n "$perspective" ]; then
            if [ -n "$_TIMEOUT_BIN" ]; then
                CRITIC_MEMBER_BUDGET_SECS="$member_timeout" "$_TIMEOUT_BIN" -k "$CRITIC_KILL_GRACE_SECS" "$member_timeout" bash "$CFP" --model "$model" --provider "$row_provider" --slug "$slug" --perspective-file "$SCRIPT_DIR/$perspective" ${CTX_ARGS[@]+"${CTX_ARGS[@]}"} < "$tmp" > "$_seq_out" 2>"$_seq_err"
                rc=$?
            else
                CRITIC_MEMBER_BUDGET_SECS="$member_timeout" bash "$CFP" --model "$model" --provider "$row_provider" --slug "$slug" --perspective-file "$SCRIPT_DIR/$perspective" ${CTX_ARGS[@]+"${CTX_ARGS[@]}"} < "$tmp" > "$_seq_out" 2>"$_seq_err"
                rc=$?
            fi
        else
            if [ -n "$_TIMEOUT_BIN" ]; then
                CRITIC_MEMBER_BUDGET_SECS="$member_timeout" "$_TIMEOUT_BIN" -k "$CRITIC_KILL_GRACE_SECS" "$member_timeout" bash "$CFP" --model "$model" --provider "$row_provider" --slug "$slug" ${CTX_ARGS[@]+"${CTX_ARGS[@]}"} < "$tmp" > "$_seq_out" 2>"$_seq_err"
                rc=$?
            else
                CRITIC_MEMBER_BUDGET_SECS="$member_timeout" bash "$CFP" --model "$model" --provider "$row_provider" --slug "$slug" ${CTX_ARGS[@]+"${CTX_ARGS[@]}"} < "$tmp" > "$_seq_out" 2>"$_seq_err"
                rc=$?
            fi
        fi
        _seq_duration="$(( $(date +%s) - _seq_start ))"

        process_member "$slug" "$_seq_out" "$rc" "$_seq_err" "$fallback_chain" "$perspective" "$model" "$fb_provider" "$fallback_trigger" "$member_timeout" "$_seq_duration"

    done << ROWSEOF
$rows
ROWSEOF

else
    outdir="$(tmpdir)" || {
        echo "critic-panel: mktemp failed" >&2
        exit 2
    }

    i=0
    while IFS="	" read -r slug model perspective fallback_chain row_provider fallback_trigger fb_provider row_timeout; do
        [ -n "$slug" ] || continue
        if _panel_deadline_passed; then
            echo "critic-panel.sh: TOTAL panel deadline ${CRITIC_PANEL_TOTAL_TIMEOUT_SECS}s exceeded after launching ${i} member(s) — not launching the rest (raise CRITIC_PANEL_TOTAL_TIMEOUT_SECS)" >&2
            echo "panel-availability: $slug unavailable (panel-deadline) reason=panel-deadline" >&2
            _queue_avail "$slug" unavailable "" panel-deadline ""
            while IFS="	" read -r _s _rest; do
                [ -n "$_s" ] || continue
                echo "panel-availability: $_s unavailable (panel-deadline) reason=panel-deadline" >&2
                _queue_avail "$_s" unavailable "" panel-deadline ""
            done
            break
        fi
        [ "$perspective" = "-" ] && perspective=""
        [ "$fallback_chain" = "-" ] && fallback_chain=""
        [ "$row_provider" = "-" ] && row_provider=""
        [ "$fallback_trigger" = "-" ] && fallback_trigger=""
        [ "$fb_provider" = "-" ] && fb_provider=""
        [ "$row_timeout" = "-" ] && row_timeout=""
        total=$((total + 1))
        member_timeout="$(_resolve_member_timeout "$slug" "$row_timeout")"
        member_timeout="$(_clamp_to_panel_budget "$member_timeout")"
        printf '%s' "$slug"  > "$outdir/$i.slug"
        printf '%s' "$model" > "$outdir/$i.model"
        printf '%s' "$perspective"     > "$outdir/$i.persp"
        printf '%s' "$fallback_chain"  > "$outdir/$i.fb"
        printf '%s' "$fallback_trigger" > "$outdir/$i.trigger"
        printf '%s' "$fb_provider"      > "$outdir/$i.fbprov"
        printf '%s' "$member_timeout"   > "$outdir/$i.timeout"
        date +%s > "$outdir/$i.start"
        (
            if [ -n "$perspective" ]; then
                if [ -n "$_TIMEOUT_BIN" ]; then
                    CRITIC_MEMBER_BUDGET_SECS="$member_timeout" "$_TIMEOUT_BIN" -k "$CRITIC_KILL_GRACE_SECS" "$member_timeout" bash "$CFP" --model "$model" --provider "$row_provider" --slug "$slug" --perspective-file "$SCRIPT_DIR/$perspective" ${CTX_ARGS[@]+"${CTX_ARGS[@]}"} < "$tmp" > "$outdir/$i.out" 2>"$outdir/$i.err"
                    echo $? > "$outdir/$i.rc"
                else
                    CRITIC_MEMBER_BUDGET_SECS="$member_timeout" bash "$CFP" --model "$model" --provider "$row_provider" --slug "$slug" --perspective-file "$SCRIPT_DIR/$perspective" ${CTX_ARGS[@]+"${CTX_ARGS[@]}"} < "$tmp" > "$outdir/$i.out" 2>"$outdir/$i.err"
                    echo $? > "$outdir/$i.rc"
                fi
            else
                if [ -n "$_TIMEOUT_BIN" ]; then
                    CRITIC_MEMBER_BUDGET_SECS="$member_timeout" "$_TIMEOUT_BIN" -k "$CRITIC_KILL_GRACE_SECS" "$member_timeout" bash "$CFP" --model "$model" --provider "$row_provider" --slug "$slug" ${CTX_ARGS[@]+"${CTX_ARGS[@]}"} < "$tmp" > "$outdir/$i.out" 2>"$outdir/$i.err"
                    echo $? > "$outdir/$i.rc"
                else
                    CRITIC_MEMBER_BUDGET_SECS="$member_timeout" bash "$CFP" --model "$model" --provider "$row_provider" --slug "$slug" ${CTX_ARGS[@]+"${CTX_ARGS[@]}"} < "$tmp" > "$outdir/$i.out" 2>"$outdir/$i.err"
                    echo $? > "$outdir/$i.rc"
                fi
            fi
            date +%s > "$outdir/$i.end"
        ) &
        i=$((i + 1))
    done << ROWSEOF
$rows
ROWSEOF

    wait

    i=0
    while [ "$i" -lt "$total" ]; do
        slug=""
        read -r slug < "$outdir/$i.slug" || true
        rc_val=1
        read -r rc_val < "$outdir/$i.rc" || true
        persp_val=""
        read -r persp_val < "$outdir/$i.persp" 2>/dev/null || true
        fb_val=""
        read -r fb_val < "$outdir/$i.fb" 2>/dev/null || true
        trig_val=""
        read -r trig_val < "$outdir/$i.trigger" 2>/dev/null || true
        fbprov_val=""
        read -r fbprov_val < "$outdir/$i.fbprov" 2>/dev/null || true
        timeout_val=""
        read -r timeout_val < "$outdir/$i.timeout" 2>/dev/null || true
        model_val=""
        read -r model_val < "$outdir/$i.model" 2>/dev/null || true
        start_val=""
        read -r start_val < "$outdir/$i.start" 2>/dev/null || true
        end_val=""
        read -r end_val < "$outdir/$i.end" 2>/dev/null || true
        dur_val=""
        if [ -n "$start_val" ] && [ -n "$end_val" ]; then
            dur_val=$((end_val - start_val))
        fi
        process_member "$slug" "$outdir/$i.out" "$rc_val" "$outdir/$i.err" "$fb_val" "$persp_val" "$model_val" "$fbprov_val" "$trig_val" "$timeout_val" "$dur_val"
        i=$((i + 1))
    done
fi
total=$((total + _fm_total))

_floor_local=""
if [ -z "${CRITICS_JSON:-}" ] && command -v _ccfg_local_path >/dev/null 2>&1; then
    _floor_local="$(_ccfg_local_path "$SCRIPT_DIR" 2>/dev/null)" || _floor_local=""  # swallow-ok: no overlay path leaves the base floor
    [ -f "$_floor_local" ] || _floor_local=""
fi
_floor="$(FLOOR_SRC="${CRITICS_JSON:-$_REG_BASE}" FLOOR_LOCAL="$_floor_local" REG="$REG" node -e '
  const fs = require("fs");
  try { let f = JSON.parse(fs.readFileSync(process.env.FLOOR_SRC, "utf8")).claude_floor;
    if (process.env.FLOOR_LOCAL) {
      const l = JSON.parse(fs.readFileSync(process.env.FLOOR_LOCAL, "utf8"));
      if (l && Object.prototype.hasOwnProperty.call(l, "claude_floor")) f = l.claude_floor;
    }
    if (!f || typeof f !== "object" || f.when !== "codex-exhausted" || !f.model || !f.provider) process.exit(0);
    const slug = f.slug || "claude";
    const p = JSON.parse(fs.readFileSync(process.env.REG, "utf8")).panel || [];
    if (p.some(r => r && r.slug === slug && !r.drop)) process.exit(0);
    process.stdout.write([slug, f.model, f.provider].join("\t")); } catch (e) {}' 2>/dev/null)" || _floor=""
_codex_out=""
_nc_ok=0
_nc_hard=0
_nc_out=""
if [ -n "$_floor" ]; then
    while IFS="	" read -r _cx_slug _cx_model _cx_p _cx_fb _cx_route _cx_rest; do
        [ -n "$_cx_slug" ] || continue
        [ "$_cx_slug" != "${_floor%%	*}" ] || continue
        case "$_cx_route" in claude*) continue ;; esac
        _cx_row=""
        [ -f "$PANEL_SPOOL_DIR/avail.${_cx_slug//\//_}" ] && _cx_row="$(tail -n 1 "$PANEL_SPOOL_DIR/avail.${_cx_slug//\//_}")"
        if [ "$(printf '%s' "$_cx_row" | awk -F '\034' '{print $2}')" = ok ]; then _nc_ok=1; continue; fi
        _cx_reason="$(printf '%s' "$_cx_row" | awk -F '\034' '{print $4}')"
        _cx_line="$_cx_slug reason=${_cx_reason:-none}: $(printf '%s' "$_cx_row" | awk -F '\034' '{print $5}')"
        _nc_out="${_nc_out:+$_nc_out; }$_cx_line"
        [ "$(_avail_reason_class "$_cx_reason")" != lasting ] || _nc_hard=1
        { [ "$_cx_slug" = codex ] || [ "$_cx_route" = openai-codex ]; } || continue
        case "$_cx_reason" in
            quota-5h|quota-long) [ -n "$_codex_out" ] || _codex_out="$_cx_line" ;;
        esac
    done << FLOORROWSEOF
$rows
$_fm_slot_rows
FLOORROWSEOF
fi
_missed=0
_fl_why=""
if [ -n "$_codex_out" ]; then
    _fl_why="codex ran out"
    _fl_detail="$_codex_out"
elif [ -n "$_floor" ] && [ "$_nc_ok" -eq 0 ] && { [ "$_nc_hard" -eq 1 ] || [ -z "$_nc_out" ]; }; then
    _fl_why="no non-Claude critic answered"
    _fl_detail="${_nc_out:-no non-Claude member in the panel}"
fi
if [ "$_FM" = 1 ] && { [ -n "$_fm_accepted" ] || [ "$_fm_families" != anthropic ]; }; then
    _fl_why=""
fi
_fl_class=critics-unavailable
[ "$_fl_why" != "codex ran out" ] || _fl_class=codex-exhausted
if [ -n "$_fl_why" ]; then
    _sf_line="$(bash "$SCRIPT_DIR/single-family.sh" 2>/dev/null)" || _sf_line=""  # swallow-ok: an unreadable resolver declares no family, so the existing floor logic runs
    case "$_sf_line" in
        "mode=declared "*family=claude)
            echo "critic-panel.sh: single review family ${_sf_line##*family=} is declared - the unsigned panel floor is skipped; floor-review.sh runs the signed floor review" >&2
            _fl_why="" ;;
    esac
fi
if [ -n "$_fl_why" ]; then
    _fl_slug="${_floor%%	*}"; _fl_rest="${_floor#*	}"
    _fl_model="$(bash "$SCRIPT_DIR/critic-model.sh" "${_fl_rest%%	*}")" || _fl_model=""
    _fl_provider="${_fl_rest#*	}"
    _fl_head="${REVIEW_HEAD:-}"
    _fl_where="${REVIEW_BRANCH:-?}@${_fl_head:0:12}${CR_TARGET_PR:+ PR #$CR_TARGET_PR}"
    if _panel_deadline_passed; then
        echo "panel-availability: $_fl_slug unavailable (panel-deadline) reason=panel-deadline" >&2
        _queue_avail "$_fl_slug" unavailable "" panel-deadline ""
        _fl_result="skipped (total panel deadline reached)"
    elif [ -z "$_fl_model" ]; then
        _fl_model="${_fl_rest%%	*}"
        echo "panel-availability: $_fl_slug unavailable (critic-skipped) reason=critic-skipped" >&2
        _queue_avail "$_fl_slug" unavailable "" critic-skipped "the model list names no model for $_fl_model"
        _fl_result="skipped (the model list names no model for it)"
    else
        total=$((total + 1))
        _fl_timeout="$(_clamp_to_panel_budget "$(_resolve_member_timeout "$_fl_slug" "")")"
        _fl_out="$(mktemp -t critic-panel-floor.XXXXXX)" || { echo "critic-panel: mktemp failed" >&2; exit 2; }
        _fl_err="$(mktemp -t critic-panel-floor-err.XXXXXX)" || { rm -f "$_fl_out"; echo "critic-panel: mktemp failed" >&2; exit 2; }
        echo "critic-panel.sh: $_fl_why ($_fl_detail) — running the Claude floor $_fl_model on $_fl_provider" >&2
        _fl_start="$(date +%s)"
        _RM_TIMEOUT_SECS="$_fl_timeout"
        _run_cfp_member "$_fl_model" "$_fl_slug" "" "$_fl_out" "$_fl_err" "$_fl_provider"
        unset _RM_TIMEOUT_SECS
        _fl_rc=$_rm_rc
        process_member "$_fl_slug" "$_fl_out" "$_fl_rc" "$_fl_err" "" "" "$_fl_model" "" "" "$_fl_timeout" "$(( $(date +%s) - _fl_start ))"
        rm -f "$_fl_out" "$_fl_err"
        _fl_result="ran rc=$_fl_rc"
    fi
    [ -r "$SCRIPT_DIR/critic-alert.sh" ] && . "$SCRIPT_DIR/critic-alert.sh"
    _fl_key="$(printf '%s' "${REVIEW_BRANCH:-}" | grep -oiE '[a-z][a-z0-9]*-[0-9]+' | head -n 1 | tr '[:lower:]' '[:upper:]')"
    _fl_subject="${CR_TARGET_PR:+PR $CR_TARGET_PR}"
    _fl_subject="${_fl_subject:-the branch ${REVIEW_BRANCH:-?}}"
    _fl_line="$_fl_why on $_fl_where ($_fl_detail); the Claude floor $_fl_model on $_fl_provider $_fl_result${_fl_key:+
$_fl_key}"
    if ! command -v critic_loud_alert >/dev/null 2>&1; then
        echo "CRITIC-ALERT ($_fl_class): critic-alert.sh unreadable — $_fl_why on $_fl_where ($_fl_detail); the Claude floor $_fl_result" >&2
    elif [ "$_fl_result" = "ran rc=0" ]; then
        critic_loud_alert "$_fl_class" critic-floor-only "$_fl_subject reviewed by Claude only: $_fl_line"
    else
        _missed=1
        critic_loud_alert "$_fl_class" critic-no-review "$_fl_subject got no review: $_fl_line
Blocks: the merge of $_fl_subject. Do: rerun the critic panel once a non-Claude critic answers, or review it by hand"
    fi
fi

if [ "$_PAIR" = 1 ]; then
    _pair_loop
    _pair_floor_capture
fi

_fm_exit9=0
if [ "$_FM" = 1 ] && [ -z "$_fm_accepted" ]; then
    _fm_floor_ok=0
    if [ -n "$_fl_why" ] && [ -f "$PANEL_SPOOL_DIR/avail.${_fl_slug//\//_}" ] \
        && [ "$(tail -n 1 "$PANEL_SPOOL_DIR/avail.${_fl_slug//\//_}" | awk -F '\034' '{print $2}')" = ok ]; then
        _fm_floor_ok=1
    fi
    if [ "$_fm_floor_ok" = 0 ]; then
        _fm_exit9=1
        if [ -n "$_fm_transient" ]; then
            _fm_text="no cross-family critic answered (transient: $_fm_transient); retry"
        elif [ "$_fm_origin_refused" = 1 ]; then
            _fm_text="no cross-family critic for author $_fm_families: the Gemini standby reviews only the himmel repo"
        else
            _fm_text="no cross-family critic for author $_fm_families: add a standby row of another family"
        fi
        echo "critic-panel.sh: $_fm_text (exit 9)" >&2
        if [ -z "$_fl_why" ]; then
            [ -r "$SCRIPT_DIR/critic-alert.sh" ] && . "$SCRIPT_DIR/critic-alert.sh"
            _fm_subject="${CR_TARGET_PR:+PR $CR_TARGET_PR}"
            _fm_subject="${_fm_subject:-the branch ${REVIEW_BRANCH:-?}}"
            _fm_where="${REVIEW_BRANCH:-?}@${REVIEW_HEAD:0:12}"
            if command -v critic_loud_alert >/dev/null 2>&1; then
                _missed=1
                critic_loud_alert no-cross-family critic-no-review "$_fm_subject got no cross-family review on $_fm_where: $_fm_text
Blocks: the merge of $_fm_subject."
            else
                echo "CRITIC-ALERT (no-cross-family): critic-alert.sh unreadable — $_fm_subject on $_fm_where: $_fm_text" >&2
            fi
        fi
    fi
fi

if [ "$_fm_exit9$_missed" = 00 ] && [ -r "$SCRIPT_DIR/critic-alert.sh" ]; then
    for _ov_spool in "$PANEL_SPOOL_DIR"/avail.*; do
        [ -f "$_ov_spool" ] && [ "$(tail -n 1 "$_ov_spool" | awk -F '\034' '{print $2}')" = ok ] || continue
        . "$SCRIPT_DIR/critic-alert.sh"
        critic_alert_over
        break
    done
fi

_have_panel_findings=0
for _rf_spool in "$PANEL_SPOOL_DIR"/finding.*; do
    [ -f "$_rf_spool" ] && _have_panel_findings=1
done
if [ "$_have_panel_findings" -eq 1 ] && [ "${_SKIP_LEDGER:-0}" != "1" ]; then
    if { for _rf_spool in "$PANEL_SPOOL_DIR"/finding.*; do
             [ -f "$_rf_spool" ] && cat "$_rf_spool"
         done; } | CR_LEDGER="$PANEL_LEDGER" REVIEW_BRANCH="$REVIEW_BRANCH" REVIEW_HEAD="$REVIEW_HEAD" \
             CR_REVIEW_ROUND="${CR_REVIEW_ROUND:-}" PANEL_SPOOL_DIR="$PANEL_SPOOL_DIR" \
             node "$SCRIPT_DIR/finding-reraise.js" > "$PANEL_SPOOL_DIR/.finding-enriched.jsonl"; then
        agg_crit="$(cat "$PANEL_SPOOL_DIR/.active-crit")"
        agg_imp="$(cat "$PANEL_SPOOL_DIR/.active-imp")"
        agg_sug="$(cat "$PANEL_SPOOL_DIR/.active-sug")"
        agg_reraise="$(cat "$PANEL_SPOOL_DIR/.reraises")"
        for _rf_spool in "$PANEL_SPOOL_DIR"/finding.*; do
            [ -f "$_rf_spool" ] && rm -f "$_rf_spool"
        done
    else
        echo "critic-panel.sh: disposition lookup failed; leaving every finding active" >&2
        rm -f "$PANEL_SPOOL_DIR/.finding-enriched.jsonl" "$PANEL_SPOOL_DIR/.active-crit" \
            "$PANEL_SPOOL_DIR/.active-imp" "$PANEL_SPOOL_DIR/.active-sug" "$PANEL_SPOOL_DIR/.reraises"
    fi
fi

if [ "$_PAIR" = 1 ]; then _pair_split_stage; fi

nc=0; ni=0; ns=0; nr=0; nd=0
[ -n "$agg_crit" ] && nc="$(printf '%s\n' "$agg_crit" | grep -c '^- ')" || nc=0
[ -n "$agg_imp"  ] && ni="$(printf '%s\n' "$agg_imp"  | grep -c '^- ')" || ni=0
[ -n "$agg_sug"  ] && ns="$(printf '%s\n' "$agg_sug"  | grep -c '^- ')" || ns=0
[ -n "$agg_reraise" ] && nr="$(printf '%s\n' "$agg_reraise" | grep -c '^- ')" || nr=0
[ -n "$agg_drop" ] && nd="$(printf '%s\n' "$agg_drop" | grep -c '^- ')" || nd=0

drop_blocking="$agg_drop_blocking"
ndb=0
[ -n "$drop_blocking" ] && ndb="$(printf '%s\n' "$drop_blocking" | grep -c '^- ')" || ndb=0
citation_guard_id=""
if [ "$ndb" -gt 0 ]; then
    nc=$((nc + 1))
    _guard_digest="$(printf '%s\n' "$drop_blocking" | sha256sum 2>/dev/null | awk '{print $1}')"
    if ! grep -qE '^[0-9a-f]{64}$' <<< "$_guard_digest"; then
        _guard_digest="$(printf '%s\n' "$drop_blocking" | shasum -a 256 2>/dev/null | awk '{print $1}')"
    fi
    if ! grep -qE '^[0-9a-f]{64}$' <<< "$_guard_digest"; then
        echo "critic-panel.sh: FATAL cannot compute the citation-guard SHA-256 id (sha256sum/shasum missing or failing) — refusing to certify this run (exit 6). Blocking findings were rejected by the citation validator; fix the digest tooling and re-run." >&2
        if [ "${_SKIP_LEDGER:-0}" != "1" ]; then
            CR_LEDGER="$PANEL_LEDGER" bash "$LEDGER_APPEND" avail --branch "$REVIEW_BRANCH" --head "$REVIEW_HEAD" \
                --model critic-panel --status unavailable --reason certify-refused \
                --detail "citation-guard digest unavailable (sha256sum/shasum); run refused, exit 6" >/dev/null \
                || echo "critic-panel.sh: could not record certify-refused on the CR ledger" >&2
            _fixed_common="$(git -C "$REVIEW_ROOT" rev-parse --git-common-dir 2>/dev/null)" || _fixed_common=""
            if [ -n "$_fixed_common" ]; then
                case "$_fixed_common" in
                    /*) _fixed_ledger="$_fixed_common/cr-critic-scores.jsonl" ;;
                    *) _fixed_ledger="$REVIEW_ROOT/$_fixed_common/cr-critic-scores.jsonl" ;;
                esac
                if [ "$_fixed_ledger" != "$PANEL_LEDGER" ]; then
                    CR_LEDGER="$_fixed_ledger" bash "$LEDGER_APPEND" avail --branch "$REVIEW_BRANCH" --head "$REVIEW_HEAD" \
                        --model critic-panel --status unavailable --reason certify-refused \
                        --detail "citation-guard digest unavailable (sha256sum/shasum); run refused, exit 6" >/dev/null \
                        || echo "critic-panel.sh: could not record certify-refused on the CR ledger" >&2
                fi
            fi
        fi
        exit 6
    fi
    citation_guard_id="citation-guard-$(printf '%.16s' "$_guard_digest")"
    _guard_text="${drop_blocking//$'\r\n'/ }"
    _guard_text="${_guard_text//$'\n'/ }"
    _guard_text="${_guard_text//$'\r'/ }"
    _queue_finding citation-guard "$citation_guard_id" crit "" "" "$_guard_text"
fi

printf '# Critic Panel Review (%d/%d critics responded)\n' "$responded" "$total"
printf '\n'
if [ "$responded" -ge 1 ]; then
    if [ "$responded" -lt "$total" ]; then
        printf '## Note: %d of %d critics did not respond (review proceeds on the rest)\n' \
            "$((total - responded))" "$total"
        printf '\n'
        _emit_unavailable_critics
        printf '\n'
    fi
    printf '## Critical Issues (%d found)\n' "$nc"
    [ -n "$agg_crit" ] && printf '%s\n' "$agg_crit"
    if [ -n "$citation_guard_id" ]; then
        printf '%s\n' "- [$citation_guard_id]: Review is not clean: $ndb blocking finding(s) were rejected because their citations were unverifiable. Inspect Dropped Citations below."
    fi
    printf '\n'
    printf '## Important Issues (%d found)\n' "$ni"
    [ -n "$agg_imp" ] && printf '%s\n' "$agg_imp"
    printf '\n'
    printf '## Suggestions (%d found)\n' "$ns"
    [ -n "$agg_sug" ] && printf '%s\n' "$agg_sug"
    if [ "$_PAIR_WITHHELD" -gt 0 ]; then
        printf '%s suggestions withheld until the review clears (advisory)\n' "$_PAIR_WITHHELD"
    fi
    if [ "$nr" -gt 0 ]; then
        printf '\n'
        printf '## Already Dispositioned Re-raises (%d found)\n' "$nr"
        printf '%s\n' "$agg_reraise"
    fi
    if [ "$nd" -gt 0 ]; then
        printf '\n'
        printf '## Dropped Citations (%d dropped)\n' "$nd"
        printf '%s\n' "$agg_drop"
    fi
else
    printf '## REVIEW NOT PERFORMED (0 of %d critics responded)\n' "$total"
    printf '\n'
    printf 'This is NOT a clean review. The panel reached no critic, so no\n'
    printf 'findings were collected. Do NOT treat this output as a passed review.\n'
    printf '\n'
    printf 'Unavailable critics:\n'
    _emit_unavailable_critics
    printf '\n'
    printf 'Resolve the unavailability above and re-run the review.\n'
fi

if [ "${_SKIP_LEDGER:-0}" != "1" ]; then
    if ! _append_panel_ledger; then
        echo "critic-panel.sh: CR-ledger append failed; review output was emitted but this run is NOT certified" >&2
        exit 5
    fi
    _pair_finish
fi

[ "$_fm_exit9" = 0 ] || exit 9
[ "$responded" -ge 1 ] || exit 1
exit 0
