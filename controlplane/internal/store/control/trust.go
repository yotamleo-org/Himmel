package control

import (
	"crypto/ed25519"
	"crypto/sha256"
	"database/sql"
	"encoding/base64"
	"encoding/hex"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
	"syscall"
)

type Pin struct {
	Current string
	Keys    map[string]ed25519.PublicKey
}

func KeyID(key ed25519.PublicKey) string {
	sum := sha256.Sum256(key)
	return hex.EncodeToString(sum[:8])
}

func SystemPin() (Pin, error) {
	path := "/etc/himmel/approval.pub"
	if runtime.GOOS == "darwin" {
		path = "/Library/Application Support/himmel/approval.pub"
	}
	return ReadPin(path)
}

func ReadPin(path string) (Pin, error) {
	if !filepath.IsAbs(path) || filepath.Clean(path) != path {
		return Pin{}, errors.New("invalid pin path")
	}
	for p := path; ; p = filepath.Dir(p) {
		info, err := os.Lstat(p)
		if err != nil {
			return Pin{}, err
		}
		if info.Sys().(*syscall.Stat_t).Uid != 0 || info.Mode()&0022 != 0 || (p == path && !info.Mode().IsRegular()) || (p != path && !info.IsDir()) {
			return Pin{}, fmt.Errorf("unsafe pin path %s", p)
		}
		if p == "/" {
			break
		}
	}
	data, err := os.ReadFile(path)
	if err != nil {
		return Pin{}, err
	}
	return parsePin(string(data))
}

func parsePin(data string) (Pin, error) {
	pin := Pin{Keys: map[string]ed25519.PublicKey{}}
	for _, line := range strings.Split(strings.TrimSuffix(data, "\n"), "\n") {
		f := strings.Fields(line)
		if len(f) != 3 || f[0] != "ed25519" {
			return Pin{}, errors.New("invalid pin")
		}
		key, err := base64.RawURLEncoding.Strict().DecodeString(f[2])
		if err != nil || len(key) != ed25519.PublicKeySize || KeyID(key) != f[1] || pin.Keys[f[1]] != nil {
			return Pin{}, errors.New("invalid pin key")
		}
		if pin.Current == "" {
			pin.Current = f[1]
		}
		pin.Keys[f[1]] = key
	}
	return pin, nil
}

var ErrEmptied = errors.New("control.emptied-after-enrollment")

// liveHead reads the signed head through a new connection: a pooled one can
// still hold a database file that has since been replaced.
func (s *Store) liveHead() (int64, error) {
	db, err := sql.Open("sqlite", s.readDSN)
	if err != nil {
		return 0, err
	}
	defer db.Close()
	h, sig, err := scanHead(db.QueryRow(headQuery))
	if err != nil {
		return 0, err
	}
	pin, err := s.pin()
	if err != nil {
		return 0, err
	}
	if h.Station != s.station || !pin.valid(h.Key, h.message(), sig) {
		return 0, errors.New("invalid signed head")
	}
	return h.Seq, nil
}

// Serialize the compare-and-raise across processes, including across renames.
// A zero candidate is a genesis precondition check and never creates a mark.
func (s *Store) mark(seq int64, raise bool) error {
	dir, err := os.Open(s.dir)
	if err != nil {
		return err
	}
	defer dir.Close()
	if err = syscall.Flock(int(dir.Fd()), syscall.LOCK_EX); err != nil {
		return err
	}
	path := filepath.Join(s.dir, "head.hw")
	var prior int64
	info, err := os.Lstat(path)
	if err == nil {
		if !info.Mode().IsRegular() {
			return errors.New("invalid high-water file")
		}
		data, err := os.ReadFile(path)
		if err != nil {
			return err
		}
		prior, err = strconv.ParseInt(strings.TrimSpace(string(data)), 10, 64)
		if err != nil || prior < 1 {
			return errors.New("invalid high-water mark")
		}
	} else if !os.IsNotExist(err) {
		return err
	} else if seq > 1 {
		return errors.New("missing high-water mark")
	}
	if seq == 0 && (prior > 0 || s.Highest() > 0) {
		return ErrEmptied
	}
	if floor := max(prior, s.Highest()); seq < floor {
		// A WAL snapshot can predate a concurrent commit. It is stale, not
		// rolled back, only if the live database still reaches the floor. A
		// stale snapshot never lowers the mark.
		live, err := s.liveHead()
		if err != nil {
			return fmt.Errorf("control rollback: %w", err)
		}
		if live < floor {
			return errors.New("control rollback")
		}
		return nil
	}
	if !raise {
		return nil
	}
	s.highest.Store(seq)
	if prior == seq {
		return nil
	}
	f, err := os.CreateTemp(s.dir, ".head-*")
	if err != nil {
		return err
	}
	defer os.Remove(f.Name())
	_, err = fmt.Fprintln(f, seq)
	if err == nil {
		err = f.Sync()
	}
	if err = errors.Join(err, f.Close()); err != nil {
		return err
	}
	if err = os.Rename(f.Name(), path); err != nil {
		return err
	}
	return dir.Sync()
}
