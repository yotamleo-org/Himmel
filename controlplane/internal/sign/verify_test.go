package sign

import (
	"crypto/ed25519"
	"database/sql"
	"errors"
	"strings"
	"testing"

	"himmel/controlplane/internal/store/control"
)

func policy() []control.Write {
	out := []control.Write{control.Put("route_policies", map[string]any{"id": "build", "role": "builder", "scope_repo": "*", "cross_family": "off", "when_exhausted": "wait"})}
	for i, id := range []string{"a", "b", "c"} {
		access := "api_key"
		if i == 0 {
			access = "sign_in"
		}
		out = append(out, control.Put("route_steps", map[string]any{
			"policy_id": "build", "position": i + 1, "step_kind": "model", "provider_id": id, "access": access,
			"model": "demo", "depth": "deep", "below_pct": 85, "require_no_cooldown": 1, "on_unknown": "skip", "enabled": 1, "api_account": nil,
		}))
	}
	return out
}
func protected(tx *sql.Tx) ([]Slot, error) {
	rows, err := tx.Query("SELECT p.id,p.family FROM route_steps s JOIN providers p ON p.id=s.provider_id WHERE s.enabled AND p.enabled")
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	slot := Slot{Name: "builder"}
	for rows.Next() {
		var lane Lane
		if err = rows.Scan(&lane.Provider, &lane.Family); err != nil {
			return nil, err
		}
		slot.Lanes = append(slot.Lanes, lane)
	}
	return []Slot{slot}, rows.Err()
}
func TestRejectInvalidChanges(t *testing.T) {
	f := newFixture(t)
	f.boot()
	f.slots = protected
	bad := policy()
	bad[2].Row["on_unknown"] = "use"
	bank := f.inventory[3]
	bank.Row["windows_json"] = `["no_seed"]`
	for _, tc := range []struct {
		kind string
		ws   []control.Write
	}{
		{"quota.cap.set", []control.Write{capWrite(101)}},
		{"quota.cap.set", []control.Write{control.Delete("quota_caps", nil)}},
		{"quota.bank.set", []control.Write{bank}},
		{"provider.set", []control.Write{control.Put("quota_state", nil)}},
		{"route.policy.set", bad},
		{"route.policy.set", policy()[:3]},
		{"unknown", policy()},
	} {
		if _, err := f.Challenge(tc.kind, tc.ws); err == nil {
			t.Fatalf("accepted %s", tc.kind)
		}
	}
	slot := Slot{Name: "builder", Lanes: []Lane{{Provider: "a", Family: "a"}, {Provider: "b", Family: "b"}, {Provider: "c", Family: "c", ExplicitOnly: true}}}
	if err := resilient([]Slot{slot}); err == nil || !strings.Contains(err.Error(), "removing a") {
		t.Fatal(err)
	}
	slot.Lanes[2].ExplicitOnly = false
	slot.Lanes[2].NamedOnly = true
	if err := resilient([]Slot{slot}); err == nil {
		t.Fatal("named-only counted")
	}
	f.commit("route.policy.set", policy()...)
	f.count(2)
}
func TestAuthorityTamperingAndRepair(t *testing.T) {
	f := newFixture(t)
	f.boot()
	f.slots = protected
	f.commit("route.policy.set", policy()...)
	f.commit("quota.override.set", control.Put("quota_overrides", map[string]any{"id": "lift", "kind": "standing", "account_id": nil, "bank_id": "claude", "window": "weekly", "until": nil}))
	f.commit("quota.cap.set", capWrite(99))
	f.commit("quota.cap.set", capWrite(85))
	f.exec("INSERT INTO credential_health(account_id,access,health,checked_at) SELECT account_id,access,'ok',123 FROM account_credentials")
	for _, q := range []string{
		"UPDATE route_steps SET below_pct=99",
		"UPDATE quota_caps SET cap_pct=99,event_id=4",
		"DELETE FROM quota_overrides",
		"INSERT INTO quota_caps VALUES ('model','demo',90,1)",
		"UPDATE providers SET display='damaged'",
	} {
		f.exec(q)
		_, err := f.Verify(false, false)
		want(t, err, control.ErrLocked)
		want(t, err, control.ErrState)
		_, err = f.Challenge("quota.cap.set", []control.Write{capWrite(70)})
		want(t, err, control.ErrLocked)
		_, err = f.Verify(true, false)
		want(t, err, control.ErrState)
		_, err = f.Verify(true, true)
		must(t, err)
		_, err = f.Verify(true, false)
		must(t, err)
	}
	tx, err := f.store.Read()
	must(t, err)
	defer tx.Rollback()
	var n int
	must(t, tx.QueryRow("SELECT count(*) FROM credential_health").Scan(&n))
	if n != 4 {
		t.Fatal("repair lost live health")
	}
	f.commit("quota.override.cleared", control.Delete("quota_overrides", map[string]any{"id": "lift"}))
	_, err = f.Verify(true, false)
	must(t, err)
}
func TestChainDamageLocksRepair(t *testing.T) {
	for _, q := range []string{
		"UPDATE events SET sig=zeroblob(64) WHERE id=1",
		"UPDATE events SET key_id='other' WHERE id=1",
		"UPDATE events SET prev_hash=zeroblob(32) WHERE id=2",
		"UPDATE events SET payload=x'11' WHERE id=2",
		"UPDATE control_heads SET sig=zeroblob(64) WHERE seq=2",
		"UPDATE control_heads SET key_id='other' WHERE seq=2",
		"UPDATE control_heads SET station_id='other' WHERE seq=2",
		"CREATE TRIGGER changed AFTER INSERT ON events BEGIN SELECT 1; END",
	} {
		t.Run(q, func(t *testing.T) {
			f := newFixture(t)
			f.boot()
			f.commit("quota.cap.set", capWrite(60))
			c := f.challenge("quota.cap.set", capWrite(61))
			f.exec(q)
			_, err := f.Verify(false, false)
			want(t, err, control.ErrLocked)
			_, err = f.Verify(true, true)
			want(t, err, control.ErrLocked)
			_, err = f.Sign(c.ID, []byte("correct"))
			want(t, err, control.ErrLocked)
			f.count(2)
		})
	}
}
func TestKeyRotation(t *testing.T) {
	f := newFixture(t)
	f.boot()
	pub, key, err := ed25519.GenerateKey(nil)
	must(t, err)
	old := f.pin.Current
	f.pin.Current = control.KeyID(pub)
	f.pin.Keys[f.pin.Current] = pub
	_, err = f.Verify(false, false)
	must(t, err)
	c := f.challenge("quota.cap.set", capWrite(60))
	_, err = f.Sign(c.ID, []byte("correct"))
	want(t, err, control.ErrKeyMismatch)
	f.decrypt = func([]byte) (ed25519.PrivateKey, error) { return key, nil }
	f.commit("quota.cap.set", capWrite(60))
	for _, b := range key {
		if b != 0 {
			t.Fatal("private key retained")
		}
	}
	delete(f.pin.Keys, old)
	_, err = f.Verify(false, false)
	want(t, err, control.ErrLocked)
}

func TestSingleSignInReplacement(t *testing.T) {
	f := newFixture(t)
	f.boot()
	old := f.inventory[1]
	id := old.Row["id"]
	next := control.Put("provider_accounts", map[string]any{"id": "replacement", "provider_id": "a", "kind": "sign_in", "label": "A", "account_key": "new", "state": "active"})
	cred := f.inventory[2]
	cred.Row["account_id"] = "replacement"
	if _, err := f.Challenge("account.set", []control.Write{next, cred}); err == nil {
		t.Fatal("second sign-in accepted")
	}
	old.Row["state"] = "removed"
	f.commit("account.set", control.Delete("account_credentials", map[string]any{"account_id": id, "access": "sign_in"}), old, next, cred)
	_, err := f.Verify(true, false)
	must(t, err)
	tx, err := f.store.Read()
	must(t, err)
	defer tx.Rollback()
	var got string
	must(t, tx.QueryRow("SELECT group_concat(account_id) FROM account_credentials WHERE access='sign_in'").Scan(&got))
	if got != "replacement" {
		t.Fatal(got)
	}
}

func TestOwnSnapshot(t *testing.T) {
	f := newFixture(t)
	f.boot()
	tx, err := f.store.Read()
	must(t, err)
	defer tx.Rollback()
	_, err = control.Verify(tx)
	must(t, err)
	f.exec("UPDATE providers SET display='tampered'")
	_, err = control.Verify(tx)
	must(t, err)
	_, err = f.Verify(false, false)
	if !errors.Is(err, control.ErrLocked) {
		t.Fatal(err)
	}
}

func TestServePrefix(t *testing.T) {
	f := newFixture(t)
	f.store.EnableServeCache()
	f.boot()
	_, err := f.Verify(false, false)
	must(t, err)
	f.commit("quota.cap.set", capWrite(90))
	_, err = f.Verify(false, false)
	must(t, err)
	f.exec("UPDATE events SET sig=zeroblob(64) WHERE id=1")
	_, err = f.Verify(false, false)
	want(t, err, control.ErrLocked)
}

func TestAllAuthorityTablesReplay(t *testing.T) {
	f := newFixture(t)
	f.boot()
	f.slots = protected
	f.commit("route.policy.set", policy()...)
	f.commit("quota.cap.set", capWrite(80))
	f.commit("quota.override.set", control.Put("quota_overrides", map[string]any{"id": "lift", "kind": "standing", "account_id": nil, "bank_id": "claude", "window": "weekly", "until": nil}))
	acct := f.inventory[1].Row["id"]
	f.commit("quota.policy.set", control.Put("quota_policy", map[string]any{
		"account_id": acct, "bank_id": "claude", "window": "weekly", "reserve_pct": 2, "hysteresis_pct": 3, "max_age_s": 600,
		"settle_s": 90, "floor_units": 1.25, "burst_cap_cp": 300,
	}))
	f.commit("quota.estimate.set", control.Put("quota_estimates", map[string]any{
		"bank_id": "claude", "window": "new", "role": "builder", "depth": "deep", "est_cp": 50, "max_job_s": 300,
	}))
	f.inventory[3].Row["windows_json"] = `["5h","weekly","new"]`
	f.commit("quota.bank.set", f.inventory[3])
	f.inventory[0].Row["display"] = "renamed"
	f.commit("provider.set", f.inventory[0])
	cred := f.inventory[6]
	cred.Row["key_source"] = "keyring"
	cred.Row["keyring_item"] = "provider/b/demo/api_key@v1"
	cred.Row["key_version"] = 1
	cred.Row["fingerprint"] = "fixture"
	f.commit("credential.api_key.set", cred)
	f.commit("credential.api_key.removed", control.Delete("account_credentials", map[string]any{"account_id": cred.Row["account_id"], "access": "api_key"}))
	f.inventory[5].Row["state"] = "removed"
	h := f.commit("account.removed", f.inventory[5])
	_, err := f.Verify(true, false)
	must(t, err)
	f.exec("UPDATE quota_policy SET floor_units=1.5")
	_, err = f.Verify(false, false)
	want(t, err, control.ErrState)
	fixed, err := f.Verify(true, true)
	must(t, err)
	if h.Seq != fixed.Seq {
		t.Fatal("repair advanced the head")
	}
	f.count(11)
}

func TestNoPinAndNoGenesisFallback(t *testing.T) {
	f := newFixture(t)
	pin := f.pin
	f.pin = control.Pin{}
	_, err := f.Challenge(control.Bootstrap, f.inventory)
	want(t, err, control.ErrLocked)
	f.pin = pin
	f.boot()
	f.exec("UPDATE providers SET display='corrupt'")
	_, err = f.Challenge(control.Bootstrap, f.inventory)
	want(t, err, control.ErrConflict)
	_, err = f.Challenge("quota.cap.set", []control.Write{capWrite(70)})
	want(t, err, control.ErrLocked)
	f.count(1)
}
