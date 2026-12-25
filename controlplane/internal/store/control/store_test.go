package control

import (
	"bytes"
	"crypto/ed25519"
	"encoding/base64"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func check(t *testing.T, err error) {
	t.Helper()
	if err != nil {
		t.Fatal(err)
	}
}

func TestMigration(t *testing.T) {
	dir := t.TempDir()
	for range 2 {
		s, err := Open(dir, "test", nil)
		check(t, err)
		tx, err := s.Read()
		check(t, err)
		check(t, checkLayout(tx.Tx))
		for query, want := range map[string]int{
			"PRAGMA foreign_keys": 1,
			"PRAGMA query_only":   1,
			"PRAGMA user_version": 1,
			"SELECT count(*) FROM pragma_table_list WHERE schema='main' AND strict=1":   18,
			"SELECT count(*) FROM sqlite_schema WHERE type='index' AND sql IS NOT NULL": 4,
			"SELECT count(*) FROM pragma_foreign_key_check":                             0,
		} {
			var got int
			check(t, tx.QueryRow(query).Scan(&got))
			if got != want {
				t.Fatalf("%s = %d", query, got)
			}
		}
		check(t, tx.Rollback())
		check(t, s.Close())
	}
}

func TestPin(t *testing.T) {
	line := func() string {
		key, _, err := ed25519.GenerateKey(nil)
		check(t, err)
		return fmt.Sprintf("ed25519 %s %s\n", KeyID(key), base64.RawURLEncoding.EncodeToString(key))
	}
	a, b := line(), line()
	pin, err := parsePin(a + b)
	check(t, err)
	if pin.Current != strings.Fields(a)[1] || len(pin.Keys) != 2 {
		t.Fatal("current or archive lost")
	}
	for _, bad := range []string{"", a + a, a + "garbage", strings.Replace(a, strings.Fields(a)[1], strings.Fields(b)[1], 1)} {
		if _, err := parsePin(bad); err == nil {
			t.Fatal("accepted malformed pin")
		}
	}
	dir := t.TempDir()
	path := filepath.Join(dir, "approval.pub")
	check(t, os.WriteFile(path, []byte(a+b), 0600))
	_, err = ReadPin(path)
	if os.Getenv("TEST_ROOT_PIN") == "1" {
		check(t, err)
	} else if os.Geteuid() != 0 && err == nil {
		t.Fatal("unprivileged pin trusted")
	}
	link := filepath.Join(dir, "link")
	check(t, os.Symlink(path, link))
	if _, err = ReadPin(link); err == nil {
		t.Fatal("symlink trusted")
	}
	check(t, os.Chmod(path, 0620))
	if _, err = ReadPin(path); err == nil {
		t.Fatal("writable pin trusted")
	}
	check(t, os.Chmod(path, 0600))
	check(t, os.Chmod(dir, 0770))
	if _, err = ReadPin(path); err == nil {
		t.Fatal("writable parent trusted")
	}
}

func TestDigestOrderAndLiveExclusion(t *testing.T) {
	db, tx, err := scratch()
	check(t, err)
	defer db.Close()
	defer tx.Rollback()
	exec := func(q string) { t.Helper(); _, err := tx.Exec(q); check(t, err) }
	get := func() []byte { t.Helper(); d, err := digest(tx); check(t, err); return d }
	exec(`INSERT INTO events VALUES(1,'inventory.bootstrap',x'00',x'00',x'00','k',x'00',0);
 INSERT INTO providers VALUES('p','model',NULL,'Demo',1,0,1,1);
 INSERT INTO provider_accounts VALUES('a','p','sign_in','A','a','active',1);
 INSERT INTO account_credentials VALUES('a','p','sign_in',NULL,NULL,NULL,NULL,1);
 INSERT INTO quota_banks VALUES('b','p','sign_in','pct','["5h"]','probe',NULL,1);
 INSERT INTO quota_caps VALUES('model','b',90,1),('model','a',80,1)`)
	before := get()
	exec(`DELETE FROM quota_caps;
 INSERT INTO quota_caps VALUES('model','a',80,1),('model','b',90,1);
 INSERT INTO quota_state VALUES('a','b','5h',900,'ok',8400,NULL,900,NULL,100,'test',NULL);
 INSERT INTO quota_recent VALUES('a','b','5h',100,8400);
 INSERT INTO quota_latches VALUES('a','b','5h',900,8500,100);
 INSERT INTO credential_health VALUES('a','sign_in','ok','a',NULL,100,NULL);
 INSERT INTO route_admissions(dispatch_id,fingerprint,retry_group,retry_ordinal,head_seq,path,verdict,
  account_id,decision_json,decision_sha256,binding_sha256,owner_pid,owner_started_at,created_at,expires_at,state)
  VALUES('job','f','f',1,1,'subscription','ADMIT','a','{}','d','b',42,1,100,400,'admitted');
 INSERT INTO quota_reservations VALUES('job','a','b','5h',900,50,1,100,400,NULL,NULL)`)
	if !bytes.Equal(before, get()) {
		t.Fatal("row order or live rows changed digest")
	}
	exec("UPDATE providers SET family=''")
	if bytes.Equal(before, get()) {
		t.Fatal("NULL and empty TEXT conflated")
	}
}

func TestInvalidMark(t *testing.T) {
	s := &Store{dir: t.TempDir()}
	path := filepath.Join(s.dir, "head.hw")
	for _, text := range []string{"0", "-1", "bad", ""} {
		check(t, os.WriteFile(path, []byte(text), 0600))
		if s.mark(0, false) == nil || s.mark(1, false) == nil {
			t.Fatal("accepted corrupt mark")
		}
	}
}

// A read snapshot taken at head N must survive a commit of N+1, while a
// database replaced by the N copy still locks.
func TestStaleSnapshotIsNotRollback(t *testing.T) {
	public, key, err := ed25519.GenerateKey(nil)
	check(t, err)
	id := KeyID(public)
	pin := func() (Pin, error) { return Pin{Current: id, Keys: map[string]ed25519.PublicKey{id: public}}, nil }
	dir := t.TempDir()
	open := func() *Store {
		s, err := Open(dir, "test", pin)
		check(t, err)
		t.Cleanup(func() { s.Close() })
		return s
	}
	commit := func(s *Store, kind string) {
		tx, err := s.Immediate()
		check(t, err)
		defer tx.Rollback()
		var h Head
		if kind == Bootstrap {
			h, err = Genesis(tx)
		} else {
			h, err = Verify(tx)
		}
		check(t, err)
		payload, err := Prepare(h.Last+1, nil)
		check(t, err)
		_, err = Commit(tx, h, kind, payload, bytes.Clone(key), 1)
		check(t, err)
	}
	reader, other := open(), open()
	commit(reader, Bootstrap)
	// The writer is this store, then a store with its own in-memory state.
	for i, writer := range []*Store{reader, other} {
		tx, err := reader.Read()
		check(t, err)
		var n int64
		check(t, tx.QueryRow("SELECT max(seq) FROM control_heads").Scan(&n))
		commit(writer, "test")
		h, err := Verify(tx)
		check(t, err)
		check(t, tx.Rollback())
		mark, err := os.ReadFile(filepath.Join(dir, "head.hw"))
		check(t, err)
		if h.Seq != int64(i+1) || string(mark) != fmt.Sprintf("%d\n", i+2) {
			t.Fatalf("head %d, mark %q", h.Seq, mark)
		}
	}
	old := filepath.Join(dir, "old.db")
	_, err = reader.writer.Exec("VACUUM INTO ?", old)
	check(t, err)
	commit(reader, "test")
	check(t, other.Close())
	check(t, reader.writer.Close())
	reader.reader.SetMaxIdleConns(0)
	path := filepath.Join(dir, "control.db")
	for _, suffix := range []string{"-wal", "-shm"} {
		if err = os.Remove(path + suffix); err != nil && !os.IsNotExist(err) {
			t.Fatal(err)
		}
	}
	check(t, os.Rename(old, path))
	tx, err := reader.Read()
	check(t, err)
	defer tx.Rollback()
	if _, err = Verify(tx); !errors.Is(err, ErrLocked) || !strings.Contains(err.Error(), "control rollback") {
		t.Fatalf("replaced database: %v", err)
	}
}
