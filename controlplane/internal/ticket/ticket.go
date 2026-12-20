// Package ticket makes the one Jira create of A.6 P6: at most one per confirmed
// prompt digest, until the operator authorizes one more attempt. The private
// send record (P6a), never the memory file, decides whether a create may have
// been sent. Frontmatter hand-off state (P7) belongs to the caller.
package ticket

import (
	"context"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"syscall"
	"time"
)

var (
	ErrForbidden = errors.New("ticket: operator authority required")
	ErrStale     = errors.New("ticket: stale preview")
	ErrUnsafe    = errors.New("ticket: safety scan refused")
	// ErrPending means a ticket may already exist; see the returned record.
	ErrPending = errors.New("ticket: a create is pending")
	// ErrPreSend means the CLI proved that it sent nothing.
	ErrPreSend  = errors.New("ticket: nothing was sent")
	ErrNoRecord = errors.New("ticket: no send record")
)

const (
	StateSending    = "sending"
	StateUnresolved = "unresolved"
	StateTicket     = "ticket"
)

// Record is the durable per-digest send evidence. Attempt 0 with no SentAt is a
// ticket adopted by search: nothing was sent from here.
type Record struct {
	PromptDigest string `json:"prompt_digest"`
	MemoryID     string `json:"memory_id"`
	BodySHA256   string `json:"body_sha256"`
	Attempt      int    `json:"attempt"`
	State        string `json:"state"`
	Ticket       string `json:"ticket"`
	SentAt       string `json:"sent_at"`
}

// Preview is a fresh render of the current memory file.
type Preview struct {
	MemoryID     string
	Prompt       string
	PromptDigest string
	Title, Body  string
	Sector       string // optional; passed to the CLI as --sector
}

// Render re-renders from the current file on every call.
type Render func(context.Context) (Preview, error)

// Service files tickets. A nil field refuses every request that needs it.
type Service struct {
	Dir       string // send records; see DefaultDir
	Authorize func(context.Context) error
	Scan      func(string) error
	Jira      Runner
}

// DefaultDir is outside every memory folder.
func DefaultDir() (string, error) {
	home, err := os.UserHomeDir()
	return filepath.Join(home, ".himmel", "state", "memory", "guardrail-sends"), err
}

var digestShape = regexp.MustCompile(`^[0-9a-f]{64}$`)

// lock takes the digest's file lock, which also holds off a second process: a
// record still sending then has no job anywhere.
func (s *Service) lock(digest string) (func(), error) {
	if err := os.MkdirAll(s.Dir, 0o700); err != nil {
		return nil, err
	}
	f, err := os.OpenFile(filepath.Join(s.Dir, digest+".lock"), os.O_CREATE|os.O_RDWR, 0o600)
	if err != nil {
		return nil, err
	}
	for {
		err = syscall.Flock(int(f.Fd()), syscall.LOCK_EX)
		if !errors.Is(err, syscall.EINTR) {
			break
		}
	}
	if err != nil {
		f.Close()
		return nil, err
	}
	return func() { f.Close() }, nil // closing releases the lock
}

// begin checks authority and takes the digest lock. The returned context
// ignores the request's cancellation: the job, not the request, owns the lock.
func (s *Service) begin(ctx context.Context, digest string) (context.Context, func(), error) {
	if s.Authorize == nil || s.Jira == nil || s.Dir == "" {
		return nil, nil, ErrForbidden
	}
	if err := s.Authorize(ctx); err != nil {
		return nil, nil, fmt.Errorf("%w: %v", ErrForbidden, err)
	}
	if !digestShape.MatchString(digest) {
		return nil, nil, ErrStale
	}
	unlock, err := s.lock(digest)
	if err != nil {
		return nil, nil, err
	}
	return context.WithoutCancel(ctx), unlock, nil
}

// Confirm creates the ticket for a previewed digest, or returns the one that
// already exists.
func (s *Service) Confirm(ctx context.Context, digest string, render Render) (Record, error) {
	ctx, unlock, err := s.begin(ctx, digest)
	if err != nil {
		return Record{}, err
	}
	defer unlock()

	rec, err := s.load(digest)
	switch {
	case err == nil && rec.State == StateTicket:
		return rec, nil
	case err == nil:
		return rec, ErrPending
	case !errors.Is(err, ErrNoRecord):
		return Record{}, err
	}
	p, err := s.preview(ctx, digest, render)
	if err != nil {
		return Record{}, err
	}
	key, err := s.search(ctx, digest)
	if err != nil {
		return Record{}, fmt.Errorf("%w: search: %v", ErrPreSend, err)
	}
	rec = Record{PromptDigest: digest, MemoryID: p.MemoryID, BodySHA256: fmt.Sprintf("%x", sha256.Sum256([]byte(p.Body)))}
	if key != "" {
		rec.State, rec.Ticket = StateTicket, key
		return rec, s.save(rec, false)
	}
	rec.State, rec.Attempt, rec.SentAt = StateSending, 1, time.Now().UTC().Format(time.RFC3339)
	if err := s.save(rec, false); err != nil {
		return Record{}, err
	}
	return s.send(ctx, rec, p)
}

// Reconcile searches again for an uncertain create. It never creates.
func (s *Service) Reconcile(ctx context.Context, digest string) (Record, error) {
	ctx, unlock, err := s.begin(ctx, digest)
	if err != nil {
		return Record{}, err
	}
	defer unlock()

	rec, err := s.load(digest)
	if err != nil || rec.State == StateTicket {
		return rec, err
	}
	key, err := s.search(ctx, digest)
	if err != nil {
		return rec, fmt.Errorf("%w: search: %v", ErrPending, err)
	}
	if key == "" {
		return rec, ErrPending
	}
	rec.State, rec.Ticket = StateTicket, key
	return rec, s.save(rec, true)
}

// CreateAnyway is the operator's retry of an unresolved create. attempt must be
// the record's current one, so each press authorizes at most one create.
func (s *Service) CreateAnyway(ctx context.Context, digest string, attempt int, render Render) (Record, error) {
	ctx, unlock, err := s.begin(ctx, digest)
	if err != nil {
		return Record{}, err
	}
	defer unlock()

	rec, err := s.load(digest)
	if err != nil {
		return rec, err
	}
	if rec.State != StateUnresolved || rec.Attempt != attempt {
		return rec, ErrPending
	}
	p, err := s.preview(ctx, digest, render)
	if err != nil {
		return rec, err
	}
	rec.State, rec.Attempt, rec.SentAt = StateSending, attempt+1, time.Now().UTC().Format(time.RFC3339)
	if err := s.save(rec, true); err != nil {
		return rec, err
	}
	return s.send(ctx, rec, p)
}

// preview re-renders and scans. Every refusal here happens before any send.
func (s *Service) preview(ctx context.Context, digest string, render Render) (Preview, error) {
	if render == nil || s.Scan == nil {
		return Preview{}, ErrUnsafe
	}
	p, err := render(ctx)
	if err != nil {
		return Preview{}, fmt.Errorf("%w: render: %w", ErrUnsafe, err)
	}
	if p.PromptDigest != digest || fmt.Sprintf("%x", sha256.Sum256([]byte(p.Prompt))) != digest {
		return Preview{}, ErrStale
	}
	// Without this line a lost reply could never be reconciled.
	if !hasDigestLine(p.Body, digest) {
		return Preview{}, fmt.Errorf("%w: body lacks the prompt digest", ErrUnsafe)
	}
	for _, text := range []string{p.Prompt, p.Title, p.Body, p.Sector} {
		if err := s.Scan(text); err != nil {
			return Preview{}, fmt.Errorf("%w: %w", ErrUnsafe, err)
		}
	}
	return p, nil
}

// send makes the single create call for a record already saved as sending.
func (s *Service) send(ctx context.Context, rec Record, p Preview) (Record, error) {
	key, err := s.create(ctx, p)
	if err == nil {
		rec.State, rec.Ticket = StateTicket, key
		// If this write fails the record stays sending, so no second create
		// follows; the key still reaches the caller.
		return rec, s.save(rec, true)
	}
	if errors.Is(err, ErrPreSend) && rec.Attempt == 1 {
		if rmErr := os.Remove(s.path(rec.PromptDigest)); rmErr == nil {
			return Record{}, err
		}
	}
	// A retry's pre-send failure says nothing about earlier attempts.
	rec.State = StateUnresolved
	if saveErr := s.save(rec, true); saveErr != nil {
		err = errors.Join(err, saveErr)
	}
	if errors.Is(err, ErrPreSend) {
		return rec, err
	}
	return rec, fmt.Errorf("%w: %v", ErrPending, err)
}

func (s *Service) path(digest string) string { return filepath.Join(s.Dir, digest+".json") }

// load reads a record under the digest lock. A record still sending has no job,
// because this caller holds the lock, so it is rewritten as unresolved. An
// unreadable record refuses: it may stand for a sent create.
func (s *Service) load(digest string) (Record, error) {
	data, err := os.ReadFile(s.path(digest))
	if errors.Is(err, fs.ErrNotExist) {
		return Record{}, ErrNoRecord
	}
	if err != nil {
		return Record{}, err
	}
	var rec Record
	if err := json.Unmarshal(data, &rec); err != nil {
		return Record{}, fmt.Errorf("ticket: corrupt send record: %w", err)
	}
	valid := rec.State == StateSending || rec.State == StateUnresolved || (rec.State == StateTicket && rec.Ticket != "")
	if rec.PromptDigest != digest || !valid {
		return Record{}, errors.New("ticket: corrupt send record")
	}
	if rec.State == StateSending {
		rec.State = StateUnresolved
		return rec, s.save(rec, true)
	}
	return rec, nil
}

// save writes a whole record, mode 0600, and syncs it and its directory.
// Without replace it is an exclusive create: an existing record is an error.
func (s *Service) save(rec Record, replace bool) error {
	data, err := json.Marshal(rec)
	if err != nil {
		return err
	}
	if err := os.MkdirAll(s.Dir, 0o700); err != nil {
		return err
	}
	f, err := os.CreateTemp(s.Dir, ".send-*") // CreateTemp uses mode 0600
	if err != nil {
		return err
	}
	defer os.Remove(f.Name())
	_, err = f.Write(data)
	if err = errors.Join(err, f.Chmod(0o600), f.Sync(), f.Close()); err != nil {
		return err
	}
	if replace {
		err = os.Rename(f.Name(), s.path(rec.PromptDigest))
	} else {
		err = os.Link(f.Name(), s.path(rec.PromptDigest))
	}
	if err != nil {
		return err
	}
	dir, err := os.Open(s.Dir)
	if err != nil {
		return err
	}
	return errors.Join(dir.Sync(), dir.Close())
}

// hasDigestLine accepts a digest followed by a non-hex byte: the CLI's
// markdown conversion joins soft-wrapped lines with spaces.
func hasDigestLine(body, digest string) bool {
	parts := strings.Split(body, "prompt_digest: "+digest)
	return slices.ContainsFunc(parts[1:], func(after string) bool {
		return after == "" || !strings.ContainsRune("0123456789abcdef", rune(after[0]))
	})
}
