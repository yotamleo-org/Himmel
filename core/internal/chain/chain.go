// Package chain runs one guard script under bash and classifies its result.
package chain

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"
)

const (
	ReadinessGuard  = "guard-readiness-tools.sh"
	memberMaxBuffer = 16 << 20
	waitDelay       = time.Second
	accessExecute   = 1
)

type Kind string

const (
	Allow   Kind = "allow"
	Deny    Kind = "deny"
	Error   Kind = "error"
	Crash   Kind = "crash"
	Timeout Kind = "timeout"
	Spawn   Kind = "spawn"
)

type Result struct {
	Kind       Kind
	Status     int
	Signal     string
	SignalName string
	Output     map[string]any
	Answer     map[string]any // Output, read also behind a byte order mark
	Stdout     string
	Stderr     string
	Reason     string
	Elapsed    time.Duration
	Held       bool // the check had ended, but its output was open at the end of its time
}

func under(child, parent string) bool {
	rel, err := filepath.Rel(parent, child)
	return err == nil && rel != ".." && !strings.HasPrefix(rel, ".."+string(filepath.Separator))
}

// ResolveBash returns the first absolute bash on PATH outside project, then
// /bin/bash, /usr/bin/bash and last a bash inside project, that is a regular
// file this process may execute. A project that holds home excludes nothing.
func ResolveBash(path, project, home string) string {
	var candidates, inside []string
	apply := filepath.IsAbs(project) && filepath.Clean(project) != "/" && (home == "" || !under(home, project))
	for _, dir := range filepath.SplitList(path) {
		switch {
		case !filepath.IsAbs(dir):
		case apply && under(dir, project):
			inside = append(inside, filepath.Join(dir, "bash"))
		default:
			candidates = append(candidates, filepath.Join(dir, "bash"))
		}
	}
	candidates = append(append(candidates, "/bin/bash", "/usr/bin/bash"), inside...)
	for _, c := range candidates {
		st, err := os.Stat(c) //nolint:gosec // G703: only absolute interpreter candidates are inspected for execute access.
		if err == nil && st.Mode().IsRegular() && syscall.Access(c, accessExecute) == nil {
			return c
		}
	}
	return ""
}

var errOverflow = errors.New("member output over its buffer")

// Both streams share one 16 MiB budget and one overflow notification.
type outputs struct {
	mu       sync.Mutex
	bufs     [2]bytes.Buffer
	over     bool
	overflow chan struct{}
}

type stream struct {
	o *outputs
	i int
}

func (s stream) Write(p []byte) (int, error) {
	s.o.mu.Lock()
	defer s.o.mu.Unlock()
	if s.o.over {
		return 0, errOverflow
	}
	if s.o.bufs[0].Len()+s.o.bufs[1].Len()+len(p) > memberMaxBuffer {
		s.o.over = true
		close(s.o.overflow)
		return 0, errOverflow
	}
	return s.o.bufs[s.i].Write(p)
}

func (o *outputs) read() (stdout, stderr string, over bool) {
	o.mu.Lock()
	defer o.mu.Unlock()
	return o.bufs[0].String(), o.bufs[1].String(), o.over
}

// Darwin answers EPERM when everything in the group has ended.
func killGroup(pid int) string {
	if err := kill(-pid, syscall.SIGKILL); err != nil && !errors.Is(err, syscall.ESRCH) && !errors.Is(err, syscall.EPERM) {
		return "; killing its process group failed: " + err.Error()
	}
	return ""
}

// Timeouts and ctx cancellation kill the original process group. Descendants can
// leave it.
func Run(ctx context.Context, bash, script string, input []byte, env []string, bound time.Duration) Result {
	start := time.Now()
	timer := time.NewTimer(bound)
	defer timer.Stop()
	if err := ctx.Err(); err != nil {
		return Result{Kind: Spawn, Reason: err.Error(), Elapsed: time.Since(start)}
	}
	p, err := launch(bash, script, input, env)
	if err != nil {
		return Result{Kind: Spawn, Reason: err.Error(), Elapsed: time.Since(start)}
	}
	defer p.collect()
	defer p.closePipes()
	var end syscall.WaitStatus
	late := false
	done := make(chan struct{})
	go func() {
		defer close(done)
		end = <-p.ended
		select {
		case <-p.written:
		case <-time.After(waitDelay):
			late = true
		}
	}()
	killed, killErr := "", ""
	select {
	case <-done:
	case <-timer.C:
		killed = "ETIMEDOUT"
	case <-p.out.overflow:
		killed = "ENOBUFS"
	case <-ctx.Done():
		killed = "cancelled"
	}
	if killed != "" {
		killErr = killGroup(p.pid)
		<-done
	}
	stdout, stderr, over := p.out.read()
	elapsed := time.Since(start)
	switch {
	case over:
		if killed == "" {
			killErr = killGroup(p.pid)
		}
		killed = "ENOBUFS"
	case killed == "" && elapsed >= bound:
		killed, killErr = "ETIMEDOUT", killGroup(p.pid)
	case killed == "" && late && end == 0:
		killed, killErr = "a descendant held its output open after it exited", killGroup(p.pid)
	case killed == "" && end != 0:
		_ = killGroup(p.pid)
	}
	if killed != "" {
		if r, no := completeNo(end, filepath.Base(script), stdout, stderr); no && !over {
			r.Elapsed = elapsed
			return r
		}
		return Result{Kind: Timeout, Reason: killed + killErr, Stdout: stdout, Stderr: stderr, Elapsed: elapsed}
	}
	r := Result{Stdout: stdout, Stderr: stderr, Elapsed: elapsed, Status: -1}
	if end.Signaled() {
		r.Signal = end.Signal().String()
	} else {
		r.Status = end.ExitStatus()
	}
	classify(&r, filepath.Base(script))
	return r
}

func parseObject(s string) map[string]any {
	if !json.Valid([]byte(s)) {
		return nil
	}
	var v any
	in := json.NewDecoder(strings.NewReader(s))
	in.UseNumber() // a number no float64 holds must not hide the object around it
	if in.Decode(&v) != nil {
		return nil
	}
	m, _ := v.(map[string]any)
	return m
}

// Trim cuts the white space that JavaScript's trim cuts.
func Trim(s string) string {
	return strings.TrimFunc(s, func(r rune) bool {
		return strings.ContainsRune("\t\n\v\f\r \u00a0\u1680\u2028\u2029\u202f\u205f\u3000\ufeff", r) || r >= 0x2000 && r <= 0x200a
	})
}

func IsDeny(out map[string]any) bool {
	if out == nil {
		return false
	}
	if out["decision"] == "block" {
		return true
	}
	h, _ := out["hookSpecificOutput"].(map[string]any)
	return h != nil && h["permissionDecision"] == "deny"
}

func BlockReason(out map[string]any) string {
	if out == nil {
		return ""
	}
	if out["decision"] == "block" {
		s, _ := out["reason"].(string)
		return s
	}
	h, _ := out["hookSpecificOutput"].(map[string]any)
	s, _ := h["permissionDecisionReason"].(string)
	return s
}

// Unread reports whether the harness itself would not read the check's answer:
// it stands behind a mark, or the check ended with an error after it.
func (r *Result) Unread() bool {
	return r.Output == nil || r.Status != 0 && r.Status != 2
}

// refused gives the words of a refusal: the answer's own reason where the
// harness would not read it, else what the check wrote to stderr.
func (r *Result) refused() {
	said, text := strings.TrimSpace(BlockReason(r.Answer)), strings.TrimSpace(r.Stderr)
	r.Kind, r.Reason = Deny, text
	if text == "" || r.Unread() && said != "" {
		r.Reason = said
	}
}

func classify(r *Result, base string) {
	r.Output, r.Answer = parseObject(r.Stdout), parseObject(Trim(r.Stdout))
	if IsDeny(r.Answer) {
		r.refused()
		return
	}
	if base == ReadinessGuard {
		switch {
		case r.Signal != "":
			r.Kind, r.Reason = Crash, "readiness guard left its allow/deny protocol: signal "+r.Signal
			return
		case r.Status == 0 && r.Stdout != "":
			r.Kind, r.Reason = Crash, "readiness guard left its allow/deny protocol: output on exit 0"
			return
		case r.Status != 0 && r.Status != 2:
			r.Kind, r.Reason = Crash, "readiness guard left its allow/deny protocol: rc="+strconv.Itoa(r.Status)
			return
		}
	}
	switch {
	case r.Signal != "":
		r.Kind, r.Reason = Crash, "signal "+r.Signal
	case r.Status == 2:
		r.refused()
	case r.Status == 0:
		r.Kind = Allow
	default:
		r.Kind, r.Reason = Error, "rc="+strconv.Itoa(r.Status)
	}
}
