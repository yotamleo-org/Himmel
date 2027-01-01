// Package scripttest compares a ported check with its script, case by case.
package scripttest

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"runtime"
	"slices"
	"strings"
	"sync"
	"syscall"
	"testing"
	"time"

	"himmel/core/internal/guards"
	"himmel/core/internal/shell"
)

const (
	RootMark    = "@ROOT@"
	AccountMark = "@ACCOUNT@"
	systemBash  = "/bin/bash"
	workers     = 4
	defaultWait = 5 * time.Second
	recordWait  = 90 * time.Second
)

type Piece struct {
	Text  string `json:"s"`
	Times int    `json:"n"`
}

type Case struct {
	Name    string            `json:"name"`
	From    string            `json:"from"`
	Input   string            `json:"input,omitempty"`
	Pieces  []Piece           `json:"pieces,omitempty"`
	Command *string           `json:"command,omitempty"`
	Tool    string            `json:"tool,omitempty"`
	Env     map[string]string `json:"env,omitempty"`
	Unset   []string          `json:"unset,omitempty"`
	Layout  string            `json:"layout,omitempty"`
	Dir     string            `json:"dir,omitempty"`
	Refuse  bool              `json:"refuse"`
	Message string            `json:"message,omitempty"`
	Row     string            `json:"row,omitempty"`
	// Endless marks an input the bash 3.2 of macOS does not finish.
	Endless bool `json:"endless,omitempty"`
}

type Layout struct {
	Dirs  []string          `json:"dirs"`
	Files map[string]string `json:"files"`
	Links map[string]string `json:"links"`
	Repos map[string]string `json:"repos"`
}

type Suite struct {
	Script  string
	Data    string
	Check   func(guards.Input) (guards.Decision, error)
	Account string
	Audited bool
	// Home is the made-up home's folder, "house" when empty.
	Home string
	// Exact keeps what bash itself puts into the script's message.
	Exact bool
	// Runner sees the script as the runner of the hooks does: the first bash on
	// PATH, nothing of an allowed call's stderr, and whatever it writes to stdout.
	Runner bool
}

type Answer struct {
	Refuse  bool
	Message string
	Row     string
	Silent  bool
}

func (c Case) Payload() string {
	text := c.Input
	for _, p := range c.Pieces {
		text += strings.Repeat(p.Text, p.Times)
	}
	if c.Command != nil {
		text = *c.Command + text
	}
	if c.Tool == "" {
		return text
	}
	var b bytes.Buffer
	enc := json.NewEncoder(&b)
	enc.SetEscapeHTML(false)
	if err := enc.Encode(map[string]any{"tool_name": c.Tool, "tool_input": map[string]string{"command": text}}); err != nil {
		panic(err)
	}
	return strings.TrimSuffix(b.String(), "\n")
}

func handed(c Case, got Answer) bool {
	if !strings.Contains(got.Message, guards.ErrNoAnswer.Error()) {
		return false
	}
	if p := c.Payload(); p != "" && strings.TrimSpace(p) == "" {
		return true
	}
	calls := json.NewDecoder(strings.NewReader(c.Payload()))
	for {
		var call struct {
			Input struct {
				Command string `json:"command"`
				Cmd     string `json:"cmd"`
			} `json:"tool_input"`
		}
		if calls.Decode(&call) != nil {
			return false
		}
		if (shell.Locale{UTF8: true}).Unsure(call.Input.Command + call.Input.Cmd) {
			return true
		}
	}
}

func Load(tb testing.TB, path string) []Case {
	tb.Helper()
	f, err := os.Open(path)
	if err != nil {
		tb.Fatal(err)
	}
	defer func() { _ = f.Close() }()
	var out []Case
	lines := bufio.NewScanner(f)
	lines.Buffer(nil, 16<<20)
	for lines.Scan() {
		var c Case
		if err := json.Unmarshal(lines.Bytes(), &c); err != nil {
			tb.Fatalf("%s:%d: %v", path, len(out)+1, err)
		}
		out = append(out, c)
	}
	if err := lines.Err(); err != nil {
		tb.Fatal(err)
	}
	return out
}

func save(tb testing.TB, path string, cases []Case) {
	tb.Helper()
	var b bytes.Buffer
	enc := json.NewEncoder(&b)
	enc.SetEscapeHTML(false)
	for _, c := range cases {
		if err := enc.Encode(c); err != nil {
			tb.Fatal(err)
		}
	}
	if err := os.WriteFile(path, b.Bytes(), 0o600); err != nil {
		tb.Fatal(err)
	}
}

type World struct {
	suite Suite
	base  string
	roots map[string]string
}

func NewWorld(tb testing.TB, s Suite) *World {
	tb.Helper()
	if s.Home == "" {
		s.Home = "house"
	}
	base, err := filepath.EvalSymlinks(tb.TempDir())
	if err != nil {
		tb.Fatal(err)
	}
	raw, err := os.ReadFile(filepath.Join(s.Data, "layouts.json"))
	if err != nil {
		tb.Fatal(err)
	}
	var layouts map[string]Layout
	if err := json.Unmarshal(raw, &layouts); err != nil {
		tb.Fatal(err)
	}
	w := &World{suite: s, base: base, roots: map[string]string{}}
	for name, l := range layouts {
		root := filepath.Join(base, name)
		w.roots[name] = root
		w.build(tb, root, l)
	}
	return w
}

func (w *World) build(tb testing.TB, root string, l Layout) {
	tb.Helper()
	must := func(err error) {
		if err != nil {
			tb.Fatal(err)
		}
	}
	for _, d := range append([]string{w.suite.Home, "tmp", "work"}, l.Dirs...) {
		must(os.MkdirAll(filepath.Join(root, d), 0o700))
	}
	for name, text := range l.Files {
		must(os.MkdirAll(filepath.Dir(filepath.Join(root, name)), 0o700))
		must(os.WriteFile(filepath.Join(root, name), []byte(w.fill(text, root)), 0o600))
	}
	for name, target := range l.Links {
		must(os.MkdirAll(filepath.Dir(filepath.Join(root, name)), 0o700))
		must(os.Symlink(w.fill(target, root), filepath.Join(root, name)))
	}
	for name, head := range l.Repos {
		dir := filepath.Join(root, name)
		must(os.MkdirAll(dir, 0o700))
		for _, args := range [][]string{{"init", "-q"}, {"symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/" + head}} {
			cmd := exec.Command("git", args...)
			cmd.Dir, cmd.Env = dir, w.environment(root, Case{})
			if out, err := cmd.CombinedOutput(); err != nil {
				tb.Fatalf("git %v: %v\n%s", args, err, out)
			}
		}
	}
}

func (w *World) fill(s, root string) string {
	return strings.NewReplacer(RootMark, root, AccountMark, w.suite.Account).Replace(s)
}

func (w *World) mask(s, root string) string {
	s = strings.ReplaceAll(s, root, RootMark)
	if w.suite.Account != "" {
		s = strings.ReplaceAll(s, w.suite.Account, AccountMark)
	}
	return s
}

func (w *World) environment(root string, c Case) []string {
	env := map[string]string{
		"PATH": os.Getenv("PATH"), "LANG": "C.UTF-8", "HOME": root + "/" + w.suite.Home, "TMPDIR": root + "/tmp",
		"GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1", "GIT_CEILING_DIRECTORIES": root,
	}
	for k, v := range c.Env {
		env[k] = w.fill(v, root)
	}
	for _, k := range c.Unset {
		delete(env, k)
	}
	var out []string
	for k, v := range env {
		out = append(out, k+"="+v)
	}
	slices.Sort(out)
	return out
}

func (w *World) input(c Case) (guards.Input, string) {
	layout := c.Layout
	if layout == "" {
		layout = "plain"
	}
	root, ok := w.roots[layout]
	if !ok {
		panic("unknown layout " + layout)
	}
	dir := c.Dir
	if dir == "" {
		dir = "work"
	}
	return guards.Input{
		Payload: []byte(w.fill(c.Payload(), root)),
		Env:     w.environment(root, c),
		Dir:     filepath.Join(root, dir),
		Root:    filepath.Dir(filepath.Dir(filepath.Dir(w.suite.Script))),
		Script:  w.suite.Script,
	}, root
}

func (w *World) Go(c Case) Answer {
	answer, _ := w.ask(c)
	return answer
}

func (w *World) ask(c Case) (Answer, error) {
	in, root := w.input(c)
	d, err := w.suite.Check(in)
	message := d.Message
	if err != nil && !d.Refuse {
		message = "a fault that does not refuse: " + err.Error()
	}
	answer := Answer{Refuse: d.Refuse, Message: w.mask(message, root)}
	if a := d.Attempt; a != nil {
		answer.Row = w.mask(row(a.Action, physical(in.Dir, a.File), a.Session), root)
	}
	return answer, err
}

func row(action, file, session string) string { return action + " | " + file + " | " + session }

func physical(dir, file string) string {
	if !filepath.IsAbs(file) {
		file = dir + "/" + file
	}
	file = filepath.Clean(file)
	if p, err := filepath.EvalSymlinks(file); err == nil {
		return p
	}
	if p, err := filepath.EvalSymlinks(filepath.Dir(file)); err == nil {
		return filepath.Join(p, filepath.Base(file))
	}
	return file
}

func auditRow(tb testing.TB, dir string) string {
	tb.Helper()
	raw, err := os.ReadFile(filepath.Join(dir, "audit.jsonl"))
	if err != nil {
		return ""
	}
	var r struct{ Action, File, Session string }
	if err := json.Unmarshal(raw, &r); err != nil {
		tb.Errorf("audit row %q: %v", raw, err)
	}
	return row(r.Action, r.File, r.Session)
}

func shellPath() string {
	if p := os.Getenv("GUARD_BASH"); p != "" {
		return p
	}
	return systemBash
}

func (w *World) Shell(tb testing.TB, c Case, wait time.Duration) Answer {
	tb.Helper()
	in, root := w.input(c)
	ctx, cancel := context.WithTimeout(context.Background(), wait)
	defer cancel()
	bash := shellPath()
	if w.suite.Runner && os.Getenv("GUARD_BASH") == "" {
		if first, err := exec.LookPath("bash"); err == nil {
			bash = first
		}
	}
	cmd := exec.CommandContext(ctx, bash, w.suite.Script)
	cmd.Dir, cmd.Env, cmd.Stdin = in.Dir, append(in.Env, "PWD="+in.Dir), bytes.NewReader(in.Payload)
	audit := filepath.Join(w.base, "audit-"+c.Name)
	if w.suite.Audited {
		cmd.Env = append(cmd.Env, "HIMMEL_CONFIG_AUDIT_DIR="+audit)
	}
	cmd.SysProcAttr = &syscall.SysProcAttr{Setpgid: true}
	cmd.Cancel = func() error { return syscall.Kill(-cmd.Process.Pid, syscall.SIGKILL) }
	cmd.WaitDelay = time.Second
	var stdout, stderr bytes.Buffer
	cmd.Stderr = &stderr
	if w.suite.Runner {
		cmd.Stdout = &stdout
	}
	err := cmd.Run()
	if ctx.Err() != nil {
		return Answer{Silent: true}
	}
	var exit *exec.ExitError
	if err != nil && !errors.As(err, &exit) {
		tb.Errorf("%s: the script did not run: %v", c.Name, err)
		return Answer{Silent: true}
	}
	code := cmd.ProcessState.ExitCode()
	message := stderr.String()
	if !w.suite.Exact {
		message = ownWords.ReplaceAllString(message, "")
	}
	message = w.mask(message, root)
	switch {
	case code == 0 && w.suite.Runner:
		message = ""
	case code != 0 && code != 2:
		message = fmt.Sprintf("exit status %d: %s", code, message)
	}
	if stdout.Len() > 0 {
		message = "stdout " + w.mask(stdout.String(), root) + "\n" + message
	}
	answer := Answer{Refuse: code != 0, Message: message}
	if w.suite.Audited {
		answer.Row = w.mask(auditRow(tb, audit), root)
	}
	return answer
}

// ownWords is what bash itself puts into a message: where in the script a fault
// arose, and newer versions' note about a NUL byte.
var ownWords = regexp.MustCompile(`(?m)^\S+\.sh: line \d+: (warning: command substitution: ignored null byte in input\n)?`)

func forEach(cases []Case, do func(i int)) {
	var wg sync.WaitGroup
	next := make(chan int)
	for range workers {
		wg.Go(func() {
			for i := range next {
				do(i)
			}
		})
	}
	for i := range cases {
		next <- i
	}
	close(next)
	wg.Wait()
}

func shorten(s string) string {
	if len(s) > 600 {
		return s[:300] + " … " + s[len(s)-300:]
	}
	return s
}

// recordedOn is the system whose answers testdata holds. Elsewhere bash, tr and
// readlink differ in small ways, so there the script's own answer is the measure.
const recordedOn = "darwin"

// Compare checks every case against its recorded answer and runs the script for
// every fourth, or for all with GUARD_ALL=1 or where nothing is recorded.
func Compare(t *testing.T, s Suite, record bool) {
	t.Helper()
	recorded := runtime.GOOS == recordedOn
	thorough := !recorded || os.Getenv("GUARD_ALL") != ""
	if testing.Short() && !recorded {
		t.Skip("the recorded answers are those of " + recordedOn)
	}
	path := filepath.Join(s.Data, "cases.jsonl")
	cases := Load(t, path)
	w := NewWorld(t, s)
	only := os.Getenv("GUARD_CASES")
	var mu sync.Mutex
	var silent, toBash []string
	wait := defaultWait
	if record {
		wait = recordWait
	}
	forEach(cases, func(i int) {
		c := cases[i]
		if !strings.HasPrefix(c.Name, only) {
			return
		}
		got := w.Go(c)
		want := Answer{Refuse: c.Refuse, Message: c.Message, Row: c.Row}
		if record || (!testing.Short() && (thorough || i%4 == 0) && !(c.Endless && recorded && shellPath() == systemBash)) {
			switch script := w.Shell(t, c, wait); {
			case script.Silent:
				mu.Lock()
				silent = append(silent, c.Name)
				mu.Unlock()
			case !recorded:
				want = script
			case record:
				want = script
				cases[i].Refuse, cases[i].Message, cases[i].Row = script.Refuse, script.Message, script.Row
			case script != want:
				t.Errorf("%s: the script's answer is no longer the recorded one\n input %s\n now  %+v\n then %+v", c.Name, shorten(c.Payload()), script, want)
			}
		}
		switch {
		case handed(c, got):
			mu.Lock()
			toBash = append(toBash, c.Name)
			mu.Unlock()
		case got != want:
			t.Errorf("%s: answers differ\n input  %s\n env    %v\n script %+v\n go     %+v", c.Name, shorten(c.Payload()), c.Env, want, got)
		}
	})
	if len(toBash) > 0 {
		t.Logf("%d of %d inputs: no answer in Go, the bash file answers", len(toBash), len(cases))
	}
	if len(silent) > 0 {
		t.Logf("%d of %d inputs: the script gave no answer in %v here, so the recorded answer counts: %s", len(silent), len(cases), wait, strings.Join(silent, " "))
	}
	if record {
		save(t, path, cases)
	}
}

// Marked reports whether a check left a file, named from the plain layout's root.
func (w *World) Marked(name string) bool {
	_, err := os.Stat(filepath.Join(w.roots["plain"], name))
	return err == nil
}
