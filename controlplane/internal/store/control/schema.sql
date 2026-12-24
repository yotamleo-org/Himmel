-- control.db, chain class. Reference shape this spec requires (O1 reconciles it with the API spec's `events`).
CREATE TABLE events(id INTEGER PRIMARY KEY CHECK (id > 0),
  kind TEXT NOT NULL,
  payload BLOB NOT NULL,                  -- the exact signed bytes: {"writes":[{table, key, op, row}]}
  prev_hash BLOB NOT NULL, hash BLOB NOT NULL UNIQUE,
  key_id TEXT NOT NULL, sig BLOB NOT NULL, created_at INTEGER NOT NULL) STRICT;
CREATE TABLE control_heads(seq INTEGER PRIMARY KEY CHECK (seq > 0),
  last_event_id INTEGER NOT NULL UNIQUE REFERENCES events(id),
  chain_hash BLOB NOT NULL,
  state_digest BLOB NOT NULL,             -- S.4: digest of every authority row at this head
  station_id TEXT NOT NULL, key_id TEXT NOT NULL, sig BLOB NOT NULL, signed_at INTEGER NOT NULL) STRICT;

-- control.db, authority class (S.1): written only by S.3, covered by control_heads.state_digest
CREATE TABLE quota_banks(id TEXT NOT NULL PRIMARY KEY, provider_id TEXT NOT NULL REFERENCES providers(id),
  access TEXT NOT NULL CHECK (access IN ('sign_in','api_key','app')),
  meter TEXT NOT NULL CHECK (meter IN ('pct','usd_balance','cooldown','delegated')),
  windows_json TEXT NOT NULL CHECK (json_valid(windows_json)), probe TEXT NOT NULL, legacy_bank TEXT,
  event_id INTEGER NOT NULL REFERENCES events(id)) STRICT;
CREATE TABLE quota_policy(account_id TEXT NOT NULL REFERENCES provider_accounts(id),
  bank_id TEXT NOT NULL REFERENCES quota_banks(id), window TEXT NOT NULL,
  reserve_pct INTEGER NOT NULL DEFAULT 0 CHECK (reserve_pct BETWEEN 0 AND 99),
  hysteresis_pct INTEGER NOT NULL DEFAULT 3 CHECK (hysteresis_pct BETWEEN 0 AND 20),
  max_age_s INTEGER NOT NULL CHECK (max_age_s BETWEEN 1 AND 86400),
  settle_s INTEGER NOT NULL DEFAULT 90 CHECK (settle_s BETWEEN 30 AND 3600),
  floor_units REAL CHECK (floor_units IS NULL OR floor_units >= 0),
  burst_cap_cp INTEGER CHECK (burst_cap_cp IS NULL OR burst_cap_cp BETWEEN 1 AND 10000),
  event_id INTEGER NOT NULL REFERENCES events(id),
  PRIMARY KEY (account_id, bank_id, window)) STRICT;
CREATE TABLE quota_caps(scope TEXT NOT NULL CHECK (scope IN ('global','model')), model TEXT NOT NULL,
  cap_pct INTEGER NOT NULL CHECK (cap_pct BETWEEN 1 AND 100),   -- G08: 100 means off
  event_id INTEGER NOT NULL REFERENCES events(id),
  PRIMARY KEY (scope, model), CHECK ((scope = 'global') = (model = '*'))) STRICT;
CREATE TABLE quota_estimates(bank_id TEXT NOT NULL REFERENCES quota_banks(id), window TEXT NOT NULL,
  role TEXT NOT NULL, depth TEXT NOT NULL CHECK (depth IN ('fast','balanced','deep','max')),
  est_cp INTEGER NOT NULL CHECK (est_cp BETWEEN 10 AND 5000),   -- hundredths of a point: 0.10 to 50.00
  max_job_s INTEGER NOT NULL DEFAULT 21600 CHECK (max_job_s BETWEEN 300 AND 86400),
  event_id INTEGER NOT NULL REFERENCES events(id),
  PRIMARY KEY (bank_id, window, role, depth)) STRICT;
CREATE TABLE quota_overrides(id TEXT NOT NULL PRIMARY KEY,
  kind TEXT NOT NULL CHECK (kind IN ('window','standing')),
  account_id TEXT REFERENCES provider_accounts(id),
  bank_id TEXT NOT NULL REFERENCES quota_banks(id),
  window TEXT NOT NULL CHECK (window = 'weekly'),
  until INTEGER,
  event_id INTEGER NOT NULL REFERENCES events(id),
  CHECK ((kind = 'window' AND account_id IS NOT NULL AND until IS NOT NULL)
      OR (kind = 'standing' AND account_id IS NULL AND until IS NULL))) STRICT;
CREATE UNIQUE INDEX one_override_per_bank ON quota_overrides(bank_id, window);
CREATE TABLE route_policies(id TEXT NOT NULL PRIMARY KEY, scope_repo TEXT NOT NULL DEFAULT '*',
  role TEXT NOT NULL CHECK (role IN ('builder','planner','reviewer','second_reviewer','judge','chief','helper')),
  when_exhausted TEXT NOT NULL CHECK (when_exhausted IN ('wait','refuse','ask')),
  cross_family TEXT NOT NULL DEFAULT 'off' CHECK (cross_family IN ('required','preferred','off')),
  event_id INTEGER NOT NULL REFERENCES events(id),
  UNIQUE (scope_repo, role)) STRICT;
CREATE TABLE route_steps(policy_id TEXT NOT NULL REFERENCES route_policies(id),
  position INTEGER NOT NULL CHECK (position >= 1),
  step_kind TEXT NOT NULL DEFAULT 'model' CHECK (step_kind IN ('model','claude_floor')),
  provider_id TEXT NOT NULL REFERENCES providers(id),
  access TEXT NOT NULL CHECK (access IN ('sign_in','api_key','app')),
  model TEXT, depth TEXT NOT NULL CHECK (depth IN ('fast','balanced','deep','max')),
  below_pct INTEGER CHECK (below_pct IS NULL OR below_pct BETWEEN 1 AND 100),
  require_no_cooldown INTEGER NOT NULL DEFAULT 1 CHECK (require_no_cooldown IN (0,1)),
  on_unknown TEXT NOT NULL DEFAULT 'skip' CHECK (on_unknown IN ('skip','use')),
  enabled INTEGER NOT NULL DEFAULT 1 CHECK (enabled IN (0,1)),
  api_account TEXT,                       -- r5: the 7069 letter or the signed API account (B.6.2)
  event_id INTEGER NOT NULL REFERENCES events(id),
  PRIMARY KEY (policy_id, position),
  CHECK (api_account IS NULL OR access = 'api_key'),
  CHECK (step_kind = 'model' OR (access = 'sign_in' AND below_pct IS NULL AND on_unknown = 'skip'))) STRICT;

-- control.db, live class (S.1): unsigned, outside the digest, never projected, never read by a guard
CREATE TABLE quota_state(account_id TEXT NOT NULL REFERENCES provider_accounts(id),
  bank_id TEXT NOT NULL REFERENCES quota_banks(id), window TEXT NOT NULL,
  window_epoch INTEGER,                   -- resets_at of the window instance; NULL while unknown
  state TEXT NOT NULL CHECK (state IN ('ok','stale','unknown','cooling')),
  used_cp INTEGER CHECK (used_cp IS NULL OR used_cp BETWEEN 0 AND 10000),   -- converted once at ingestion (B.2)
  remaining_units REAL, resets_at INTEGER, cooldown_until INTEGER, observed_at INTEGER,
  source TEXT NOT NULL, reason_code TEXT,
  PRIMARY KEY (account_id, bank_id, window),
  CHECK (state <> 'ok' OR (observed_at IS NOT NULL AND (used_cp IS NOT NULL OR remaining_units IS NOT NULL))),
  CHECK (state <> 'cooling' OR cooldown_until IS NOT NULL)) STRICT;
CREATE TABLE quota_recent(account_id TEXT NOT NULL, bank_id TEXT NOT NULL, window TEXT NOT NULL,
  observed_at INTEGER NOT NULL, used_cp INTEGER NOT NULL CHECK (used_cp BETWEEN 0 AND 10000),
  PRIMARY KEY (account_id, bank_id, window, observed_at),   -- the last 3600 s only (burst stop, B.4.1)
  FOREIGN KEY (account_id, bank_id, window) REFERENCES quota_state(account_id, bank_id, window) ON DELETE CASCADE) STRICT;
CREATE TABLE quota_latches(account_id TEXT NOT NULL, bank_id TEXT NOT NULL, window TEXT NOT NULL,
  window_epoch INTEGER NOT NULL, ceiling_cp INTEGER NOT NULL CHECK (ceiling_cp BETWEEN 1 AND 10000),
  set_at INTEGER NOT NULL,
  PRIMARY KEY (account_id, bank_id, window, window_epoch, ceiling_cp),
  FOREIGN KEY (account_id, bank_id, window) REFERENCES quota_state(account_id, bank_id, window) ON DELETE CASCADE) STRICT;
CREATE TABLE route_admissions(dispatch_id TEXT NOT NULL PRIMARY KEY
    CHECK (length(dispatch_id) BETWEEN 1 AND 80 AND dispatch_id NOT GLOB '*[^A-Za-z0-9-]*'),  -- the fleet attempt id (r5)
  fingerprint TEXT NOT NULL,              -- sha256 of the canonical request (B.4.4)
  retry_group TEXT NOT NULL,              -- r5: the fingerprint; groups fresh attempt ids
  retry_ordinal INTEGER NOT NULL CHECK (retry_ordinal >= 1),
  head_seq INTEGER NOT NULL,              -- the verified signed head the decision read
  path TEXT NOT NULL CHECK (path IN ('subscription','api_7069','api_openai','usd_balance','cooldown','claude_floor','none')),
  verdict TEXT NOT NULL,                  -- the typed verdict token returned to the caller
  account_id TEXT REFERENCES provider_accounts(id), step_position INTEGER,
  decision_json TEXT NOT NULL CHECK (json_valid(decision_json)),   -- display only; never chooses (B.4.4)
  decision_sha256 TEXT NOT NULL,
  binding_sha256 TEXT,                    -- r5: SHA-256 of the binding only the launcher holds (B.4.4)
  owner_pid INTEGER, owner_started_at INTEGER,       -- pre-spawn owner: the launcher
  session_pid INTEGER, session_started_at INTEGER,   -- r5: running owner, bound by `started`
  created_at INTEGER NOT NULL,
  expires_at INTEGER,                     -- the one job lifetime, held or not (B.3)
  handed_off_at INTEGER, ended_at INTEGER,
  state TEXT NOT NULL CHECK (state IN ('refused','delegated','admitted','handed_off','running',
    'ended','cancelled','expired','overlong')),
  delegate_account TEXT,                  -- r5: the step's 7069 letter (B.4.5)
  delegate_claimant_pid INTEGER, delegate_claimant_started_at INTEGER, delegate_claimed_at INTEGER,
  delegate_claim_nonce TEXT,              -- r8: the claim's expected launch identity (B.4.5)
  delegate_outcome TEXT CHECK (delegate_outcome IS NULL OR
    delegate_outcome IN ('admitted','refused_d2','refused_fleet','refused_shape','lost','unclaimed')),
  refusal_reason TEXT,
  trace_emitted INTEGER NOT NULL DEFAULT 0 CHECK (trace_emitted IN (0,1)),
  UNIQUE (dispatch_id, account_id, expires_at),
  CHECK (retry_group = fingerprint),
  CHECK ((owner_pid IS NULL) = (owner_started_at IS NULL)),
  CHECK ((state = 'refused') = (owner_pid IS NULL)),      -- r6: a delegated row names its requester
  CHECK ((state IN ('refused','delegated')) = (account_id IS NULL)),    -- a refused row owns no account
  CHECK ((state IN ('refused','delegated')) = (expires_at IS NULL)),    -- nor a lifetime, so no hold can match it
  CHECK ((state = 'refused') = (binding_sha256 IS NULL)), -- r6: and its signed selection's binding
  CHECK (expires_at IS NULL OR expires_at >= created_at + 300),
  CHECK ((state = 'delegated') = (delegate_account IS NOT NULL)),
  CHECK (delegate_outcome IS NULL OR state = 'delegated'),
  CHECK ((delegate_claimed_at IS NULL) = (delegate_claimant_pid IS NULL)
     AND (delegate_claimant_pid IS NULL) = (delegate_claimant_started_at IS NULL)),
  CHECK (delegate_claimed_at IS NULL OR state = 'delegated'),
  CHECK ((delegate_claimed_at IS NULL) = (delegate_claim_nonce IS NULL)),   -- r8: every claim has a nonce
  CHECK (delegate_claim_nonce IS NULL OR (length(delegate_claim_nonce) = 32
     AND delegate_claim_nonce NOT GLOB '*[^0-9a-f]*')),
  CHECK (delegate_outcome IS NULL OR (delegate_outcome = 'unclaimed') = (delegate_claimed_at IS NULL)),  -- r7: only recovery's unclaimed lacks a claim
  CHECK (delegate_claimant_pid IS NULL OR (delegate_claimant_pid = owner_pid
     AND delegate_claimant_started_at = owner_started_at)),   -- r6: only the requester claims
  CHECK (state <> 'admitted' OR handed_off_at IS NULL),
  CHECK (state NOT IN ('handed_off','running','overlong') OR handed_off_at IS NOT NULL),  -- overlong only after handoff
  CHECK ((session_pid IS NULL) = (session_started_at IS NULL)),
  CHECK (state NOT IN ('admitted','handed_off') OR session_pid IS NULL),
  CHECK (state NOT IN ('running','overlong') OR session_pid IS NOT NULL),
  CHECK (state <> 'ended' OR ended_at IS NOT NULL)) STRICT;
CREATE TABLE quota_reservations(dispatch_id TEXT NOT NULL,
  account_id TEXT NOT NULL,
  bank_id TEXT NOT NULL REFERENCES quota_banks(id), window TEXT NOT NULL, window_epoch INTEGER NOT NULL,
  est_cp INTEGER NOT NULL CHECK (est_cp BETWEEN 10 AND 5000),
  estimate_event INTEGER NOT NULL CHECK (estimate_event >= 0),   -- the estimate row's event_id; 0 = code seed
  created_at INTEGER NOT NULL, expires_at INTEGER NOT NULL, released_at INTEGER,
  release_reason TEXT CHECK (release_reason IS NULL OR
    release_reason IN ('settled','reset','expired','overlong','cancelled')),
  PRIMARY KEY (dispatch_id, bank_id, window),
  FOREIGN KEY (dispatch_id, account_id, expires_at)
    REFERENCES route_admissions(dispatch_id, account_id, expires_at),   -- same account, same lifetime
  FOREIGN KEY (account_id) REFERENCES provider_accounts(id),
  CHECK ((released_at IS NULL) = (release_reason IS NULL)),
  CHECK (expires_at >= created_at + 300)) STRICT;
CREATE INDEX quota_reservations_open ON quota_reservations(account_id, bank_id, window)
  WHERE released_at IS NULL;              -- the open sum of B.4.1, read on every decision

-- control.db, authority class (S.1)
CREATE TABLE providers(id TEXT NOT NULL PRIMARY KEY,
  kind TEXT NOT NULL CHECK (kind IN ('model','reviewer','forge','channel','tracker')),
  family TEXT, display TEXT NOT NULL,
  sign_in INTEGER NOT NULL CHECK (sign_in IN (0,1)), api_key INTEGER NOT NULL CHECK (api_key IN (0,1)),
  enabled INTEGER NOT NULL DEFAULT 0 CHECK (enabled IN (0,1)),
  event_id INTEGER NOT NULL REFERENCES events(id)) STRICT;
CREATE TABLE provider_accounts(id TEXT NOT NULL PRIMARY KEY,
  provider_id TEXT NOT NULL REFERENCES providers(id),
  kind TEXT NOT NULL CHECK (kind IN ('sign_in','api_key')),   -- r5: one access path per account
  label TEXT NOT NULL, account_key TEXT NOT NULL,          -- hash of a non-secret id (B.2)
  state TEXT NOT NULL CHECK (state IN ('active','disabled','removed')),
  event_id INTEGER NOT NULL REFERENCES events(id),
  UNIQUE (provider_id, account_key), UNIQUE (id, provider_id, kind)) STRICT;
CREATE TABLE account_credentials(account_id TEXT NOT NULL, provider_id TEXT NOT NULL,
  access TEXT NOT NULL CHECK (access IN ('sign_in','api_key')),
  key_source TEXT,                        -- r5: 'keyring' (S6) or 'legacy' (today's resolution, no key material)
  keyring_item TEXT, key_version INTEGER, fingerprint TEXT,
  event_id INTEGER NOT NULL REFERENCES events(id),
  PRIMARY KEY (account_id, access),
  FOREIGN KEY (account_id, provider_id, access) REFERENCES provider_accounts(id, provider_id, kind),  -- r5
  CHECK ((access = 'sign_in' AND key_source IS NULL AND keyring_item IS NULL AND key_version IS NULL
          AND fingerprint IS NULL)
      OR (access = 'api_key' AND key_source IS 'keyring' AND keyring_item IS NOT NULL
          AND key_version IS NOT NULL AND key_version >= 1 AND fingerprint IS NOT NULL)
      OR (access = 'api_key' AND key_source IS 'legacy' AND keyring_item IS NULL AND key_version IS NULL
          AND fingerprint IS NULL))) STRICT;   -- IS, never =: a NULL comparison is NULL and passes a CHECK
CREATE UNIQUE INDEX one_sign_in_per_provider ON account_credentials(provider_id)
  WHERE access = 'sign_in';               -- OR-3: at most one SSO sign-in per provider
CREATE UNIQUE INDEX one_sign_in_account_per_provider ON provider_accounts(provider_id)
  WHERE kind = 'sign_in' AND state <> 'removed';   -- r5: OR-3 on the account rows too

-- control.db, live class (S.1)
CREATE TABLE credential_health(account_id TEXT NOT NULL, access TEXT NOT NULL,
  health TEXT NOT NULL CHECK (health IN ('ok','expiring','expired','signed_out','locked','rejected',
    'rate_limited','not_installed','identity_mismatch','unknown')),
  observed_identity TEXT,                 -- the account_key the CLI reports now (C.6)
  health_code TEXT, checked_at INTEGER NOT NULL, expires_at INTEGER,
  PRIMARY KEY (account_id, access),
  FOREIGN KEY (account_id, access) REFERENCES account_credentials(account_id, access) ON DELETE CASCADE) STRICT;
