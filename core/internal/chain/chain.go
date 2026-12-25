// Package chain runs one guard script under bash and classifies its result.
package chain

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"os"
	"os/exec"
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
	Stdout     string
	Stderr     string
	Reason     string
	Elapsed    time.Duration
	Held       bool // the check had ended, but its output was open at the end of its time
}

// ResolveBash returns the first absolute bash on PATH, then /bin/bash and
// /usr/bin/bash, that is a regular file this process may execute.
func ResolveBash(path string) string {
	var candidates []string
	for _, dir := range filepath.SplitList(path) {
		if filepath.IsAbs(dir) {
			candidates = append(candidates, filepath.Join(dir, "bash"))
		}
	}
	candidates = append(candidates, "/bin/bash", "/usr/bin/bash")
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

func killGroup(pid int) string {
	if err := syscall.Kill(-pid, syscall.SIGKILL); err != nil && !errors.Is(err, syscall.ESRCH) {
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
	out := &outputs{overflow: make(chan struct{})}
	cmd := exec.Command(bash, script) //nolint:gosec // G204: bash is ResolveBash's absolute interpreter and script a member the dispatcher verified.
	cmd.Stdin = bytes.NewReader(input)
	cmd.Stdout, cmd.Stderr = stream{out, 0}, stream{out, 1}
	cmd.Env = env
	cmd.SysProcAttr = &syscall.SysProcAttr{Setpgid: true}
	cmd.WaitDelay = waitDelay
	if err := ctx.Err(); err != nil {
		return Result{Kind: Spawn, Reason: err.Error(), Elapsed: time.Since(start)}
	}
	if err := begin(cmd); err != nil {
		return Result{Kind: Spawn, Reason: err.Error(), Elapsed: time.Since(start)}
	}
	defer live.Delete(cmd.Process.Pid)
	var waitErr error
	done := make(chan struct{})
	go func() {
		waitErr = cmd.Wait()
		close(done)
	}()
	killed, killErr := "", ""
	select {
	case <-done:
	case <-timer.C:
		killed = "ETIMEDOUT"
	case <-out.overflow:
		killed = "ENOBUFS"
	case <-ctx.Done():
		killed = "cancelled"
	}
	if killed != "" {
		killErr = killGroup(cmd.Process.Pid)
		<-done
	}
	stdout, stderr, over := out.read()
	elapsed := time.Since(start)
	switch {
	case over:
		if killed == "" {
			killErr = killGroup(cmd.Process.Pid)
		}
		killed = "ENOBUFS"
	case killed == "" && elapsed >= bound:
		killed, killErr = "ETIMEDOUT", killGroup(cmd.Process.Pid)
	case killed == "" && errors.Is(waitErr, exec.ErrWaitDelay):
		killed, killErr = "a descendant held its output open after it exited", killGroup(cmd.Process.Pid)
	case killed == "" && waitErr != nil:
		// A nonzero exit hides ErrWaitDelay, so a helper holding the pipe is not reported. https://pkg.go.dev/os/exec#Cmd.Wait
		killErr = killGroup(cmd.Process.Pid)
	}
	if killed != "" {
		if r, no := completeNo(cmd.ProcessState, filepath.Base(script), stdout, stderr); no && !over {
			r.Elapsed = elapsed
			return r
		}
		return Result{Kind: Timeout, Reason: killed + killErr, Stdout: stdout, Stderr: stderr, Elapsed: elapsed}
	}
	r := Result{Stdout: stdout, Stderr: stderr, Elapsed: elapsed, Status: -1}
	var exit *exec.ExitError
	switch {
	case waitErr == nil:
		r.Status = 0
	case errors.As(waitErr, &exit):
		if ws, ok := exit.Sys().(syscall.WaitStatus); ok && ws.Signaled() {
			r.Signal = ws.Signal().String()
		} else {
			r.Status = exit.ExitCode()
		}
	default:
		return Result{Kind: Spawn, Reason: waitErr.Error(), Elapsed: elapsed}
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

func classify(r *Result, base string) {
	r.Output = parseObject(r.Stdout)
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
	case r.Status == 2 || (r.Status == 0 && IsDeny(r.Output)):
		r.Kind = Deny
		r.Reason = strings.TrimSpace(r.Stderr)
		if r.Reason == "" {
			r.Reason = strings.TrimSpace(BlockReason(r.Output))
		}
	case r.Status == 0:
		r.Kind = Allow
	default:
		r.Kind, r.Reason = Error, "rc="+strconv.Itoa(r.Status)
	}
}
