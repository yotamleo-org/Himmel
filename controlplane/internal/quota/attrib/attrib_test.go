package attrib

import (
	"errors"
	"go/parser"
	"go/token"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

type fakeAct struct {
	active func(from, to int64) bool
	err    error
}

func (f fakeAct) HimmelActive(_ string, from, to int64) (bool, error) {
	return f.active(from, to), f.err
}

type fakeTel struct {
	n   int64
	err error
}

func (f fakeTel) WeightedTokens(string, int64, int64) (int64, error) { return f.n, f.err }

func rd(at int64, cp int) Reading {
	return Reading{Account: "a1", Bank: "claude", Window: "5h", Epoch: 100, UsedCP: cp, ObservedAt: at, Known: true}
}

func identity(t *testing.T, s Split) {
	t.Helper()
	if s.UnattributedCP+s.OtherMinCP+s.MixedCP != s.TotalCP {
		t.Fatalf("identity broken: %+v", s)
	}
}

func always(v bool) func(int64, int64) bool { return func(int64, int64) bool { return v } }

func TestWorkedCase(t *testing.T) {
	s := Compute([]Reading{rd(0, 6200), rd(600, 6400)}, fakeAct{active: always(true)}, GapMaxS)
	if s.UnattributedCP != 6200 || s.MixedCP != 200 || s.OtherMinCP != 0 || s.TotalCP != 6400 || s.Degraded {
		t.Fatalf("%+v", s)
	}
	identity(t, s)
	want := "Total 64 % · before tracking 62 % · Himmel 0 to 2 % · Other at least 0 %"
	if got := Display(s, nil); got != want {
		t.Fatalf("%q", got)
	}
}

func TestOtherVersusMixed(t *testing.T) {
	act := fakeAct{active: func(from, to int64) bool { return from == 600 }}
	s := Compute([]Reading{rd(0, 1000), rd(600, 1300), rd(1200, 1450), rd(1800, 1450)}, act, GapMaxS)
	if s.OtherMinCP != 300 || s.MixedCP != 150 || s.UnattributedCP != 1000 || len(s.Mixed) != 1 {
		t.Fatalf("%+v", s)
	}
	identity(t, s)
}

func TestRebaseline(t *testing.T) {
	act := fakeAct{active: always(true)}
	// decrease
	s := Compute([]Reading{rd(0, 1000), rd(10, 1500), rd(20, 400), rd(30, 500)}, act, GapMaxS)
	if s.Rebaselines != 1 || s.UnattributedCP != 400 || s.MixedCP != 100 {
		t.Fatalf("decrease: %+v", s)
	}
	identity(t, s)
	// gap
	s = Compute([]Reading{rd(0, 1000), rd(GapMaxS+1, 1500)}, act, GapMaxS)
	if s.Rebaselines != 1 || s.UnattributedCP != 1500 || s.MixedCP != 0 {
		t.Fatalf("gap: %+v", s)
	}
	// exactly gap max is not a gap
	s = Compute([]Reading{rd(0, 1000), rd(GapMaxS, 1500)}, act, GapMaxS)
	if s.Rebaselines != 0 || s.MixedCP != 500 {
		t.Fatalf("edge: %+v", s)
	}
	// account change
	b := rd(10, 1100)
	b.Account = "a2"
	s = Compute([]Reading{rd(0, 1000), b}, act, GapMaxS)
	if s.Rebaselines != 1 || s.Account != "a2" || s.UnattributedCP != 1100 {
		t.Fatalf("account: %+v", s)
	}
}

func TestNewEpochStartsOver(t *testing.T) {
	old := rd(0, 9000)
	old.Epoch = 50
	s := Compute([]Reading{old, rd(10, 100), rd(20, 300)}, fakeAct{active: always(false)}, GapMaxS)
	if s.Epoch != 100 || s.UnattributedCP != 100 || s.OtherMinCP != 200 || s.Rebaselines != 0 {
		t.Fatalf("%+v", s)
	}
	identity(t, s)
}

func TestOutOfOrderAndUnknown(t *testing.T) {
	bad := rd(5, 9999)
	bad.Known = false
	s := Compute([]Reading{rd(20, 300), bad, rd(0, 100)}, fakeAct{active: always(false)}, GapMaxS)
	if !s.Degraded || s.OtherMinCP != 200 || s.TotalCP != 300 {
		t.Fatalf("%+v", s)
	}
	identity(t, s)
	// the same reason is reported once
	s = Compute([]Reading{bad, bad, rd(0, 100)}, nil, GapMaxS)
	if len(s.Reasons) != 1 {
		t.Fatalf("%v", s.Reasons)
	}
}

func TestDegradedSources(t *testing.T) {
	rs := []Reading{rd(0, 100), rd(10, 200), rd(20, 200)}
	s := Compute(rs, nil, GapMaxS)
	if !s.Degraded || s.MixedCP != 100 || s.OtherMinCP != 0 {
		t.Fatalf("nil act: %+v", s)
	}
	s = Compute(rs, fakeAct{active: always(false), err: errors.New("ledger down")}, GapMaxS)
	if !s.Degraded || s.MixedCP != 100 {
		t.Fatalf("err act: %+v", s)
	}
	identity(t, s)
}

func TestEmpty(t *testing.T) {
	for _, in := range [][]Reading{nil, {{Known: false}}} {
		s := Compute(in, nil, GapMaxS)
		if !s.Degraded || s.TotalCP != 0 {
			t.Fatalf("%+v", s)
		}
		_ = Display(s, nil)
	}
}

func TestLearnRateAndEstimate(t *testing.T) {
	if _, ok := LearnRate(nil); ok {
		t.Fatal("empty rate ok")
	}
	if _, ok := LearnRate([]RateSample{{DeltaCP: 5, WeightedTokens: 0}, {DeltaCP: -1, WeightedTokens: 9}}); ok {
		t.Fatal("unusable samples ok")
	}
	r, ok := LearnRate([]RateSample{{DeltaCP: 100, WeightedTokens: 1_000_000}, {DeltaCP: 100, WeightedTokens: 1_000_000}})
	if !ok || r.DeltaCP != 200 || r.Tokens != 2_000_000 {
		t.Fatalf("%+v", r)
	}
	s := Compute([]Reading{rd(0, 6200), rd(600, 6400)}, fakeAct{active: always(true)}, GapMaxS)
	if cp, ok := Estimate(s, fakeTel{n: 500_000}, r); !ok || cp != 50 {
		t.Fatalf("%d %v", cp, ok)
	}
	if cp, ok := Estimate(s, fakeTel{n: 900_000_000}, r); !ok || cp != 200 {
		t.Fatalf("clamp %d %v", cp, ok)
	}
	if cp, ok := Estimate(s, fakeTel{n: 1 << 62}, Rate{DeltaCP: 1 << 40, Tokens: 1}); !ok || cp != 200 {
		t.Fatalf("overflow %d %v", cp, ok)
	}
	for name, got := range map[string]bool{
		"nil tel":    func() bool { _, ok := Estimate(s, nil, r); return ok }(),
		"zero rate":  func() bool { _, ok := Estimate(s, fakeTel{n: 1}, Rate{}); return ok }(),
		"neg rate":   func() bool { _, ok := Estimate(s, fakeTel{n: 1}, Rate{DeltaCP: -1, Tokens: 1}); return ok }(),
		"tel error":  func() bool { _, ok := Estimate(s, fakeTel{err: errors.New("x")}, r); return ok }(),
		"neg tokens": func() bool { _, ok := Estimate(s, fakeTel{n: -1}, r); return ok }(),
		"no mixed":   func() bool { _, ok := Estimate(Split{}, fakeTel{n: 1}, r); return ok }(),
	} {
		if got {
			t.Errorf("%s: estimate made", name)
		}
	}
	e := 50
	want := "Total 64 % · before tracking 62 % · Himmel about 0.5 % (estimate, 0 to 2 %) · Other at least 0 %"
	if got := Display(s, &e); got != want {
		t.Fatalf("%q", got)
	}
	s.Degraded = true
	if !strings.HasSuffix(Display(s, nil), " · degraded") {
		t.Fatal("degraded not shown")
	}
}

func TestPct(t *testing.T) {
	for cp, want := range map[int]string{0: "0", 1: "0.01", 10: "0.1", 6200: "62", 6250: "62.5", 8001: "80.01", 10000: "100"} {
		if got := Pct(cp); got != want {
			t.Errorf("%d: %q want %q", cp, got, want)
		}
	}
}

// TestT11ImportGraph: attrib is display-only. It reads injected values and
// never opens a file or database, runs a process or names the state database.
func TestT11ImportGraph(t *testing.T) {
	files, err := filepath.Glob("*.go")
	if err != nil || len(files) == 0 {
		t.Fatal("no sources", err)
	}
	banned := []string{"os", "io/ioutil", "os/exec", "database/sql", "net/http", "syscall", "unsafe", "himmel/controlplane/internal/quota/probe"}
	checked := 0
	for _, f := range files {
		if strings.HasSuffix(f, "_test.go") {
			continue
		}
		checked++
		af, err := parser.ParseFile(token.NewFileSet(), f, nil, parser.ImportsOnly)
		if err != nil {
			t.Fatal(err)
		}
		for _, imp := range af.Imports {
			path := strings.Trim(imp.Path.Value, `"`)
			for _, b := range banned {
				if path == b {
					t.Errorf("%s imports %s", f, path)
				}
			}
			if strings.Contains(path, ".") && !strings.HasPrefix(path, "himmel/controlplane/internal/") {
				t.Errorf("%s imports non-stdlib %s", f, path)
			}
		}
		src, err := os.ReadFile(f)
		if err != nil {
			t.Fatal(err)
		}
		if strings.Contains(string(src), "himmel-state"+".db") {
			t.Errorf("%s names the state database", f)
		}
	}
	if checked == 0 {
		t.Fatal("nothing checked")
	}
}

func TestResetsAtJitterIsOneEpoch(t *testing.T) {
	a, b := rd(0, 100), rd(10, 300)
	a.Epoch, b.Epoch = 18000, 17999
	s := Compute([]Reading{a, b}, fakeAct{active: always(false)}, GapMaxS)
	if s.UnattributedCP != 100 || s.OtherMinCP != 200 {
		t.Fatalf("%+v", s)
	}
	identity(t, s)
}

func TestOtherWindowsAreIgnored(t *testing.T) {
	week, bank := rd(5, 9000), rd(6, 8000)
	week.Window, bank.Bank = "weekly", "codex"
	s := Compute([]Reading{rd(0, 100), week, bank, rd(10, 300)}, fakeAct{active: always(false)}, GapMaxS)
	if s.UnattributedCP != 100 || s.OtherMinCP != 200 || s.Rebaselines != 0 {
		t.Fatalf("%+v", s)
	}
	identity(t, s)
}
