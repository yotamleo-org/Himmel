package chain

import "syscall"

func completeNo(end syscall.WaitStatus, base, stdout, stderr string) (Result, bool) {
	if !end.Exited() {
		return Result{}, false
	}
	r := Result{Status: end.ExitStatus(), Stdout: stdout, Stderr: stderr}
	classify(&r, base)
	return r, r.Kind == Deny
}
