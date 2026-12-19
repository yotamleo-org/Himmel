package auth

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
)

// stagingEntry names a keyring item this package created. It holds no key.
type stagingEntry struct {
	Item string `json:"item"`
	At   int64  `json:"at"`
}

// StagedKey is a key change waiting for a signature.
type StagedKey struct {
	Pending   Pending
	AccountID string
	Item      string
	Version   int
}

func (s *Service) entryPath(item string) string {
	sum := sha256.Sum256([]byte(item))
	return filepath.Join(s.StagingDir, hex.EncodeToString(sum[:])+".json")
}

// usedPath is where a discarded item's record stays, so its name is never
// staged again.
func (s *Service) usedPath(item string) string {
	return strings.TrimSuffix(s.entryPath(item), ".json") + ".used"
}

// reserve records item atomically at mode 0600, failing with fs.ErrExist if the
// name was ever recorded.
func (s *Service) reserve(item string) error {
	if err := os.MkdirAll(s.StagingDir, 0o700); err != nil {
		return err
	}
	f, err := os.CreateTemp(s.StagingDir, "tmp-*") // CreateTemp makes it 0600
	if err != nil {
		return err
	}
	defer os.Remove(f.Name())
	err = json.NewEncoder(f).Encode(stagingEntry{Item: item, At: s.now().Unix()})
	if err = errors.Join(err, f.Sync(), f.Close()); err != nil {
		return err
	}
	if err := os.Link(f.Name(), s.entryPath(item)); err != nil {
		return err
	}
	// Checked after the link: discard renames the record to usedPath atomically.
	_, err = os.Lstat(s.usedPath(item))
	if errors.Is(err, fs.ErrNotExist) {
		return nil
	}
	if err == nil {
		err = fs.ErrExist
	}
	return errors.Join(err, os.Remove(s.entryPath(item)))
}

// discard deletes a keyring item and then retires its record. On failure the
// record stays, so the next sweep retries.
func (s *Service) discard(ctx context.Context, item string) error {
	if err := s.Keyring.Delete(ctx, item); err != nil {
		return fmt.Errorf("auth.staged-key-orphan %s: %w", item, err)
	}
	if err := os.Rename(s.entryPath(item), s.usedPath(item)); err != nil && !errors.Is(err, fs.ErrNotExist) {
		return err
	}
	return nil
}

// StageKey writes key as a new inactive version and returns the challenge for
// credential.api_key.set. Any failure removes what it wrote.
func (s *Service) StageKey(ctx context.Context, id string, key []byte) (StagedKey, error) {
	if s.ServeDown {
		return StagedKey{}, ErrReadOnly
	}
	a, err := s.account(ctx, id)
	if err != nil {
		return StagedKey{}, err
	}
	if a.Kind != APIKey || len(key) == 0 || strings.ContainsAny(string(key), "\x00\r\n") {
		return StagedKey{}, ErrInvalid
	}
	was := a
	version := 1
	if a.Credential != nil {
		version = a.Credential.KeyVersion + 1
	}
	var item string
	for {
		item = fmt.Sprintf("provider/%s/%s/api_key@v%d", a.ProviderID, a.ID, version)
		err = s.reserve(item)
		if errors.Is(err, fs.ErrExist) {
			version++
			continue
		}
		if err != nil {
			return StagedKey{}, fmt.Errorf("auth: staging record: %w", err)
		}
		break
	}
	if err := s.Keyring.Set(ctx, item, key); err != nil {
		return StagedKey{}, errors.Join(fmt.Errorf("auth: stage key: %w", err), s.discard(ctx, item))
	}
	a.Credential = &Credential{Access: APIKey, KeySource: SourceKeyring, KeyringItem: item,
		KeyVersion: version, Fingerprint: fingerprint(key)}
	p, err := s.challenge(ctx, Mutation{Op: "credential.api_key.set", Put: []Account{a}, Expect: []Account{was}})
	if err != nil {
		return StagedKey{}, errors.Join(err, s.discard(ctx, item))
	}
	return StagedKey{Pending: p, AccountID: a.ID, Item: item, Version: version}, nil
}

func (s *Service) named(ctx context.Context) (map[string]bool, error) {
	rows, err := s.Store.Accounts(ctx)
	if err != nil {
		return nil, err
	}
	m := map[string]bool{}
	for _, a := range rows {
		if a.Credential != nil && a.Credential.KeyringItem != "" {
			m[a.Credential.KeyringItem] = true
		}
	}
	return m, nil
}

// discardUnnamed discards item only if it has a staging record and no verified
// row names it: the name may come from the caller, and the keyring is shared.
// When the rows cannot be read it keeps the item for the sweep.
func (s *Service) discardUnnamed(ctx context.Context, item string) error {
	if _, err := os.Lstat(s.entryPath(item)); errors.Is(err, fs.ErrNotExist) {
		return nil
	} else if err != nil {
		return err
	}
	named, err := s.named(ctx)
	if err != nil {
		return err
	}
	if named[item] {
		return nil
	}
	return s.discard(ctx, item)
}

// ActivateKey commits a staged key and deletes the version it replaces. A
// failed commit leaves the old version in force and removes the staged one.
func (s *Service) ActivateKey(ctx context.Context, k StagedKey, signature []byte) error {
	if s.ServeDown {
		return ErrReadOnly
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	a, err := s.account(ctx, k.AccountID)
	if err != nil {
		return errors.Join(err, s.discardUnnamed(ctx, k.Item))
	}
	if k.Pending.Mutation.Op != "credential.api_key.set" {
		return errors.Join(ErrInvalid, s.discardUnnamed(ctx, k.Item))
	}
	old := ""
	if c := a.Credential; c != nil {
		if c.KeyVersion >= k.Version {
			return errors.Join(ErrStale, s.discardUnnamed(ctx, k.Item))
		}
		old = c.KeyringItem
	}
	put := k.Pending.Mutation.Put
	if len(put) != 1 || put[0].Credential == nil ||
		put[0].ID != k.AccountID || put[0].Credential.KeyringItem != k.Item {
		return errors.Join(ErrInvalid, s.discardUnnamed(ctx, k.Item))
	}
	got, err := s.Keyring.Get(ctx, k.Item)
	if err == nil && fingerprint(got) != put[0].Credential.Fingerprint {
		err = ErrFingerprintMismatch
	}
	if err != nil {
		return errors.Join(err, s.discardUnnamed(ctx, k.Item))
	}
	if err := s.Signer.Commit(ctx, k.Pending.Challenge.ID, k.Pending.Mutation, signature); err != nil {
		// The commit may have landed despite the error; only the rows say.
		return errors.Join(fmt.Errorf("auth: activate key: %w", err), s.discardUnnamed(ctx, k.Item))
	}
	if old != "" {
		// The key is active; a failed delete is retried by the sweep.
		_ = s.discardUnnamed(ctx, old)
	}
	return nil
}

// DeactivateKey returns the challenge that drops an account's credential.
func (s *Service) DeactivateKey(ctx context.Context, id string) (StagedKey, error) {
	if s.ServeDown {
		return StagedKey{}, ErrReadOnly
	}
	a, err := s.account(ctx, id)
	if err != nil {
		return StagedKey{}, err
	}
	if a.Kind != APIKey || a.Credential == nil {
		return StagedKey{}, ErrNoKey
	}
	item := a.Credential.KeyringItem
	was := a
	a.Credential = nil
	p, err := s.challenge(ctx, Mutation{Op: "credential.api_key.delete", Put: []Account{a}, Expect: []Account{was}})
	if err != nil {
		return StagedKey{}, err
	}
	return StagedKey{Pending: p, AccountID: id, Item: item}, nil
}

// CommitDeactivate commits the removal, then deletes the keyring item.
func (s *Service) CommitDeactivate(ctx context.Context, k StagedKey, signature []byte) error {
	if s.ServeDown {
		return ErrReadOnly
	}
	if k.Pending.Mutation.Op != "credential.api_key.delete" {
		return ErrInvalid
	}
	if err := s.Signer.Commit(ctx, k.Pending.Challenge.ID, k.Pending.Mutation, signature); err != nil {
		return fmt.Errorf("auth: deactivate key: %w", err)
	}
	if k.Item == "" {
		return nil
	}
	return s.discardUnnamed(ctx, k.Item)
}

// Sweep deletes recorded items older than orphan_sweep_s that no verified row
// names. It returns the items it could not delete (auth.staged-key-orphan).
func (s *Service) Sweep(ctx context.Context) ([]string, error) {
	if s.ServeDown {
		return nil, ErrReadOnly
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	named, err := s.named(ctx)
	if err != nil {
		return nil, err
	}
	files, err := filepath.Glob(filepath.Join(s.StagingDir, "*.json"))
	if err != nil {
		return nil, err
	}
	var orphans []string
	var errs []error
	for _, path := range files {
		var e stagingEntry
		b, err := os.ReadFile(path)
		if errors.Is(err, fs.ErrNotExist) {
			continue
		}
		if err == nil {
			err = json.Unmarshal(b, &e)
		}
		if err != nil {
			errs = append(errs, err)
			continue
		}
		if named[e.Item] || s.now().Unix()-e.At < int64(s.Rules.OrphanSweepS) {
			continue
		}
		// Read the rows again: a commit may have named the item meanwhile.
		if err := s.discardUnnamed(ctx, e.Item); err != nil {
			orphans = append(orphans, e.Item)
		}
	}
	return orphans, errors.Join(errs...)
}

// Exec is `himmel auth exec`: it starts cmd, the runner process R, with the
// verified key in R's environment only. R must drop the key before it starts
// children of its own. The caller waits on cmd.
func (s *Service) Exec(ctx context.Context, runner, id string, cmd *exec.Cmd) error {
	if !slices.Contains(s.Rules.KeyRunners, runner) {
		return ErrRunnerNotListed
	}
	a, err := s.account(ctx, id)
	if err != nil {
		return err
	}
	if a.State != Active || a.Credential == nil || a.Credential.KeySource != SourceKeyring {
		return ErrNoKey
	}
	c, err := s.Providers.Capabilities(ctx, a.ProviderID)
	if err != nil {
		return err
	}
	if c.KeyEnv == "" {
		return ErrUnsupported
	}
	key, err := s.Keyring.Get(ctx, a.Credential.KeyringItem)
	if err != nil {
		return err
	}
	if fingerprint(key) != a.Credential.Fingerprint {
		return ErrFingerprintMismatch
	}
	cmd.Env = append(cmd.Environ(), c.KeyEnv+"="+string(key)) // the last duplicate wins
	return cmd.Start()
}
