package replay

import (
	"errors"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
)

const repoRoot = "../../../.."

type echoPinned struct{}

func (echoPinned) Run(s Snapshot) (string, string, error) { return s.ExpectToken, s.ExpectLane, nil }

func baseCfg(t *testing.T) Config {
	t.Helper()
	return Config{FixturesDir: "testdata", CorpusDir: "testdata/samples", RepoRoot: repoRoot, Scratch: t.TempDir()}
}

func mustRun(t *testing.T, cfg Config) *Report {
	t.Helper()
	rep, err := Run(cfg)
	if err != nil {
		t.Fatal(err)
	}
	return rep
}

// copyTree copies testdata to a scratch directory so a case can break it.
func copyTree(t *testing.T) string {
	t.Helper()
	dst := t.TempDir()
	err := filepath.Walk("testdata", func(p string, fi os.FileInfo, err error) error {
		if err != nil {
			return err
		}
		rel, _ := filepath.Rel("testdata", p)
		if fi.IsDir() {
			return os.MkdirAll(filepath.Join(dst, rel), 0o755)
		}
		b, err := os.ReadFile(p)
		if err != nil {
			return err
		}
		return os.WriteFile(filepath.Join(dst, rel), b, 0o644)
	})
	if err != nil {
		t.Fatal(err)
	}
	return dst
}

func edit(t *testing.T, root, rel, from, to string) {
	t.Helper()
	p := filepath.Join(root, rel)
	b, err := os.ReadFile(p)
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(string(b), from) {
		t.Fatalf("%s lacks %q", rel, from)
	}
	if err := os.WriteFile(p, []byte(strings.Replace(string(b), from, to, 1)), 0o644); err != nil {
		t.Fatal(err)
	}
}

func redWith(t *testing.T, cfg Config, want string) {
	t.Helper()
	rep := mustRun(t, cfg)
	if !rep.Failed() || !strings.Contains(rep.Text, want) {
		t.Fatalf("want a red run mentioning %q, got:\n%s", want, rep.Text)
	}
}

func TestGoldenReportAndPinnedPrograms(t *testing.T) {
	rep := mustRun(t, baseCfg(t))
	if rep.Failed() {
		t.Fatalf("committed fixtures are red:\n%s", rep.Text)
	}
	want, err := os.ReadFile("testdata/golden-report.txt")
	if err != nil {
		t.Fatal(err)
	}
	expected := string(want)
	if runtime.GOOS != "darwin" {
		expected = strings.Replace(expected, "darwin-platform: token=PROCEED lane=native delta=- ok", "darwin-platform: token=PROCEED lane=native delta=- token-only (Darwin unverified)", 1)
	}
	if rep.Text != expected {
		t.Fatalf("report differs from golden:\n%s", rep.Text)
	}
}

func TestTwoRunsPrintTheSameReport(t *testing.T) {
	cfg := baseCfg(t)
	cfg.Pinned = echoPinned{}
	a, b := mustRun(t, cfg), mustRun(t, cfg)
	if a.Text != b.Text {
		t.Fatalf("reports differ:\n%s\n---\n%s", a.Text, b.Text)
	}
}

func TestRefusesWithoutInputDirectories(t *testing.T) {
	for _, cfg := range []Config{{}, {FixturesDir: "testdata"}, {CorpusDir: "testdata/samples"}} {
		cfg.RepoRoot = repoRoot
		if _, err := Run(cfg); !errors.Is(err, ErrNoInput) {
			t.Fatalf("want ErrNoInput, got %v", err)
		}
	}
	cfg := baseCfg(t)
	cfg.CorpusDir = filepath.Join(t.TempDir(), "absent")
	if _, err := Run(cfg); err == nil {
		t.Fatal("a missing corpus directory must be refused")
	}
}

func TestRejectsSymlinkedInput(t *testing.T) {
	cfg := baseCfg(t)
	cfg.Pinned = echoPinned{}
	fx := copyTree(t)
	if err := os.Symlink(filepath.Join(fx, "deltas.json"), filepath.Join(fx, "link.json")); err != nil {
		t.Fatal(err)
	}
	cfg.FixturesDir = fx
	if _, err := Run(cfg); !errors.Is(err, ErrSymlink) {
		t.Fatalf("symlink in fixtures: %v", err)
	}
	cfg.FixturesDir = "testdata"
	corpus := t.TempDir()
	if err := os.Symlink(filepath.Join("testdata", "samples", "cadence-ledger.jsonl"), filepath.Join(corpus, "cadence-ledger.jsonl")); err != nil {
		t.Fatal(err)
	}
	cfg.CorpusDir = corpus
	if _, err := Run(cfg); !errors.Is(err, ErrSymlink) {
		t.Fatalf("symlink in corpus: %v", err)
	}
	link := filepath.Join(t.TempDir(), "fx")
	if err := os.Symlink(copyTree(t), link); err != nil {
		t.Fatal(err)
	}
	for _, suffix := range []string{"", "/", "/."} {
		cfg.FixturesDir, cfg.CorpusDir = link+suffix, "testdata/samples"
		if _, err := Run(cfg); !errors.Is(err, ErrSymlink) {
			t.Errorf("symlinked directory with suffix %q: %v", suffix, err)
		}
	}
}

func TestLeavesInputUnchanged(t *testing.T) {
	before, _ := treeDigest("testdata")
	mustRun(t, baseCfg(t))
	after, _ := treeDigest("testdata")
	if before != after {
		t.Fatal("a replay changed its inputs")
	}
}

func TestRedCases(t *testing.T) {
	cases := []struct {
		name, want string
		mutate     func(t *testing.T, fx, corpus string)
	}{
		{"a Go-only fixture line removed", "missing required fixture class goonly:LOCKED", func(t *testing.T, fx, _ string) {
			edit(t, fx, "goonly/cases.jsonl", `{"class":"LOCKED","input":{"fact":"control_state_unverified"},"expect":"LOCKED"}`+"\n", "")
		}},
		{"a parity fixture line removed", "missing required fixture class parity:weekly-only", func(t *testing.T, fx, _ string) {
			p := filepath.Join(fx, "parity/snapshots.jsonl")
			b, _ := os.ReadFile(p)
			var keep []string
			for _, l := range strings.Split(string(b), "\n") {
				if !strings.Contains(l, `"class":"weekly-only"`) {
					keep = append(keep, l)
				}
			}
			os.WriteFile(p, []byte(strings.Join(keep, "\n")), 0o644)
		}},
		{"a changed Go-only expectation", "goonly BUSY", func(t *testing.T, fx, _ string) {
			edit(t, fx, "goonly/cases.jsonl", `"fact":"store_write_lock_timeout"},"expect":"BUSY"`, `"fact":"store_write_lock_timeout"},"expect":"LOCKED"`)
		}},
		{"a changed legacy token", "legacy projection", func(t *testing.T, fx, _ string) {
			edit(t, fx, "parity/snapshots.jsonl", `"expect_token":"BANK-STALE"`, `"expect_token":"PROCEED"`)
		}},
		{"an unlisted admission difference", "is not an approved reason code", func(t *testing.T, fx, _ string) {
			edit(t, fx, "deltas.json", `"token_map"`, `"other"`)
		}},
		{"a changed cadence verdict", "no listed reason", func(t *testing.T, _, c string) {
			edit(t, c, "cadence-ledger.jsonl", `"verdict":"BANK-STALE"`, `"verdict":"PROCEED"`)
		}},
		{"lost demonstrated route coverage", "demonstrated coverage lost", func(t *testing.T, fx, _ string) {
			edit(t, fx, "route/coverage.json", `"X1"`, `"X1","Z9"`)
		}},
		{"a changed recorded route rule", "route line 3: recorded", func(t *testing.T, _, c string) {
			edit(t, c, "route-ledger.jsonl", `"rule":"H1"`, `"rule":"F-J1"`)
		}},
		{"a changed route model", "route line 3: recorded", func(t *testing.T, _, c string) {
			edit(t, c, "route-ledger.jsonl", `"rule":"H1","table_version":"2026-11-28.1","model":"claude-haiku-5-5"`, `"rule":"H1","table_version":"2026-11-28.1","model":"some-other-model"`)
		}},
		{"a route row without its class", "route rule H1: demonstrated coverage lost", func(t *testing.T, _, c string) {
			edit(t, c, "route-ledger.jsonl", `,"class":"leaf"`, "")
		}},
		{"a disposition naming no rule case", "covered by a rule case", func(t *testing.T, fx, _ string) {
			edit(t, fx, "dispositions.json", "route-rule-fixture-E1", "route-rule-fixture-E9")
		}},
		{"a rule case its table does not give", "route rule case route-rule-fixture-E1", func(t *testing.T, fx, _ string) {
			edit(t, fx, "route/rule-cases.jsonl", `"class":"leaf-high"`, `"class":"leaf"`)
		}},
		{"no eligible history without rule cases", "route rule F-J1: no eligible row", func(t *testing.T, fx, c string) {
			edit(t, fx, "dispositions.json", `"route_no_eligible_history": false`, `"route_no_eligible_history": true`)
			edit(t, fx, "route/coverage.json", `"F-J1", "H1", "X1"`, "")
			p := filepath.Join(c, "route-ledger.jsonl")
			b, _ := os.ReadFile(p)
			s := strings.NewReplacer(`"2026-11-28.1"`, `"2099-01-01.1"`, `"2026-12-01.1"`, `"2099-01-01.1"`).Replace(string(b))
			os.WriteFile(p, []byte(s), 0o644)
		}},
		{"a listed station that explains every row", "nothing was replayed", func(t *testing.T, fx, c string) {
			edit(t, fx, "dispositions.json", `"bbbbbbbbbbbbbbbb"`, `"bbbbbbbbbbbbbbbb", "aaaaaaaaaaaaaaaa"`)
			p := filepath.Join(c, "cadence-ledger.jsonl")
			b, _ := os.ReadFile(p)
			s := strings.NewReplacer(`"verdict":"PROCEED"`, `"verdict":"BANK-STALE"`, `"verdict":"BANK-STALE"`, `"verdict":"PROCEED"`).Replace(string(b))
			os.WriteFile(p, []byte(s), 0o644)
		}},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			fx := copyTree(t)
			corpus := filepath.Join(fx, "samples")
			tc.mutate(t, fx, corpus)
			cfg := baseCfg(t)
			cfg.FixturesDir, cfg.CorpusDir, cfg.Pinned = fx, corpus, echoPinned{}
			redWith(t, cfg, tc.want)
		})
	}
}

func TestLegacyDriftFailsTheRun(t *testing.T) {
	fx := copyTree(t)
	edit(t, fx, "pins.json", `"scripts/lib/usage-lift.sh": "`, `"scripts/lib/usage-lift.sh": "0`)
	cfg := baseCfg(t)
	cfg.FixturesDir, cfg.CorpusDir, cfg.Pinned = fx, filepath.Join(fx, "samples"), echoPinned{}
	redWith(t, cfg, "legacy drift")
}

func TestPinnedDifferenceFailsTheRun(t *testing.T) {
	fx := copyTree(t)
	edit(t, fx, "parity/snapshots.jsonl", `"expect_lane":"claudex"`, `"expect_lane":"native"`)
	cfg := baseCfg(t)
	cfg.FixturesDir, cfg.CorpusDir = fx, filepath.Join(fx, "samples")
	redWith(t, cfg, "pinned program gave")
}

func TestManifestMatchesRequiredClasses(t *testing.T) {
	fx := copyTree(t)
	edit(t, fx, "goonly/required.txt", "LOCKED\n", "")
	cfg := baseCfg(t)
	cfg.FixturesDir, cfg.CorpusDir, cfg.Pinned = fx, filepath.Join(fx, "samples"), echoPinned{}
	if _, err := Run(cfg); err == nil {
		t.Fatal("a shortened manifest must be refused")
	}
}

func TestCentiPointSum(t *testing.T) {
	out, err := ReferenceGo{}.Decide([]byte(`{"fact":"sum_cp","parts":["80.01","4.99"],"limit":"85"}`))
	if err != nil || out != "ADMIT" {
		t.Fatalf("80.01 + 4.99 against 85: %q %v", out, err)
	}
	out, _ = ReferenceGo{}.Decide([]byte(`{"fact":"sum_cp","parts":["80.01","5.00"],"limit":"85"}`))
	if out != "REFUSE" {
		t.Fatalf("85.01 against 85: %q", out)
	}
}

func TestBalanceParsing(t *testing.T) {
	for _, tc := range []struct {
		in    string
		state int
		v     float64
	}{{"", 0, 0}, {"150.00", 1, 150}, {"-2.50", 1, -2.5}, {"10", 1, 10}, {"1.2.3", 2, 0}, {"-", 2, 0}, {"abc", 2, 0}, {".", 2, 0}} {
		got := parseBalance(tc.in)
		if got.State != tc.state || got.V != tc.v {
			t.Errorf("parseBalance(%q) = %+v, want state %d value %v", tc.in, got, tc.state, tc.v)
		}
	}
	if got := (Snapshot{Lane: "openrouter", OrCost: "150.00"}).input().OrBalance; !got.IsNum() || got.V != 150 {
		t.Errorf("a balance above 100 must stay a number, got %+v", got)
	}
}

func TestReadingParsing(t *testing.T) {
	for _, tc := range []struct {
		in   any
		want int
	}{{"20", 1}, {"0", 1}, {"100", 1}, {"100.5", 2}, {"01", 2}, {"1e1", 2}, {"-1", 2}, {"", 0}, {nil, 0}, {true, 2}} {
		if got := parseReading(tc.in).State; got != tc.want {
			t.Errorf("parseReading(%v) state %d, want %d", tc.in, got, tc.want)
		}
	}
}
