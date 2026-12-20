// Package sign implements the two server-side step-up calls. No password or
// private key is retained in a challenge.
package sign

import (
	"crypto/ed25519"
	"crypto/rand"
	"crypto/sha256"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"maps"
	"os"
	"slices"
	"strings"
	"sync"
	"time"

	"filippo.io/age"
	"himmel/controlplane/internal/store/control"
)

var ErrPassword = errors.New("bad_password")

// KeyFile reads a password-encrypted age file containing a raw Ed25519 seed.
// SECURE owns provisioning. The envelope is isolated here pending O1.
func KeyFile(path string) func([]byte) (ed25519.PrivateKey, error) {
	return func(password []byte) (ed25519.PrivateKey, error) {
		file, err := os.Open(path)
		if err != nil {
			return nil, err
		}
		defer file.Close()
		identity, err := age.NewScryptIdentity(string(password))
		if err != nil {
			return nil, ErrPassword
		}
		plain, err := age.Decrypt(file, identity)
		if err != nil {
			return nil, ErrPassword
		}
		var seed [ed25519.SeedSize + 1]byte
		defer clear(seed[:])
		if n, err := io.ReadFull(plain, seed[:]); n != ed25519.SeedSize || err != io.ErrUnexpectedEOF {
			return nil, ErrPassword
		}
		return ed25519.NewKeyFromSeed(seed[:ed25519.SeedSize]), nil
	}
}

type Challenge struct {
	ID      string `json:"challenge_id"`
	Summary string `json:"summary"`
	Digest  string `json:"digest"`
	Base    int64  `json:"base_head_seq"`
}
type pending struct {
	kind    string
	payload []byte
	base    int64
	expires time.Time
}
type Service struct {
	store   *control.Store
	decrypt func([]byte) (ed25519.PrivateKey, error)
	// Resolve protected slots against the effective candidate and routing catalog.
	slots   func(*sql.Tx) ([]Slot, error)
	now     func() time.Time
	mu      sync.Mutex
	pending map[string]pending
}

func New(s *control.Store, decrypt func([]byte) (ed25519.PrivateKey, error), slots func(*sql.Tx) ([]Slot, error)) *Service {
	return &Service{store: s, decrypt: decrypt, slots: slots, now: time.Now, pending: map[string]pending{}}
}

func (s *Service) Challenge(kind string, writes []control.Write) (Challenge, error) {
	tx, err := s.store.Read()
	if err != nil {
		return Challenge{}, err
	}
	defer tx.Rollback()
	base, payload, err := control.Preview(tx, kind, writes, func(candidate *sql.Tx) error {
		if err := shape(kind, writes); err != nil {
			return err
		}
		return s.validate(candidate, kind)
	})
	if err != nil {
		return Challenge{}, err
	}
	summary, err := describe(payload)
	if err != nil {
		return Challenge{}, err
	}
	c := Challenge{rand.Text(), summary, fmt.Sprintf("%x", sha256.Sum256(payload)), base.Seq}
	s.mu.Lock()
	defer s.mu.Unlock()
	now := s.now()
	for id, p := range s.pending {
		if !now.Before(p.expires) {
			delete(s.pending, id)
		}
	}
	s.pending[c.ID] = pending{kind, payload, c.Base, now.Add(120 * time.Second)}
	return c, nil
}

// Render the same frozen bytes that are sent to the signer. Quote text so
// a label cannot inject an extra instruction into the operator's preview.
func describe(payload []byte) (string, error) {
	var p struct {
		Writes []struct {
			Table, Op string
			Key, Row  map[string]json.RawMessage
		}
	}
	if err := json.Unmarshal(payload, &p); err != nil {
		return "", err
	}
	var lines []string
	for _, w := range p.Writes {
		verb, fields := "Set", w.Row
		if w.Op == "delete" {
			verb, fields = "Delete", w.Key
		}
		var details []string
		for _, c := range slices.Sorted(maps.Keys(fields)) {
			if c != "event_id" {
				details = append(details, strings.ReplaceAll(c, "_", " ")+" = "+string(fields[c]))
			}
		}
		lines = append(lines, fmt.Sprintf("%s %s (%s).", verb, strings.ReplaceAll(w.Table, "_", " "), strings.Join(details, ", ")))
	}
	return strings.Join(lines, "\n"), nil
}

func (s *Service) Sign(id string, password []byte) (control.Head, error) {
	defer clear(password)
	s.mu.Lock()
	p, ok := s.pending[id]
	delete(s.pending, id)
	s.mu.Unlock()
	if !ok {
		return control.Head{}, control.ErrConflict
	}
	tx, err := s.store.Immediate()
	if err != nil {
		return control.Head{}, err
	}
	defer tx.Rollback()
	var h control.Head
	if p.kind == control.Bootstrap {
		h, err = control.Genesis(tx)
	} else {
		h, err = control.Verify(tx)
	}
	if err != nil {
		return control.Head{}, err
	}
	now := s.now()
	if !now.Before(p.expires) || h.Seq != p.base {
		return control.Head{}, control.ErrConflict
	}
	key, err := s.decrypt(password)
	if err != nil {
		clear(key)
		return control.Head{}, err
	}
	return control.Commit(tx, h, p.kind, p.payload, key, now.Unix())
}

func (s *Service) Verify(replay, repair bool) (control.Head, error) {
	begin := s.store.Read
	if repair {
		begin = s.store.Immediate
	}
	tx, err := begin()
	if err != nil {
		return control.Head{}, err
	}
	defer tx.Rollback()
	if !replay && !repair {
		return control.Verify(tx)
	}
	h, err := control.Replay(tx, repair)
	if err == nil && repair {
		err = tx.Commit()
	}
	return h, err
}
