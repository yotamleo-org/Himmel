#!/usr/bin/env bash
# review-ledger-evidence.sh — does the CR critic panel carry the gate at this SHA?
# rc 0 = the panel carries it; rc 1 = it does not, or the evidence cannot be read.
_CR_LEDGER_AMEND_AUTH="$(cd "$(dirname "${BASH_SOURCE[0]}")/../cr" 2>/dev/null && pwd)/ledger-amend-auth.js"

cr_ledger_carries_gate() {
    local full_sha="${1:-}"

    local git_dir
    git_dir=$(git rev-parse --git-common-dir 2>/dev/null || true)
    if [ -z "$git_dir" ]; then
        printf 'no-git-dir\n'; return 1
    fi
    local ledger="$git_dir/cr-critic-scores.jsonl"

    command -v node >/dev/null 2>&1 || { printf 'no-node\n'; return 1; }

    local line
    line=$(LEDGER="$ledger" FULL_SHA="$full_sha" AMEND_AUTH="$_CR_LEDGER_AMEND_AUTH" node -e '
      const fs = require("fs"), e = process.env;
      const lines = fs.existsSync(e.LEDGER)
          ? fs.readFileSync(e.LEDGER, "utf8").split("\n").filter(Boolean) : [];
      const cp = require("child_process");
      // atHead: a ledger head is EVIDENCE — it must name this commit, not merely
      // look like it. Prefix equality accepted any record whose head shared the
      // first 7 chars, so a DIFFERENT commit with a colliding abbreviation
      // satisfied the gate. /pr-check writes SHORT heads, so short-SHA support
      // survives via RESOLVE-then-compare; an unresolvable or ambiguous
      // abbreviation resolves to null and matches nothing.
      const HEX = "0123456789abcdef";
      const isHex = (s) => s.length >= 7 && s.length <= 40 &&
          s.split("").every((c) => HEX.indexOf(c) >= 0);
      const cache = new Map();
      const resolve = (h) => {
          if (!cache.has(h)) {
              let full = null;
              try {
                  full = cp.execFileSync("git",
                      ["rev-parse", "--verify", "--quiet", h + "^{commit}"],
                      { encoding: "utf8", stdio: ["ignore", "pipe", "ignore"] }).trim();
              } catch { full = null; }
              cache.set(h, full || null);
          }
          return cache.get(h);
      };
      const atHead = (o) => {
          const h = String(o.head || "");
          // Exact string equality FIRST: a head identical to the one the caller
          // asked about IS evidence at that head, hex-shaped or not. In
          // production FULL_SHA is a full 40-hex oid, so any h equal to it is
          // hex anyway and this ordering is semantically identical — it only
          // lets hermetic suites use short stub heads. isHex then gates ONLY
          // the resolve path, where prefix collisions are the actual risk.
          if (e.FULL_SHA === h) return true;
          if (!isHex(h)) return false;
          // PREFIX PRE-FILTER, identical to clear-review-marker.sh (see
          // the long note there). git resolves an abbreviation by object-name
          // prefix, so resolve(h) can only return FULL_SHA when h is a prefix of
          // it; a non-prefix head needs no git call. Performance only - the
          // resolve-then-compare decision for every surviving head is unchanged,
          // and an ambiguous prefix still resolves to null and matches nothing.
          if (!e.FULL_SHA.startsWith(h)) return false;
          return resolve(h) === e.FULL_SHA;
      };
      // A malformed record is a REFUSAL, not a skip: silently skipping
      // unparseable lines fails OPEN (a blocking finding corrupted while an
      // avail-ok line stays readable would clear the gate unevaluated). An
      // unreadable ledger is an unknown verdict, and unknown is never clean.
      let responders = 0, models = [], blocking = [], malformed = 0;
      // AMENDS: the ledger is append-only, so a correction arrives as a
      // supersede record. Collect them FIRST (keyed by the ORIGINAL tuple) and
      // apply before any finding is judged, so a correction (wrong severity,
      // wrong head) actually takes effect. Later amends win per key; a set.head
      // re-keys the finding, so atHead evaluates it against its real head.
      // SEP is U+001F (unit separator) via fromCharCode — no raw control byte
      // in the file, and U+001F cannot occur in a sha/slug/artifact/perspective
      // (so two tuples cannot flatten to one key and mis-route an amend).
      const isAncestor = (a, b) => {
          try {
              cp.execFileSync("git", ["merge-base", "--is-ancestor", a, b],
                  { stdio: ["ignore", "ignore", "ignore"] });
              return true;
          } catch { return false; }
      };
      // prior-head path: a fixed verdict disposes only when its
      // reason names a sha that resolves, sits on the current head, is not the
      // prior head, and is not older than the prior head.
      const priorPath = e.CUR_HEAD !== "" && e.CUR_HEAD !== e.FULL_SHA;
      const fixedOk = (why) => {
          if (!priorPath) return false;
          const m = why.match(/\b[0-9a-f]{7,40}\b/);
          if (!m) return false;
          const fix = resolve(m[0]);
          if (!fix || fix === e.FULL_SHA) return false;
          const prior = resolve(e.FULL_SHA);
          if (prior !== null && (fix === prior || isAncestor(fix, prior))) return false;
          return isAncestor(fix, e.CUR_HEAD);
      };
      const SEP = String.fromCharCode(31);
      const amends = new Map();
      // Past the cutover only a signed lowering amend counts (ledger-amend-auth.js).
      for (const l of require(e.AMEND_AUTH).filterLines(lines)) {
          let a;
          try { a = JSON.parse(l); } catch { continue; }
          if (a.kind !== "amend" || !a.set || typeof a.set !== "object") continue;
          const k = [a.target_head, a.finding_id, a.artifact || "diff", a.perspective || "off"].join(SEP);
          amends.set(k, Object.assign({}, amends.get(k) || {}, a.set));
      }
      for (const l of lines) {
          let o;
          try { o = JSON.parse(l); } catch { malformed++; continue; }
          if (o.kind === "amend") continue;
          if (o.kind === "finding") {
              const k = [o.head, o.finding_id, o.artifact || "diff", o.perspective || "off"].join(SEP);
              if (amends.has(k)) o = Object.assign({}, o, amends.get(k));
          }
          if (!atHead(o)) continue;
          if (o.kind === "avail" && o.status === "ok") {
              responders++;
              const model = (typeof o.model === "string" ? o.model : "").trim();
              if (model) models.push(model);
          }
          if (o.kind === "finding" && (o.severity === "crit" || o.severity === "imp")
              && o.verdict !== "disproved") {
              // DEFERRAL: accepted ONLY when TRACKED — verdict deferred AND a
              // ticket key AND a reason. A bare "deferred" stays blocking (a
              // third truthful exit, not a free pass).
              const ticket = typeof o.deferred_to === "string" ? o.deferred_to.trim() : "";
              const why = typeof o.reason === "string" ? o.reason.trim() : "";
              if (o.verdict === "deferred" && /^[A-Z][A-Z0-9]*-[0-9]+$/.test(ticket) && why) {
                  continue;
              }
              blocking.push((o.finding_id || "?") + "(" + o.severity + "," +
                  (o.verdict || "no-verdict") + ")");
          }
      }
      if (malformed > 0) {
          process.stdout.write("carried=0 reason=malformed:" + malformed);
      } else if (responders < 1) {
          process.stdout.write("carried=0 reason=no-responders");
      } else if (blocking.length > 0) {
          process.stdout.write("carried=0 reason=blocking:" + blocking.join(","));
      } else {
          process.stdout.write("carried=1 responders=" + responders +
              " models=" + (models.length ? models.join(",") : "?"));
      }
    ' 2>/dev/null) || line=""
    if [ -z "$line" ]; then
        printf 'ledger-unreadable\n'; return 1
    fi

    local carried="" reason="" responders="" models="" tok
    for tok in $line; do
        case "$tok" in
            carried=*)   carried=${tok#carried=} ;;
            reason=*)    reason=${tok#reason=} ;;
            responders=*) responders=${tok#responders=} ;;
            models=*)    models=${tok#models=} ;;
        esac
    done
    if [ "$carried" = "1" ]; then
        printf 'carried responders=%s models=%s\n' "${responders:-?}" "${models:-?}"
        return 0
    fi
    printf '%s\n' "${reason:-not-carried}"
    return 1
}

cr_ledger_outside_dispositioned() {
    local full_sha="${1:-}" id="${2:-}" file="${3:-}" line="${4:-}" cur_head="${5:-}"
    [ -n "$full_sha" ] && [ -n "$id" ] && [ -n "$file" ] && [ -n "$line" ] || return 1
    local git_dir
    git_dir=$(git rev-parse --git-common-dir 2>/dev/null || true)
    [ -n "$git_dir" ] || return 1
    local ledger="$git_dir/cr-critic-scores.jsonl"
    command -v node >/dev/null 2>&1 || return 1

    local out
    out=$(LEDGER="$ledger" FULL_SHA="$full_sha" OD_ID="$id" OD_FILE="$file" OD_LINE="$line" CUR_HEAD="$cur_head" AMEND_AUTH="$_CR_LEDGER_AMEND_AUTH" node -e '
      const fs = require("fs"), cp = require("child_process"), e = process.env;
      if (!fs.existsSync(e.LEDGER)) { process.stdout.write("no"); process.exit(0); }
      const lines = fs.readFileSync(e.LEDGER, "utf8").split("\n").filter(Boolean);
      const HEX = "0123456789abcdef";
      const isHex = (s) => s.length >= 7 && s.length <= 40 &&
          s.split("").every((c) => HEX.indexOf(c) >= 0);
      const resolve = (h) => {
          try {
              return cp.execFileSync("git",
                  ["rev-parse", "--verify", "--quiet", h + "^{commit}"],
                  { encoding: "utf8", stdio: ["ignore", "pipe", "ignore"] }).trim() || null;
          } catch { return null; }
      };
      const atHead = (h) => {
          h = String(h || "");
          if (e.FULL_SHA === h) return true;
          if (!isHex(h) || !e.FULL_SHA.startsWith(h)) return false;
          return resolve(h) === e.FULL_SHA;
      };
      const isAncestor = (a, b) => {
          try {
              cp.execFileSync("git", ["merge-base", "--is-ancestor", a, b],
                  { stdio: ["ignore", "ignore", "ignore"] });
              return true;
          } catch { return false; }
      };
      // prior-head path: a fixed verdict disposes only when its
      // reason names a sha that resolves, sits on the current head, is not the
      // prior head, and is not older than the prior head.
      const priorPath = e.CUR_HEAD !== "" && e.CUR_HEAD !== e.FULL_SHA;
      const fixedOk = (why) => {
          if (!priorPath) return false;
          const m = why.match(/\b[0-9a-f]{7,40}\b/);
          if (!m) return false;
          const fix = resolve(m[0]);
          if (!fix || fix === e.FULL_SHA) return false;
          const prior = resolve(e.FULL_SHA);
          if (prior !== null && (fix === prior || isAncestor(fix, prior))) return false;
          return isAncestor(fix, e.CUR_HEAD);
      };
      const SEP = String.fromCharCode(31);
      const amends = new Map();
      let malformed = 0;
      // Past the cutover only a signed lowering amend counts (ledger-amend-auth.js).
      for (const l of require(e.AMEND_AUTH).filterLines(lines)) {
          let a;
          try { a = JSON.parse(l); } catch { malformed++; continue; }
          if (a.kind !== "amend" || !a.set || typeof a.set !== "object") continue;
          const k = [a.target_head, a.finding_id, a.artifact || "diff", a.perspective || "off"].join(SEP);
          const set = Object.assign({}, a.set);
          const isRekeyRow = set.rekey === true;
          delete set.head;
          if (!isRekeyRow) { delete set.file; delete set.line; }
          amends.set(k, Object.assign({}, amends.get(k) || {}, set));
      }
      if (malformed > 0) { process.stdout.write("no"); process.exit(0); }
      // Like clear-cr-marker gate 4: ANY row for this finding at this head that
      // is not a valid disposition blocks (a later unaddressed row is not
      // outvoted by an earlier deferral — correct it with an amend).
      let ok = false, bad = false;
      for (const l of lines) {
          let o = JSON.parse(l);
          if (o.kind !== "finding" || o.finding_id !== e.OD_ID) continue;
          const k = [o.head, o.finding_id, o.artifact || "diff", o.perspective || "off"].join(SEP);
          const tokenMatches = (r) => String(r.file) === e.OD_FILE && String(r.line) === e.OD_LINE;
          const originalMatches = tokenMatches(o);
          if (amends.has(k)) o = Object.assign({}, o, amends.get(k));
          if (!atHead(o.head)) continue;
          if (!originalMatches && !tokenMatches(o)) continue;
          const why = typeof o.reason === "string" ? o.reason.trim() : "";
          const ticket = typeof o.deferred_to === "string" ? o.deferred_to.trim() : "";
          if ((o.verdict === "deferred" && /^[A-Z][A-Z0-9]*-[0-9]+$/.test(ticket) && why) ||
              (o.verdict === "disproved" && why) ||
              (o.verdict === "fixed" && why && fixedOk(why))) ok = true;
          else bad = true;
      }
      process.stdout.write(ok && !bad ? "yes" : "no");
    ' 2>/dev/null) || return 1
    [ "$out" = "yes" ]
}
