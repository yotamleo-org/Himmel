package sign

import (
	"bytes"
	"crypto/ed25519"
	"crypto/sha256"
	"encoding/base64"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"filippo.io/age"
	"himmel/controlplane/internal/auth"
	"himmel/controlplane/internal/store/control"
)

type fixture struct {
	*Service
	t         *testing.T
	dir       string
	pin       control.Pin
	inventory []control.Write
	calls     int
	now       time.Time
}

func must(t *testing.T, err error) {
	t.Helper()
	if err != nil {
		t.Fatal(err)
	}
}
func want(t *testing.T, err, target error) {
	t.Helper()
	if !errors.Is(err, target) {
		t.Fatalf("got %v, want %v", err, target)
	}
}
func newFixture(t *testing.T) *fixture {
	t.Helper()
	pub, key, err := ed25519.GenerateKey(nil)
	must(t, err)
	id := control.KeyID(pub)
	f := &fixture{t: t, dir: t.TempDir(), pin: control.Pin{Current: id, Keys: map[string]ed25519.PublicKey{id: pub}}, now: time.Unix(5000, 0)}
	load := func() (control.Pin, error) { return f.pin, nil }
	if os.Getenv("TEST_ROOT_PIN") == "1" {
		pinPath := filepath.Join(t.TempDir(), "approval.pub")
		load = func() (control.Pin, error) {
			var lines strings.Builder
			write := func(id string) {
				fmt.Fprintf(&lines, "ed25519 %s %s\n", id, base64.RawURLEncoding.EncodeToString(f.pin.Keys[id]))
			}
			write(f.pin.Current)
			for id := range f.pin.Keys {
				if id != f.pin.Current {
					write(id)
				}
			}
			if err := os.WriteFile(pinPath, []byte(lines.String()), 0600); err != nil {
				return control.Pin{}, err
			}
			return control.ReadPin(pinPath)
		}
	}
	s, err := control.Open(f.dir, "station", load)
	must(t, err)
	t.Cleanup(func() { must(t, s.Close()) })
	f.Service = New(s, func(password []byte) (ed25519.PrivateKey, error) {
		f.calls++
		switch string(password) {
		case "correct":
			return bytes.Clone(key), nil
		case "mismatch":
			_, other, err := ed25519.GenerateKey(nil)
			return other, err
		default:
			return nil, ErrPassword
		}
	}, nil)
	f.Service.now = func() time.Time { return f.now }
	f.inventory, err = auth.Inventory([]auth.Provider{
		{ID: "a", Kind: "model", Display: "A", Family: "a", SignIn: true, Enabled: true, Banks: []auth.Bank{{ID: "claude", Access: "sign_in", Meter: "pct", Windows: []string{"5h", "weekly"}}}},
		{ID: "b", Kind: "model", Display: "B", Family: "b", APIKey: true, APILabels: []string{"A", "B"}, Enabled: true},
		{ID: "c", Kind: "model", Display: "C", Family: "c", APIKey: true, APILabels: []string{"A"}, Enabled: true},
	}, func(string) (string, error) { return "private-id", nil })
	must(t, err)
	return f
}
func (f *fixture) challenge(kind string, ws ...control.Write) Challenge {
	f.t.Helper()
	c, err := f.Challenge(kind, ws)
	must(f.t, err)
	if c.ID == "" || len(c.Digest) != 64 || strings.Contains(c.Summary, "private-id") {
		f.t.Fatal(c)
	}
	return c
}
func (f *fixture) commit(kind string, ws ...control.Write) control.Head {
	f.t.Helper()
	c := f.challenge(kind, ws...)
	h, err := f.Sign(c.ID, []byte("correct"))
	must(f.t, err)
	if h.Seq != c.Base+1 {
		f.t.Fatal(h.Seq)
	}
	return h
}
func (f *fixture) boot() { f.t.Helper(); f.commit(control.Bootstrap, f.inventory...) }
func (f *fixture) exec(q string, args ...any) {
	f.t.Helper()
	tx, err := f.store.Immediate()
	must(f.t, err)
	defer tx.Rollback()
	_, err = tx.Exec(q, args...)
	must(f.t, err)
	must(f.t, tx.Commit())
}
func (f *fixture) count(n int) {
	f.t.Helper()
	tx, err := f.store.Read()
	must(f.t, err)
	defer tx.Rollback()
	for _, table := range []string{"events", "control_heads"} {
		var got int
		must(f.t, tx.QueryRow("SELECT count(*) FROM "+table).Scan(&got))
		if got != n {
			f.t.Fatalf("%s: %d != %d", table, got, n)
		}
	}
}
func capWrite(n int) control.Write {
	return control.Put("quota_caps", map[string]any{"scope": "global", "model": "*", "cap_pct": n})
}

func TestGenesisStepUp(t *testing.T) {
	f := newFixture(t)
	_, err := f.Verify(false, false)
	want(t, err, control.ErrLocked)
	for i, cse := range []struct {
		password string
		want     error
	}{{"bad", ErrPassword}, {"mismatch", control.ErrKeyMismatch}} {
		c := f.challenge(control.Bootstrap, f.inventory...)
		if f.calls != i {
			t.Fatal("challenge decrypted")
		}
		pw := []byte(cse.password)
		_, err = f.Sign(c.ID, pw)
		want(t, err, cse.want)
		if !bytes.Equal(pw, make([]byte, len(pw))) {
			t.Fatal("password retained")
		}
		f.count(0)
		if _, err = os.Stat(filepath.Join(f.dir, "head.hw")); !os.IsNotExist(err) {
			t.Fatal("premature mark")
		}
	}
	f.boot()
	f.count(1)
	b, err := os.ReadFile(filepath.Join(f.dir, "head.hw"))
	must(t, err)
	if string(b) != "1\n" || f.store.Highest() != 1 {
		t.Fatal("wrong high water")
	}
	_, err = f.Challenge(control.Bootstrap, f.inventory)
	want(t, err, control.ErrConflict)
	_, err = f.Verify(true, false)
	must(t, err)
}

func TestFirstWriters(t *testing.T) {
	f := newFixture(t)
	a := f.challenge(control.Bootstrap, f.inventory...)
	b := f.challenge(control.Bootstrap, f.inventory...)
	results := make(chan error, 2)
	for _, c := range []Challenge{a, b} {
		go func() { _, err := f.Sign(c.ID, []byte("correct")); results <- err }()
	}
	first, second := <-results, <-results
	if second == nil {
		first, second = second, first
	}
	must(t, first)
	want(t, second, control.ErrConflict)
	f.count(1)
	if f.calls != 1 {
		t.Fatal(f.calls)
	}
}

func TestStaleAndExpired(t *testing.T) {
	f := newFixture(t)
	f.boot()
	a := f.challenge("quota.cap.set", capWrite(70))
	f.commit("quota.cap.set", capWrite(60))
	_, err := f.Sign(a.ID, []byte("correct"))
	want(t, err, control.ErrConflict)
	b := f.challenge("quota.cap.set", capWrite(80))
	f.now = f.now.Add(120 * time.Second)
	_, err = f.Sign(b.ID, []byte("correct"))
	want(t, err, control.ErrConflict)
	f.count(2)
	if f.calls != 2 {
		t.Fatal(f.calls)
	}
}

func TestRollbackAndRestart(t *testing.T) {
	f := newFixture(t)
	// Simulate a constraint failure after event insertion, before the head.
	c := f.challenge(control.Bootstrap, f.inventory...)
	p := f.pending[c.ID]
	p.payload = bytes.Replace(p.payload, []byte(`"kind":"model"`), []byte(`"kind":"bogus"`), 1)
	f.pending[c.ID] = p
	if _, err := f.Sign(c.ID, []byte("correct")); err == nil {
		t.Fatal("bad write committed")
	}
	f.count(0)
	path := filepath.Join(f.dir, "head.hw")
	if _, err := os.Stat(path); !os.IsNotExist(err) {
		t.Fatal("premature mark")
	}
	f.boot()
	must(t, os.Remove(path))
	_, err := f.Verify(false, false)
	must(t, err)
	b, err := os.ReadFile(path)
	must(t, err)
	if string(b) != "1\n" {
		t.Fatal("mark not recovered")
	}
	f.commit("quota.cap.set", capWrite(80))
	must(t, os.Remove(path))
	_, err = f.Verify(false, false)
	want(t, err, control.ErrLocked)
}

func TestEmptiedAndRollback(t *testing.T) {
	f := newFixture(t)
	path := filepath.Join(f.dir, "head.hw")
	must(t, os.WriteFile(path, []byte("7"), 0600))
	_, err := f.Challenge(control.Bootstrap, f.inventory)
	want(t, err, control.ErrEmptied)
	_, err = f.Verify(false, false)
	want(t, err, control.ErrEmptied)
	f.count(0)
	g := newFixture(t)
	g.boot()
	g.commit("quota.cap.set", capWrite(80))
	g.exec("DELETE FROM quota_caps; DELETE FROM control_heads WHERE seq=2; DELETE FROM events WHERE id=2")
	_, err = g.Verify(true, true)
	want(t, err, control.ErrLocked)
	// A fresh verifier with no in-memory state must refuse the old copy too.
	fresh, err := control.Open(g.dir, "station", func() (control.Pin, error) { return g.pin, nil })
	must(t, err)
	defer fresh.Close()
	_, err = New(fresh, nil, nil).Verify(false, false)
	want(t, err, control.ErrLocked)
	must(t, os.WriteFile(filepath.Join(g.dir, "head.hw"), []byte("1"), 0600))
	_, err = g.Verify(false, false)
	want(t, err, control.ErrLocked)
}

func TestEncryptedKey(t *testing.T) {
	_, key, err := ed25519.GenerateKey(nil)
	must(t, err)
	path := filepath.Join(t.TempDir(), "op.age")
	file, err := os.Create(path)
	must(t, err)
	r, err := age.NewScryptRecipient("fixture")
	must(t, err)
	r.SetWorkFactor(12)
	writer, err := age.Encrypt(file, r)
	must(t, err)
	_, err = writer.Write(key.Seed())
	must(t, err)
	must(t, writer.Close())
	must(t, file.Close())
	_, err = KeyFile(path)([]byte("wrong"))
	want(t, err, ErrPassword)
	got, err := KeyFile(path)([]byte("fixture"))
	must(t, err)
	if !got.Equal(key) {
		t.Fatal("key mismatch")
	}
}

func TestChallengeFrozen(t *testing.T) {
	f := newFixture(t)
	c := f.challenge(control.Bootstrap, f.inventory...)
	f.inventory[0].Row["display"] = "changed"
	_, err := f.Sign(c.ID, []byte("correct"))
	must(t, err)
	tx, err := f.store.Read()
	must(t, err)
	defer tx.Rollback()
	var payload []byte
	must(t, tx.QueryRow("SELECT payload FROM events").Scan(&payload))
	if fmt.Sprintf("%x", sha256.Sum256(payload)) != c.Digest || bytes.Contains(payload, []byte("changed")) {
		t.Fatal("payload changed")
	}
	if _, err = tx.Exec("DELETE FROM events"); err == nil {
		t.Fatal("read transaction writable")
	}
}
