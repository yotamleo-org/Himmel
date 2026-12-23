package keyring

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"slices"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

func TestDeleteMissingSucceeds(t *testing.T) {
	r := &Ring{"darwin", func(context.Context, string, []string, []byte) ([]byte, []byte, int) {
		return nil, nil, 44
	}}
	if err := r.Delete(t.Context(), item); err != nil {
		t.Fatal(err)
	}
}

func TestToolTimeoutIsLocked(t *testing.T) {
	ctx, cancel := context.WithTimeout(t.Context(), 50*time.Millisecond)
	defer cancel()
	_, _, status := execute(ctx, "/bin/sleep", []string{"5"}, nil)
	r := &Ring{"linux", func(context.Context, string, []string, []byte) ([]byte, []byte, int) {
		return nil, nil, status
	}}
	if _, err := r.command(t.Context(), lookup, "name", nil); err != ErrLocked {
		t.Fatal(status, err)
	}
}

func TestActivateClearsKey(t *testing.T) {
	buf := []byte("fake-key")
	r := &Ring{"linux", func(context.Context, string, []string, []byte) ([]byte, []byte, int) {
		return buf, nil, 0
	}}
	if _, err := r.Activate(t.Context(), item, sha256.Sum256(buf)); err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(buf, make([]byte, len(buf))) {
		t.Fatal("key left in memory")
	}
}

var item = Item{"codex", "acct-A", 1}

func TestCommandProtocol(t *testing.T) {
	ctx := t.Context()
	const name = "provider/codex/acct-A/api_key@v1"
	const key = "  canary' \" $(dont-run); \\  "
	for _, platform := range []string{"darwin", "linux"} {
		t.Run(platform, func(t *testing.T) {
			path := "/usr/bin/secret-tool"
			attrs := []string{"service", "himmel", "key", name, "scope", "user"}
			find := append([]string{"lookup"}, attrs...)
			add := append([]string{"store", "--label", "himmel: " + name}, attrs...)
			del := append([]string{"clear"}, attrs...)
			input, output, missing := key, key, 1
			if platform == "darwin" {
				path = "/usr/bin/security"
				find = []string{"find-generic-password", "-s", "himmel", "-a", name, "-w"}
				add = []string{"-i"}
				del = []string{"delete-generic-password", "-s", "himmel", "-a", name}
				input = "add-generic-password -s himmel -a " + name + " -X " + hex.EncodeToString([]byte(key)) + "\n"
				output, missing = key+"\n", 44
			}
			steps := []struct {
				args          []string
				stdin, stdout string
				status        int
			}{
				{find, "", "", missing}, {add, input, "", 0}, {find, "", output, 0}, {find, "", output, 0}, {del, "", "", 0}, {find, "", "", missing},
			}
			r := &Ring{platform, func(_ context.Context, command string, args []string, in []byte) ([]byte, []byte, int) {
				if len(steps) == 0 {
					t.Fatal("unexpected command")
				}
				step := steps[0]
				steps = steps[1:]
				if command != path || !slices.Equal(args, step.args) || string(in) != step.stdin {
					t.Fatal("wrong executable, arguments or stdin")
				}
				return []byte(step.stdout), nil, step.status
			}}
			fp, err := r.Stage(ctx, item, []byte(key))
			if err != nil || fp != sha256.Sum256([]byte(key)) {
				t.Fatal("stage", err)
			}
			active, err := r.Activate(ctx, item, fp)
			if err != nil {
				t.Fatal("activate", err)
			}
			if got, err := r.Read(ctx, active); err != nil || string(got) != key {
				t.Fatal("round trip", err)
			}
			if err := r.Delete(ctx, item); err != nil {
				t.Fatal(err)
			}
			if got, err := r.Read(ctx, active); err != ErrMissing || got != nil {
				t.Fatal("missing", err)
			}
			if len(steps) != 0 {
				t.Fatal("incomplete protocol")
			}
		})
	}
}

func TestInvalidInputNeverExecutes(t *testing.T) {
	r := &Ring{"darwin", func(context.Context, string, []string, []byte) ([]byte, []byte, int) {
		t.Fatal("unexpected execution")
		return nil, nil, -1
	}}
	for _, bad := range []Item{{"", "a", 1}, {"codex", "", 1}, {"a/b", "c", 1}, {"a", "b/c", 1}, {"a", "..", 1}, {"a", "b\nquit", 1}, {"a", "b -U", 1}, {"-s", "a", 1}, {"a", "b", 0}, {"a", "b", -1}} {
		if _, err := r.Stage(t.Context(), bad, []byte("key")); err != ErrInvalid {
			t.Error("stage", err)
		}
		if err := r.Delete(t.Context(), bad); err != ErrInvalid {
			t.Error("delete", err)
		}
		if _, err := r.Activate(t.Context(), bad, Fingerprint{}); err != ErrInvalid {
			t.Error("activate", err)
		}
	}
	for _, key := range []string{"", "a\nquit", "a\x00b", "\x80"} {
		if _, err := r.Stage(t.Context(), item, []byte(key)); err != ErrInvalid {
			t.Error("key", err)
		}
	}
	if got, err := r.Read(t.Context(), Active{}); got != nil || err != ErrInvalid {
		t.Error("zero reference", err)
	}
	for _, platform := range []string{"linux", "darwin"} {
		r.platform = platform
		if _, err := r.command(t.Context(), store, "name", bytes.Repeat([]byte("x"), 8193)); err != ErrInvalid {
			t.Error("oversized", err)
		}
	}
	if err := (&Ring{}).Delete(t.Context(), item); err != ErrUnavailable {
		t.Error(err)
	}
}

func TestRedactedFailures(t *testing.T) {
	const canary = "fake-secret-must-stay-private"
	for _, tc := range []struct {
		platform   string
		op         operation
		status     int
		diagnostic string
		want       error
	}{
		{"darwin", lookup, 36, "", ErrLocked},
		{"darwin", lookup, 1, "User interaction is not allowed. " + canary, ErrLocked},
		{"linux", lookup, 1, "org.freedesktop.Secret.Error.IsLocked " + canary, ErrLocked},
		{"linux", lookup, 1, "no service " + canary, ErrUnavailable},
		{"darwin", lookup, 44, canary, ErrMissing},
		{"linux", lookup, 1, "", ErrMissing},
		{"darwin", store, 0, "security: " + canary, ErrUnavailable},
		{"darwin", store, 45, canary, ErrExists},
		{"linux", lookup, 1, "collection is unlocked " + canary, ErrUnavailable},
		{"linux", store, 1, "", ErrUnavailable},
		{"linux", remove, -1, canary, ErrUnavailable},
		{"darwin", remove, 1, canary, ErrUnavailable},
	} {
		r := &Ring{tc.platform, func(_ context.Context, path string, args []string, _ []byte) ([]byte, []byte, int) {
			if strings.Contains(path+strings.Join(args, " "), canary) {
				t.Fatal("secret in argv")
			}
			return []byte(canary), []byte(tc.diagnostic), tc.status
		}}
		got, err := r.command(t.Context(), tc.op, "name", []byte(canary))
		if got != nil || err != tc.want || strings.Contains(fmt.Sprintf("%+v", err), canary) {
			t.Error("unredacted or misclassified failure")
		}
	}
}

// Model secret-tool's replace semantics, including concurrency between
// independent clients. No test contacts the workstation's credentials.
func memoryRing() *Ring {
	var values sync.Map
	return &Ring{"linux", func(_ context.Context, _ string, args []string, stdin []byte) ([]byte, []byte, int) {
		name := args[len(args)-3]
		switch args[0] {
		case "lookup":
			if value, ok := values.Load(name); ok {
				return bytes.Clone(value.([]byte)), nil, 0
			}
			return nil, nil, 1
		case "store":
			values.Store(name, bytes.Clone(stdin))
		case "clear":
			values.Delete(name)
		}
		return nil, nil, 0
	}}
}

func TestRotationAndSubstitution(t *testing.T) {
	ctx := t.Context()
	r := memoryRing()
	next := Item{"codex", "acct-A", 2}
	fp, err := r.Stage(ctx, item, []byte("first"))
	if err != nil {
		t.Fatal(err)
	}
	old, err := r.Activate(ctx, item, fp)
	if err != nil {
		t.Fatal(err)
	}
	newFP, err := r.Stage(ctx, next, []byte("second"))
	if err != nil {
		t.Fatal(err)
	}
	if got, err := r.Read(ctx, old); err != nil || string(got) != "first" {
		t.Fatal("staging changed active key")
	}
	if a, err := r.Activate(ctx, next, fp); err != ErrMismatch || a != (Active{}) {
		t.Fatal("accepted wrong fingerprint")
	}
	current, err := r.Activate(ctx, next, newFP)
	if err != nil {
		t.Fatal(err)
	}
	if err := r.Delete(ctx, item); err != nil {
		t.Fatal(err)
	}
	if got, err := r.Read(ctx, current); err != nil || string(got) != "second" {
		t.Fatal("deleted wrong version")
	}
	name, _ := next.Name()
	if _, err := r.command(ctx, store, name, []byte("substituted")); err != nil {
		t.Fatal(err)
	}
	if got, err := r.Read(ctx, current); got != nil || err != ErrMismatch {
		t.Fatal("returned substituted key")
	}
}

func TestConcurrentStage(t *testing.T) {
	ctx := t.Context()
	r := memoryRing()
	var wins atomic.Int32
	var wg sync.WaitGroup
	for i := range 32 {
		wg.Go(func() {
			client := *r
			key := []byte(fmt.Sprintf("test-%d", i))
			fp, err := client.Stage(ctx, item, key)
			if err == ErrExists {
				return
			}
			if err != nil {
				t.Error(err)
				return
			}
			wins.Add(1)
			if _, err := client.Activate(ctx, item, fp); err != nil {
				t.Error(err)
			}
		})
	}
	wg.Wait()
	if wins.Load() != 1 {
		t.Errorf("%d successful writes", wins.Load())
	}
}

func TestCleanupRetry(t *testing.T) {
	r := memoryRing()
	ctx := t.Context()
	fp, err := r.Stage(ctx, item, []byte("abandoned"))
	if err != nil {
		t.Fatal(err)
	}
	locked := &Ring{"linux", func(_ context.Context, _ string, args []string, _ []byte) ([]byte, []byte, int) {
		if args[0] == "store" {
			t.Fatal("attempted to write after a locked lookup")
		}
		return nil, []byte("locked"), 1
	}}
	if err := locked.Delete(ctx, item); err != ErrLocked {
		t.Fatal("cleanup", err)
	}
	if got, err := locked.Stage(ctx, item, []byte("replacement")); err != ErrLocked || got != (Fingerprint{}) {
		t.Fatal("stage", err)
	}
	if a, err := locked.Activate(ctx, item, fp); err != ErrLocked || a != (Active{}) {
		t.Fatal("activate", err)
	}
	if err := r.Delete(ctx, item); err != nil {
		t.Fatal("retry", err)
	}
	if _, err := r.Activate(ctx, item, fp); err != ErrMissing {
		t.Fatal("orphan persisted", err)
	}
}

func TestExecutorAndCancellation(t *testing.T) {
	// Exercise the real pipe and exit-status handling without a live keyring.
	data := []byte("fake input with $ and spaces")
	ctx := t.Context()
	out, diagnostic, status := execute(ctx, "/bin/cat", nil, data)
	if status != 0 || len(diagnostic) != 0 || !bytes.Equal(out, data) {
		t.Fatal("stdin round trip")
	}
	absent := t.TempDir() + "/missing"
	if out, diagnostic, status := execute(ctx, "/bin/cat", []string{absent}, nil); status <= 0 || len(diagnostic) == 0 || out != nil {
		t.Fatal("exit status")
	}
	if _, _, status := execute(ctx, absent, nil, nil); status != -1 {
		t.Fatal("missing tool")
	}
	cancelled, cancel := context.WithCancel(ctx)
	cancel()
	r := New()
	r.run = func(context.Context, string, []string, []byte) ([]byte, []byte, int) {
		t.Fatal("executed after cancellation")
		return nil, nil, -1
	}
	if err := r.Delete(cancelled, item); err != context.Canceled {
		t.Fatal(err)
	}
}
