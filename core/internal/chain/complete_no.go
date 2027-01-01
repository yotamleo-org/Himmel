package chain

import "syscall"

func completeNo(end syscall.WaitStatus, base, stdout, stderr string) (Result, bool) {
	r := Result{Status: -1, Stdout: stdout, Stderr: stderr}
	if end.Exited() {
		r.Status = end.ExitStatus()
	} else {
		r.Signal = end.Signal().String()
	}
	classify(&r, base)
	return r, r.Kind == Deny
}
