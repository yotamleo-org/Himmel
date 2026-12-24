// Package replay is the offline evaluator of the memory-quota routing design
// (E.1): fixture parity, cadence verdict replay and route recommendation
// replay. It reads fixture and corpus files only. It has no live mode, opens
// no store, and changes no live routing.
package replay

import (
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"runtime"
	"strings"
)

// Config names the inputs of one replay. There is no live mode.
type Config struct {
	FixturesDir string // frozen parity and Go-only sets, tables, dispositions, pins
	CorpusDir   string // cadence-ledger.jsonl and route-ledger.jsonl
	RepoRoot    string // checkout holding the pinned pre-cutover programs
	Scratch     string // empty directory for the pinned run; created if empty
	Pinned      Pinned // nil: run the pinned scripts from RepoRoot
	Admitter    Admitter
	Go          GoDecider
}

// Report is the deterministic result of a replay.
type Report struct {
	Parity   []string
	Cadence  *CadenceReport
	Route    *RouteReport
	Failures []string
	Text     string
}

// Failed reports whether the run must be red.
func (r *Report) Failed() bool { return len(r.Failures) > 0 }

// ErrNoInput refuses a run without a fixtures or corpus directory.
var ErrNoInput = errors.New("replay: a fixtures directory and a corpus directory are required")

// Run replays the fixtures and the corpus. It fails closed: any input fault is
// an error, and any difference is reported in Failures.
func Run(cfg Config) (*Report, error) {
	if cfg.FixturesDir == "" || cfg.CorpusDir == "" {
		return nil, ErrNoInput
	}
	if cfg.RepoRoot == "" {
		return nil, errors.New("replay: a repo root holding the pinned programs is required")
	}
	engine := "engine=injected"
	if cfg.Admitter == nil && cfg.Go == nil {
		engine = "engine=reference (the Go route engine is not linked)"
	}
	if cfg.Admitter == nil {
		cfg.Admitter = ReferenceAdmitter{}
	}
	if cfg.Go == nil {
		cfg.Go = ReferenceGo{}
	}
	dirs := []string{cfg.FixturesDir, cfg.CorpusDir}
	before := make([]string, len(dirs))
	for i, d := range dirs {
		if err := checkTree(d); err != nil {
			return nil, err
		}
		h, err := treeDigest(d)
		if err != nil {
			return nil, err
		}
		before[i] = h
	}
	fx, err := LoadFixtures(cfg.FixturesDir)
	if err != nil {
		return nil, err
	}
	rep := &Report{}
	fail := func(f string) { rep.Failures = append(rep.Failures, f) }
	for _, m := range fx.MissingClasses() {
		fail("missing required fixture class " + m)
	}
	for _, m := range fx.Mislabelled() {
		fail("fixture class " + m + " does not carry the feature it names")
	}
	if err := VerifyPins(cfg.RepoRoot, fx.Pins); err != nil {
		fail(err.Error())
	} else {
		pin := cfg.Pinned
		if pin == nil {
			scratch := cfg.Scratch
			if scratch == "" {
				if scratch, err = os.MkdirTemp("", "route-replay-"); err != nil {
					return nil, err
				}
				defer os.RemoveAll(scratch)
			}
			sp, err := NewScriptPinned(cfg.RepoRoot, scratch)
			if err != nil {
				return nil, err
			}
			if err := VerifyPins(sp.repo, fx.Pins); err != nil {
				return nil, err
			}
			pin = sp
		}
		for _, s := range fx.Parity {
			tok, lane, err := pin.Run(s)
			if err != nil {
				return nil, fmt.Errorf("parity %s: %w", s.Class, err)
			}
			if s.Platform == "darwin" && runtime.GOOS != "darwin" {
				// Not part of the report: the golden report is the same on every system.
				fmt.Fprintf(os.Stderr, "route-replay: parity %s ran as %s, not as Darwin; only a run on macOS exercises it\n", s.Class, runtime.GOOS)
			}
			legacy := Project(s.input())
			status := "ok"
			if tok != s.ExpectToken || lane != s.ExpectLane {
				status = "PINNED-DIFFERS"
				fail(fmt.Sprintf("parity %s: pinned program gave %s on %s, fixture expects %s on %s", s.Class, tok, lane, s.ExpectToken, s.ExpectLane))
			}
			if legacy != s.ExpectToken {
				status = "PROJECTION-DIFFERS"
				fail(fmt.Sprintf("parity %s: legacy projection %s, fixture expects %s", s.Class, legacy, s.ExpectToken))
			}
			delta := "-"
			tok2, code := cfg.Admitter.Admit(s.input(), legacy)
			if code == "" && tok2 != legacy {
				fail(fmt.Sprintf("parity %s: admission %s differs from %s with no reason code", s.Class, tok2, legacy))
			}
			if code != "" {
				delta = code
				if !fx.Deltas[code] {
					fail(fmt.Sprintf("parity %s: admission difference %q is not an approved reason code", s.Class, code))
				}
			}
			rep.Parity = append(rep.Parity, fmt.Sprintf("  %s: token=%s lane=%s delta=%s %s", s.Class, s.ExpectToken, s.ExpectLane, delta, status))
		}
	}
	for _, c := range fx.GoOnly {
		got, err := cfg.Go.Decide(c.Input)
		if err != nil || got != c.Expect {
			fail(fmt.Sprintf("goonly %s: got %q (%v), expected %q", c.Class, got, err, c.Expect))
		}
	}
	cb, err := readIn(cfg.CorpusDir, "cadence-ledger.jsonl")
	if err != nil {
		return nil, err
	}
	if rep.Cadence, err = ReplayCadence(cb, fx, cfg.Admitter); err != nil {
		return nil, err
	}
	rb, err := readIn(cfg.CorpusDir, "route-ledger.jsonl")
	if err != nil {
		return nil, err
	}
	if rep.Route, err = ReplayRoute(rb, fx); err != nil {
		return nil, err
	}
	rep.Failures = append(rep.Failures, rep.Cadence.Failures...)
	rep.Failures = append(rep.Failures, rep.Route.Failures...)
	for i, d := range dirs {
		h, err := treeDigest(d)
		if err != nil || h != before[i] {
			return nil, fmt.Errorf("replay: input %s changed during the run", filepath.Base(d))
		}
	}
	var sb strings.Builder
	fmt.Fprintf(&sb, "route-replay: parity=%d goonly=%d %s\n", len(fx.Parity), len(fx.GoOnly), engine)
	for _, p := range rep.Parity {
		sb.WriteString(p + "\n")
	}
	rep.Cadence.write(&sb)
	rep.Route.write(&sb)
	for _, f := range rep.Failures {
		sb.WriteString("FAIL " + f + "\n")
	}
	if rep.Failed() {
		sb.WriteString("route-replay: RED\n")
	} else {
		sb.WriteString("route-replay: GREEN\n")
	}
	rep.Text = sb.String()
	return rep, nil
}
