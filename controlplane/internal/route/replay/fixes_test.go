package replay

import (
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"testing"
)

type silentAdmitter struct{}

func (silentAdmitter) Admit(Input, string) (string, string) { return Proceed, "" }

func TestAdmissionDifferenceWithoutReasonIsRed(t *testing.T) {
	cfg := baseCfg(t)
	cfg.Admitter, cfg.Pinned = silentAdmitter{}, echoPinned{}
	redWith(t, cfg, "with no reason code")
}

func TestMissingPinIsRed(t *testing.T) {
	fx := copyTree(t)
	edit(t, fx, "pins.json", "scripts/lib/usage-preflight.sh", "scripts/lib/prim.sh")
	cfg := baseCfg(t)
	cfg.FixturesDir, cfg.CorpusDir, cfg.Pinned = fx, filepath.Join(fx, "samples"), echoPinned{}
	redWith(t, cfg, "no pin for")
}

func TestFixtureValueIsNotExecuted(t *testing.T) {
	marker := filepath.Join(t.TempDir(), "ran")
	sp, err := NewScriptPinned(repoRoot, t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	for _, s := range []Snapshot{
		{Lane: "claudex", Platform: "linux", Claudex: "x'; touch " + marker + "; echo '"},
		{Lane: "openrouter", Platform: "linux", OrCost: "1'; touch " + marker + "; echo '"},
	} {
		_, _, _ = sp.Run(s)
	}
	if _, err := os.Lstat(marker); err == nil {
		t.Fatal("a fixture value ran as shell")
	}
}

func TestRelativeScratch(t *testing.T) {
	repo, err := filepath.Abs(repoRoot)
	if err != nil {
		t.Fatal(err)
	}
	t.Chdir(t.TempDir())
	sp, err := NewScriptPinned(repo, "scratch")
	if err != nil {
		t.Fatal(err)
	}
	if _, _, err := sp.Run(Snapshot{Lane: "claudex", Platform: "linux", Claudex: "funded"}); err != nil {
		t.Fatal(err)
	}
}

func TestSecondValueOnALineIsRefused(t *testing.T) {
	if _, _, err := decodeLines([]byte(`{"a":1}{"b":2}`)); err == nil {
		t.Fatal("a second record on one line was accepted")
	}
}

func TestNamedPipeIsRefused(t *testing.T) {
	dir := t.TempDir()
	if err := syscall.Mkfifo(filepath.Join(dir, "p"), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := checkTree(dir); err == nil || !strings.Contains(err.Error(), "not a regular file") {
		t.Fatalf("a named pipe was accepted: %v", err)
	}
}

func TestLiftExplainsNoBurstGap(t *testing.T) {
	r := cadenceRow{recorded: SkippedBnk, burstGap: true, in: Input{SevenDay: Reading{State: 1, V: 50}, Lift: true}}
	if why := (&Fixtures{}).explain(r, Proceed); why != "" {
		t.Fatalf("explained as %q with a lift on", why)
	}
}

func TestKnobExplainsOnlyWhatItCanCause(t *testing.T) {
	num := func(v float64) Reading { return Reading{State: 1, V: v} }
	for _, tc := range []struct {
		name, recorded, got string
		in                  Input
		want                bool
	}{
		{"a lower percent limit", SkippedBnk, Proceed, Input{FiveHour: num(80), SevenDay: num(80), Age: 30}, true},
		{"a higher percent limit", Proceed, SkippedBnk, Input{FiveHour: num(100), Age: 30}, true},
		{"a skip that no percent limit caused", Proceed, SkippedBnk, Input{SevenDay: num(50), Age: 30}, false},
		{"a lower age limit", BankStale, Proceed, Input{FiveHour: num(20), Age: 30}, true},
		{"a reading of this second", BankStale, Proceed, Input{FiveHour: num(20)}, false},
		{"an unknown bank", BankUnk, Proceed, Input{FiveHour: num(20), Age: 30}, false},
	} {
		if got := knobExplains(tc.in, tc.recorded, tc.got); got != tc.want {
			t.Errorf("%s: %v, want %v", tc.name, got, tc.want)
		}
	}
}

func TestUnknownLaneWordingIsRefused(t *testing.T) {
	repo := t.TempDir()
	for _, d := range []string{"scripts/lib", "scripts/lanes"} {
		if err := os.MkdirAll(filepath.Join(repo, d), 0o755); err != nil {
			t.Fatal(err)
		}
	}
	if err := os.WriteFile(filepath.Join(repo, "scripts/lib/usage-preflight.sh"), []byte("echo reworded >&2\necho PROCEED\n"), 0o755); err != nil {
		t.Fatal(err)
	}
	sp := &ScriptPinned{repo: repo, scratch: t.TempDir()}
	if _, _, err := sp.Run(Snapshot{Lane: "claudex", Platform: "linux", Claudex: "funded"}); err == nil || !strings.Contains(err.Error(), "no known lane") {
		t.Fatalf("a claudex case with unknown wording was read as native: %v", err)
	}
	if _, lane, err := sp.Run(Snapshot{Lane: "native", Platform: "linux"}); err != nil || lane != "native" {
		t.Fatalf("native case: %q %v", lane, err)
	}
}

func TestLostCoverageIsRedWithoutEligibleRows(t *testing.T) {
	fx := &Fixtures{Route: &RouteFixtures{Baseline: []string{"X1"}}, Disp: Dispositions{RouteNoEligible: true}}
	rep, err := ReplayRoute(nil, fx)
	if err != nil {
		t.Fatal(err)
	}
	if rep.Status != "FAIL" {
		t.Fatalf("status %s with all coverage lost", rep.Status)
	}
}

func TestClassLabelNeedsItsContent(t *testing.T) {
	for _, tc := range []struct{ file, from, to, want string }{
		{"goonly/cases.jsonl", `"fact":"control_state_unverified"},"expect":"LOCKED"`, `"fact":"store_write_lock_timeout"},"expect":"BUSY"`, "goonly:LOCKED"},
		{"parity/snapshots.jsonl", `"age":700`, `"age":10`, "parity:stale-age"},
	} {
		fx := copyTree(t)
		edit(t, fx, tc.file, tc.from, tc.to)
		cfg := baseCfg(t)
		cfg.FixturesDir, cfg.CorpusDir, cfg.Pinned = fx, filepath.Join(fx, "samples"), echoPinned{}
		redWith(t, cfg, tc.want+" does not carry")
	}
}

func TestSecondValueInAConfigFileIsRefused(t *testing.T) {
	dir := t.TempDir()
	if err := os.WriteFile(filepath.Join(dir, "a.json"), []byte("{}\n{}\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	var v map[string]any
	if err := readJSON(dir, "a.json", &v); err == nil || !strings.Contains(err.Error(), "more than one value") {
		t.Fatalf("content after the first value was accepted: %v", err)
	}
}
