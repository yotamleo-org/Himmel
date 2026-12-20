package control

import (
	"bytes"
	"crypto/ed25519"
	"crypto/sha256"
	"database/sql"
	"encoding/binary"
	"errors"
	"fmt"
)

var (
	ErrLocked      = errors.New("locked")
	ErrConflict    = errors.New("conflict")
	ErrKeyMismatch = errors.New("key_mismatch")
	ErrState       = errors.New("control state digest mismatch")
)

const Bootstrap = "inventory.bootstrap"

type Head struct {
	Seq, Last    int64
	Chain, State []byte
	Station, Key string
}
type event struct {
	id                  int64
	kind                string
	payload, prev, hash []byte
	key                 string
	sig                 []byte
	at                  int64
}

func (h Head) message() []byte {
	var b bytes.Buffer
	b.WriteString("himmel-control-head-v1\x00")
	b.Write(binary.BigEndian.AppendUint64(nil, uint64(h.Seq)))
	b.Write(binary.BigEndian.AppendUint64(nil, uint64(h.Last)))
	field(&b, 'B', h.Chain)
	field(&b, 'B', h.State)
	field(&b, 'S', []byte(h.Station))
	field(&b, 'S', []byte(h.Key))
	return b.Bytes()
}
func (e event) sum() []byte {
	h := sha256.New()
	h.Write([]byte("himmel-control-event-v1\x00"))
	h.Write(binary.BigEndian.AppendUint64(nil, uint64(e.id)))
	field(h, 'S', []byte(e.kind))
	field(h, 'B', e.payload)
	field(h, 'B', e.prev)
	field(h, 'S', []byte(e.key))
	h.Write(binary.BigEndian.AppendUint64(nil, uint64(e.at)))
	return h.Sum(nil)
}
func (e event) insert(tx *sql.Tx) error {
	_, err := tx.Exec("INSERT INTO events VALUES(?,?,?,?,?,?,?,?)", e.id, e.kind, e.payload, e.prev, e.hash, e.key, e.sig, e.at)
	return err
}
func (e event) materialize(tx *sql.Tx) error {
	if err := e.insert(tx); err != nil {
		return err
	}
	return apply(tx, e.payload)
}

func (p Pin) valid(id string, msg, sig []byte) bool {
	k := p.Keys[id]
	return len(k) == ed25519.PublicKeySize && KeyID(k) == id && ed25519.Verify(k, msg, sig)
}

func (tx *Tx) loadPin() (Pin, error) {
	if err := checkLayout(tx.Tx); err != nil {
		return Pin{}, err
	}
	p, err := tx.store.pin()
	if err != nil {
		return Pin{}, err
	}
	if k := p.Keys[p.Current]; len(k) != ed25519.PublicKeySize || KeyID(k) != p.Current {
		return Pin{}, errors.New("invalid current key")
	}
	tx.pin = p
	return p, nil
}

// Genesis is only selected by an explicit inventory request, never a failed Verify.
func Genesis(tx *Tx) (Head, error) {
	if _, err := tx.loadPin(); err != nil {
		return Head{}, errors.Join(ErrLocked, err)
	}
	for _, name := range append([]string{"control_heads", "events"}, authority...) {
		var present bool
		if err := tx.QueryRow("SELECT EXISTS(SELECT 1 FROM " + name + ")").Scan(&present); err != nil {
			return Head{}, errors.Join(ErrLocked, err)
		}
		if present {
			return Head{}, ErrConflict
		}
	}
	if err := tx.store.mark(0, false); err != nil {
		return Head{}, errors.Join(ErrLocked, err)
	}
	return Head{Station: tx.store.station, Chain: make([]byte, 32)}, nil
}

const headQuery = "SELECT seq,last_event_id,chain_hash,state_digest,station_id,key_id,sig FROM control_heads ORDER BY seq DESC LIMIT 1"

func scanHead(row *sql.Row) (h Head, sig []byte, err error) {
	err = row.Scan(&h.Seq, &h.Last, &h.Chain, &h.State, &h.Station, &h.Key, &sig)
	return h, sig, err
}

// Verify runs in the caller's snapshot. Replay and repair share all trust
// checks with ordinary readers. Only a state mismatch can enter repair.
func Verify(tx *Tx) (Head, error) { return verify(tx, nil, false) }

func verify(tx *Tx, replay *sql.Tx, repair bool) (Head, error) {
	h, err := verifySnapshot(tx, replay, repair)
	if err != nil {
		return Head{}, errors.Join(ErrLocked, err)
	}
	return h, nil
}

func verifySnapshot(tx *Tx, replay *sql.Tx, repair bool) (Head, error) {
	pin, err := tx.loadPin()
	if err != nil {
		return Head{}, err
	}
	h, sig, err := scanHead(tx.QueryRow(headQuery))
	if errors.Is(err, sql.ErrNoRows) {
		if err = tx.store.mark(0, false); err != nil {
			return h, err
		}
		return h, errors.New("no signed head")
	}
	if err != nil {
		return h, err
	}
	if h.Station != tx.store.station || h.Seq < 1 || !pin.valid(h.Key, h.message(), sig) {
		return h, errors.New("invalid signed head")
	}
	if err = tx.store.mark(h.Seq, false); err != nil {
		return h, err
	}
	if err = verifyEvents(tx, h, pin, replay); err != nil {
		return h, err
	}
	if replay != nil {
		if err = compare(replay, h); err != nil {
			return h, fmt.Errorf("replay: %w", err)
		}
	}
	err = compare(tx.Tx, h)
	if repair && errors.Is(err, ErrState) {
		if err = restore(tx.Tx, replay); err == nil {
			err = compare(tx.Tx, h)
		}
	}
	if err != nil {
		return h, err
	}
	return h, tx.store.mark(h.Seq, true)
}

func compare(tx *sql.Tx, h Head) error {
	sum, err := digest(tx)
	if err != nil {
		return err
	}
	if !bytes.Equal(sum, h.State) {
		return ErrState
	}
	return nil
}

// Only long-lived serve instances opt into the prefix cache. Re-read and
// hash even cached rows so edits under an unchanged signed head still lock.
// A CLI instance verifies every signature, as does independent replay.
type verifiedPrefix struct {
	seq    int64
	chain  []byte
	proofs [][sha256.Size]byte
}

func (s *Store) EnableServeCache() {
	s.prefix.CompareAndSwap(nil, &verifiedPrefix{})
}

func (e event) proof(key ed25519.PublicKey) [sha256.Size]byte {
	h := sha256.New()
	field(h, 'K', key)
	field(h, 'B', e.hash)
	field(h, 'S', e.sig)
	var proof [sha256.Size]byte
	h.Sum(proof[:0])
	return proof
}

func verifyEvents(tx *Tx, h Head, pin Pin, replay *sql.Tx) error {
	rows, err := tx.Query("SELECT id,kind,payload,prev_hash,hash,key_id,sig,created_at FROM events ORDER BY id")
	if err != nil {
		return err
	}
	defer rows.Close()
	cached := tx.store.prefix.Load()
	var proofs [][sha256.Size]byte
	var last int64
	prev := make([]byte, 32)
	for rows.Next() {
		var e event
		if err = rows.Scan(&e.id, &e.kind, &e.payload, &e.prev, &e.hash, &e.key, &e.sig, &e.at); err != nil {
			return err
		}
		if e.id != last+1 || (e.id == 1) != (e.kind == Bootstrap) || !bytes.Equal(prev, e.prev) || !bytes.Equal(e.sum(), e.hash) {
			return fmt.Errorf("invalid event %d", e.id)
		}
		verified := false
		if cached != nil && replay == nil {
			proof := e.proof(pin.Keys[e.key])
			proofs = append(proofs, proof)
			verified = cached.seq <= h.Seq && (cached.seq < h.Seq || bytes.Equal(cached.chain, h.Chain)) && last < int64(len(cached.proofs)) && cached.proofs[last] == proof
		}
		if !verified && !pin.valid(e.key, e.hash, e.sig) {
			return fmt.Errorf("invalid signature on event %d", e.id)
		}
		if replay != nil {
			if err = e.materialize(replay); err != nil {
				return err
			}
		}
		prev, last = e.hash, e.id
	}
	if err = rows.Err(); err != nil {
		return err
	}
	if h.Last != last || !bytes.Equal(prev, h.Chain) || (h.Seq == 1 && last != 1) {
		return errors.New("chain does not end at head")
	}
	if cached != nil && replay == nil && h.Seq > cached.seq {
		tx.store.prefix.CompareAndSwap(cached, &verifiedPrefix{h.Seq, bytes.Clone(h.Chain), proofs})
	}
	return nil
}

// Commit signs one event per challenge. It consumes the transaction, clears
// the decrypted key before file I/O and distinguishes a post-commit failure.
func Commit(tx *Tx, base Head, kind string, payload []byte, key ed25519.PrivateKey, now int64) (Head, error) {
	defer clear(key)
	if len(key) != ed25519.PrivateKeySize || !bytes.Equal(key.Public().(ed25519.PublicKey), tx.pin.Keys[tx.pin.Current]) {
		return Head{}, ErrKeyMismatch
	}
	e := event{id: base.Last + 1, kind: kind, payload: payload, prev: base.Chain, key: tx.pin.Current, at: now}
	e.hash = e.sum()
	e.sig = ed25519.Sign(key, e.hash)
	if err := e.materialize(tx.Tx); err != nil {
		return Head{}, err
	}
	state, err := digest(tx.Tx)
	if err != nil {
		return Head{}, err
	}
	h := Head{base.Seq + 1, e.id, e.hash, state, base.Station, e.key}
	_, err = tx.Exec("INSERT INTO control_heads VALUES(?,?,?,?,?,?,?,?)", h.Seq, h.Last, h.Chain, h.State, h.Station, h.Key, ed25519.Sign(key, h.message()), now)
	if err != nil {
		return Head{}, err
	}
	if err = tx.Commit(); err != nil {
		return Head{}, err
	}
	clear(key)
	if err = tx.store.mark(h.Seq, true); err != nil {
		return h, fmt.Errorf("head %d committed, mark failed: %w", h.Seq, err)
	}
	return h, nil
}
