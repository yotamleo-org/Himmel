package telemetry

import (
	"bytes"
	"database/sql"
	"io"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"testing/synctest"
	"time"
)

const schema = `CREATE TABLE meta(key TEXT PRIMARY KEY,value TEXT NOT NULL);
 CREATE TABLE hook_chains(chain_sha TEXT PRIMARY KEY,members TEXT);
 CREATE TABLE hook_runs(id INTEGER PRIMARY KEY,ts,day,harness,event,tool,session,repo,engine,engine_version,verdict,deny_member,exit_code,elapsed_ms,slow,chain_sha,member_ms,member_outcome,fail_class,fail_exit,fail_program,fail_excerpt);
 CREATE TABLE hook_run_members(run_id,ord,budget,occurrence,reason,deny_line);
 CREATE TABLE guard_events(ts,day,kind,session,hook,detail);`

func closedWrite(t *testing.T, path string, e Event, log io.Writer) *sql.DB {
	t.Helper()
	db := write(path, e, log)
	if db != nil {
		t.Cleanup(func() { _ = db.Close() })
	}
	return db
}

func TestTransaction(t *testing.T) { synctest.Test(t, testTransaction) }

func testTransaction(t *testing.T) {
	db, err := sql.Open("sqlite", ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	defer func() { _ = db.Close() }()
	execute := func(q string) {
		t.Helper()
		if _, e := db.Exec(q); e != nil {
			t.Fatal(e)
		}
	}
	execute(schema)
	e := Event{Start: time.Now(), Verdict: "allow", Members: []Member{{Name: "one", Outcome: "w", Reason: "API_TOKEN=private"}, {Name: "two", Outcome: "s", Reason: "timeout"}}}
	count := func(want int) {
		t.Helper()
		var n int
		if scanErr := db.QueryRow("select count(*) from hook_runs").Scan(&n); scanErr != nil || n != want {
			t.Fatalf("rows %d want %d err %v", n, want, scanErr)
		}
	}
	if writeErr := insert(db, e, failure{}, false, io.Discard); writeErr != nil {
		t.Fatal(writeErr)
	}
	count(0)
	execute("INSERT INTO meta VALUES('cutover:hook-runs','1:now'),('cutover:guard-events','1:now'),('min_writer','6')")
	if insert(db, e, failure{}, false, io.Discard) == nil {
		t.Fatal("floor ignored")
	}
	count(0)
	execute("UPDATE meta SET value='5' WHERE key='min_writer'")
	if writeErr := insert(db, e, failure{}, false, io.Discard); writeErr != nil {
		t.Fatal(writeErr)
	}
	count(1)
	var reason, outcome string
	if scanErr := db.QueryRow("SELECT reason,member_outcome FROM hook_run_members JOIN hook_runs ON run_id=id JOIN hook_chains USING(chain_sha) CROSS JOIN guard_events WHERE ord=0").Scan(&reason, &outcome); scanErr != nil || outcome != "ws" || strings.Contains(reason, "private") {
		t.Fatal(scanErr, outcome, reason)
	}
	execute("DROP TABLE guard_events")
	if insert(db, e, failure{}, false, io.Discard) == nil {
		t.Fatal("expected transaction rollback")
	}
	count(1)
}

func TestNoCreateAndWALGate(t *testing.T) {
	path := filepath.Join(t.TempDir(), "db")
	var log bytes.Buffer
	Write(path, Event{}, &log)
	if _, err := os.Stat(path); !os.IsNotExist(err) || log.Len() != 0 {
		t.Fatal(err, log.String())
	}
	for _, p := range []string{path, path + "-wal"} {
		if err := os.WriteFile(p, nil, 0o600); err != nil {
			t.Fatal(err)
		}
	}
	if err := os.Truncate(path+"-wal", 9<<20); err != nil {
		t.Fatal(err)
	}
	Write(path, Event{Blocking: true, Verdict: "deny", DenyMember: "guard"}, &log)
	if !strings.Contains(log.String(), "deny guard") {
		t.Fatal(log.String())
	}
}

func TestLiveWAL(t *testing.T) { synctest.Test(t, testLiveWAL) }

func testLiveWAL(t *testing.T) {
	path := filepath.Join(t.TempDir(), "events.db")
	db, err := sql.Open("sqlite", path)
	if err != nil {
		t.Fatal(err)
	}
	defer func() { _ = db.Close() }()
	db.SetMaxOpenConns(1)
	execSQL := func(q string) {
		t.Helper()
		if _, e := db.Exec(q); e != nil {
			t.Fatal(e)
		}
	}
	execSQL("PRAGMA journal_mode=WAL; PRAGMA wal_autocheckpoint=0;" + schema)
	execSQL(`INSERT INTO meta VALUES('cutover:hook-runs','1:now'),('min_writer','5');
        ALTER TABLE hook_runs ADD COLUMN extra TEXT DEFAULT 'ok';
        CREATE TABLE padding(data BLOB);
        INSERT INTO padding VALUES(zeroblob(5242880))`)
	size := func() int64 {
		t.Helper()
		st, e := os.Stat(path + "-wal")
		if e != nil {
			t.Fatal(e)
		}
		return st.Size()
	}
	var log bytes.Buffer
	event := Event{Start: time.Now(), Blocking: true, Verdict: "allow", Members: []Member{{Name: "one", Outcome: "a"}}}
	closedWrite(t, path, event, &log)
	if n := size(); n < 4<<20 || log.Len() != 0 {
		t.Fatal(n, log.String())
	}
	event.Blocking = false
	closedWrite(t, path, event, &log)
	if n := size(); n >= 64<<10 || log.Len() != 0 {
		t.Fatal(n, log.String())
	}
	var count int
	if e := db.QueryRow("SELECT count(*) FROM hook_runs WHERE extra='ok'").Scan(&count); e != nil || count != 2 {
		t.Fatal(count, e)
	}
	execSQL("DELETE FROM meta WHERE key='min_writer'")
	closedWrite(t, path, event, &log)
	if !strings.Contains(log.String(), "invalid min_writer") {
		t.Fatal(log.String())
	}
	log.Reset()
	execSQL("BEGIN IMMEDIATE")
	start := time.Now()
	writer := closedWrite(t, path, event, &log)
	execSQL("ROLLBACK")
	if !strings.Contains(log.String(), "locked") || time.Since(start) > time.Second {
		t.Fatal(time.Since(start), log.String())
	}
	var wait int
	if e := writer.QueryRow("PRAGMA busy_timeout").Scan(&wait); e != nil || wait > 50 {
		t.Fatal(wait, e)
	}
}
