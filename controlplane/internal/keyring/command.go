package keyring

import (
	"bytes"
	"context"
	"encoding/hex"
	"os/exec"
	"regexp"
	"strings"
	"testing"
	"time"
)

var start = exec.CommandContext

// Matches "locked", "is locked" and "IsLocked", never "unlocked".
var lockedWord = regexp.MustCompile(`\b(?:is)?locked\b`)

// An executor returns raw command output and exit status (-1 on failure to
// run). Keep all diagnostics inside this boundary, even on partial success.
const timedOut = -2 // the tool was still waiting, typically on an unlock prompt

type executor func(context.Context, string, []string, []byte) (stdout, stderr []byte, status int)

func execute(ctx context.Context, path string, args []string, input []byte) ([]byte, []byte, int) {
	ctx, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	if testing.Testing() && (path == "/usr/bin/secret-tool" || path == "/usr/bin/security") {
		return nil, nil, -1
	}
	cmd := start(ctx, path, args...)
	cmd.Stdin = bytes.NewReader(input)
	var stderr bytes.Buffer
	cmd.Stderr = &stderr
	out, err := cmd.Output()
	if err != nil {
		if ctx.Err() == context.DeadlineExceeded {
			return nil, nil, timedOut
		}
		if exit, ok := err.(*exec.ExitError); ok {
			return nil, stderr.Bytes(), exit.ExitCode()
		}
		return nil, nil, -1
	}
	return out, stderr.Bytes(), 0
}

type operation int

const (
	lookup operation = iota
	store
	remove
)

func (r *Ring) command(ctx context.Context, op operation, name string, key []byte) ([]byte, error) {
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	var path string
	var args []string
	var input []byte
	switch r.platform {
	case "linux":
		path = "/usr/bin/secret-tool"
		switch op {
		case lookup:
			args = []string{"lookup"}
		case store:
			if len(key) > 8192 {
				return nil, ErrInvalid
			}
			args = []string{"store", "--label", "himmel: " + name}
			input = key
		case remove:
			args = []string{"clear"}
		}
		args = append(args, "service", "himmel", "key", name, "scope", "user")
	case "darwin":
		path = "/usr/bin/security"
		switch op {
		case lookup:
			args = []string{"find-generic-password", "-s", "himmel", "-a", name, "-w"}
		case store:
			// No -U (overwrite) and no key in argv. security -i has a
			// 4096-byte line buffer. Do not let it split a command.
			prefix := "add-generic-password -s himmel -a " + name + " -X "
			if len(prefix)+hex.EncodedLen(len(key))+1 >= 4096 {
				return nil, ErrInvalid
			}
			args = []string{"-i"}
			input = append(hex.AppendEncode([]byte(prefix), key), '\n')
		case remove:
			args = []string{"delete-generic-password", "-s", "himmel", "-a", name}
		}
	default:
		return nil, ErrUnavailable
	}

	out, diagnostic, status := r.run(ctx, path, args, input)
	if ctx.Err() != nil {
		return nil, ctx.Err()
	}
	// Interactive security may report the command's failure on stderr.
	if status != 0 || (r.platform == "darwin" && op == store && len(diagnostic) > 0) {
		msg := strings.ToLower(string(diagnostic))
		switch {
		case status == timedOut, r.platform == "darwin" && status == 36: // errSecInteractionNotAllowed
			return nil, ErrLocked
		case lockedWord.MatchString(msg), strings.Contains(msg, "interaction is not allowed"), strings.Contains(msg, "interaction not allowed"):
			return nil, ErrLocked
		case r.platform == "darwin" && status == 44 && op != store:
			return nil, ErrMissing
		case r.platform == "linux" && status == 1 && len(diagnostic) == 0 && op != store:
			return nil, ErrMissing
		case r.platform == "darwin" && op == store && (status == 45 /* errSecDuplicateItem */ || strings.Contains(msg, "already exists")):
			return nil, ErrExists
		default:
			return nil, ErrUnavailable
		}
	}
	if op != lookup {
		return nil, nil
	}
	if r.platform == "darwin" {
		out = bytes.TrimSuffix(out, []byte("\n"))
	}
	if len(out) == 0 {
		return nil, ErrUnavailable
	}
	return out, nil
}
