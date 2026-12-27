#!/usr/bin/env bash
# selector: tree-scan
# Lint for scripts/observability/ledgers.json — the ledger registry.
#
# Keeps the registry current, structurally rather than by prose:
#   1. ledgers.json parses and every row carries every required field.
#   2. Row ids and default paths are unique.
#   3. Each row's writer and every reader exist in the repo and actually
#      reference the ledger (its default basename or its override env var) —
#      a stale row (renamed writer, dropped reader) fails here.
#   4. Completeness: every ~/.himmel ledger path a tracked non-test script
#      spells out is registered — a NEW ledger cannot land without a row.
#   5. Envelope: a row that is not grandfathered must list the minimum
#      envelope v, ts, host, source, kind.
# Read-only: touches no live ledger.
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$DIR/../.." && pwd)"
REGISTRY="$DIR/ledgers.json"

command -v python3 >/dev/null 2>&1 || { echo "SKIP test-ledgers-registry (python3 not on PATH)"; exit 0; }

if [ ! -f "$REGISTRY" ]; then
  echo "FAIL: registry missing at $REGISTRY"
  echo "FAIL test-ledgers-registry"
  exit 1
fi

REPO="$REPO" REGISTRY="$REGISTRY" python3 - <<'PYEOF'
import json, os, re, subprocess, sys

repo, registry = os.environ["REPO"], os.environ["REGISTRY"]
fails = []

try:
    doc = json.load(open(registry, encoding="utf-8"))
except Exception as e:
    print(f"FAIL: ledgers.json does not parse: {e}")
    print("FAIL test-ledgers-registry")
    sys.exit(1)

REQUIRED = ["id", "class", "bound", "default_path", "override_env", "writer", "readers", "format",
            "rotation", "retention", "schema_version", "envelope", "grandfathered"]
CLASSES = {"queue", "audit", "telemetry", "state"}
BOUND_RE = re.compile(r"^(unbounded|max_bytes:[1-9][0-9]*|days:[1-9][0-9]*|drain|last-run|upsert)$")
MIN_ENVELOPE = {"v", "ts", "host", "source", "kind"}
# The ten ledgers that pre-date the registry; only these may be grandfathered.
LEGACY = {"flow-runs", "quota-gauge", "ci-queue", "session-runs", "tool-call-census",
          "hermes-egress", "classifier-denials", "cadence-bank", "cadence-alerts",
          "hook-chain-skips"}

# These pre-existing domains do not share the registry's new envelope.
# Usage has disjoint ticket / phase-cost / route-call shapes (no shared key);
# CR lineage rows are signed without ts. Do not exempt future ledgers.
LEGACY_ENVELOPE_SCHEMA = {
    "usage-records": set(),
    "cr-critic-scores": {"kind"},
    "hook-runs": {"v", "ts", "host", "origin", "event", "session", "callId", "tool", "invocation", "exit", "elapsed", "fast", "members"},
    "hook-integrity-bypass": {"ts", "session", "session_id", "cwd", "worktree", "hook_paths", "via"},
    "where-are-we": {"ts", "source", "key", "kind"},
    "ticket-status-events": {"ts"},
}
ROTATION_POLICIES = {"none", "fold-compact-zst", "key-latest-plus-window-zst",
                     "baseline-preserving-zst", "active-branch-closure-zst",
                     "incident-window-zst", "audit-preserving-zst"}
ACTIVATION_ALLOWLIST = set()
ELIGIBLE = {"usage-records": "key-latest-plus-window-zst",
            "eval-runs": "baseline-preserving-zst",
            "hook-runs": "incident-window-zst"}
REQUIRED_READERS = {"eval-runs": {"scripts/config-ui/rag-eval.ts",
                                  "scripts/handover/chief-kit/tick.sh"}}
WRITER_COPIES = {
    "hook-runs": {"marketplace/plugins/himmel-ops/hooks/run-hook-with-bash.js"},
    "hook-integrity-bypass": {"scripts/hooks/block-worker-write-fence.sh",
                              "marketplace/plugins/himmel-ops/hooks/hook-integrity.js"},
}

rows = doc.get("ledgers")
if not isinstance(rows, list) or not rows:
    print("FAIL: ledgers.json has no non-empty 'ledgers' array")
    print("FAIL test-ledgers-registry")
    sys.exit(1)


def mentions(rel, needles):
    p = os.path.join(repo, rel)
    if not os.path.isfile(p):
        return None
    text = open(p, encoding="utf-8", errors="replace").read()
    return any(n and n in text for n in needles)


def lint(rows):
    fails = []
    ids, paths = set(), set()
    for i, r in enumerate(rows):
        tag = r.get("id", f"row[{i}]")
        missing = [k for k in REQUIRED if k not in r]
        if missing:
            fails.append(f"{tag}: missing field(s) {missing}")
            continue
        if not isinstance(r["rotation"], str):
            fails.append(f"{tag}: rotation must be a string")
            continue
        if r["class"] not in CLASSES:
            fails.append(f"{tag}: class must be one of {sorted(CLASSES)}")
        if not isinstance(r["bound"], str) or not BOUND_RE.match(r["bound"]):
            fails.append(f"{tag}: bound must match {BOUND_RE.pattern}")
        active = r.get("rotation_active", False)
        if not isinstance(active, bool):
            fails.append(f"{tag}: rotation_active must be a boolean")
        elif active and r["id"] not in ACTIVATION_ALLOWLIST:
            fails.append(f"{tag}: rotation_active true is not in the activation allowlist")
        if r["id"] in ids:
            fails.append(f"{tag}: duplicate id")
        ids.add(r["id"])
        if r["default_path"] in paths:
            fails.append(f"{tag}: duplicate default_path {r['default_path']}")
        paths.add(r["default_path"])
        if not isinstance(r["readers"], list) or not isinstance(r["envelope"], list):
            fails.append(f"{tag}: readers and envelope must be arrays")
            continue
        needles = [os.path.basename(r["default_path"]), r["override_env"]]
        # A reader may resolve the path through the writer module's own helper
        # (flow-exporter.ts imports ledgerPath from ../telegram/flow-run-ledger).
        writer_import = "/" + os.path.splitext(os.path.basename(r["writer"]))[0] + '"'
        # A reader may also resolve the path from this registry by id
        # (flow-exporter.ts registryLedgerPath("<id>", ...)).
        registry_lookup = 'registryLedgerPath("' + r["id"] + '"'
        additional = r.get("additional_writers", [])
        if not isinstance(additional, list) or any(not isinstance(x, str) for x in additional):
            fails.append(f"{tag}: additional_writers must be an array of paths")
            continue
        if len(set(additional)) != len(additional) or r["writer"] in additional:
            fails.append(f"{tag}: duplicate writer")
        policy = r.get("rotation_policy")
        if "rotation_policy" in r and (not isinstance(policy, str) or policy not in ROTATION_POLICIES):
            fails.append(f"{tag}: invalid rotation_policy enum")
        if policy is not None and policy != r["rotation"]:
            fails.append(f"{tag}: rotation_policy must agree with rotation")
        # where-are-we passes an explicit --ledger path into its IO functions.
        if tag == "where-are-we":
            needles += ["ledgerPath", "./lib/ledger.mjs", "./ledger.mjs"]
        for role, rel in ([("writer", r["writer"])] +
                          [("additional writer", x) for x in additional] +
                          [("reader", x) for x in r["readers"]]):
            hit = mentions(rel, needles + ([writer_import, registry_lookup] if role == "reader" else []))
            if hit is None:
                fails.append(f"{tag}: {role} {rel} does not exist")
            elif not hit:
                fails.append(f"{tag}: {role} {rel} references neither {needles[0]} nor {needles[1]}")
        if r["grandfathered"] and r["id"] not in LEGACY:
            fails.append(f"{tag}: only the pre-registry ledgers may be grandfathered")
        if tag in LEGACY_ENVELOPE_SCHEMA:
            if set(r["envelope"]) != LEGACY_ENVELOPE_SCHEMA[tag]:
                fails.append(f"{tag}: legacy envelope does not match domain schema")
        elif not r["grandfathered"]:
            lacking = MIN_ENVELOPE - set(r["envelope"])
            if lacking:
                fails.append(f"{tag}: new (non-grandfathered) ledger lacks envelope field(s) {sorted(lacking)}")

    for missing in sorted(LEGACY_ENVELOPE_SCHEMA.keys() - ids):
        fails.append(f"{missing}: required B1 ledger is not registered")
    status = next((r for r in rows if r.get("id") == "ticket-status-events"), {})
    if status.get("authoritative") is not True or status.get("rotation") != "none":
        fails.append("ticket-status-events: authoritative lifecycle ledger must never rotate")

    for tag, rotation in ELIGIBLE.items():
        row = next((r for r in rows if r.get("id") == tag), {})
        if row.get("rotation") != rotation or row.get("rotation_active") is not False:
            fails.append(f"{tag}: must carry rotation {rotation} with rotation_active false")
    for field, needed in (("readers", REQUIRED_READERS), ("additional_writers", WRITER_COPIES)):
        for ledger, wanted in needed.items():
            row = next((r for r in rows if r.get("id") == ledger), {})
            for rel in sorted(wanted - set(row.get(field, []))):
                fails.append(f"{ledger}: {field} must list {rel}")

    return fails


fails = lint(rows)

# Completeness: every ~/.himmel ledger literal in tracked non-test scripts is registered.
registered = {r["default_path"].split(".himmel/", 1)[1] for r in rows if ".himmel/" in r.get("default_path", "")}
ls = subprocess.run(["git", "-C", repo, "ls-files", "scripts"],
                    capture_output=True, text=True)
if ls.returncode != 0:
    print(f"FAIL: git ls-files failed (rc={ls.returncode}): {ls.stderr.strip()}")
    print("FAIL test-ledgers-registry")
    sys.exit(1)
tracked = ls.stdout.split("\n")
pat = re.compile(r"\.himmel/((?:[A-Za-z0-9_.-]+/)*[A-Za-z0-9_.-]+\.(?:jsonl|log))")
for rel in tracked:
    base = os.path.basename(rel)
    if not rel or base.startswith("test-") or ".test." in base or "/tests/" in rel:
        continue
    if not re.search(r"\.(sh|ts|mjs|js|py|ps1)$", base):
        continue
    try:
        text = open(os.path.join(repo, rel), encoding="utf-8", errors="replace").read()
    except OSError:
        continue
    for m in sorted(set(pat.findall(text))):
        if m not in registered:
            fails.append(f"unregistered ledger {m} (spelled in {rel}) — add a row to ledgers.json")

def mutated(ledger, changes):
    copy = json.loads(json.dumps(rows))
    row = next(r for r in copy if r.get("id") == ledger)
    for key, value in changes.items():
        row[key] = value(row[key]) if callable(value) else value
    return copy


def without(rel):
    return lambda listed: [p for p in listed if p != rel]


controls = [
    ("eval-runs", {"rotation": 7}, "rotation must be a string"),
    ("eval-runs", {"rotation_active": "false"}, "rotation_active must be a boolean"),
    ("eval-runs", {"rotation_active": True}, "not in the activation allowlist"),
    ("flow-runs", {"rotation_active": True}, "not in the activation allowlist"),
    ("usage-records", {"rotation": "none"}, "must carry rotation"),
    ("usage-records", {"envelope": ["v"]}, "legacy envelope does not match"),
    ("flow-runs", {"envelope": [], "grandfathered": False}, "lacks envelope field"),
    ("eval-runs", {"readers": without("scripts/config-ui/rag-eval.ts")}, "readers must list"),
    ("eval-runs", {"readers": without("scripts/handover/chief-kit/tick.sh")}, "readers must list"),
    ("hook-runs", {"additional_writers": []}, "additional_writers must list"),
    ("hook-integrity-bypass", {"additional_writers": []}, "additional_writers must list"),
    ("ticket-status-events", {"rotation": "audit-preserving-zst"}, "must never rotate"),
    ("flow-runs", {"class": "misc"}, "class must be one of"),
    ("flow-runs", {"bound": "forever"}, "bound must match"),
    ("flow-runs", {"bound": 5}, "bound must match"),
]
if not fails:
    for ledger, changes, expected in controls:
        if not any(expected in f for f in lint(mutated(ledger, changes))):
            fails.append(f"control: {ledger} {sorted(changes)} was not refused with '{expected}'")

for f in fails:
    print(f"FAIL: {f}")
if fails:
    print("FAIL test-ledgers-registry")
    sys.exit(1)
print(f"registry lint clean ({len(rows)} ledgers)")
PYEOF
status=$?
[ "$status" -eq 0 ] || exit "$status"

if command -v node >/dev/null 2>&1; then
  if node "$DIR/render-ledgers.mjs" --check >/dev/null 2>&1; then
    echo "registry.d matches ledgers.json"
  else
    node "$DIR/render-ledgers.mjs" --check
    echo "FAIL: ledgers.json drifted from registry.d — run: node scripts/observability/render-ledgers.mjs --write"
    echo "FAIL test-ledgers-registry"
    exit 1
  fi

  . "$DIR/../lib/prim.sh" || exit 1
  work="$(tmpdir)" || exit 1
  trap 'rm -rf "$work"' EXIT
  cp -R "$DIR/registry.d" "$work/registry.d"
  cp "$REGISTRY" "$work/ledgers.json"
  node "$DIR/render-ledgers.mjs" --check --dir "$work/registry.d" --out "$work/ledgers.json" >/dev/null 2>&1 \
    || { echo "FAIL: control: a fresh copy of registry.d did not pass --check"; echo "FAIL test-ledgers-registry"; exit 1; }

  sed 's/"unbounded"/"max_bytes:5"/' "$work/registry.d/20-audit.json" > "$work/audit.edit" && mv "$work/audit.edit" "$work/registry.d/20-audit.json"
  if node "$DIR/render-ledgers.mjs" --check --dir "$work/registry.d" --out "$work/ledgers.json" >/dev/null 2>&1; then
    echo "FAIL: control: a fragment edited without re-rendering was not refused"
    echo "FAIL test-ledgers-registry"
    exit 1
  fi
  if ! node "$DIR/render-ledgers.mjs" --write --dir "$work/registry.d" --out "$work/ledgers.json" >/dev/null 2>&1 \
    || ! node "$DIR/render-ledgers.mjs" --check --dir "$work/registry.d" --out "$work/ledgers.json" >/dev/null 2>&1; then
    echo "FAIL: control: re-rendering did not clear the drift"
    echo "FAIL test-ledgers-registry"
    exit 1
  fi

  sed 's/"class": "audit"/"class": "misc"/' "$work/registry.d/20-audit.json" > "$work/audit.edit" && mv "$work/audit.edit" "$work/registry.d/20-audit.json"
  if node "$DIR/render-ledgers.mjs" --write --dir "$work/registry.d" --out "$work/ledgers.json" >/dev/null 2>&1; then
    echo "FAIL: control: a fragment with an unknown class was rendered"
    echo "FAIL test-ledgers-registry"
    exit 1
  fi
  echo "drift controls clean"

  # shellcheck source=../lib/flow-run-ledger.sh
  . "$DIR/../lib/flow-run-ledger.sh"
  flow_start=$(flow_run_row_start fixture first)
  if ! (cd "$DIR" && FLOW_START="$flow_start" node --input-type=module <<'JS'
import assert from 'node:assert/strict';
import { test } from 'node:test';
import { readFileSync, readdirSync, truncateSync } from 'node:fs';
import { join } from 'node:path';
import { makeTmpDir } from '../lib/test-tmpdir.mjs';
import { appendSessionRun, SESSION_RUN_ROTATE_BYTES, SESSION_RUN_SCHEMA_VERSION } from './session-run-ledger.ts';
import { appendFlowRun, FLOW_RUN_ROTATE_BYTES } from '../telegram/flow-run-ledger.ts';

const { ledgers } = JSON.parse(readFileSync('ledgers.json', 'utf8'));
const session = { v: SESSION_RUN_SCHEMA_VERSION, kind: 'session', ev: 'start', session_id: 'first', started_at: '2026-01-01T00:00:00Z' };
for (const [id, append, bytes, row, key] of [
  ['session-runs', appendSessionRun, SESSION_RUN_ROTATE_BYTES, session, 'session_id'],
  ['flow-runs', appendFlowRun, FLOW_RUN_ROTATE_BYTES, JSON.parse(process.env.FLOW_START), 'run_id'],
]) test(id + ' registry matches the writer across two rollovers', () => {
  const entry = ledgers.find(l => l.id === id);
  const dir = makeTmpDir(id + '-');
  const path = join(dir, 'runs');
  const read = file => JSON.parse(readFileSync(file, 'utf8').split('\n', 1)[0]);
  append({ ...row, v: 1 }, path);
  append(row, path);
  const versions = readFileSync(path, 'utf8').trim().split('\n').map(line => JSON.parse(line).v);
  assert.deepEqual(versions, [1, row.v]);
  for (const next of ['second', 'third']) {
    const previous = read(path)[key];
    truncateSync(path, bytes);
    append({ ...row, [key]: next }, path);
    assert.equal(read(path + '.1')[key], previous);
    assert.equal(read(path)[key], next);
  }
  assert.deepEqual(readdirSync(dir).sort(), ['runs', 'runs.1']);
  assert.deepEqual({
    schema_version: entry.schema_version,
    bound: entry.bound,
    writer_rotation: entry.writer_rotation,
    retention: entry.retention,
  }, {
    schema_version: versions[1],
    bound: 'max_bytes:' + bytes,
    writer_rotation: { threshold_bytes: bytes, backups: 1 },
    retention: 'current file and one backup',
  });
});
JS
  ); then
    echo "FAIL test-ledgers-registry"
    exit 1
  fi
else
  echo "SKIP drift check (node not on PATH)"
fi

echo "PASS test-ledgers-registry"
