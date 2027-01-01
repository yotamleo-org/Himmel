// Package guards holds what the ported guard checks share: the input of one
// hook call, the decision, and a refusal for every internal fault.
package guards

import (
	"bytes"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"os/exec"
	"os/user"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"unicode/utf8"

	"mvdan.cc/sh/v3/syntax"

	"himmel/core/internal/guards/hookjson"
	"himmel/core/internal/shell"
)

const defaultPath = "/usr/gnu/bin:/usr/local/bin:/usr/bin:/bin:."

// Input is one hook call. Root is the checkout whose data files a check reads.
// Script is the path the check's script would be called by, for a check that
// looks beside it; empty means its place below Root.
// Output, when it is set, runs the programs that the check starts.
// Shared, when the caller gives every check of one event the same one, keeps
// what Call and Line read, so that they read it once. A new check reads the
// call through those two. The infrastructure and private-mark ports still split
// the command themselves.
type Input struct {
	Payload []byte
	Env     []string
	Dir     string
	Root    string
	Script  string
	Output  func(*exec.Cmd) ([]byte, error)
	Shared  *Shared
}

// Call is the hook call, decoded. It is read only.
type Call struct {
	Tool       string
	Command    string // tool_input.command, else .cmd
	HasCommand bool
	Doc        hookjson.Value
}

// Shared holds what has been read of one event. Its zero value is empty.
type Shared struct {
	mu sync.Mutex

	decoded bool
	payload []byte
	call    Call
	ok      bool

	parsed  bool
	command string
	file    *syntax.File
	err     error

	line *shell.Line
	key  lineKey
}

type lineKey struct {
	command, home    string
	homeSet, unclear bool
}

// File is the syntax tree of a command, parsed when first asked. It is read only.
func (s *Shared) File(command string) (*syntax.File, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.parse(command)
}

func (s *Shared) parse(command string) (*syntax.File, error) {
	if !s.parsed || s.command != command {
		s.file, s.err = shell.Parse(strings.NewReader(command))
		s.command, s.parsed = command, true
	}
	return s.file, s.err
}

// Call decodes the payload. It reports false unless the payload is one UTF-8
// JSON object without NUL whose tool name and command are text or absent; a
// check then decides by its own reading or returns ErrNoAnswer.
func (in Input) Call() (Call, bool) {
	s := in.Shared
	if s == nil {
		return decode(in.Payload)
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if !s.decoded || !bytes.Equal(s.payload, in.Payload) {
		s.payload = bytes.Clone(in.Payload)
		s.call, s.ok = decode(s.payload)
		s.decoded = true
	}
	return s.call, s.ok
}

// Line reads the command of a Bash call, when first asked. It is never nil: a
// call without a readable command gives a line that is Unsure. It is read only.
func (in Input) Line() *shell.Line {
	call, ok := in.Call()
	if !ok || call.Tool != "Bash" || !call.HasCommand {
		return &shell.Line{Unsure: "not a Bash call with a command that can be read"}
	}
	home, homeSet := shell.Lookup(in.Env, "HOME")
	key := lineKey{call.Command, home, homeSet, shell.LocaleFrom(in.Env).Unsure(call.Command)}
	s := in.Shared
	if s == nil {
		s = new(Shared)
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.line == nil || s.key != key {
		parse := func() (*syntax.File, error) { return s.parse(key.command) }
		line := shell.ReadLine(key.command, parse, home, homeSet)
		if key.unclear && line.Unsure == "" {
			line.Unsure = "the locale may read the command another way"
		}
		s.line, s.key = line, key
	}
	return s.line
}

func decode(payload []byte) (Call, bool) {
	if !utf8.Valid(payload) || bytes.IndexByte(payload, 0) >= 0 {
		return Call{}, false
	}
	docs, err := hookjson.Stream(string(payload))
	if err != nil || len(docs) != 1 || docs[0].Kind != hookjson.Object {
		return Call{}, false
	}
	text := func(v hookjson.Value) (s string, present, readable bool) {
		switch v.Kind {
		case hookjson.Null, hookjson.False:
			return "", false, true
		case hookjson.String:
			return v.Text, true, !strings.ContainsRune(v.Text, 0)
		case hookjson.True, hookjson.Number, hookjson.Array, hookjson.Object:
		}
		return "", false, false
	}
	tool, _, toolOK := text(docs[0].Fields["tool_name"])
	args := docs[0].Fields["tool_input"]
	if !toolOK || (args.Truthy() && args.Kind != hookjson.Object) {
		return Call{}, false
	}
	command, has, commandOK := text(args.Fields["command"])
	other, hasOther, otherOK := text(args.Fields["cmd"])
	if !commandOK || !otherOK || (has && hasOther && command != other) {
		return Call{}, false
	}
	if !has {
		command, has = other, hasOther
	}
	return Call{Tool: tool, Command: command, HasCommand: has, Doc: docs[0]}, true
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
