package replay

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

type legacyEcho struct{}

func (legacyEcho) Admit(_ Input, legacy string) (string, string) { return legacy, "" }

func TestRequiredAdmissionChanges(t *testing.T) {
	cfg := baseCfg(t)
	cfg.Pinned, cfg.Admitter = echoPinned{}, legacyEcho{}
	if !strings.Contains(mustRun(t, cfg).Text, "admission-engine=injected goonly-engine=reference") {
		t.Error("mixed engine report omitted the reference")
	}
	redWith(t, cfg, "cadence line 4: missing admission change")
	redWith(t, cfg, "parity stale-age: missing admission change")
}

func TestCoverageNeedsMatchingEvidence(t *testing.T) {
	for _, class := range []string{"skipped-five-hour-over", "skipped-seven-day-over"} {
		s := Snapshot{Lane: "claudex", Claudex: "spent", SevenDay: "100"}
		if class == "skipped-five-hour-over" {
			s.FiveHour = "100"
		}
		if parityFeature[class](s, s.input()) {
			t.Errorf("%s credited a non-native lane", class)
		}
	}
	fx := Fixtures{Parity: []Snapshot{
		{Class: "case", Lane: "native", FiveHour: "10", ExpectToken: Proceed},
		{Class: "case", Lane: "native", FiveHour: "100", ExpectToken: SkippedBnk},
	}}
	if !fx.parityCovers(Proceed, []string{"case"}) {
		t.Error("later case erased matching evidence")
	}
}

func TestAmbiguousRecommendation(t *testing.T) {
	cfg := baseCfg(t)
	cfg.Pinned = echoPinned{}
	cfg.CorpusDir = filepath.Join(copyTree(t), "samples")
	edit(t, cfg.CorpusDir, "route-ledger.jsonl", `"class":"leaf-high"`, `"class":"judge"`)
	redWith(t, cfg, "route line 4: no candidate produced")
}

type emptyAdmission struct{}

type estimatedAdmission struct{}

func (estimatedAdmission) Admit(in Input, legacy string) (string, string) {
	if legacy == Proceed {
		return SkippedBnk, "estimate"
	}
	return ReferenceAdmitter{}.Admit(in, legacy)
}

func TestRecordedEvidence(t *testing.T) {
	cfg := baseCfg(t)
	cfg.Pinned, cfg.Admitter = echoPinned{}, estimatedAdmission{}
	redWith(t, cfg, "parity proceed-basic: reason code")
	cfg.Admitter = nil
	cfg.CorpusDir = filepath.Join(copyTree(t), "samples")
	edit(t, cfg.CorpusDir, "route-ledger.jsonl", `"kind":"judge"`, `"kind":"review"`)
	redWith(t, cfg, "no candidate supports")
	cfg.CorpusDir = filepath.Join(copyTree(t), "samples")
	edit(t, cfg.CorpusDir, "cadence-ledger.jsonl", `"verdict":"PROCEED"`, `"verdict":"BANK-UNKNOWN"`)
	redWith(t, cfg, "recorded BANK-UNKNOWN, projection PROCEED")
}

func TestPinnedDecimalBurst(t *testing.T) {
	sp, err := NewScriptPinned(repoRoot, t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	for _, base := range []string{"15.1", "15.2"} {
		s := Snapshot{Lane: "native", Age: 10, SevenDay: "18.1", BurstBase: base}
		tok, _, err := sp.Run(s)
		t.Logf("base %s: pinned %q, projection %q", base, tok, Project(s.input()))
		if err != nil || tok != Project(s.input()) {
			t.Errorf("base %s: pinned %q, projection %q, error %v", base, tok, Project(s.input()), err)
		}
	}
}

func (emptyAdmission) Admit(Input, string) (string, string) { return "", "token_map" }

func TestEvidenceMustMatchDecision(t *testing.T) {
	cfg := baseCfg(t)
	cfg.Pinned, cfg.Admitter = echoPinned{}, emptyAdmission{}
	rep := mustRun(t, cfg)
	if !rep.Failed() || !strings.Contains(rep.Parity[0], "ADMISSION-DIFFERS") {
		t.Error("an invalid admission must fail in both the row and the report")
	}
	fx, err := LoadFixtures("testdata")
	if err != nil {
		t.Fatal(err)
	}
	fx.Disp.CadenceMissing = map[string][]string{
		Proceed: {"proceed-basic"}, BankStale: {"stale-age"}, BankUnk: {"unknown-no-primary"}, SkippedBnk: {"skipped-five-hour-over"},
	}
	r, err := ReplayCadence(nil, fx, ReferenceAdmitter{})
	if err != nil || len(r.Failures) == 0 {
		t.Fatal("no cadence decisions compared")
	}
	fx.Disp.CadenceMissing[BankUnk] = []string{"proceed-basic"}
	r, err = ReplayCadence(nil, fx, ReferenceAdmitter{})
	if err != nil || r.Class[BankUnk].Status != "FAIL" {
		t.Error("wrong verdict counted as coverage")
	}
	data, err := os.ReadFile("testdata/samples/route-ledger.jsonl")
	if err != nil {
		t.Fatal(err)
	}
	route, err := ReplayRoute([]byte(strings.Replace(string(data), "F-J1", "L1", 1)), fx)
	if err != nil || len(route.Failures) == 0 {
		t.Error("live label hid a table decision")
	}
}

func TestFixtureInputs(t *testing.T) {
	fx, err := LoadFixtures("testdata")
	if err != nil {
		t.Fatal(err)
	}
	fx.Pins["other"] = "unused"
	if err := VerifyPins(repoRoot, fx.Pins); err == nil || !strings.Contains(err.Error(), "unexpected pin") {
		t.Errorf("unknown pin: %v", err)
	}
	dir := copyTree(t)
	edit(t, dir, "route/tables.json", "f793d0b6", "invalid-")
	if _, err := loadRoute(dir); err == nil || !strings.Contains(err.Error(), "invalid table digest") {
		t.Errorf("invalid digest: %v", err)
	}
	if _, _, err := decodeLines([]byte("null")); err == nil {
		t.Error("expected a ledger object")
	}
	rows, _, err := decodeLines([]byte(`{"verdict":"PROCEED","five_hour":"5","degraded":true,"age":"12","account":"aaaaaaaaaaaaaaaa","lift":"false"}`))
	if err != nil || !classify(rows[0]).incomplete {
		t.Error("invalid lift field accepted")
	}
	if parityFeature["stale-age"](Snapshot{}, Input{Lane: "openrouter", Age: 700}) {
		t.Error("expected native stale input")
	}
}

func TestExactAmounts(t *testing.T) {
	for _, raw := range []string{
		`{"fact":"sum_cp","parts":["92233720368547758.08"],"limit":"1"}`,
		`{"fact":"sum_cp","parts":["92233720368547758.07","0.01"],"limit":"1"}`,
	} {
		if _, err := (ReferenceGo{}).Decide([]byte(raw)); err == nil {
			t.Error("unrepresentable amount accepted")
		}
	}
}

func TestPinnedBoundaryAndScratch(t *testing.T) {
	dir := t.TempDir()
	sp, err := NewScriptPinned(repoRoot, dir)
	if err != nil {
		t.Fatal(err)
	}
	s := Snapshot{Lane: "native", Age: maxAge, FiveHour: "20", SevenDay: "30"}
	tok, _, err := sp.Run(s)
	if err != nil || tok != Proceed {
		t.Fatalf("boundary gave %s: %v", tok, err)
	}
	if _, err := os.Stat(filepath.Join(sp.repo, "scripts", "lib", "usage-preflight.sh")); err != nil {
		t.Fatal(err)
	}
	if _, err := NewScriptPinned(repoRoot, dir); err == nil {
		t.Error("reused a previous run directory")
	}
}
