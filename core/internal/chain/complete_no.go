package chain

import "os"

func completeNo(leader *os.ProcessState, base, stdout, stderr string) (Result, bool) {
	if leader == nil || !leader.Exited() {
		return Result{}, false
	}
	r := Result{Status: leader.ExitCode(), Stdout: stdout, Stderr: stderr}
	classify(&r, base)
	return r, r.Kind == Deny
}
