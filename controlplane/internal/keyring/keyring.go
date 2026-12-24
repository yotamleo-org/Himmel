// Package keyring stores immutable, versioned API keys under service himmel.
// Only the signed account row selects an active version (C.3).
package keyring

import (
	"bytes"
	"context"
	"crypto/sha256"
	"errors"
	"fmt"
	"regexp"
	"runtime"
	"sync"
)

var (
	ErrInvalid     = errors.New("invalid keyring item or key")
	ErrLocked      = errors.New("auth_locked")
	ErrUnavailable = errors.New("keyring unavailable")
	ErrMissing     = errors.New("keyring item missing")
	ErrExists      = errors.New("keyring version already staged")
	ErrMismatch    = errors.New("auth_fingerprint_mismatch")
)

type Item struct {
	Provider, Account string
	Version           int64
}

// Restrict both path segments to single, unquoted security -i tokens.
var segment = regexp.MustCompile(`^[a-zA-Z0-9_][a-zA-Z0-9_.:-]*$`)

func (i Item) Name() (string, error) {
	if i.Version < 1 || !segment.MatchString(i.Provider) || !segment.MatchString(i.Account) {
		return "", ErrInvalid
	}
	return fmt.Sprintf("provider/%s/%s/api_key@v%d", i.Provider, i.Account, i.Version), nil
}

type Fingerprint [sha256.Size]byte

// Active is an opaque reference, never a cached secret.
type Active struct {
	item        Item
	fingerprint Fingerprint
}

type Ring struct {
	platform string
	run      executor
}

func New() *Ring { return &Ring{runtime.GOOS, execute} }

// secret-tool store replaces existing values. Serialize the existence check
// and write across Ring instances. The authority must serialize version
// allocation across processes as part of the signed write protocol.
var mutations sync.Mutex

// Stage creates a new item without changing the active version. API keys
// must be printable ASCII because security -w hexifies nonprintable data.
func (r *Ring) Stage(ctx context.Context, item Item, key []byte) (Fingerprint, error) {
	name, err := item.Name()
	if err != nil || len(key) == 0 || bytes.IndexFunc(key, func(c rune) bool { return c < ' ' || c > '~' }) >= 0 {
		return Fingerprint{}, ErrInvalid
	}
	mutations.Lock()
	defer mutations.Unlock()
	switch _, err := r.command(ctx, lookup, name, nil); err {
	case ErrMissing:
	case nil:
		return Fingerprint{}, ErrExists
	default:
		return Fingerprint{}, err
	}
	if _, err := r.command(ctx, store, name, key); err != nil {
		return Fingerprint{}, err
	}
	return sha256.Sum256(key), nil
}

// Activate binds the exact item and fingerprint from a verified row. The
// caller owns verification and deletes the old item only after commit.
func (r *Ring) Activate(ctx context.Context, item Item, verified Fingerprint) (Active, error) {
	a := Active{item, verified}
	key, err := r.Read(ctx, a)
	if err != nil {
		return Active{}, err
	}
	clear(key)
	return a, nil
}

// Read checks the fingerprint again on every use, including after rotation.
func (r *Ring) Read(ctx context.Context, a Active) ([]byte, error) {
	name, err := a.item.Name()
	if err != nil {
		return nil, err
	}
	key, err := r.command(ctx, lookup, name, nil)
	if err != nil {
		return nil, err
	}
	if sha256.Sum256(key) != a.fingerprint {
		return nil, ErrMismatch
	}
	return key, nil
}

// Delete targets exactly one retired or abandoned version.
func (r *Ring) Delete(ctx context.Context, item Item) error {
	name, err := item.Name()
	if err != nil {
		return err
	}
	mutations.Lock()
	defer mutations.Unlock()
	if _, err = r.command(ctx, remove, name, nil); err == ErrMissing {
		return nil
	}
	return err
}
