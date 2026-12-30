#!/usr/bin/env bash
# selector: tree-scan
# shellcheck disable=SC2016  # the emitter fixtures are literal single-quoted lines that must not expand
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
TABLE="$REPO/scripts/telegram/message-classes.json"
T="$(mktemp -d "${TMPDIR:-/tmp}/message-classes.XXXXXX")" || exit 1
trap 'rm -rf "$T"' EXIT
cd "$REPO" || exit 1
CONTROL_SENDERS="scripts/lib/merge-block-alert.sh scripts/hooks/detect-token-in-output.sh scripts/lib/config-audit.sh scripts/handover/chief-kit/chief-wait.sh scripts/telegram/poller.ts scripts/station-ops/recover.sh scripts/security/security-audit-cadence.sh scripts/security/snyk-scan-cadence.sh docs/handover/running-a-chief.md"
PASS=0; FAILN=0

pass() { PASS=$((PASS + 1)); echo "ok - $1"; }
fail() { FAILN=$((FAILN + 1)); echo "not ok - $1"; [ -n "${2:-}" ] && printf '%s\n' "$2" | sed 's/^/    /'; return 0; }

cat > "$T/lint.py" <<'PY'
import json, os, re, subprocess, sys, tempfile

CONTROL = ["merge-blocked", "token-in-output", "hold-ask-operator", "hold-ask-stuck", "denial-stuck", "config-audit",
           "monitor-chat-down", "chief-reply", "recover-failed", "cadence:security-audit", "cadence:snyk-scan"]
PIN_PENDING = []
NAMED = {"chief-ask": ("escalate", "scripts/handover/chief-kit/ask-mirror.sh"),
         "bypass-ask": ("escalate", "scripts/station-ops/bypass-launchd.sh"),
         "bypass-failed": ("escalate", "scripts/station-ops/bypass-launchd.sh"),
         "bypass-result": ("silent", "scripts/station-ops/bypass-launchd.sh"),
         "bypass-refusal": ("monitor", "scripts/station-ops/bypass-launchd.sh"),
         "denial-page": ("silent", "scripts/handover/chief-kit/chief-wait.sh"),
         "version-approval": ("escalate", "scripts/handover/chief-kit/version-approval-alert.sh"),
         "claude-only-clear": ("silent", "scripts/cr/clear-review-marker.sh"),
         "afk-grant-approved": ("silent", "scripts/lib/afk-sudo-request"),
         "critic-floor-only": ("silent", "scripts/cr/critic-panel.sh"),
         "failure-review": ("silent", "scripts/eval/worker-digest/failure_review.py"),
         "cadence:graph-key-*": ("escalate", "scripts/graphify/semantic-update.sh")}
NAMED_PINNED = ["cadence:graph-key-*", "version-approval", "claude-only-clear"]
METHOD3 = ["vault-stall", "vm-maintain-cadence", "graph-channel-publish", "librarian"]
REPAIR_VERBS = ["doctor-fix", "rerun:rollup"]
ESCALATE_TO = ["chief", "operator"]
FAMILY = re.compile(r"^cadence:[a-z0-9]+-[a-z0-9]+-")
CALL = re.compile(r"(?:cadence-alert\.sh|\$ALERT|\$alert)[\"']?\s+fail\s+(\S+)")
EMIT = re.compile(r"cadence-alert\.sh[\"']?\s+fail\s+(\S+)")
slug = lambda w: re.sub(r"[^A-Za-z0-9_-]", "_", w)

a = sys.argv[1:]
opt = {"--new": None, "--table": None, "--repo": None, "--overlay": None, "--emitters-file": None, "--only": None, "--doc": None}
while a:
    k = a.pop(0)
    opt[k] = a.pop(0)
table, repo = json.load(open(opt["--table"])), opt["--repo"]
only = set(opt["--only"].split(",")) if opt["--only"] else None
rows = table["kinds"]
errs = []
want = lambda c: only is None or c in only
err = lambda c, m: errs.append("LINT %s: %s" % (c, m))


def find(rel):
    for base in (opt["--overlay"], repo):
        if base and os.path.isfile(os.path.join(base, rel)):
            return os.path.join(base, rel)
    return None


def resolve(kind):
    for r in rows:
        if r["kind"] == kind:
            return r
    for r in rows:
        k = r["kind"]
        if k.endswith("*") and k.count("*") == 1 and FAMILY.match(k) and kind.startswith(k[:-1]):
            return r
    return None


def code_text(path):
    return "\n".join(l for l in open(path, encoding="utf-8", errors="replace").read().split("\n") if not l.lstrip().startswith(("#", "//")))


by = {}
for r in rows:
    by.setdefault(r["kind"], []).append(r)
for k, v in by.items():
    if len(v) > 1:
        err("rows", "kind %s appears %d times" % (k, len(v)))

if want("control"):
    for k in CONTROL:
        r = by.get(k, [None])[0]
        if r is None or r["class"] != "escalate":
            err("control", "%s must be an escalate row (it is %s)" % (k, r["class"] if r else "missing"))

if want("pins"):
    for r in rows:
        if "pin" in r:
            p = find(r["sender"])
            if p is None:
                err("pins", "%s: sender %s not found" % (r["kind"], r["sender"]))
            elif r["pin"] not in code_text(p):
                err("pins", "%s: pin %r is not in %s as code" % (r["kind"], r["pin"], r["sender"]))
    for k in CONTROL:
        r = by.get(k, [None])[0]
        if r is not None and k != "chief-reply" and k not in PIN_PENDING and "pin" not in r:
            err("pins", "%s: control row has no pin" % k)

if want("named"):
    for k, (cls, sender) in NAMED.items():
        r = by.get(k, [None])[0]
        if r is None:
            err("named", "%s has no row" % k)
            continue
        if r["class"] != cls:
            err("named", "%s must be %s (it is %s)" % (k, cls, r["class"]))
        if r["sender"] != sender:
            err("named", "%s: sender must be %s (it is %s)" % (k, sender, r["sender"]))
        if k in NAMED_PINNED:
            if "pin" not in r:
                err("named", "%s: row has no pin" % k)
            else:
                p = find(r["sender"])
                if p is None or r["pin"] not in code_text(p):
                    err("named", "%s: pin %r is not in %s as code" % (k, r["pin"], r["sender"]))

if want("cadence-silent"):
    for r in rows:
        if r["kind"].startswith("cadence:") and r["class"] == "silent":
            err("cadence-silent", "%s is silent" % r["kind"])

if want("family"):
    for r in rows:
        k = r["kind"]
        if "*" in k and not (k.count("*") == 1 and k.endswith("*") and FAMILY.match(k)):
            err("family", "%s is not a family row of at least cadence:<word>-<word>-*" % k)

def tracked(check, *paths):
    p = subprocess.run(["git", "-C", repo, "ls-files", *paths], capture_output=True, text=True)
    if p.returncode != 0 or not p.stdout.strip():
        err(check, "git ls-files listed no file (exit %d)" % p.returncode)
    return p.stdout.split("\n")


known = []
if want("workers1"):
    files = tracked("workers1")
    for rel in files:
        if not rel.endswith((".sh", ".py", ".ts", ".mjs", ".js", ".bash")):
            continue
        base = os.path.basename(rel)
        if base.startswith("test-") or ".test." in base or "/tests/" in "/" + rel or "/fixtures/" in "/" + rel:
            continue
        p = os.path.join(repo, rel)
        if not os.path.isfile(p):
            continue
        for line in open(p, encoding="utf-8", errors="replace"):
            if line.lstrip().startswith(("#", "//")):
                continue
            m = CALL.search(line)
            if not m:
                continue
            w = m.group(1).strip("\"'")
            if not w or any(c in w for c in "<$…"):
                continue
            if resolve("cadence:" + slug(w)) is None:
                err("workers1", "cadence worker %s (%s) has no row cadence:%s" % (w, rel, slug(w)))

if want("workers2"):
    home, vault = tempfile.mkdtemp(), tempfile.mkdtemp()
    env = dict(os.environ, HOME=home, LINT_VAULT=vault, HANDOVER_DIR=vault, PATH=os.environ["LINT_STUB_PATH"])
    for cmd in [l for l in open(opt["--emitters-file"]).read().split("\n") if l.strip()]:
        p = subprocess.run(["bash", "-c", cmd], capture_output=True, text=True, env=env, cwd=repo)
        if p.returncode != 0:
            err("workers2", "emitter exited %d: %s :: %s" % (p.returncode, cmd, p.stderr.strip().split("\n")[0][:120]))
            continue
        ws = EMIT.findall(p.stdout)
        if not ws:
            err("workers2", "emitter printed no fail line: " + cmd)
        for w in ws:
            w = w.strip("\"'")
            if resolve("cadence:" + slug(w)) is None:
                err("workers2", "cadence worker %s (runner printed by %s) has no row cadence:%s" % (w, cmd, slug(w)))

if want("method3"):
    for w in METHOD3:
        r = resolve("cadence:" + w)
        if r is None:
            err("method3", "worker %s has no row" % w)
            continue
        p = find(r["sender"])
        if p is None or not re.search(r"(?<![A-Za-z0-9_-])%s(?![A-Za-z0-9_-])" % re.escape(w), open(p, encoding="utf-8", errors="replace").read()):
            err("method3", "worker %s: its literal is not in %s" % (w, r["sender"]))

if want("grafana"):
    text = open(os.path.join(repo, "scripts/observability/provisioning/alerting/rules.yaml")).read()
    titles = re.findall(r'^\s+title: "(.*)"$', text, re.M)
    if not titles:
        err("grafana", "no rule title found in rules.yaml")
    for t in titles:
        k = "cadence:" + slug("grafana-" + re.sub(r"[^A-Za-z0-9_.-]", "_", t)[:64])
        if k not in by:
            err("grafana", "rule %r has no exact row %s" % (t, k))
    if "cadence:grafana-DatasourceNoData" not in by:
        err("grafana", "cadence:grafana-DatasourceNoData has no row")

if want("senders"):
    for r in rows:
        if find(r["sender"]) is None:
            err("senders", "%s: sender %s does not exist" % (r["kind"], r["sender"]))
    chief = by.get("chief-reply", [{}])[0]
    if chief.get("sender") != "docs/handover/running-a-chief.md":
        err("senders", "chief-reply's sender must be docs/handover/running-a-chief.md")

if want("docs"):
    text = open(opt["--doc"], encoding="utf-8").read()
    for r in rows:
        if not re.search(r"^\|\s*`%s`\s*\|\s*%s\s*\|" % (re.escape(r["kind"]), re.escape(r["class"])), text, re.M):
            err("docs", "%s has no table row with class %s in the doc" % (r["kind"], r["class"]))

CODE_LINE_HEURISTIC = re.compile(r"\b(?:go|no|yes|approve|deny)[ :]+[A-Za-z0-9-]*[0-9][A-Za-z0-9-]{2,}\b|\b(?:go|no|approval|pairing|one-time) code\b", re.I)
GROUPS = ["dm", "needs-you", "errors", "go-grants", "sign-in", "spec-copy"]
if want("groups"):
    for r in rows:
        if r["class"] == "escalate":
            if r.get("group") not in GROUPS:
                err("groups", "%s has no group (one of %s)" % (r["kind"], ", ".join(GROUPS)))
        elif "group" in r:
            err("groups", "%s is %s and must carry no group" % (r["kind"], r["class"]))
        if "copy" in r and r["copy"] is not False:
            err("groups", "%s: copy is either absent or false" % r["kind"])
        if r["class"] == "escalate" and r.get("copy") is not False and CODE_LINE_HEURISTIC.search(r.get("sample", "")):
            err("groups", "%s: its sample carries an approval code, so the row needs \"copy\": false (a heuristic backstop; copyToAlerts itself never copies a go-grants or sign-in row)" % r["kind"])

VARIABLE_SITES = {
    "scripts/handover/chief-kit/chief-wait.sh": ["hold-ask-operator", "hold-ask-stuck", "denial-stuck", "denial-page"],
    "scripts/lib/afk-sudo-request": ["afk-grant-expired", "afk-grant-approved", "afk-grant-denied"],
    "scripts/lib/merge-block-alert.sh": [],
    "scripts/luna/vault-stall-alert.sh": ["cadence:vault-stall", "cadence:vault-stall-repair", "failure-review", "cache-health"],
    "scripts/station-ops/recover.sh": ["recover-failed", "recover-ok"],
    "scripts/station-ops/bypass-launchd.sh": ["bypass-ask", "bypass-failed", "bypass-result", "bypass-refusal"],
    "scripts/telegram/chief-route.ts": [],
    "scripts/cr/critic-alert.sh": ["critic-floor-only", "critic-no-review"],
}
SHELL_WORD = re.compile(r"""\s*((?:"(?:\\.|[^"\\])*"|'[^']*'|[^\s;|&()<>"'`]+)+)(?![<>])""")
ROUTE_SH = re.compile(r"""chief-route\.ts["']?\s+(?:reply|receipt)\b(.*)""")
SH_KIND = re.compile(r"""--kind[ =]+("[^"]*"|'[^']*'|[^\s;|&()<>"'`}]+)""")
PY_LIST = re.compile(r"\[[^\[\]]*\]")
PY_KIND = re.compile(r"""["']--kind["']\s*,\s*([^,\]]+)""")
TS_CALL = re.compile(r"""(?<![A-Za-z0-9_.])(function\s+)?kindChat\(\s*([^,)]+)""")


def literal(word):
    bare = word[1:-1] if len(word) > 1 and word[0] == word[-1] and word[0] in "\"'" else word
    return bare if re.fullmatch(r"[a-z0-9][a-zA-Z0-9:._-]*", bare) else None


def shell_kinds(text):
    for line in text.split("\n"):
        for m in re.finditer(r"(?<![A-Za-z0-9_])_mba_send(?=\s)", line):
            pos, words = m.end(), []
            while len(words) < 3:
                w = SHELL_WORD.match(line, pos)
                if not w:
                    break
                words.append(w.group(1))
                pos = w.end()
            if len(words) == 3:
                yield words[2]
        r = ROUTE_SH.search(line)
        k = SH_KIND.search(r.group(1)) if r else None
        if k:
            yield k.group(1)


def sent_kinds(rel, text):
    if rel.endswith(".py"):
        if "chief-route.ts" in text:
            for lst in PY_LIST.findall(text):
                if re.search(r"""chief-route\.ts|["'](reply|receipt|operator|--owed)["']""", lst):
                    for w in PY_KIND.findall(lst):
                        w = w.strip()
                        yield w if w[0] in "\"'" else "$" + w
    elif rel.endswith((".ts", ".mjs", ".js")):
        for m in TS_CALL.finditer(text):
            if not m.group(1):
                w = m.group(2).strip()
                yield w if w[0] in "\"'" else "$" + w
    else:
        for w in shell_kinds(text.replace("\\\n", " ")):
            yield w


def skipped(rel):
    base = os.path.basename(rel)
    if base.startswith(("test-", "testlib")) or ".test." in base or "/tests/" in "/" + rel or "/fixtures/" in "/" + rel:
        return True
    return not (rel.endswith((".sh", ".bash", ".py", ".ts", ".mjs", ".js")) or "." not in base)


# --new <dir>: the entries the added files named on stdin still lack; table and doc are those under <dir>.
if opt["--new"]:
    import json as _json
    doc = open(opt["--doc"], encoding="utf-8").read()
    found, named = [], set()
    for rel in sys.stdin.read().split("\n"):
        if not rel or skipped(rel):
            continue
        code = code_text(os.path.join(opt["--new"], rel))
        sent = [literal(w) for w in sent_kinds(rel, code)] if rel.startswith(("scripts/", "marketplace/")) else []
        sent += ["cadence:" + slug(w.strip("\"'")) for w in CALL.findall(code) if w.strip("\"'") and not any(c in w for c in "<$\u2026")]
        if None in sent and rel not in VARIABLE_SITES:
            found.append(["variable", rel, "", ""])
        for k in sorted(set(k for k in sent if k)):
            row = resolve(k)
            cls = row["class"] if row else "escalate"
            if k in named:
                continue
            named.add(k)
            if row is None:
                found.append(["kind", rel, k, cls])
            name = row["kind"] if row else k
            if not re.search(r"^\|\s*`%s`\s*\|\s*%s\s*\|" % (re.escape(name), re.escape(cls)), doc, re.M):
                found.append(["doc", rel, name, cls])
    print(_json.dumps(found))
    sys.exit(0)

if want("kinds"):
    rels = set(tracked("kinds", "scripts", "marketplace"))
    if opt["--overlay"]:
        for top, _, names in os.walk(opt["--overlay"]):
            rels.update(os.path.relpath(os.path.join(top, n), opt["--overlay"]) for n in names)
    for rel in sorted(rels):
        if skipped(rel):
            continue
        p = find(rel)
        if p is None:
            continue
        for w in sent_kinds(rel, code_text(p)):
            k = literal(w)
            if k is None:
                if rel not in VARIABLE_SITES:
                    err("kinds", "%s: non-literal kind %s at a route call, and the file is not on the named list" % (rel, w))
            elif resolve(k) is None:
                err("kinds", "%s in %s has no row" % (k, rel))
    for rel, kinds in VARIABLE_SITES.items():
        for k in kinds:
            if resolve(k) is None:
                err("kinds", "%s in %s has no row" % (k, rel))


def on_alert_action(e):
    nonempty = lambda v: isinstance(v, str) and v.strip() != ""
    do = e.get("do")
    if do == "repair":
        return None if e.get("verb") in REPAIR_VERBS else "verb %s is not in the allow-list %s" % (e.get("verb"), ", ".join(REPAIR_VERBS))
    if do == "escalate":
        if e.get("to") not in ESCALATE_TO:
            return "escalate to %s is not one of %s" % (e.get("to"), ", ".join(ESCALATE_TO))
        return None if nonempty(e.get("reason")) else "escalate needs a non-empty reason"
    if do == "info":
        return None if nonempty(e.get("why")) else "info needs a non-empty why"
    return "do %s is not repair, escalate or info" % do


if want("on-alert"):
    for r in rows:
        if r["class"] != "monitor":
            continue
        k, oa = r["kind"], r.get("on-alert")
        if oa is None:
            err("on-alert", "%s has no on-alert" % k)
        elif isinstance(oa, dict):
            if "match" in oa:
                err("on-alert", "%s: a single on-alert has no match" % k)
            m = on_alert_action(oa)
            if m:
                err("on-alert", "%s: %s" % (k, m))
        elif isinstance(oa, list) and oa and all(isinstance(e, dict) for e in oa):
            for i, e in enumerate(oa):
                if i < len(oa) - 1:
                    if "match" not in oa[i]:
                        err("on-alert", "%s: entry %d has no match and is not the last" % (k, i))
                    else:
                        try:
                            re.compile(e["match"])
                        except (re.error, TypeError):
                            err("on-alert", "%s: entry %d match %r is not a regex" % (k, i, e["match"]))
                m = on_alert_action(e)
                if m:
                    err("on-alert", "%s: entry %d: %s" % (k, i, m))
            if "match" in oa[-1]:
                err("on-alert", "%s: the list has no fallback (its last entry has a match)" % k)
        else:
            err("on-alert", "%s: on-alert is neither one entry nor a non-empty list of entries" % k)

print("\n".join(errs))
sys.exit(1 if errs else 0)
PY

if [ "${1:-}" = --list-new-files ]; then
    [ "$#" -eq 2 ] || exit 2
    python3 -I "$T/lint.py" --repo "$2" --only none --new "$2" \
        --table "$2/scripts/telegram/message-classes.json" --doc "$2/docs/internals/telegram-bridge.md"
    exit $?
fi

cat > "$T/samples.ts" <<'TS'
import { readFileSync } from "node:fs";
import { briefText } from "/__REPO__/scripts/telegram/key-brief";
const [table, mirror] = process.argv.slice(2);
const t = JSON.parse(readFileSync(table, "utf8"));
const errs: string[] = [];
for (const r of t.kinds) {
  if (r.class !== "escalate") continue;
  if (r.sample === undefined) { if (r.cap !== "none") errs.push(`LINT samples: ${r.kind} is an escalate row with no sample`); continue; }
  const s = briefText(r.sample, mirror, r["ref-word"] ?? "PR");
  if (s.length > t.cap) errs.push(`LINT samples: ${r.kind}: sample is ${s.length} characters after the plain-words rule, the cap is ${t.cap}`);
  if (/(?<!worker )(?<![A-Za-z0-9-])N[0-9]+[a-z]*(?![A-Za-z0-9])/i.test(s)) errs.push(`LINT samples: ${r.kind}: sample names a bare worker label`);
  if (/(^|[ (])#[0-9]+/.test(s)) errs.push(`LINT samples: ${r.kind}: sample names a bare #number`);
  if (r.sample.includes("\u2026")) errs.push(`LINT samples: ${r.kind}: sample has a cut mark`);
  if ((r.group === "errors" || r.group === "needs-you") && !/(^|[ \n])Do: /.test(r.sample)) errs.push(`LINT samples: ${r.kind}: the sample of a ${r.group} kind has no Do: step`);
}
console.log(errs.join("\n"));
process.exit(errs.length ? 1 : 0);
TS
sed "s#/__REPO__#$REPO#" "$T/samples.ts" > "$T/samples-run.ts" && mv "$T/samples-run.ts" "$T/samples.ts"

mkdir -p "$T/stub" "$T/fx"
for s in crontab qmd claude graphify; do printf '#!/bin/sh\nexit 0\n' > "$T/stub/$s"; chmod +x "$T/stub/$s"; done
mkdir -p "$T/nodeshim"
printf '#!/bin/sh\ncase "$*" in *route.mjs*) printf %%s '"'"'{"model":"stub-model","alias":"stub-model"}'"'"' ;; *) cat >/dev/null; printf %%s stub-model ;; esac\n' > "$T/nodeshim/node"
chmod +x "$T/nodeshim/node"
export LINT_STUB_PATH="$T/stub:/usr/bin:/bin:$T/nodeshim"
cat > "$T/emitters" <<'EM'
bash scripts/luna/qmd-cadence.sh arm --dry-run
bash scripts/luna/graphmap-cadence.sh arm --with-publish --vault "$LINT_VAULT" --dry-run
bash scripts/luna/graphmap-cadence.sh arm --luna-only --with-luna-semantic --api-account A --vault "$LINT_VAULT" --dry-run
bash scripts/luna/pipeline-cadence.sh arm --vault "$LINT_VAULT" --dry-run
bash scripts/upstreams/upstream-watch-cadence.sh arm --dry-run
EM

lint_clean() {
  local name="$1"; shift
  local out
  if out="$(python3 -I "$T/lint.py" --repo "$REPO" "$@" 2>&1)"; then pass "$name"; else fail "$name" "$out"; fi
}
lint_dirty() {
  local name="$1" want="$2"; shift 2
  local out; if out="$(python3 -I "$T/lint.py" --repo "$REPO" "$@" 2>&1)"; then fail "$name (the lint passed)"; elif [[ "$out" == *"$want"* ]]; then pass "$name"; else fail "$name (wrong reason)" "$out"; fi
}
mut() {
  python3 -I -c 'import json,sys; t=json.load(open(sys.argv[1])); exec(sys.argv[3]); json.dump(t,open(sys.argv[2],"w"))' "$TABLE" "$1" "$2"
}
emitter() { printf '%s\n' "$1" > "$T/emitters-one"; }

command -v bun >/dev/null 2>&1 || { fail "bun is on PATH"; echo "1..$((PASS + FAILN))"; exit 1; }

if out="$(bun run "$T/samples.ts" "$TABLE" "$REPO/scripts/telegram/fixtures/jira-mirror" 2>&1)"; then pass "every escalate sample fits the cap and names no bare label"; else fail "every escalate sample fits the cap and names no bare label" "$out"; fi
mut "$T/long-sample.json" 'for r in t["kinds"]:
    if r["kind"]=="merge-blocked": r["sample"]="Merge refused. Blocks: x. "+"word "*120+"Do: y"'
if bun run "$T/samples.ts" "$T/long-sample.json" "$REPO/scripts/telegram/fixtures/jira-mirror" >/dev/null 2>&1; then fail "a sample over the cap fails the lint"; else pass "a sample over the cap fails the lint"; fi
mut "$T/bare-num.json" 'for r in t["kinds"]:
    if r["kind"]=="merge-blocked": r["sample"]="Merge refused: #4882. Blocks: x. Do: y"'
if bun run "$T/samples.ts" "$T/bare-num.json" "$REPO/scripts/telegram/fixtures/jira-mirror" >/dev/null 2>&1; then fail "a bare #number in a sample fails the lint"; else pass "a bare #number in a sample fails the lint"; fi
samples_dirty() {
  local name="$1" want="$2" out
  if out="$(bun run "$T/samples.ts" "$T/s.json" "$REPO/scripts/telegram/fixtures/jira-mirror" 2>&1)"; then fail "$name (the lint passed)"; elif [[ "$out" == *"$want"* ]]; then pass "$name"; else fail "$name (wrong reason)" "$out"; fi
}
mut "$T/s.json" '[r.update({"sample": "Merge refused. Blocks: the merge. Do: ask the reviewer about PR 4882 \u2026"}) for r in t["kinds"] if r["kind"]=="merge-blocked"]'
samples_dirty "a sample with a cut mark fails the lint" "merge-blocked: sample has a cut mark"
mut "$T/s.json" '[r.update({"sample": "Merge refused: PR 4882 in octo/demo. Blocks: the merge after GO."}) for r in t["kinds"] if r["kind"]=="merge-blocked"]'
samples_dirty "a needs-you sample with no Do: step fails the lint" "merge-blocked: the sample of a needs-you kind has no Do: step"
mut "$T/s.json" '[r.update({"sample": "Reboot recovery failed: the bridge did not come back. Blocks: every Telegram message."}) for r in t["kinds"] if r["kind"]=="recover-failed"]'
samples_dirty "an errors sample with no Do: step fails the lint" "recover-failed: the sample of a errors kind has no Do: step"
mut "$T/s.json" '[r.update({"sample": "Copy, no action needed: the chief signed a spec."}) for r in t["kinds"] if r["kind"]=="spec-cc"]'
if out="$(bun run "$T/samples.ts" "$T/s.json" "$REPO/scripts/telegram/fixtures/jira-mirror" 2>&1)"; then pass "a spec-copy sample needs no Do: step"; else fail "a spec-copy sample needs no Do: step" "$out"; fi
mut "$T/s.json" '[r.pop("sample") for r in t["kinds"] if r["kind"]=="critic-no-review"]'
samples_dirty "an escalate row with no sample fails the lint" "critic-no-review is an escalate row with no sample"

lint_clean "control kinds are escalate" --table "$TABLE" --only control
mut "$T/token-silent.json" '[r.update({"class":"silent"}) for r in t["kinds"] if r["kind"]=="token-in-output"]'
lint_dirty "token-in-output set to silent fails the lint" "token-in-output must be an escalate row" --table "$T/token-silent.json" --only control
mut "$T/reply-silent.json" '[r.update({"class":"silent"}) for r in t["kinds"] if r["kind"]=="chief-reply"]'
lint_dirty "chief-reply set to silent fails the lint" "chief-reply must be an escalate row" --table "$T/reply-silent.json" --only control

lint_clean "each control row's pin is in its sender file" --table "$TABLE" --only pins
mkdir -p "$T/ov1/scripts/security" "$T/ov2/scripts/security"
sed 's/fail snyk-scan/fail snyk-renamed/g' "$REPO/scripts/security/snyk-scan-cadence.sh" > "$T/ov1/scripts/security/snyk-scan-cadence.sh"
lint_dirty "a sender copy with the pinned call renamed fails the lint" "cadence:snyk-scan: pin" --table "$TABLE" --only pins --overlay "$T/ov1"
printf '#!/usr/bin/env bash\n# fail snyk-scan is only a comment here\necho snyk-scan\n' > "$T/ov2/scripts/security/snyk-scan-cadence.sh"
lint_dirty "a sender whose only snyk-scan is a comment fails the lint" "cadence:snyk-scan: pin" --table "$TABLE" --only pins --overlay "$T/ov2"

lint_clean "every control row but chief-reply is pinned, bar the four senders still to pass a kind (R4.8)" --table "$TABLE" --only pins
mut "$T/stuck-nopin.json" '[r.pop("pin") for r in t["kinds"] if r["kind"]=="hold-ask-stuck"]'
lint_dirty "a table copy with the hold-ask-stuck pin removed fails the lint" "hold-ask-stuck: control row has no pin" --table "$T/stuck-nopin.json" --only pins
mut "$T/snyk-nopin.json" '[r.pop("pin") for r in t["kinds"] if r["kind"]=="cadence:snyk-scan"]'
lint_dirty "a control row outside the pending list with no pin fails the lint" "cadence:snyk-scan: control row has no pin" --table "$T/snyk-nopin.json" --only pins
mut "$T/op-nopin.json" '[r.pop("pin") for r in t["kinds"] if r["kind"]=="hold-ask-operator"]'
lint_dirty "a table copy with the hold-ask-operator pin removed fails the lint" "hold-ask-operator: control row has no pin" --table "$T/op-nopin.json" --only pins

lint_clean "the bypass, version-approval and graph-key escalations are named with their class and sender" --table "$TABLE" --only named
for k in bypass-ask bypass-failed bypass-result bypass-refusal denial-page version-approval 'cadence:graph-key-*'; do
  mut "$T/named-drop.json" "t['kinds']=[r for r in t['kinds'] if r['kind']!='$k']"
  lint_dirty "a table copy with the $k row dropped fails the lint" "$k has no row" --table "$T/named-drop.json" --only named
done
for k in bypass-ask bypass-failed version-approval 'cadence:graph-key-*'; do
  mut "$T/named-down.json" "[r.update({'class':'monitor'}) for r in t['kinds'] if r['kind']=='$k']"
  lint_dirty "the operator-owned $k set to monitor fails the lint" "$k must be escalate" --table "$T/named-down.json" --only named
done
for c in monitor escalate; do
  mut "$T/named-up.json" "[r.update({'class':'$c'}) for r in t['kinds'] if r['kind']=='denial-page']"
  lint_dirty "the quiet kind denial-page set to $c fails the lint (nobody acts on it, so it stays silent)" "denial-page must be silent" --table "$T/named-up.json" --only named
done
for k in afk-grant-approved critic-floor-only claude-only-clear failure-review; do
  for c in monitor escalate; do
    mut "$T/named-up.json" "[r.update({'class':'$c'}) for r in t['kinds'] if r['kind']=='$k']"
    lint_dirty "the info-only $k set to $c fails the lint (it only records an outcome, so it stays silent)" "$k must be silent" --table "$T/named-up.json" --only named
  done
done
for c in monitor escalate; do
  mut "$T/named-up.json" "[r.update({'class':'$c'}) for r in t['kinds'] if r['kind']=='bypass-result']"
  lint_dirty "bypass-result set to $c fails the lint (it only records a launch or an answer, so it stays silent)" "bypass-result must be silent" --table "$T/named-up.json" --only named
done
for c in silent escalate; do
  mut "$T/named-up.json" "[r.update({'class':'$c'}) for r in t['kinds'] if r['kind']=='bypass-refusal']"
  lint_dirty "bypass-refusal set to $c fails the lint (it carries real refusals, so it stays monitor)" "bypass-refusal must be monitor" --table "$T/named-up.json" --only named
done
mut "$T/named-sender.json" "[r.update({'sender':'scripts/handover/chief-kit/chief-wait.sh'}) for r in t['kinds'] if r['kind']=='version-approval']"
lint_dirty "version-approval with another sender fails the lint" "version-approval: sender must be" --table "$T/named-sender.json" --only named
mut "$T/key-nopin.json" "[r.pop('pin') for r in t['kinds'] if r['kind']=='cadence:graph-key-*']"
lint_dirty "a table copy with the graph-key pin removed fails the lint" "cadence:graph-key-*: row has no pin" --table "$T/key-nopin.json" --only named
for k in version-approval claude-only-clear; do
  mut "$T/pin-drop.json" "[r.pop('pin') for r in t['kinds'] if r['kind']=='$k']"
  lint_dirty "a table copy with the $k pin removed fails the lint" "$k: row has no pin" --table "$T/pin-drop.json" --only named
done
mkdir -p "$T/ov4/scripts/handover/chief-kit" "$T/ov5/scripts/cr"
sed 's/"\$text" version-approval/"$text"/' "$REPO/scripts/handover/chief-kit/version-approval-alert.sh" > "$T/ov4/scripts/handover/chief-kit/version-approval-alert.sh"
lint_dirty "a version-approval-alert copy that stops passing the kind fails the lint" "version-approval: pin" --table "$TABLE" --only named --overlay "$T/ov4"
sed 's/ claude-only-clear ||/ ||/' "$REPO/scripts/cr/clear-review-marker.sh" > "$T/ov5/scripts/cr/clear-review-marker.sh"
lint_dirty "a clear-review-marker copy that stops passing the kind fails the lint" "claude-only-clear: pin" --table "$TABLE" --only named --overlay "$T/ov5"
mkdir -p "$T/ov3/scripts/graphify"
sed 's/fail "graph-key-/fail "graph-renamed-/' "$REPO/scripts/graphify/semantic-update.sh" > "$T/ov3/scripts/graphify/semantic-update.sh"
lint_dirty "a sender copy with the graph-key call renamed fails the lint" "cadence:graph-key-*: pin" --table "$TABLE" --only named --overlay "$T/ov3"

lint_clean "no cadence row is silent" --table "$TABLE" --only cadence-silent
mut "$T/vault-silent.json" '[r.update({"class":"silent"}) for r in t["kinds"] if r["kind"]=="cadence:vault-stall"]'
lint_dirty "cadence:vault-stall set to silent fails the lint" "cadence:vault-stall is silent" --table "$T/vault-silent.json" --only cadence-silent

lint_clean "the two family rows are long enough" --table "$TABLE" --only family
for bad in 'cadence:*' 'cadence:grafana-*' 'cadence:graphmap-*'; do
  mut "$T/fam.json" "t['kinds'].append({'kind':'$bad','class':'monitor','sender':'scripts/luna/graphmap-cadence.sh'})"
  lint_dirty "a family row $bad fails the lint" "is not a family row" --table "$T/fam.json" --only family
done

lint_clean "every cadence worker found at a call site has a row" --table "$TABLE" --only workers1
mut "$T/no-doctor.json" 't["kinds"]=[r for r in t["kinds"] if r["kind"]!="cadence:himmel-doctor"]'
lint_dirty "a call-site worker with no row fails the lint" "cadence worker himmel-doctor" --table "$T/no-doctor.json" --only workers1
lint_clean "every worker in the four emitters' runner bodies has a row" --table "$TABLE" --only workers2 --emitters-file "$T/emitters"
emitter 'printf "%s\n" "x/cadence-alert.sh fail graphmap-new \"rc-\$_rc\" \"\$log\""'
lint_dirty "a fixture runner printing fail graphmap-new with no row fails the lint" "graphmap-new" --table "$TABLE" --only workers2 --emitters-file "$T/emitters-one"
emitter 'printf "%s\n" "x/cadence-alert.sh fail fetch-new probe-bad \"\$log\""'
lint_dirty "a fixture runner printing fail fetch-new probe-bad with no row fails the lint" "fetch-new" --table "$TABLE" --only workers2 --emitters-file "$T/emitters-one"
emitter 'echo nothing to see'
lint_dirty "an emitter whose dry run prints no fail line fails the lint" "printed no fail line" --table "$TABLE" --only workers2 --emitters-file "$T/emitters-one"
emitter 'echo broken >&2; exit 2'
lint_dirty "an emitter that exits 2 fails the lint" "emitter exited 2" --table "$TABLE" --only workers2 --emitters-file "$T/emitters-one"
emitter 'printf "%s\n" "x/cadence-alert.sh fail qmd-reindex \"rc-\$_rc\""'
lint_clean "a fixture runner printing a worker that has a row passes" --table "$TABLE" --only workers2 --emitters-file "$T/emitters-one"
lint_clean "every variable-held worker has its literal in its sender" --table "$TABLE" --only method3

lint_clean "every rules.yaml rule has an exact row" --table "$TABLE" --only grafana
mut "$T/no-watcher.json" 't["kinds"]=[r for r in t["kinds"] if r["kind"]!="cadence:grafana-Watcher_down"]'
lint_dirty "a rule with no row fails the lint" "Watcher down" --table "$T/no-watcher.json" --only grafana
mut "$T/no-nodata.json" 't["kinds"]=[r for r in t["kinds"] if r["kind"]!="cadence:grafana-DatasourceNoData"]'
lint_dirty "cadence:grafana-DatasourceNoData without a row fails the lint" "DatasourceNoData" --table "$T/no-nodata.json" --only grafana

lint_clean "K1: every escalate row names a group and no monitor or silent row does" --table "$TABLE" --only groups
mut "$T/grp-none.json" '[r.pop("group", None) for r in t["kinds"] if r["kind"]=="token-in-output"]'
lint_dirty "K1: a table copy with the token-in-output group removed fails the lint" "token-in-output has no group" --table "$T/grp-none.json" --only groups
mut "$T/grp-mon.json" '[r.update({"group":"alerts"}) for r in t["kinds"] if r["kind"]=="cadence:rollup"]'
lint_dirty "K1: a monitor row given a group fails the lint" "cadence:rollup is monitor and must carry no group" --table "$T/grp-mon.json" --only groups
mut "$T/grp-bad.json" '[r.update({"group":"alerts"}) for r in t["kinds"] if r["kind"]=="merge-blocked"]'
lint_dirty "K1: a group outside the six fails the lint" "merge-blocked has no group" --table "$T/grp-bad.json" --only groups
mut "$T/copy-on.json" '[r.pop("copy", None) for r in t["kinds"] if r["kind"]=="bypass-ask"]'
lint_dirty "K1: a code-carrying row without copy false fails the lint" "bypass-ask: its sample carries an approval code" --table "$T/copy-on.json" --only groups
mut "$T/copy-true.json" '[r.update({"copy":True}) for r in t["kinds"] if r["kind"]=="bypass-ask"]'
lint_dirty "K1: copy true fails the lint" "bypass-ask: copy is either absent or false" --table "$T/copy-true.json" --only groups

lint_clean "K2: every kind a code file sends has a row" --table "$TABLE" --only kinds
mut "$T/no-spec-cc.json" 't["kinds"]=[r for r in t["kinds"] if r["kind"]!="spec-cc"]'
lint_dirty "K2: a table copy without spec-cc fails the lint naming the kind and file" "spec-cc in scripts/handover/chief-kit/spec-cc.sh has no row" --table "$T/no-spec-cc.json" --only kinds
mkdir -p "$T/ovk1/scripts/x" "$T/ovk2/scripts/x" "$T/ovk3/scripts/x"
printf '#!/usr/bin/env bash\n_mba_send "$chat" "$msg" "$kind" || exit 1\n' > "$T/ovk1/scripts/x/new-sender.sh"
lint_dirty "K2: a non-literal kind at a route call outside the named list fails the lint" "scripts/x/new-sender.sh: non-literal kind" --table "$TABLE" --only kinds --overlay "$T/ovk1"
printf '#!/usr/bin/env bash\nbash "$OWE_SH" add --kind step\n' > "$T/ovk2/scripts/x/owes.sh"
lint_clean "K2: a --kind of another command is ignored" --table "$TABLE" --only kinds --overlay "$T/ovk2"
printf 'import { kindChat } from "../telegram/chief-route";\nkindChat("no-such-kind", 1, "x", d);\n' > "$T/ovk3/scripts/x/sender.ts"
lint_dirty "K2: a TypeScript kindChat call with an unknown kind fails the lint" "no-such-kind in scripts/x/sender.ts has no row" --table "$TABLE" --only kinds --overlay "$T/ovk3"
mkdir -p "$T/not-a-repo"
lint_dirty "K2: a file listing git cannot give fails the kinds scan" "LINT kinds: git ls-files listed no file" --table "$TABLE" --only kinds --repo "$T/not-a-repo"
lint_dirty "a file listing git cannot give fails the cadence-worker scan" "LINT workers1: git ls-files listed no file" --table "$TABLE" --only workers1 --repo "$T/not-a-repo"

missing=""
for f in $CONTROL_SENDERS; do [ -f "$REPO/$f" ] || missing="$missing $f"; done
if [ -z "$missing" ]; then pass "every control kind's sender file exists"; else fail "every control kind's sender file exists" "$missing"; fi
lint_clean "every row's sender exists" --table "$TABLE" --only senders
mut "$T/bad-sender.json" '[r.update({"sender":"scripts/no/such-sender.sh"}) for r in t["kinds"] if r["kind"]=="worker-silent"]'
lint_dirty "a row whose sender is missing fails the lint" "does not exist" --table "$T/bad-sender.json" --only senders

DOC="$REPO/docs/internals/telegram-bridge.md"
lint_clean "every kind has a row with its class in the doc table" --table "$TABLE" --only docs --doc "$DOC"
grep -v '^| `merge-blocked` ' "$DOC" > "$T/doc-no-row.md"
lint_dirty "a doc copy with a kind's row removed fails the lint naming the kind" "merge-blocked has no table row" --table "$TABLE" --only docs --doc "$T/doc-no-row.md"
sed 's/^| `token-in-output` | escalate |/| `token-in-output` | monitor |/' "$DOC" > "$T/doc-wrong-class.md"
lint_dirty "a doc row with the wrong class fails the lint" "token-in-output has no table row with class escalate" --table "$TABLE" --only docs --doc "$T/doc-wrong-class.md"

lint_clean "W1: every monitor row carries one valid on-alert" --table "$TABLE" --only on-alert
mut "$T/oa-none.json" '[r.pop("on-alert", None) for r in t["kinds"] if r["kind"]=="cadence:rollup"]'
lint_dirty "W1: a monitor row with no on-alert fails the lint" "cadence:rollup has no on-alert" --table "$T/oa-none.json" --only on-alert
mut "$T/oa-noreason.json" '[r.update({"on-alert":{"do":"escalate","to":"chief","reason":""}}) for r in t["kinds"] if r["kind"]=="cadence:ledger-drift"]'
lint_dirty "W1: an escalate with an empty reason fails the lint" "cadence:ledger-drift: escalate needs a non-empty reason" --table "$T/oa-noreason.json" --only on-alert
mut "$T/oa-verb.json" '[r.update({"on-alert":{"do":"repair","verb":"rerun:pipeline"}}) for r in t["kinds"] if r["kind"]=="cadence:rollup"]'
lint_dirty "W1: a repair verb outside the allow-list fails the lint" "cadence:rollup: verb rerun:pipeline is not in the allow-list" --table "$T/oa-verb.json" --only on-alert
mut "$T/oa-nofallback.json" '[r.update({"on-alert":[{"match":"^C1-guardrail$","do":"repair","verb":"doctor-fix"}]}) for r in t["kinds"] if r["kind"]=="cadence:himmel-doctor"]'
lint_dirty "W1: a list with no fallback fails the lint" "cadence:himmel-doctor: the list has no fallback" --table "$T/oa-nofallback.json" --only on-alert

lint_clean "the whole lint passes on the real table" --table "$TABLE" --emitters-file "$T/emitters" --doc "$DOC"

echo "1..$((PASS + FAILN)) pass=$PASS fail=$FAILN"
[ "$FAILN" -eq 0 ]
