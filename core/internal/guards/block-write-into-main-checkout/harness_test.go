package maincheckout

import (
	"bufio"
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"maps"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"sync"
	"testing"
	"time"
)

type testCase struct {
	Name   string            `json:"name"`
	Layout string            `json:"lay"`
	In     string            `json:"in,omitempty"`
	Raw    []byte            `json:"inb,omitempty"`
	Env    map[string]string `json:"env,omitempty"`
	Dir    string            `json:"cwd,omitempty"`
	Modes  string            `json:"modes"`
	Want   map[string]string `json:"want,omitempty"`
}

var (
	uid     = strconv.Itoa(os.Geteuid())
	fillUID = strings.NewReplacer("{UID}", uid)
)

type entryOf struct {
	Type string `json:"t"`
	Text string `json:"v"`
	Raw  []byte `json:"b"`
	Copy string `json:"c"`
	Exec int    `json:"x"`
	Mode uint32 `json:"m"`
}

type bench struct {
	top     string
	hooks   string
	layouts map[string]map[string]entryOf
	built   map[string]*sync.Once
	limit   time.Duration
}

const tooSlow = "no answer in time"

const noAnswer = "no answer"

func hooksDir(t testing.TB) string {
	t.Helper()
	dir, err := filepath.Abs("../../../../scripts/hooks")
	if err != nil {
		t.Fatal(err)
	}
	return dir
}

func newBench(t testing.TB) *bench {
	t.Helper()
	base := os.Getenv("MAINCHECKOUT_TEST_ROOT")
	if base == "" {
		cache, err := os.UserCacheDir()
		if err != nil {
			t.Skip("no folder outside the temporary ones:", err)
		}
		base = cache
	}
	if err := os.MkdirAll(base, 0o755); err != nil {
		t.Skip("no folder outside the temporary ones:", err)
	}
	base, err := filepath.EvalSymlinks(base)
	if err != nil {
		t.Fatal(err)
	}
	if isTemp(strings.ToLower(base)) {
		t.Skip("set MAINCHECKOUT_TEST_ROOT to a folder outside the temporary ones")
	}
	top, err := os.MkdirTemp(base, ".acme-")
	if err != nil {
		t.Skip(err)
	}
	t.Cleanup(func() {
		_ = filepath.WalkDir(top, func(p string, d os.DirEntry, err error) error {
			if err == nil && d.IsDir() {
				return os.Chmod(p, 0o755)
			}
			return nil
		})
		if err := os.RemoveAll(top); err != nil {
			t.Error(err)
		}
	})
	b := &bench{limit: 10 * time.Minute, top: top, hooks: hooksDir(t), built: map[string]*sync.Once{}}
	data, err := os.ReadFile("testdata/layouts.json")
	if err != nil {
		t.Fatal(err)
	}
	if err := json.Unmarshal(data, &b.layouts); err != nil {
		t.Fatal(err)
	}
	for id := range b.layouts {
		b.built[id] = new(sync.Once)
	}
	return b
}

func (b *bench) root(t testing.TB, id string) string {
	t.Helper()
	root := filepath.Join(b.top, "x"+id)
	once := b.built[id]
	if once == nil {
		t.Fatalf("no layout %q", id)
	}
	once.Do(func() {
		tree := maps.Clone(b.layouts["base"])
		for name, e := range b.layouts[id] {
			if e.Type == "-" {
				delete(tree, name)
			} else {
				tree[name] = e
			}
		}
		b.build(t, root, tree)
	})
	return root
}

func (b *bench) build(t testing.TB, root string, tree map[string]entryOf) {
	t.Helper()
	must := func(err error) {
		t.Helper()
		if err != nil {
			t.Fatal(err)
		}
	}
	names := make([]string, 0, len(tree))
	for n := range tree {
		names = append(names, n)
	}
	slices.Sort(names)
	must(os.MkdirAll(root, 0o755))
	for _, n := range names {
		e := tree[n]
		p := filepath.Join(root, fillUID.Replace(n))
		must(os.MkdirAll(filepath.Dir(p), 0o755))
		switch e.Type {
		case "d":
			must(os.MkdirAll(p, 0o755))
		case "l":
			must(os.Symlink(strings.ReplaceAll(e.Text, "{ROOT}", root), p))
		default:
			data := e.Raw
			if data == nil {
				data = []byte(strings.ReplaceAll(e.Text, "{ROOT}", root))
			}
			if e.Copy != "" {
				var err error
				data, err = os.ReadFile(filepath.Join(b.hooks, "../..", e.Copy))
				must(err)
			}
			mode := os.FileMode(0o644)
			if e.Exec != 0 {
				mode = 0o755
			}
			must(os.WriteFile(p, data, mode))
		}
	}
	for _, n := range slices.Backward(names) {
		if m := tree[n].Mode; m != 0 {
			must(os.Chmod(filepath.Join(root, fillUID.Replace(n)), os.FileMode(m)))
		}
	}
}

func readCases(t testing.TB, file string) []testCase {
	t.Helper()
	f, err := os.Open(file)
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	var out []testCase
	s := bufio.NewScanner(f)
	s.Buffer(nil, 1<<24)
	for s.Scan() {
		var c testCase
		if err := json.Unmarshal(s.Bytes(), &c); err != nil {
			t.Fatalf("%s: %v", file, err)
		}
		out = append(out, c)
	}
	if err := s.Err(); err != nil {
		t.Fatal(err)
	}
	return out
}

type call struct {
	in       []byte
	env      []string
	dir      string
	sourced  bool
	replacer *strings.Replacer
}

func (b *bench) call(t testing.TB, c testCase, mode byte) call {
	t.Helper()
	root := b.root(t, c.Layout)
	fill := strings.NewReplacer("{ROOT}", root, "{HOOKS}", b.hooks, "{UID}", uid)
	env := map[string]string{
		"PATH":                os.Getenv("PATH"),
		"HOME":                root + "/user",
		"LANG":                "C.UTF-8",
		"TMPDIR":              b.top + "/no-tmp",
		"GIT_CONFIG_NOSYSTEM": "1",
		"GIT_CONFIG_GLOBAL":   root + "/user/.gitconfig",
	}
	for k, v := range c.Env {
		if v == "{UNSET}" {
			delete(env, k)
		} else {
			env[k] = fill.Replace(v)
		}
	}
	x := call{in: c.Raw, dir: root, sourced: mode == 's', replacer: strings.NewReplacer(root, "{ROOT}", b.hooks, "{HOOKS}", "/claude-"+uid+"/", "/claude-{UID}/")}
	if x.in == nil {
		x.in = []byte(fill.Replace(c.In))
	}
	if c.Dir != "" {
		x.dir = fill.Replace(c.Dir)
	}
	if x.sourced {
		env["CODEX_EXTERNAL_WRITES_OK"] = "1"
	}
	for k, v := range env {
		x.env = append(x.env, k+"="+v)
	}
	slices.Sort(x.env)
	return x
}

func (x call) answer(code int, message string) string {
	return x.replacer.Replace(fmt.Sprintf("%d\n%s", code, message))
}

func short(answer string) string {
	code, message, _ := strings.Cut(answer, "\n")
	if message == "" {
		return code
	}
	return fmt.Sprintf("%s %.6x", code, sha256.Sum256([]byte(message)))
}

func (x call) input(hooks string) Input {
	return Input{JSON: x.in, Env: x.env, Dir: x.dir, Scripts: hooks, Sourced: x.sourced}
}

func (b *bench) port(x call) string {
	r, err := Check(x.input(b.hooks))
	if errors.Is(err, ErrNoAnswer) {
		return noAnswer
	}
	code := 0
	if r.Refuse {
		code = 2
	}
	if err != nil {
		r.Message += err.Error()
	}
	return x.answer(code, r.Message)
}

// script is the answer of the shell script for the same call. Bash 3.2 can
// lose a write to a signal under load and says so; such a run counts for nothing.
func (b *bench) script(t testing.TB, x call) string {
	t.Helper()
	answer := ""
	for range 3 {
		if answer = b.scriptOnce(t, x); !strings.Contains(answer, "Interrupted system call") {
			break
		}
	}
	return answer
}

func (b *bench) scriptOnce(t testing.TB, x call) string {
	t.Helper()
	name := "block-write-into-main-checkout.sh"
	if x.sourced {
		name = "block-terminal-write-fence.sh"
	}
	ctx, cancel := context.WithTimeout(context.Background(), b.limit)
	defer cancel()
	c := exec.CommandContext(ctx, "/bin/bash", filepath.Join(b.hooks, name))
	c.Dir, c.Env = x.dir, x.env
	c.Stdin = bytes.NewReader(x.in)
	var stderr bytes.Buffer
	c.Stderr = &stderr
	err := c.Run()
	if ctx.Err() != nil {
		return tooSlow
	}
	var exit *exec.ExitError
	if err != nil && !errors.As(err, &exit) {
		t.Fatalf("%s: %v", name, err)
	}
	return x.answer(c.ProcessState.ExitCode(), stderr.String())
}

func (c testCase) text() string {
	if c.Raw != nil {
		return base64.StdEncoding.EncodeToString(c.Raw)
	}
	return c.In
}
