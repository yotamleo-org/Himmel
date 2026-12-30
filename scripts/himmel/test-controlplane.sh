#!/usr/bin/env bash
# Promise: An unverified or stale control snapshot can never authorize a signed change.
set -uo pipefail
cd "$(dirname "$0")/../../controlplane" || exit 2
if [ "${1:-}" != --schema-only ]; then
    export GOTOOLCHAIN=local
    if ! awk -v have="$(cd / && go env GOVERSION 2>/dev/null)" '$1 == "go" { sub(/^go/, "", have); split(have, h, "."); split($2, n, "."); for (i = 1; i <= 3; i++) if (h[i]+0 != n[i]+0) exit !(h[i]+0 > n[i]+0) }' go.mod; then
        image=docker.io/library/golang:1.27.5-alpine
        podman image exists "$image" 2>/dev/null || { echo "SKIP: Go toolchain unavailable, the core tests did not run"; exec bash ../scripts/himmel/test-controlplane.sh --schema-only; }
        # shellcheck source=scripts/lib/prim.sh
        . ../scripts/lib/prim.sh || exit 1
        scratch="$(tmpdir)" || exit 1
        trap 'rm -rf "$scratch"' EXIT
        podman run --rm --pull=never --network=none "$image" tar -C /usr/local -cf - go | tar -C "$scratch" -xf - || exit 1
        export PATH="$scratch/go/bin:$PATH"
    fi
    go test -count=1 -v "$@" ./... || exit

fi

python3 -I - internal/store/control/schema.sql <<'PY'
import sqlite3
import sys
from pathlib import Path

db = sqlite3.connect(":memory:")
q = db.execute
q("PRAGMA foreign_keys=ON")
db.executescript("BEGIN IMMEDIATE;\n" + Path(sys.argv[1]).read_text())
tables = q("SELECT name,strict FROM pragma_table_list WHERE schema='main' AND name NOT LIKE 'sqlite_%'").fetchall()
assert len(tables) == 18 and all(strict for _,strict in tables)
assert q("SELECT count(*) FROM sqlite_schema WHERE type='index' AND sql IS NOT NULL").fetchone() == (4,)
q("INSERT INTO events VALUES(1,'inventory.bootstrap',x'00',zeroblob(32),zeroblob(32),'fixture',zeroblob(64),1)")
q("INSERT INTO control_heads VALUES(1,1,zeroblob(32),zeroblob(32),'test','fixture',zeroblob(64),1)")
q("INSERT INTO providers VALUES('p','model','p','Demo',1,1,1,1)")
for account, access, source in [('a','sign_in',None),('b','api_key','legacy'),('c','api_key','legacy')]:
    q("INSERT INTO provider_accounts VALUES(?,'p',?,?,?,'active',1)", (account,access,account,account))
    q("INSERT INTO account_credentials VALUES(?,'p',?,?,NULL,NULL,NULL,1)", (account,access,source))
q("INSERT INTO quota_banks VALUES('bank','p','sign_in','pct','[\"weekly\"]','test',NULL,1)")
q("INSERT INTO quota_policy VALUES('a','bank','weekly',0,3,600,90,NULL,NULL,1)")
q("INSERT INTO quota_caps VALUES('global','*',85,1)")
q("INSERT INTO quota_estimates VALUES('bank','weekly','builder','deep',50,300,1)")
q("INSERT INTO quota_overrides VALUES('lift','standing',NULL,'bank','weekly',NULL,1)")
q("INSERT INTO route_policies VALUES('policy','*','builder','wait','off',1)")
q("INSERT INTO route_steps VALUES('policy',1,'model','p','sign_in','demo','deep',85,1,'skip',1,NULL,1)")
q("INSERT INTO credential_health VALUES('a','sign_in','ok','a',NULL,100,NULL)")
q("INSERT INTO quota_state VALUES('a','bank','weekly',900,'ok','8400',NULL,900,NULL,100,'test',NULL)")
q("INSERT INTO quota_recent VALUES('a','bank','weekly',100,8400)")
q("INSERT INTO quota_latches VALUES('a','bank','weekly',900,8500,100)")
q("""INSERT INTO route_admissions(dispatch_id,fingerprint,retry_group,retry_ordinal,head_seq,path,verdict,
  account_id,decision_json,decision_sha256,binding_sha256,owner_pid,owner_started_at,created_at,expires_at,state)
  VALUES('job','f','f',1,1,'subscription','ADMIT','a','{}','d','b',42,1,100,400,'admitted')""")
q("INSERT INTO quota_reservations VALUES('job','a','bank','weekly',900,50,1,100,400,NULL,NULL)")
assert all(q(f'SELECT count(*) FROM "{name}"').fetchone()[0] for name,_ in tables)
assert q("SELECT typeof(used_cp) FROM quota_state").fetchone() == ('integer',)
plan = q("EXPLAIN QUERY PLAN SELECT sum(est_cp) FROM quota_reservations WHERE account_id='a' AND bank_id='bank' AND window='weekly' AND released_at IS NULL").fetchall()
assert any("quota_reservations_open" in row[3] for row in plan)
print(f"SQLite {sqlite3.sqlite_version}: 18 populated STRICT tables, 4 explicit indexes, open sum uses the partial index")

refused = {}
def reject(sql, reason):
    try:
        q(sql)
    except sqlite3.IntegrityError as exc:
        assert reason in str(exc), (sql, exc)
        refused[reason] = refused.get(reason, 0) + 1
        return
    raise AssertionError("invalid row accepted: " + sql)

reject("INSERT INTO provider_accounts VALUES('d','p','sign_in','D','d','disabled',1)", "UNIQUE")
reject("INSERT INTO account_credentials VALUES('a','p','api_key','legacy',NULL,NULL,NULL,1)", "FOREIGN KEY")
reject("UPDATE account_credentials SET fingerprint='unexpected' WHERE account_id='b'", "CHECK")
reject("UPDATE account_credentials SET key_source=NULL WHERE account_id='b'", "CHECK")
reject("UPDATE account_credentials SET key_version='bad' WHERE account_id='b'", "cannot store")
reject("UPDATE quota_state SET used_cp=8400.5", "cannot store")
reject("UPDATE quota_reservations SET est_cp=99.5", "cannot store")
reject("UPDATE quota_reservations SET account_id='b'", "FOREIGN KEY")
reject("UPDATE quota_reservations SET expires_at=401", "FOREIGN KEY")
reject("UPDATE route_admissions SET state='overlong'", "CHECK")
reject("UPDATE route_admissions SET delegate_claim_nonce='bad'", "CHECK")
reject("UPDATE route_admissions SET retry_group='other'", "CHECK")
reject("UPDATE route_steps SET below_pct=101", "CHECK")
reject("UPDATE quota_caps SET cap_pct=NULL", "NOT NULL")
q("INSERT INTO provider_accounts VALUES('old','p','sign_in','old','old','removed',1)")
reject("INSERT INTO account_credentials VALUES('old','p','sign_in',NULL,NULL,NULL,NULL,1)", "UNIQUE")
reject("INSERT INTO provider_accounts VALUES('d','p','api_key','D','b','active',1)", "UNIQUE")
reject("INSERT INTO quota_overrides VALUES('dup','standing',NULL,'bank','weekly',NULL,1)", "UNIQUE")
reject("INSERT INTO route_policies VALUES('dup','*','builder','ask','off',1)", "UNIQUE")
reject("INSERT INTO route_steps SELECT * FROM route_steps", "UNIQUE")
reject("INSERT INTO quota_reservations SELECT * FROM quota_reservations", "UNIQUE")
reject("UPDATE credential_health SET checked_at=NULL", "NOT NULL")
reject("UPDATE route_steps SET provider_id=NULL", "NOT NULL")

for table,assignment in [
    ('providers','event_id=2'), ('provider_accounts',"provider_id='other'"),
    ('quota_policy',"account_id='other'"), ('quota_estimates',"bank_id='other'"),
    ('quota_overrides',"bank_id='other'"), ('route_steps',"policy_id='other'"),
    ('quota_recent',"window='other'"), ('quota_latches',"bank_id='other'"),
    ('credential_health',"access='api_key'"),
]:
    reject(f"UPDATE {table} SET {assignment}", "FOREIGN KEY")

for table,assignments in {
    "providers": ["kind='other'", "enabled=2"],
    "provider_accounts": ["state='other'"],
    "quota_banks": ["meter='other'", "windows_json='bad'"],
    "quota_policy": ["reserve_pct=100", "hysteresis_pct=21", "max_age_s=0", "settle_s=29",
                     "floor_units=-1", "burst_cap_cp=0"],
    "quota_caps": ["cap_pct=0", "cap_pct=101", "scope='model'"],
    "quota_estimates": ["est_cp=9", "est_cp=5001", "max_job_s=299", "max_job_s=86401"],
    "quota_overrides": ["window='5h'", "until=1"],
    "route_steps": ["position=0", "on_unknown='maybe'", "api_account='B'", "step_kind='claude_floor'"],
    "quota_state": ["used_cp=-1", "used_cp=10001", "state='cooling'", "observed_at=NULL"],
    "quota_reservations": ["estimate_event=-1", "released_at=110", "release_reason='expired'"],
    "route_admissions": ["dispatch_id='bad#'", "owner_pid=NULL", "binding_sha256=NULL",
                         "handed_off_at=1", "session_pid=1", "state='ended'", "trace_emitted=2",
                         "state='running',handed_off_at=101"],
}.items():
    for assignment in assignments:
        reject(f"UPDATE {table} SET {assignment}", "CHECK")

q("""INSERT INTO route_admissions(dispatch_id,fingerprint,retry_group,retry_ordinal,head_seq,path,verdict,
  decision_json,decision_sha256,binding_sha256,owner_pid,owner_started_at,created_at,state,delegate_account)
  VALUES('api','g','g',1,1,'api_7069','DELEGATE','{}','d','b',42,1,100,'delegated','A')""")
delegate = "UPDATE route_admissions SET "
where = " WHERE dispatch_id='api'"
for outcome in ['admitted','refused_d2','refused_fleet','refused_shape','lost','parked_d6']:
    reject(delegate + f"delegate_outcome='{outcome}'" + where, "CHECK")
for assignment in ["delegate_claimant_pid=42", "delegate_claimed_at=100", "delegate_claimant_started_at=1",
                   "delegate_claim_nonce='0123456789abcdef0123456789abcdef'"]:
    reject(delegate + assignment + where, "CHECK")
claim = "delegate_claimant_pid=42,delegate_claimant_started_at=1,delegate_claimed_at=101"
reject(delegate + claim + where, "CHECK")
for nonce in ['','a'*31,'a'*33,'A'*32,'g'*32,'-'*32]:
    reject(delegate + claim + f",delegate_claim_nonce='{nonce}'" + where, "CHECK")
q(delegate + claim + ",delegate_claim_nonce='0123456789abcdef0123456789abcdef'" + where)
reject(delegate + "delegate_outcome='unclaimed'" + where, "CHECK")
reject(delegate + "delegate_claimant_pid=99" + where, "CHECK")
q(delegate + "delegate_outcome='admitted'" + where)
assert refused == {"CHECK":64, "FOREIGN KEY":12, "UNIQUE":7, "cannot store":3, "NOT NULL":3}, refused
assert q("PRAGMA foreign_keys").fetchone() == (1,)
assert q("PRAGMA foreign_key_check").fetchall() == []
assert q("PRAGMA integrity_check").fetchall() == [('ok',)]
db.commit()
print("One sign-in and two API accounts accepted, 89 invalid writes refused, foreign_key_check empty, integrity_check ok")
PY
