// Package telemetry writes one hook event to the existing telemetry database.
package telemetry

import (
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/url"
	"os"
	"regexp"
	"strconv"
	"strings"
	"time"

	// Register the pure Go SQLite driver.
	_ "modernc.org/sqlite"
)

const writerSchema = 5

type Member struct {
	Name, Outcome, Reason string
	Millis, Budget        int64
}
type Event struct {
	Harness, Name, Tool, Session, Repo, Version, Verdict, DenyMember, CallID, Summary string
	Exit                                                                              int
	Start                                                                             time.Time
	// Command, Error and Interrupted come from a PostToolUseFailure payload.
	Command, Error string
	Interrupted    bool
	Blocking       bool
	Members        []Member
}

var (
	credentials = regexp.MustCompile(`(?i)(?:\b(?:Bearer|Basic|Token)\s+|(?:^|\s)(?:-u|--user)\s+|\w*(?:token|secret|key|password|passwd|credential|cookie|auth|chat_id|dsn|_url|connection|private|cert|bearer|signature|session_id)\w*\s*[=:]\s*|https?://[^\s/]+@|https?://[^\s/]*/bot)\S+|(?:gh[pousr]|xox[baprs])_[A-Za-z0-9_-]{10,}|[A-Za-z0-9_-]{40,}`)
	id          = regexp.MustCompile(`^[a-zA-Z0-9_.:-]{1,128}$`)
)

func redact(text string, n int) string {
	text = strings.TrimSpace(text)
	line, _, _ := strings.Cut(text, "\n")
	// scrub first: one leftmost pass would stop at "Authorization: Bearer".
	points := []rune(credentials.ReplaceAllString(scrub(line), "<redacted>"))
	if len(points) > n {
		return string(points[:n-3]) + "..."
	}
	return string(points)
}

// Write is called once at process exit. Closing the final connection would
// checkpoint the WAL on a blocking event.
func Write(path string, e Event, log io.Writer) {
	write(path, e, log)
}

func write(path string, e Event, log io.Writer) (db *sql.DB) {
	defer func() {
		if recover() != nil {
			_, _ = fmt.Fprintln(log, "himmel: telemetry panic")
		}
	}()
	st, err := os.Lstat(path)
	if errors.Is(err, os.ErrNotExist) {
		return
	}
	if err != nil || !st.Mode().IsRegular() {
		_, _ = fmt.Fprintln(log, "himmel: unsafe telemetry file")
		return
	}
	fail := classify(e)
	var size int64
	if wal, statErr := os.Lstat(path + "-wal"); statErr == nil {
		size = wal.Size()
	} else if !errors.Is(statErr, os.ErrNotExist) {
		_, _ = fmt.Fprintln(log, "himmel: unreadable WAL")
		return
	}
	if e.Blocking && size > 8<<20 {
		_, _ = fmt.Fprintf(log, "himmel: WAL over 8 MiB, skipped %s %.160s\n", e.Verdict, e.DenyMember)
		return
	}
	u := url.URL{Scheme: "file", Path: path, RawQuery: "mode=rw&_txlock=immediate&_pragma=busy_timeout(50)&_pragma=foreign_keys(1)&_pragma=synchronous(NORMAL)&_pragma=wal_autocheckpoint(0)"}
	db, err = sql.Open("sqlite", u.String())
	if err == nil {
		err = insert(db, e, fail, !e.Blocking && size > 4<<20, log)
	}
	if err != nil {
		_, _ = fmt.Fprintf(log, "himmel: telemetry %.180s\n", redact(err.Error(), 180))
	}
	return
}

func insert(db *sql.DB, e Event, fail failure, checkpoint bool, log io.Writer) error {
	ctx, cancel := context.WithTimeout(context.Background(), 150*time.Millisecond)
	defer cancel()
	conn, err := db.Conn(ctx)
	if err != nil {
		return err
	}
	defer func() { _ = conn.Close() }()
	if checkpoint {
		var busy, frames, copied int
		if checkErr := conn.QueryRowContext(ctx, "PRAGMA wal_checkpoint(TRUNCATE)").Scan(&busy, &frames, &copied); checkErr != nil {
			return checkErr
		}
		if busy != 0 {
			_, _ = fmt.Fprintln(log, "himmel: telemetry checkpoint busy")
		}
	}
	tx, err := conn.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer func() { _ = tx.Rollback() }()
	var meta int
	if err = tx.QueryRow("SELECT count(*) FROM sqlite_schema WHERE name='meta' AND type='table'").Scan(&meta); err != nil || meta == 0 {
		return err
	}
	rows, err := tx.Query("SELECT key,value FROM meta WHERE key IN ('cutover:hook-runs','cutover:guard-events','min_writer')")
	if err != nil {
		return err
	}
	defer func() { _ = rows.Close() }()
	settings := map[string]string{}
	for rows.Next() {
		var key, val string
		if scanErr := rows.Scan(&key, &val); scanErr != nil {
			return scanErr
		}
		settings[key] = val
	}
	if rowsErr := rows.Err(); rowsErr != nil {
		return rowsErr
	}
	runs := strings.HasPrefix(settings["cutover:hook-runs"], "1:")
	skips := strings.HasPrefix(settings["cutover:guard-events"], "1:")
	if !runs && !skips {
		return nil
	}
	floor, err := strconv.Atoi(settings["min_writer"])
	if err != nil || floor < 0 {
		return errors.New("invalid min_writer")
	}
	if floor > writerSchema {
		return errors.New("schema-too-new")
	}
	if err := writeRows(tx, e, fail, runs, skips); err != nil {
		return err
	}
	return tx.Commit()
}

func writeRows(tx *sql.Tx, e Event, fail failure, runs, skips bool) error {
	ts := e.Start.UTC().Format(time.RFC3339Nano)
	day := ts[:10]
	elapsed := time.Since(e.Start).Milliseconds()
	slow := elapsed >= 1000
	names := make([]string, len(e.Members))
	ms := make([]int64, len(e.Members))
	var outcomes strings.Builder
	for i, m := range e.Members {
		names[i] = m.Name
		ms[i] = m.Millis
		outcomes.WriteString(m.Outcome)
	}
	if !id.MatchString(e.CallID) {
		e.CallID = ""
	}
	if !id.MatchString(e.Tool) {
		e.Tool = ""
	}
	if runs {
		list, _ := json.Marshal(names)
		times, _ := json.Marshal(ms)
		sha := fmt.Sprintf("%x", sha256.Sum256(list))
		if _, err := tx.Exec("INSERT OR IGNORE INTO hook_chains(chain_sha,members) VALUES(?,?)", sha, string(list)); err != nil {
			return err
		}
		result, err := tx.Exec(`INSERT INTO hook_runs(ts,day,harness,event,tool,session,repo,engine,engine_version,verdict,deny_member,exit_code,elapsed_ms,slow,chain_sha,member_ms,member_outcome,fail_class,fail_exit,fail_program,fail_excerpt)
 VALUES(?,?,?,?,?,?,?,'himmel-core',?,?,?,?,?,?,?,?,?,?,?,?,?)`, ts, day, e.Harness, e.Name, e.Tool, e.Session, e.Repo, e.Version, e.Verdict, e.DenyMember, e.Exit, elapsed, slow, sha, string(times), outcomes.String(), fail.Class, fail.Exit, fail.Program, fail.Excerpt)
		if err != nil {
			return err
		}
		if slow || e.Verdict == "deny" || strings.Contains(outcomes.String(), "w") {
			run, err := result.LastInsertId()
			if err != nil {
				return err
			}
			for i, m := range e.Members {
				reason := redact(m.Reason, 240)
				line := ""
				if m.Outcome == "d" || m.Outcome == "w" {
					line = reason
				}
				if _, err = tx.Exec("INSERT INTO hook_run_members(run_id,ord,budget,occurrence,reason,deny_line) VALUES(?,?,?,1,?,?)", run, i, m.Budget, reason, line); err != nil {
					return err
				}
			}
		}
	}
	if skips {
		for _, m := range e.Members {
			if m.Outcome != "s" {
				continue
			}
			detail, _ := json.Marshal(map[string]string{"callId": e.CallID, "toolCall": redact(e.Summary, 120), "reason": redact(m.Reason, 240)})
			if _, err := tx.Exec("INSERT INTO guard_events(ts,day,kind,session,hook,detail) VALUES(?,?,'chain-skip',?,?,?)", ts, day, e.Session, m.Name, string(detail)); err != nil {
				return err
			}
		}
	}
	return nil
}
