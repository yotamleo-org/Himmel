// Package guards holds what the ported guard checks share: the input of one
// hook call, the decision, and a refusal for every internal fault.
package guards

import (
	"errors"
	"fmt"
	"io/fs"
	"os"
	"os/exec"
	"os/user"
	"path/filepath"
	"strconv"
	"strings"

	"himmel/core/internal/shell"
)

const defaultPath = "/usr/gnu/bin:/usr/local/bin:/usr/bin:/bin:."

// Input is one hook call. Root is the checkout whose data files a check reads.
// Script is the path the check's script would be called by, for a check that
// looks beside it; empty means its place below Root.
// Output, when it is set, runs the programs that the check starts.
type Input struct {
	Payload []byte
	Env     []string
	Dir     string
	Root    string
	Script  string
	Output  func(*exec.Cmd) ([]byte, error)
}

func (in Input) Run(cmd *exec.Cmd) ([]byte, error) {
	if in.Output != nil {
		return in.Output(cmd)
	}
	return cmd.Output()
}

// ErrNoAnswer is what a check returns, alone or wrapped, when it can't say what
// its script would: the script then runs in its place.
var ErrNoAnswer = errors.New("guards: no answer")

// Fault says that a check crashed; its refusal is not the script's answer.
type Fault struct{ error }

// Attempt is the row a refusal leaves in the config audit; the caller writes it.
type Attempt struct {
	Action  string
	File    string
	Session string
}

type Decision struct {
	Refuse  bool
	Message string
	Stdout  string
	Attempt *Attempt
}

func Refuse(message string) Decision { return Decision{Refuse: true, Message: message} }

type denied struct{ Decision }

func Deny(message string) { DenyWith(Refuse(message)) }

func DenyWith(d Decision) { panic(denied{d}) }

func Caught(d *Decision) {
	r := recover()
	if r == nil {
		return
	}
	v, ok := r.(denied)
	if !ok {
		panic(r)
	}
	*d = v.Decision
}

func Recover(name string, d *Decision, err *error) {
	if r := recover(); r != nil {
		*err = Fault{fmt.Errorf("%sinternal fault: %v", name, r)}
		*d = Refuse((*err).Error() + "\n")
	}
}

// AccountHome is the home the system records for the account, whatever HOME says.
func AccountHome() (string, error) {
	u, err := user.LookupId(strconv.Itoa(os.Getuid()))
	if err != nil {
		return "", err
	}
	return u.HomeDir, nil
}

func LookPath(input Input, file string) (string, error) {
	path, ok := shell.Lookup(input.Env, "PATH")
	if !ok {
		path = defaultPath
	}
	for dir := range strings.SplitSeq(path, ":") {
		if dir == "" {
			dir = "."
		}
		if !filepath.IsAbs(dir) {
			dir = filepath.Join(input.Dir, dir)
		}
		full := filepath.Join(dir, file)
		info, err := os.Stat(full)
		if err == nil && info.Mode().IsRegular() && info.Mode()&0o111 != 0 {
			return full, nil
		}
	}
	return "", fmt.Errorf("%s: %w", file, fs.ErrNotExist)
}
