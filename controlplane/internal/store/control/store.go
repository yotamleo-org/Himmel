// Package control owns the station control database and its trust boundary.
package control

import (
	"database/sql"
	_ "embed"
	"errors"
	"fmt"
	"net/url"
	"os"
	"path/filepath"
	"sync/atomic"

	_ "modernc.org/sqlite"
)

//go:embed schema.sql
var schema string

var authority = []string{"providers", "provider_accounts", "account_credentials", "quota_banks", "quota_policy", "quota_caps", "quota_estimates", "quota_overrides", "route_policies", "route_steps"}

type Store struct {
	dir, station   string
	readDSN        string
	pin            func() (Pin, error)
	reader, writer *sql.DB
	highest        atomic.Int64
	prefix         atomic.Pointer[verifiedPrefix]
}

type Tx struct {
	*sql.Tx
	store *Store
	pin   Pin
}

// OpenStation locates the X1 store and always uses the onboarding pin.
func OpenStation(station string) (*Store, error) {
	home, err := os.UserHomeDir()
	if err != nil {
		return nil, err
	}
	return Open(filepath.Join(home, ".himmel", "state", "control"), station, nil)
}

// Open uses the SECURE pin by default. Offline callers can supply a fixture pin.
func Open(dir, station string, pin func() (Pin, error)) (*Store, error) {
	if station == "" || !filepath.IsAbs(dir) {
		return nil, errors.New("need station and absolute control directory")
	}
	if pin == nil {
		pin = SystemPin
	}
	if err := os.MkdirAll(dir, 0700); err != nil {
		return nil, err
	}
	path := url.URL{Scheme: "file", Path: filepath.Join(dir, "control.db")}
	dsn := path.String() + "?_pragma=busy_timeout(5000)&_pragma=foreign_keys(1)&_pragma=trusted_schema(0)"
	w, err := sql.Open("sqlite", dsn+"&_txlock=immediate")
	if err != nil {
		return nil, err
	}
	if err = migrate(w); err != nil {
		w.Close()
		return nil, err
	}
	readDSN := dsn + "&mode=ro&_pragma=query_only(1)"
	r, err := sql.Open("sqlite", readDSN)
	if err != nil {
		w.Close()
		return nil, err
	}
	return &Store{dir: dir, station: station, readDSN: readDSN, pin: pin, reader: r, writer: w}, nil
}

func migrate(db *sql.DB) error {
	if _, err := db.Exec("PRAGMA journal_mode=WAL"); err != nil {
		return err
	}
	tx, err := db.Begin()
	if err != nil {
		return err
	}
	defer tx.Rollback()
	var version int
	if err = tx.QueryRow("PRAGMA user_version").Scan(&version); err != nil {
		return err
	}
	switch version {
	case 0:
		if _, err = tx.Exec(schema + "\nPRAGMA user_version=1;"); err != nil {
			return err
		}
	case 1:
	default:
		return fmt.Errorf("unknown control schema %d", version)
	}
	return tx.Commit()
}

func (s *Store) Close() error   { return errors.Join(s.reader.Close(), s.writer.Close()) }
func (s *Store) Highest() int64 { return s.highest.Load() }

func (s *Store) begin(db *sql.DB) (*Tx, error) {
	t, err := db.Begin()
	if err != nil {
		return nil, err
	}
	return &Tx{Tx: t, store: s}, nil
}
func (s *Store) Read() (*Tx, error)      { return s.begin(s.reader) }
func (s *Store) Immediate() (*Tx, error) { return s.begin(s.writer) }

// The schema is also the allowlist for write columns. Reject altered tables,
// triggers and indexes before using any metadata from a station database.
func layout(tx *sql.Tx) (string, error) {
	var s string
	err := tx.QueryRow("SELECT group_concat(sql, char(10) ORDER BY name) FROM sqlite_schema WHERE sql IS NOT NULL AND name NOT GLOB 'sqlite_*'").Scan(&s)
	return s, err
}

func scratch() (*sql.DB, *sql.Tx, error) {
	db, err := sql.Open("sqlite", ":memory:")
	if err != nil {
		return nil, nil, err
	}
	db.SetMaxOpenConns(1)
	if _, err = db.Exec("PRAGMA foreign_keys=ON;" + schema); err != nil {
		db.Close()
		return nil, nil, err
	}
	tx, err := db.Begin()
	if err != nil {
		db.Close()
		return nil, nil, err
	}
	return db, tx, nil
}
