// Promise: Display queries cannot change the telemetry store or open another database.
package telemetryread

import (
	"context"
	"database/sql"
	"errors"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"reflect"
	"sync"
	"testing"
	"time"

	"modernc.org/sqlite"
	sqlite3 "modernc.org/sqlite/lib"
)

func fixture(t *testing.T, live bool) string {
	t.Helper()
	dir := filepath.Join(t.TempDir(), "private #?mode=rw&")
	if err := os.Mkdir(dir, 0700); err != nil {
		t.Fatal(err)
	}
	path := filepath.Join(dir, "himmel-telemetry.db")
	if err := os.WriteFile(path, nil, 0600); err != nil {
		t.Fatal(err)
	}
	u := url.URL{Scheme: "file", Path: path}
	db, err := sql.Open("sqlite", u.String())
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { db.Close() })
	schema, err := os.ReadFile("../../../scripts/storage/schema/telemetry/002-v2-jsonl.sql")
	if err != nil {
		t.Fatal(err)
	}
	if _, err = db.Exec("PRAGMA journal_mode=WAL;" + string(schema) + `
 INSERT INTO usage_daily_rollups VALUES
 ('2026-12-01','z','cli',1,0,2,100,20,10,1.25),
 ('2026-12-01','a','api',2,1,3,200,30,20,0),
 ('2026-12-02','a','api',1,0,4,300,40,30,2);`); err != nil {
		t.Fatal(err)
	}
	if !live {
		if err := db.Close(); err != nil {
			t.Fatal(err)
		}
	}
	return path
}

func openFixture(t *testing.T, path string) *Reader {
	t.Helper()
	r, err := Open(t.Context(), path)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { r.Close() })
	return r
}

func TestReadOnly(t *testing.T) {
	for _, live := range []bool{true, false} {
		path := fixture(t, live)
		before, err := os.ReadFile(path)
		if err != nil {
			t.Fatal(err)
		}
		r := openFixture(t, path)
		var q int
		if err := r.db.QueryRow("PRAGMA query_only").Scan(&q); err != nil || q != 1 {
			t.Fatal(q, err)
		}
		for range 2 {
			_, err = r.db.Exec("DELETE FROM usage_daily_rollups")
			var e *sqlite.Error
			if !errors.As(err, &e) || e.Code()&255 != sqlite3.SQLITE_READONLY {
				t.Fatalf("expected SQLITE_READONLY, got %v", err)
			}
			if _, err = r.db.Exec("PRAGMA query_only=0"); err != nil {
				t.Fatal(err)
			}
		}
		if err := r.Close(); err != nil {
			t.Fatal(err)
		}
		after, err := os.ReadFile(path)
		if err != nil || !reflect.DeepEqual(before, after) {
			t.Fatal("database changed", err)
		}
		if !live {
			files, err := os.ReadDir(filepath.Dir(path))
			if err != nil || len(files) != 1 {
				t.Fatal("reader created sidecars", files, err)
			}
		}
	}
}

func TestDailyUsage(t *testing.T) {
	for _, live := range []bool{true, false} {
		r := openFixture(t, fixture(t, live))
		want := []Usage{
			{Day: "2026-12-01", Model: "a", Lane: "api", Calls: 3, TokensIn: 200, TokensOut: 30, CacheRead: 20, USD: 0, Unpriced: 1},
			{Day: "2026-12-01", Model: "z", Lane: "cli", Calls: 2, TokensIn: 100, TokensOut: 20, CacheRead: 10, USD: 1.25},
		}
		var wg sync.WaitGroup
		for range 12 {
			wg.Go(func() {
				got, err := r.DailyUsage(t.Context(), "2026-12-01", "2026-12-02")
				if err != nil || !reflect.DeepEqual(got, want) {
					t.Error(got, err)
				}
			})
		}
		wg.Wait()
		got, err := r.DailyUsage(t.Context(), "' OR 1=1 --", "0")
		if err != nil || len(got) != 0 {
			t.Fatal(got, err)
		}
	}
}

func TestBoundedWait(t *testing.T) {
	r := openFixture(t, fixture(t, false))
	conn, err := r.db.Conn(t.Context())
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	start := time.Now()
	_, err = r.DailyUsage(t.Context(), "a", "z")
	if !errors.Is(err, context.DeadlineExceeded) || time.Since(start) > 2*time.Second {
		t.Fatal(err, time.Since(start))
	}
}

func TestMissingAndAliased(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "himmel-telemetry.db")
	reject := func(p string) {
		t.Helper()
		if r, err := Open(t.Context(), p); err == nil || r != nil {
			t.Fatal("accepted", p, err)
		}
	}
	reject(path)
	if files, err := os.ReadDir(dir); err != nil || len(files) != 0 {
		t.Fatal(files, err)
	}
	for _, name := range []string{"himmel-state.db", "control.db"} {
		target := filepath.Join(dir, name)
		if err := os.WriteFile(target, nil, 0600); err != nil {
			t.Fatal(err)
		}
		reject(target)
		for _, link := range []func(string, string) error{os.Symlink, os.Link} {
			if err := link(target, path); err != nil {
				t.Fatal(err)
			}
			reject(path)
			if err := os.Remove(path); err != nil {
				t.Fatal(err)
			}
		}
	}
	if err := os.WriteFile(path, []byte("corrupt"), 0600); err != nil {
		t.Fatal(err)
	}
	reject(path)
}

func TestClosedSnapshotExpires(t *testing.T) {
	path := fixture(t, false)
	r := openFixture(t, path)
	u := url.URL{Scheme: "file", Path: path}
	writer, err := sql.Open("sqlite", u.String())
	if err != nil {
		t.Fatal(err)
	}
	defer writer.Close()
	if _, err := writer.Exec("DELETE FROM usage_daily_rollups"); err != nil {
		t.Fatal(err)
	}
	if got, err := r.DailyUsage(t.Context(), "2026", "2027"); err == nil || got != nil {
		t.Fatal("stale snapshot", got, err)
	}
}

func TestIncompleteWAL(t *testing.T) {
	path := fixture(t, false)
	if err := os.WriteFile(path+"-wal", nil, 0600); err != nil {
		t.Fatal(err)
	}
	if r, err := Open(t.Context(), path); err == nil || r != nil {
		t.Fatal("opened incomplete WAL")
	}
	if _, err := os.Lstat(path + "-shm"); !os.IsNotExist(err) {
		t.Fatal("created shm", err)
	}
}

func TestWALUnchanged(t *testing.T) {
	// SQLite shares an existing writable SHM mapping between connections
	// in one process. The telemetry owner runs in a separate Node process.
	path := os.Getenv("TEST_TELEMETRY_WAL")
	if path == "" {
		path = fixture(t, true)
		cmd := exec.CommandContext(t.Context(), os.Args[0], "-test.run=^TestWALUnchanged$")
		cmd.Env = append(os.Environ(), "TEST_TELEMETRY_WAL="+path)
		if out, err := cmd.CombinedOutput(); err != nil {
			t.Fatalf("%v: %s", err, out)
		}
		return
	}
	read := func(suffix string) string {
		data, err := os.ReadFile(path + suffix)
		if err != nil {
			t.Fatal(err)
		}
		return string(data)
	}
	wal, shm := read("-wal"), read("-shm")
	r := openFixture(t, path)
	if _, err := r.DailyUsage(t.Context(), "2026", "2027"); err != nil {
		t.Fatal(err)
	}
	if err := r.Close(); err != nil {
		t.Fatal(err)
	}
	if wal != read("-wal") || shm != read("-shm") {
		t.Fatal("reader changed WAL sidecars")
	}
}

func TestUnsafeDirectory(t *testing.T) {
	path := fixture(t, false)
	dir := filepath.Dir(path)
	alias := filepath.Join(t.TempDir(), "alias")
	if err := os.Symlink(dir, alias); err != nil {
		t.Fatal(err)
	}
	if r, err := Open(t.Context(), filepath.Join(alias, filepath.Base(path))); err == nil || r != nil {
		t.Fatal("followed directory link")
	}
	if err := os.Chmod(dir, 0755); err != nil {
		t.Fatal(err)
	}
	if r, err := Open(t.Context(), path); err == nil || r != nil {
		t.Fatal("accepted exposed directory")
	}
}

func TestLiveSnapshotExpires(t *testing.T) {
	for name, change := range map[string]func(path string) error{
		"wal gone": func(path string) error { return os.Remove(path + "-wal") },
		"replaced": func(path string) error {
			if err := os.Rename(path, path+".old"); err != nil {
				return err
			}
			return os.WriteFile(path, nil, 0600)
		},
	} {
		t.Run(name, func(t *testing.T) {
			path := fixture(t, true)
			r := openFixture(t, path)
			if err := change(path); err != nil {
				t.Fatal(err)
			}
			if got, err := r.DailyUsage(t.Context(), "2026", "2027"); !errors.Is(err, errUnsafe) || got != nil {
				t.Fatal("stale snapshot", got, err)
			}
		})
	}
}
