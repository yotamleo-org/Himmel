// Package telemetryread supplies display-only inputs to quota/attrib.
// The Node owner runs in a separate process. Never open a writable handle
// here, as SQLite can reuse writable shared-memory mappings within a process.
package telemetryread

import (
	"context"
	"database/sql"
	"errors"
	"net/url"
	"os"
	"path/filepath"
	"syscall"
	"time"

	_ "modernc.org/sqlite"
)

const readTimeout = time.Second

type Reader struct {
	db        *sql.DB
	path      string
	main      os.FileInfo
	immutable bool
}

var errUnsafe = errors.New("unsafe telemetry path")

func privateFile(path string) (os.FileInfo, error) {
	info, err := os.Lstat(path)
	if err != nil {
		return nil, err
	}
	stat := info.Sys().(*syscall.Stat_t)
	if info.Mode() != 0600 || stat.Nlink != 1 || stat.Uid != uint32(os.Getuid()) {
		return nil, errUnsafe
	}
	return info, nil
}

// Open accepts only the owner's telemetry file. URI escaping keeps path bytes
// out of the SQLite options. Apply the pragmas on every physical connection.
func Open(ctx context.Context, path string) (*Reader, error) {
	if !filepath.IsAbs(path) || filepath.Base(path) != "himmel-telemetry.db" || filepath.Clean(path) != path {
		return nil, errUnsafe
	}
	dir, err := os.Lstat(filepath.Dir(path))
	if err != nil {
		return nil, err
	}
	if dir.Mode() != os.ModeDir|0700 || dir.Sys().(*syscall.Stat_t).Uid != uint32(os.Getuid()) {
		return nil, errUnsafe
	}
	main, err := privateFile(path)
	if err != nil {
		return nil, err
	}
	wal, walErr := privateFile(path + "-wal")
	shm, shmErr := privateFile(path + "-shm")
	if (walErr != nil && !os.IsNotExist(walErr)) || (shmErr != nil && !os.IsNotExist(shmErr)) || (wal == nil) != (shm == nil) {
		return nil, errUnsafe
	}
	if _, err := os.Lstat(path + "-journal"); !os.IsNotExist(err) {
		return nil, errUnsafe
	}

	r := &Reader{path: path, main: main}
	uri := url.URL{Scheme: "file", Path: path, RawQuery: readOptions}
	// An ordinary read-only WAL open can create sidecars on an idle
	// database. Only use immutable when there is no WAL to ignore.
	if wal == nil {
		uri.RawQuery += "&immutable=1"
		r.immutable = true
	}
	db, err := sql.Open("sqlite", uri.String())
	if err != nil {
		return nil, err
	}
	db.SetMaxOpenConns(1)
	ctx, cancel := context.WithTimeout(ctx, readTimeout)
	defer cancel()
	var version int
	if err := db.QueryRowContext(ctx, "PRAGMA schema_version").Scan(&version); err != nil {
		db.Close()
		return nil, err
	}
	r.db = db
	return r, nil
}

const readOptions = "mode=ro&readonly_shm=1" +
	"&_pragma=query_only(1)" +
	"&_pragma=busy_timeout(100)" +
	"&_pragma=temp_store(MEMORY)"

// Fail closed if the file was replaced, a live WAL pair went away, or the owner
// resumed writes to a checkpointed file. The caller can reopen.
func (r *Reader) unchanged() bool {
	now, err := privateFile(r.path)
	if err != nil || !os.SameFile(now, r.main) {
		return false
	}
	if !r.immutable {
		_, walErr := privateFile(r.path + "-wal")
		_, shmErr := privateFile(r.path + "-shm")
		return walErr == nil && shmErr == nil
	}
	for _, suffix := range []string{"-wal", "-journal"} {
		if _, err := os.Lstat(r.path + suffix); !os.IsNotExist(err) {
			return false
		}
	}
	return now.Size() == r.main.Size() && now.ModTime().Equal(r.main.ModTime())
}

func (r *Reader) Close() error { return r.db.Close() }

// Usage has no account identity. An unpriced call is not a zero-cost call.
type Usage struct {
	Day, Model, Lane                                string
	Calls, TokensIn, TokensOut, CacheRead, Unpriced int64
	USD                                             float64
}

const dailySQL = `SELECT day, model, lane, calls, tokens_in, tokens_out, cache_read, unpriced, usd
FROM usage_daily_rollups
WHERE day >= ? AND day < ?
ORDER BY day, model, lane`

// DailyUsage returns schema 002 rollups in the half-open ISO day range [from, until).
func (r *Reader) DailyUsage(ctx context.Context, from, until string) ([]Usage, error) {
	ctx, cancel := context.WithTimeout(ctx, readTimeout)
	defer cancel()
	if !r.unchanged() {
		return nil, errUnsafe
	}
	rows, err := r.db.QueryContext(ctx, dailySQL, from, until)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var result []Usage
	for rows.Next() {
		var u Usage
		if err := rows.Scan(&u.Day, &u.Model, &u.Lane, &u.Calls, &u.TokensIn, &u.TokensOut, &u.CacheRead, &u.Unpriced, &u.USD); err != nil {
			return nil, err
		}
		result = append(result, u)
	}
	if err := rows.Err(); err != nil {
		return nil, err
	}
	if !r.unchanged() {
		return nil, errUnsafe
	}
	return result, nil
}
