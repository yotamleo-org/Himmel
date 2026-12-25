package chain

import (
	"errors"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"sync"
	"syscall"
	"time"
)

const (
	lastText = 100 * time.Millisecond
	lastBeat = 200 * time.Millisecond
)

// RunEntry runs one check of an entry. With waits a child that holds the
// check's output open is waited for, and ended when the time is over; any
// other child that is left behind runs on.
func RunEntry(bash, script string, input []byte, env []string, bound time.Duration, waits bool) Result {
	start := time.Now()
	timer := time.NewTimer(bound)
	defer timer.Stop()
	spawn := func(err error) Result {
		return Result{Kind: Spawn, Reason: err.Error(), Elapsed: time.Since(start)}
	}
	cmd := exec.Command(bash, script) //nolint:gosec // G204: bash is ResolveBash's absolute interpreter and script a member the dispatcher verified.
	cmd.Env = env
	cmd.SysProcAttr = &syscall.SysProcAttr{Setpgid: true}
	stdin, inErr := cmd.StdinPipe()
	stdout, outErr := cmd.StdoutPipe()
	stderr, errErr := cmd.StderrPipe()
	if err := errors.Join(inErr, outErr, errErr); err != nil {
		return spawn(err)
	}
	if err := begin(cmd); errors.Is(err, errEnding) {
		return Result{Kind: Timeout, Reason: err.Error(), Elapsed: time.Since(start)}
	} else if err != nil {
		return spawn(err)
	}
	pid := cmd.Process.Pid
	defer live.Delete(pid)
	go func() {
		_, _ = stdin.Write(input)
		_ = stdin.Close()
	}()
	out := &outputs{overflow: make(chan struct{})}
	var copies sync.WaitGroup
	for i, from := range []io.Reader{stdout, stderr} {
		copies.Add(1)
		go func() {
			defer copies.Done()
			_, _ = io.Copy(stream{out, i}, from)
		}()
	}
	written := make(chan struct{})
	go func() {
		copies.Wait()
		close(written)
	}()
	ended := make(chan *os.ProcessState, 1)
	go func() {
		state, _ := cmd.Process.Wait()
		ended <- state
	}()

	var state *os.ProcessState
	stopped, killErr, held := "", "", false
	select {
	case state = <-ended:
	case <-timer.C:
		stopped = "ETIMEDOUT"
	case <-out.overflow:
		stopped = "ENOBUFS"
	}
	if stopped != "" {
		killErr = killGroup(pid)
		select {
		case state = <-ended:
		case <-time.After(lastBeat):
		}
	}
	if state != nil && state.Exited() {
		select {
		case <-written:
		case <-ending:
			select {
			case <-written:
			case <-time.After(endedText):
			}
		case <-out.overflow:
		case <-time.After(outputTime(bound-time.Since(start), waits)):
			held = waits
		}
		if held {
			killErr = killGroup(pid)
		}
	}
	for _, pipe := range []io.Closer{stdin, stdout, stderr} {
		_ = pipe.Close()
	}

	r := Result{Status: -1, Held: held}
	var over bool
	r.Stdout, r.Stderr, over = out.read()
	r.Elapsed = time.Since(start)
	if state == nil {
		r.Kind, r.Reason = Timeout, stopped+killErr
		return r
	}
	switch ws, ok := state.Sys().(syscall.WaitStatus); {
	case ok && ws.Exited():
		r.Status = ws.ExitStatus()
		classify(&r, filepath.Base(script))
	case ok && ws.Signaled():
		r.Signal, r.SignalName = ws.Signal().String(), signalName(ws.Signal())
		classify(&r, filepath.Base(script))
	default:
		r.Kind, r.Reason = Crash, "status "+strconv.Itoa(state.ExitCode())
	}
	if r.Kind == Deny || r.Kind == Allow && !over {
		return r
	}
	if stopped == "" {
		killErr = killGroup(pid)
		if !over {
			return r
		}
		stopped = "ENOBUFS"
	}
	r.Kind, r.Reason = Timeout, stopped+killErr
	return r
}

func outputTime(left time.Duration, waits bool) time.Duration {
	if !waits {
		left = min(waitDelay, left)
	}
	return max(lastText, left)
}
