// Package bench holds the platform-gate-3 fixture: BenchmarkEvent times the
// hot path in process, TestGate3Process times it as cold processes.
package bench

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"math"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"testing"
	"time"

	"mvdan.cc/sh/v3/syntax"
)

const (
	childEnv = "HIMMEL_CORE_FIXTURE_CHILD"
	indexEnv = "HIMMEL_CORE_FIXTURE_INDEX"
	rulesEnv = "HIMMEL_CORE_FIXTURE_RULES"
	// projectMarker stands in for the project id file until the A1 index
	// names the real one.
	projectMarker = ".himmel"
)

type payload struct {
	SessionID string `json:"session_id"`
	Cwd       string `json:"cwd"`
	Event     string `json:"hook_event_name"`
	Tool      string `json:"tool_name"`
	ToolInput struct {
		Command string `json:"command"`
	} `json:"tool_input"`
}

// The compiled index (control-plane A1) does not exist yet, so the registry
// stands in for it.
type guard struct {
	ID           string   `json:"id"`
	Tier         string   `json:"tier"`
	MustRun      bool     `json:"mustRun"`
	DefaultMode  string   `json:"defaultMode"`
	AllowedModes []string `json:"allowedModes"`
	Harnesses    []string `json:"harnesses"`
	Script       string   `json:"script"`
}

type index struct {
	Guards []guard `json:"guards"`
}

type rule struct {
	ID  string `json:"id"`
	Lit string `json:"lit"`
	Re  string `json:"re"`
}

type ruleSet struct {
	Rules []rule `json:"rules"`
}

type result struct {
	Project  string
	Selected int
	Stmts    int
	Hits     []string
}

func (r result) verdict() string {
	if len(r.Hits) > 0 {
		return "deny"
	}
	return "allow"
}

func event(in io.Reader, indexPath, rulesPath string) (result, error) {
	var res result
	var p payload
	if err := json.NewDecoder(in).Decode(&p); err != nil {
		return res, fmt.Errorf("payload: %w", err)
	}
	var idx index
	if err := decodeFile(indexPath, &idx); err != nil {
		return res, fmt.Errorf("index: %w", err)
	}
	if len(idx.Guards) == 0 {
		return res, errors.New("index: no guards")
	}
	proj, err := resolveProject(p.Cwd)
	if err != nil {
		return res, err
	}
	res.Project = proj
	for _, g := range idx.Guards {
		if g.DefaultMode != "off" && slices.Contains(g.Harnesses, "claude") {
			res.Selected++
		}
	}
	f, err := syntax.NewParser(syntax.Variant(syntax.LangBash)).Parse(strings.NewReader(p.ToolInput.Command), "")
	if err != nil {
		return res, fmt.Errorf("parse: %w", err)
	}
	res.Stmts = len(f.Stmts)
	var rs ruleSet
	if err := decodeFile(rulesPath, &rs); err != nil {
		return res, fmt.Errorf("rules: %w", err)
	}
	cmd := p.ToolInput.Command
	for _, r := range rs.Rules {
		if !strings.Contains(cmd, r.Lit) {
			continue
		}
		re, err := regexp.Compile(r.Re)
		if err != nil {
			return res, fmt.Errorf("rule %s: %w", r.ID, err)
		}
		if re.MatchString(cmd) {
			res.Hits = append(res.Hits, r.ID)
		}
	}
	return res, nil
}

func decodeFile(path string, v any) error {
	b, err := os.ReadFile(path)
	if err != nil {
		return err
	}
	return json.Unmarshal(b, v)
}

func resolveProject(cwd string) (string, error) {
	if !filepath.IsAbs(cwd) {
		return "", fmt.Errorf("cwd %q is not absolute", cwd)
	}
	for dir := filepath.Clean(cwd); ; dir = filepath.Dir(dir) {
		if _, err := os.Stat(filepath.Join(dir, projectMarker)); err == nil {
			return dir, nil
		}
		if dir == filepath.Dir(dir) {
			return "", fmt.Errorf("no project above %s", cwd)
		}
	}
}

func TestMain(m *testing.M) {
	if os.Getenv(childEnv) == "1" {
		res, err := event(os.Stdin, os.Getenv(indexEnv), os.Getenv(rulesEnv))
		if err != nil {
			fmt.Fprintln(os.Stderr, err)
			os.Exit(1)
		}
		fmt.Println(res.verdict())
		os.Exit(0)
	}
	os.Exit(m.Run())
}

type fixture struct {
	index, rules, project string
	payloads              map[string][]byte
}

func newFixture(tb testing.TB) fixture {
	tb.Helper()
	fx := fixture{
		index:    mustAbs(tb, "../../scripts/guardrails/guards.json"),
		rules:    mustAbs(tb, "testdata/rules.json"),
		project:  filepath.Join(tb.TempDir(), "proj"),
		payloads: map[string][]byte{},
	}
	if err := os.MkdirAll(filepath.Join(fx.project, projectMarker), 0o755); err != nil {
		tb.Fatal(err)
	}
	sub := filepath.Join(fx.project, "clone", "docs")
	if err := os.MkdirAll(sub, 0o755); err != nil {
		tb.Fatal(err)
	}
	for _, name := range []string{"short", "long"} {
		b, err := os.ReadFile("testdata/pre-bash-" + name + ".json")
		if err != nil {
			tb.Fatal(err)
		}
		fx.payloads[name] = withField(tb, b, "cwd", sub)
	}
	return fx
}

func mustAbs(tb testing.TB, p string) string {
	tb.Helper()
	a, err := filepath.Abs(p)
	if err != nil {
		tb.Fatal(err)
	}
	return a
}

func withCommand(tb testing.TB, base []byte, cmd string) []byte {
	tb.Helper()
	return withField(tb, base, "tool_input", map[string]any{"command": cmd})
}

func withField(tb testing.TB, base []byte, key string, v any) []byte {
	tb.Helper()
	var m map[string]any
	if err := json.Unmarshal(base, &m); err != nil {
		tb.Fatal(err)
	}
	m[key] = v
	b, err := json.Marshal(m)
	if err != nil {
		tb.Fatal(err)
	}
	return b
}

func TestEvent(t *testing.T) {
	fx := newFixture(t)
	cases := []struct {
		name    string
		payload []byte
		verdict string
		hit     string
		stmts   int
	}{
		{"short allows", fx.payloads["short"], "allow", "", 1},
		{"long allows", fx.payloads["long"], "allow", "", 3},
		{"force push denies", withCommand(t, fx.payloads["short"], "git push --force origin main"), "deny", "git-push-force", 1},
		{"stash in a compound denies", withCommand(t, fx.payloads["short"], "cd x && git stash"), "deny", "git-stash", 1},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			res, err := event(bytes.NewReader(c.payload), fx.index, fx.rules)
			if err != nil {
				t.Fatal(err)
			}
			if res.verdict() != c.verdict {
				t.Fatalf("verdict %s (hits %v), want %s", res.verdict(), res.Hits, c.verdict)
			}
			if c.hit != "" && !slices.Contains(res.Hits, c.hit) {
				t.Errorf("hits %v lack %s", res.Hits, c.hit)
			}
			if res.Stmts != c.stmts {
				t.Errorf("stmts %d, want %d", res.Stmts, c.stmts)
			}
			if res.Project != fx.project {
				t.Errorf("project %s, want %s", res.Project, fx.project)
			}
			if res.Selected == 0 {
				t.Error("no guards selected")
			}
		})
	}
}

func TestEventRulesCount(t *testing.T) {
	var rs ruleSet
	if err := decodeFile("testdata/rules.json", &rs); err != nil {
		t.Fatal(err)
	}
	if len(rs.Rules) != 282 {
		t.Fatalf("gate 3 names 282 rules, fixture has %d", len(rs.Rules))
	}
}

func TestEventErrors(t *testing.T) {
	fx := newFixture(t)
	root := string(filepath.Separator)
	if _, err := os.Stat(filepath.Join(root, projectMarker)); err == nil {
		t.Fatalf("precondition: %s holds %s", root, projectMarker)
	}
	outside := withField(t, withCommand(t, fx.payloads["short"], "ls"), "cwd", root)
	cases := []struct {
		name         string
		payload      []byte
		index, rules string
	}{
		{"bad payload", []byte("{"), fx.index, fx.rules},
		{"missing index", fx.payloads["short"], filepath.Join(t.TempDir(), "none.json"), fx.rules},
		{"missing rules", fx.payloads["short"], fx.index, filepath.Join(t.TempDir(), "none.json")},
		{"no project", outside, fx.index, fx.rules},
		{"unparsable command", withCommand(t, fx.payloads["short"], "echo ("), fx.index, fx.rules},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			if _, err := event(bytes.NewReader(c.payload), c.index, c.rules); err == nil {
				t.Fatal("want an error")
			}
		})
	}
}

func BenchmarkEvent(b *testing.B) {
	fx := newFixture(b)
	for _, name := range []string{"short", "long"} {
		b.Run(name, func(b *testing.B) {
			for b.Loop() {
				if _, err := event(bytes.NewReader(fx.payloads[name]), fx.index, fx.rules); err != nil {
					b.Fatal(err)
				}
			}
		})
	}
}

func TestGate3Process(t *testing.T) {
	s := os.Getenv("HIMMEL_CORE_GATE3_RUNS")
	if s == "" {
		t.Skip("set HIMMEL_CORE_GATE3_RUNS to run the platform gate")
	}
	runs, err := strconv.Atoi(s)
	if err != nil || runs <= 0 {
		t.Fatalf("HIMMEL_CORE_GATE3_RUNS=%q: want a positive count", s)
	}
	var capMS float64
	if s := os.Getenv("HIMMEL_CORE_GATE3_P95_MS"); s != "" {
		if capMS, err = strconv.ParseFloat(s, 64); err != nil || !(capMS > 0) || math.IsInf(capMS, 1) {
			t.Fatalf("HIMMEL_CORE_GATE3_P95_MS=%q: want a positive number of ms", s)
		}
	}
	fx := newFixture(t)
	self, err := os.Executable()
	if err != nil {
		t.Fatal(err)
	}
	env := append(os.Environ(), childEnv+"=1", indexEnv+"="+fx.index, rulesEnv+"="+fx.rules)
	for _, name := range []string{"short", "long"} {
		ms := make([]float64, 0, runs)
		for range runs {
			cmd := exec.CommandContext(t.Context(), self)
			cmd.Env = env
			cmd.Stdin = bytes.NewReader(fx.payloads[name])
			var out bytes.Buffer
			cmd.Stdout = &out
			start := time.Now()
			err := cmd.Run()
			ms = append(ms, float64(time.Since(start).Microseconds())/1000)
			if err != nil || out.String() != "allow\n" {
				t.Fatalf("child %s: err %v, stdout %q", name, err, out.String())
			}
		}
		slices.Sort(ms)
		p50, p95, p99 := nearestRank(ms, 50), nearestRank(ms, 95), nearestRank(ms, 99)
		t.Logf("GATE3 payload=%s runs=%d p50=%.2fms p95=%.2fms p99=%.2fms", name, runs, p50, p95, p99)
		if capMS > 0 && p95 > capMS {
			t.Errorf("payload %s: p95 %.2f ms above the %.2f ms gate", name, p95, capMS)
		}
	}
}

func nearestRank(sorted []float64, p int) float64 {
	i := (p*len(sorted)+99)/100 - 1
	return sorted[max(i, 0)]
}

func TestNearestRank(t *testing.T) {
	s := make([]float64, 100)
	for i := range s {
		s[i] = float64(i + 1)
	}
	if nearestRank(s, 50) != 50 || nearestRank(s, 95) != 95 || nearestRank(s, 99) != 99 {
		t.Fatalf("nearestRank = %v %v %v", nearestRank(s, 50), nearestRank(s, 95), nearestRank(s, 99))
	}
	if nearestRank([]float64{7}, 95) != 7 {
		t.Fatal("single sample")
	}
}
