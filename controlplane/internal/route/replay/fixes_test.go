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
	redWith(t, cfg, "cadence line 8: admission PROCEED differs from BANK-STALE with no reason code")
}

type wrongTokenAdmitter struct{}

func (wrongTokenAdmitter) Admit(in Input, legacy string) (string, string) {
	tok, code := ReferenceAdmitter{}.Admit(in, legacy)
	if code != "" {
		tok = map[string]string{"token_map": Proceed, "estimate": "NO-LAUNCH"}[code]
	}
	return tok, code
}

func TestReasonCodeAllowsOnlyItsToken(t *testing.T) {
	cfg := baseCfg(t)
	cfg.Admitter, cfg.Pinned = wrongTokenAdmitter{}, echoPinned{}
	for _, want := range []string{
		`parity stale-age: reason code "token_map" does not allow admission PROCEED for BANK-STALE`,
		`cadence line 4: reason code "estimate" does not allow admission NO-LAUNCH for PROCEED`,
		`cadence line 8: reason code "token_map" does not allow admission PROCEED for BANK-STALE`,
	} {
		redWith(t, cfg, want)
	}
}

// The two frozen tables of 2026-11-28.1 give edit-list the same rule and different classes.
func TestSampleEditListRowIsAmbiguous(t *testing.T) {
	fx, err := LoadFixtures("testdata")
	if err != nil {
		t.Fatal(err)
	}
	classes := map[string]bool{}
	for _, sum := range fx.Route.Candidates["2026-11-28.1"] {
		o, ok := tableOnly(fx.Route.Tables[sum], "edit-list", fx.Route.Models["2026-11-28.1"])
		if !ok || o.Rule != "E1" {
			t.Fatalf("table %s gives %+v for edit-list", sum, o)
		}
		classes[o.Class] = true
	}
	if !classes["leaf"] || !classes["leaf-high"] {
		t.Fatalf("the frozen tables give the classes %v", classes)
	}
	b, err := os.ReadFile("testdata/samples/route-ledger.jsonl")
	if err != nil {
		t.Fatal(err)
	}
	fx.Route.Baseline, fx.Disp.RouteNoEligible = nil, true
	rep, err := ReplayRoute([]byte(strings.Split(string(b), "\n")[3]), fx)
	if err != nil {
		t.Fatal(err)
	}
	if rep.Ambiguous != 1 || rep.Eligible != 0 || rep.Unmatched != 0 || len(rep.Failures) != 0 {
		t.Fatalf("the edit-list row alone: %+v", rep)
	}
}

func TestRuleSeenOnlyWithoutItsClassIsRed(t *testing.T) {
	fx := copyTree(t)
	edit(t, fx, "samples/route-ledger.jsonl", `{"event":"ask"`, `{"event":"ask","route_id":"r00000000010","rule":"Q9","table_version":"2026-11-28.1","model":"claude-opus-5-5","asked":{"kind":"judge"}}`+"\n"+`{"event":"ask"`)
	cfg := baseCfg(t)
	cfg.FixturesDir, cfg.CorpusDir, cfg.Pinned = fx, filepath.Join(fx, "samples"), echoPinned{}
	redWith(t, cfg, "route rule Q9: no eligible row")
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
		if _, lane, err := sp.Run(s); err != nil || lane != s.Lane {
			t.Fatalf("%s: the program did not read its stand-in: lane %q, %v", s.Lane, lane, err)
		}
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

func TestBurstGapNeedsARiseAboveTheCap(t *testing.T) {
	for v, want := range map[float64]string{2: "", 3: "", 3.1: "burst_history_absent"} {
		r := cadenceRow{recorded: SkippedBnk, burstGap: true, in: Input{SevenDay: Reading{State: 1, V: v}}}
		if why := (&Fixtures{}).explain(r, Proceed); why != want {
			t.Errorf("a weekly reading of %v: explained as %q, want %q", v, why, want)
		}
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
		{"a full week behind the burst guard", Proceed, SkippedBnk, Input{Lane: "native", SevenDay: num(100), BurstBase: num(90), Age: 30}, false},
		{"an old reading behind the burst guard", Proceed, BankStale, Input{Lane: "native", SevenDay: num(50), BurstBase: num(40), Age: 700}, false},
		{"a full week behind the burst guard with a lift", Proceed, SkippedBnk, Input{Lane: "native", SevenDay: num(100), BurstBase: num(90), Age: 30, Lift: true}, true},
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

func TestReplayRouteBranches(t *testing.T) {
	fx, err := LoadFixtures("testdata")
	if err != nil {
		t.Fatal(err)
	}
	if _, err := ReplayRoute([]byte("{"), fx); err == nil || !strings.Contains(err.Error(), "route ledger:") {
		t.Fatalf("malformed route ledger: %v", err)
	}
	empty, err := ReplayRoute(nil, &Fixtures{Route: &RouteFixtures{}})
	if err != nil {
		t.Fatal(err)
	}
	if empty.Status != "FAIL" || !strings.Contains(strings.Join(empty.Failures, "\n"), "route: zero eligible rows and no no_eligible_history disposition") {
		t.Fatalf("zero eligible without disposition: %+v", empty)
	}
	excused, err := ReplayRoute(nil, &Fixtures{Route: &RouteFixtures{}, Disp: Dispositions{RouteNoEligible: true}})
	if err != nil {
		t.Fatal(err)
	}
	if excused.Status != "no_eligible_history" || len(excused.Failures) != 0 {
		t.Fatalf("zero eligible with disposition: %+v", excused)
	}
	liveMismatch, err := ReplayRoute([]byte(`{"event":"ask","route_id":"r1","rule":"L1","table_version":"2026-11-28.1","model":"claude-opus-5-5","asked":{"kind":"judge"},"class":"judge"}`), fx)
	if err != nil {
		t.Fatal(err)
	}
	if liveMismatch.IncompleteBy["live_lane_rule"] != 1 || !strings.Contains(strings.Join(liveMismatch.Failures, "\n"), "route line 1: live rule L1 does not cover judge") {
		t.Fatalf("live rule kind mismatch: %+v", liveMismatch)
	}
	delete(fx.Route.Models["2026-11-28.1"], "judge")
	noModel, err := ReplayRoute([]byte(`{"event":"ask","route_id":"r1","rule":"F-J1","table_version":"2026-11-28.1","model":"claude-opus-5-5","asked":{"kind":"judge"},"class":"judge"}`), fx)
	if err != nil {
		t.Fatal(err)
	}
	if noModel.Incomplete != 1 || noModel.IncompleteBy["no_model_for_class"] != 1 {
		t.Fatalf("missing class model: %+v", noModel)
	}
}

func TestClassLabelNeedsItsContent(t *testing.T) {
	for _, tc := range []struct{ file, from, to, want string }{
		{"goonly/cases.jsonl", `"fact":"control_state_unverified"},"expect":"LOCKED"`, `"fact":"store_write_lock_timeout"},"expect":"BUSY"`, "goonly:LOCKED"},
		{"goonly/cases.jsonl", `[{"state":"unknown"},{"state":"failed"}]`, `[{"state":"failed"},{"state":"unknown"}]`, "goonly:missing_window_order"},
		{"parity/snapshots.jsonl", `"age":700`, `"age":10`, "parity:stale-age"},
		{"parity/snapshots.jsonl", `"unknown-account-mismatch","lane":"native","five_hour":"20","seven_day":"30"`, `"unknown-account-mismatch","lane":"native","five_hour":"","seven_day":""`, "parity:unknown-account-mismatch"},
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
