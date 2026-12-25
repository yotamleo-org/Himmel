package route

import (
	"bytes"
	"crypto/ed25519"
	"errors"
	"testing"
	"time"

	"himmel/controlplane/internal/auth"
	"himmel/controlplane/internal/sign"
	"himmel/controlplane/internal/store/control"
)

func TestReadiness(t *testing.T) {
	must := func(err error) {
		t.Helper()
		if err != nil {
			t.Fatal(err)
		}
	}
	pub, key, err := ed25519.GenerateKey(nil)
	must(err)
	id := control.KeyID(pub)
	s, err := control.Open(t.TempDir(), "station", func() (control.Pin, error) {
		return control.Pin{Current: id, Keys: map[string]ed25519.PublicKey{id: pub}}, nil
	})
	must(err)
	defer s.Close()
	service := sign.New(s, func([]byte) (ed25519.PrivateKey, error) { return bytes.Clone(key), nil }, nil)
	paths := []Path{{"openai", "sign_in", "codex"}, {"openai", "api_key", ""}, {"openrouter", "api_key", "credit"}}
	check := func(platform string, probe func() error, n int, locked bool) {
		t.Helper()
		tx, err := s.Read()
		must(err)
		defer tx.Rollback()
		missing, err := ready(tx, paths, time.Unix(5000, 0), platform, probe)
		if (locked && !errors.Is(err, control.ErrLocked)) || (!locked && err != nil) || len(missing) != n {
			t.Fatalf("missing=%v err=%v", missing, err)
		}
	}
	write := func(q string) {
		t.Helper()
		tx, err := s.Immediate()
		must(err)
		defer tx.Rollback()
		_, err = tx.Exec(q)
		must(err)
		must(tx.Commit())
	}
	check("linux", nil, 1, true)
	ws, err := auth.Inventory([]auth.Provider{
		{ID: "openai", Kind: "model", SignIn: true, APIKey: true, Enabled: true, APILabels: []string{"A", "B"}, Banks: []auth.Bank{{ID: "codex", Access: "sign_in", Meter: "pct", Windows: []string{"5h"}}}},
		{ID: "openrouter", Kind: "model", APIKey: true, Enabled: true, APILabels: []string{"main"}, Banks: []auth.Bank{{ID: "credit", Access: "api_key", Meter: "usd_balance", Windows: []string{"credit"}}}},
	}, func(p string) (string, error) {
		if p != "openai" {
			t.Fatal(p)
		}
		return "original", nil
	})
	must(err)
	c, err := service.Challenge(control.Bootstrap, ws)
	must(err)
	_, err = service.Sign(c.ID, []byte("pw"))
	must(err)
	check("linux", nil, 3, false)
	write(`INSERT INTO credential_health(account_id,access,observed_identity,health,checked_at)
 SELECT id,kind,CASE WHEN kind='sign_in' THEN account_key END,'ok',1400 FROM provider_accounts WHERE label!='B'`)
	check("linux", nil, 0, false)
	check("darwin", func() error { return errors.New("locked") }, 1, false)
	check("darwin", func() error { return nil }, 0, false)
	write("UPDATE credential_health SET observed_identity='unknown' WHERE access='sign_in'")
	check("linux", nil, 1, false)
	write("UPDATE credential_health SET checked_at=1399 WHERE access='api_key'")
	check("linux", nil, 3, false)
	write("UPDATE credential_health SET checked_at=5000,health='ok',observed_identity=(SELECT account_key FROM provider_accounts WHERE id=account_id)")
	check("linux", nil, 0, false)
	paths[0].Bank = "missing"
	check("linux", nil, 1, false)
	paths[0].Bank = "codex"
	ws[1].Row["state"] = "disabled"
	c, err = service.Challenge("account.set", ws[1:2])
	must(err)
	_, err = service.Sign(c.ID, []byte("pw"))
	must(err)
	check("linux", nil, 1, false)
	write("UPDATE provider_accounts SET state='active'")
	check("linux", nil, 1, true)
}
