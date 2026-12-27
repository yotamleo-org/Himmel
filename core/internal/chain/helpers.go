package chain

import (
	"bytes"
	"os/exec"
	"sync"
	"syscall"
)

// Helpers are the programs that one check written in Go starts. Each has a
// process group of its own that ends with Stop, or with the program.
type Helpers struct {
	mu      sync.Mutex
	stopped bool
	groups  map[int]bool
}

func (h *Helpers) begin(cmd *exec.Cmd) error {
	h.mu.Lock()
	defer h.mu.Unlock()
	if h.stopped {
		return errEnding
	}
	if err := begin(cmd); err != nil {
		return err
	}
	if h.groups == nil {
		h.groups = map[int]bool{}
	}
	h.groups[cmd.Process.Pid] = true
	return nil
}

// Output runs cmd and gives what it wrote, as cmd.Output does.
func (h *Helpers) Output(cmd *exec.Cmd) ([]byte, error) {
	var out bytes.Buffer
	cmd.Stdout = &out
	cmd.SysProcAttr = &syscall.SysProcAttr{Setpgid: true}
	if err := h.begin(cmd); err != nil {
		return nil, err
	}
	err := cmd.Wait()
	h.mu.Lock()
	delete(h.groups, cmd.Process.Pid)
	h.mu.Unlock()
	live.Delete(cmd.Process.Pid)
	return out.Bytes(), err
}

// Stop ends what still runs. Nothing starts after it.
func (h *Helpers) Stop() {
	h.mu.Lock()
	defer h.mu.Unlock()
	h.stopped = true
	for pid := range h.groups {
		_ = killGroup(pid)
	}
}

// Answered is the result of a check that gave this status and these outputs.
func Answered(base string, status int, stdout, stderr string) Result {
	r := Result{Status: status, Stdout: stdout, Stderr: stderr}
	classify(&r, base)
	return r
}
