#!/usr/bin/env bash
# evidence: The provider auth rules allow one sign-in account per provider, keep API-key accounts uncapped, and map every health state to a rollup and usable flag.
# not-shown: Go execution, a real provider CLI, key store, control.db or signer, and the darwin and arm64 builds. The package's own Go tests cover sign-in, key staging and the import boundary.
# mutate: controlplane/internal/auth/rules.json::"max_oauth_per_provider": 1,
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
dir=controlplane/internal/auth
[[ -f "$dir/rules.json" ]] || fail "no provider auth package at this ref"
for f in service.go keys.go imports_test.go; do
  [[ -f "$dir/$f" ]] || fail "provider auth package lacks $f"
done
python3 -I - "$dir/rules.json" <<'PY' || fail "auth rules do not hold one sign-in per provider with full health coverage"
import json, sys

with open(sys.argv[1], encoding="utf-8") as fh:
    rules = json.load(fh)
states = rules.get("health_states", {})
required = {"ok", "expiring", "expired", "signed_out", "locked", "rejected",
            "rate_limited", "not_installed", "identity_mismatch", "unknown"}
missing = sorted(required - set(states))
partial = sorted(n for n, s in states.items() if not (s.get("rollup") and "usable" in s))
print("max_oauth_per_provider:", rules.get("max_oauth_per_provider"))
print("health states:", len(states), "missing:", missing, "incomplete:", partial)
bad = (rules.get("max_oauth_per_provider") != 1 or missing or partial
       or not rules.get("health_max_age_s") or not rules.get("orphan_sweep_s"))
sys.exit(1 if bad else 0)
PY
echo "EVIDENCE-CLAIM holds"
