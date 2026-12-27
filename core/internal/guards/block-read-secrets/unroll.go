package readsecrets

import (
	"context"
	"errors"
	"os"
	"os/exec"
	"strings"
	"time"

	"himmel/core/internal/guards"
)

// maxUnrolled is the script's limit on the written-out command.
const maxUnrolled = 32768

// unroll gives the form of cmd with its loops written out, as rs_unroll in deny
// mode does, and "" where the script writes none. It runs the script's own
// programs, so that their failures are the same. false is "no answer".
func (p *proof) unroll(cmd string) (string, bool) {
	shfmt, errShfmt := guards.LookPath(p.in, "shfmt")
	jq, errJq := guards.LookPath(p.in, "jq")
	if errShfmt != nil || errJq != nil {
		return "", true
	}
	script, err := os.ReadFile(p.script)
	if err != nil {
		return "", false
	}
	progs, ok1 := between(string(script), "\nRS_UNROLL_PROGS='", "'\n")
	program, ok2 := between(string(script), "\nRS_UNROLL_JQ='\n", "'\nrs_unroll()")
	if !ok1 || !ok2 {
		return "", false
	}
	tree, err := p.run(cmd, nil, shfmt, "-ln", "bash", "--to-json")
	var exit *exec.ExitError
	if errors.As(err, &exit) && exit.ExitCode() > 0 {
		return "", true
	}
	if err != nil {
		return "", false
	}
	out, err := p.run(tree, []string{"HOME=/dev/null"}, jq,
		"-c", "--arg", "mode", "deny", "--argjson", "cap", "64", "--argjson", "progs", progs, program)
	switch {
	case err != nil || out == `"over"`:
		return "", false
	case out == "" || out == "null":
		return "", true
	}
	written, err := p.run(out, nil, shfmt, "-ln", "bash", "--from-json")
	return written, err == nil && len(written) <= maxUnrolled
}

func (p *proof) run(stdin string, env []string, path string, args ...string) (string, error) {
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, path, args...)
	cmd.Dir, cmd.Env, cmd.Stdin = p.in.Dir, append(append([]string{}, p.in.Env...), env...), strings.NewReader(stdin)
	out, err := p.in.Run(cmd)
	if ctx.Err() != nil {
		return "", ctx.Err()
	}
	return strings.TrimRight(string(out), "\n"), err
}

func between(s, from, to string) (string, bool) {
	_, rest, ok1 := strings.Cut(s, from)
	found, _, ok2 := strings.Cut(rest, to)
	return found, ok1 && ok2
}
