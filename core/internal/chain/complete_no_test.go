package chain

import (
	"context"
	"os"
	"testing"
	"time"
)

func TestCompleteNoCountsWhileAChildHoldsTheOutput(t *testing.T) {
	b := bash(t)
	const (
		blockJSON = `echo '{"decision":"block","reason":"no"}'`
		held      = "a descendant held its output open after it exited"
	)
	for _, c := range []struct {
		name, body string
		bound      time.Duration
		kind       Kind
		reason     string
	}{
		{"json no, wait ends", blockJSON + "\nsleep 10 &\nexit 0", 5 * time.Second, Deny, "no"},
		{"json no, window ends", blockJSON + "\nsleep 10 &\nexit 0", 800 * time.Millisecond, Deny, "no"},
		{"exit 2, wait ends", "echo no >&2\nsleep 10 &\nexit 2", 5 * time.Second, Deny, "no"},
		{"exit 2, window ends", "echo no >&2\nsleep 10 &\nexit 2", 800 * time.Millisecond, Deny, "no"},
		{"pass, wait ends", "sleep 10 &\nexit 0", 5 * time.Second, Timeout, held},
		{"cut-off json, wait ends", "printf '{\"decision\":\"block\"'\nsleep 10 &\nexit 0", 5 * time.Second, Timeout, held},
		{"json no, still running", blockJSON + "\nsleep 10", 800 * time.Millisecond, Deny, "no"},
		{"cut-off json, still running", "printf '{\"decision\":\"block\"'\nsleep 10", 800 * time.Millisecond, Timeout, "ETIMEDOUT"},
		{"text no, still running", "echo no >&2\nsleep 10", 800 * time.Millisecond, Timeout, "ETIMEDOUT"},
		{"json no, too much text", blockJSON + "\nhead -c 20000000 /dev/zero >&2", 5 * time.Second, Deny, "no"},
		{"json no in the last piece", "head -c 16777200 /dev/zero >&2\nsleep 0.5\n" + blockJSON + "\nsleep 10", 5 * time.Second, Deny, "no"},
		{"exit 2, too much text", "head -c 20000000 /dev/zero >&2\nexit 2", 5 * time.Second, Timeout, "ENOBUFS"},
	} {
		t.Run(c.name, func(t *testing.T) {
			r := Run(context.Background(), b, script(t, "m.sh", c.body), []byte("{}"), os.Environ(), c.bound)
			if r.Kind != c.kind || r.Reason != c.reason {
				t.Errorf("got %s %q, want %s %q", r.Kind, r.Reason, c.kind, c.reason)
			}
			if r.Elapsed > 3*time.Second {
				t.Errorf("waited %s for the child", r.Elapsed)
			}
		})
	}
}

func TestRefusalThatFailsLeavesNoHelperRunning(t *testing.T) {
	b := bash(t)
	for name, body := range map[string]string{
		"exit 1":        "(sleep 3; touch \"$0.left\") >/dev/null 2>&1 &\nexit 1",
		"too much text": "(head -c 20000000 /dev/zero >&2; sleep 3; touch \"$0.left\") &\nexit 1",
	} {
		t.Run(name, func(t *testing.T) {
			p := script(t, "m.sh", `echo '{"decision":"block","reason":"no"}'`+"\n"+body)
			if r := RunEntry(b, p, nil, os.Environ(), 2*time.Second); r.Kind != Deny || r.Output == nil {
				t.Errorf("got %s %q", r.Kind, r.Reason)
			}
			time.Sleep(4 * time.Second)
			if _, err := os.Stat(p + ".left"); err == nil {
				t.Error("a helper kept running")
			}
		})
	}
}
