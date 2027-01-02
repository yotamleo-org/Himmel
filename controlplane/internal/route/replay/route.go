package replay

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"slices"
	"strings"
)

// RouteFixtures holds the candidate tables per version, by content, and the
// rules that read live lane state.
type RouteFixtures struct {
	Candidates map[string][]string // table_version -> blob sha256 list
	Tables     map[string]tableDoc // blob sha256 -> table
	LiveRules  map[string]string
	Baseline   []string                     // rules whose coverage was demonstrated and must not be lost
	Models     map[string]map[string]string // table_version -> class -> model
	RuleCases  []RuleCase
}

// RuleCase is a frozen table-only decision for a rule the corpus cannot replay.
type RuleCase struct {
	Name  string `json:"name"`
	Table string `json:"table"`
	Kind  string `json:"kind"`
	Rule  string `json:"rule"`
	Class string `json:"class"`
	Model string `json:"model"`
}

type tableDoc struct {
	Version string `json:"version"`
	Rows    []struct {
		ID    string   `json:"id"`
		Kinds []string `json:"kinds"`
		Today struct {
			Class string `json:"class"`
		} `json:"today"`
	} `json:"rows"`
}

func loadRoute(dir string) (*RouteFixtures, error) {
	rf := &RouteFixtures{Tables: map[string]tableDoc{}}
	if err := readJSON(dir, "route/tables.json", &rf.Candidates); err != nil {
		return nil, err
	}
	if err := readJSON(dir, "route/live-rules.json", &rf.LiveRules); err != nil {
		return nil, err
	}
	var base struct {
		Rules []string `json:"rules"`
	}
	if err := readJSON(dir, "route/coverage.json", &base); err != nil {
		return nil, err
	}
	rf.Baseline = base.Rules
	if err := readJSON(dir, "route/models.json", &rf.Models); err != nil {
		return nil, err
	}
	var err error
	if rf.RuleCases, err = jsonl[RuleCase](dir, "route/rule-cases.jsonl"); err != nil {
		return nil, err
	}
	for _, v := range sortedKeys(rf.Candidates) {
		for _, sum := range rf.Candidates[v] {
			if raw, err := hex.DecodeString(sum); err != nil || len(raw) != sha256.Size || hex.EncodeToString(raw) != sum {
				return nil, fmt.Errorf("replay: invalid table digest for %s", v)
			}
			b, err := readIn(dir, "route/tables/"+sum+".json")
			if err != nil {
				return nil, err
			}
			h := sha256.Sum256(b)
			if hex.EncodeToString(h[:]) != sum {
				return nil, fmt.Errorf("replay: table blob %s does not match its sha256", sum)
			}
			var t tableDoc
			if err := json.Unmarshal(b, &t); err != nil {
				return nil, fmt.Errorf("replay: table %s: %w", sum, err)
			}
			if t.Version != v {
				return nil, fmt.Errorf("replay: table %s carries version %q, listed under %q", sum, t.Version, v)
			}
			rf.Tables[sum] = t
		}
	}
	return rf, nil
}

// checkRuleCases lists every rule case whose frozen table does not give the decision it names.
func (rf *RouteFixtures) checkRuleCases() []string {
	var bad []string
	for _, c := range rf.RuleCases {
		t, ok := rf.Tables[c.Table]
		if !ok {
			bad = append(bad, fmt.Sprintf("route rule case %s: no frozen table %s", c.Name, c.Table))
			continue
		}
		got, _ := tableOnly(t, c.Kind, rf.Models[t.Version])
		if want := (tableOut{c.Rule, c.Class, c.Model}); got != want || c.Model == "" {
			bad = append(bad, fmt.Sprintf("route rule case %s: table-only gives %+v, the case expects %+v", c.Name, got, want))
		}
	}
	return bad
}

// ruleCovered reports whether names lists at least one case and every one exists for rule.
func (rf *RouteFixtures) ruleCovered(rule string, names []string) bool {
	have := map[string]bool{}
	for _, c := range rf.RuleCases {
		have[c.Name] = have[c.Name] || c.Rule == rule
	}
	for _, n := range names {
		if !have[n] {
			return false
		}
	}
	return len(names) > 0
}

type tableOut struct{ Rule, Class, Model string }

// tableOnly is the table-only decision: the first row that takes the asked kind.
func tableOnly(t tableDoc, kind string, models map[string]string) (tableOut, bool) {
	for _, r := range t.Rows {
		for _, k := range r.Kinds {
			if k == kind {
				return tableOut{r.ID, r.Today.Class, models[r.Today.Class]}, true
			}
		}
	}
	return tableOut{}, false
}

// RouteReport is the deterministic T8b result.
type RouteReport struct {
	Rows, Ask, Eligible, Incomplete, Ambiguous, Unmatched int
	IncompleteBy                                          map[string]int
	EligibleByVersion, EligibleByRule                     map[string]int
	Excused                                               map[string][]string // rule -> the rule cases that stand in for it
	Status                                                string
	Failures                                              []string
}

// ReplayRoute replays a route ledger's ask rows against the candidate tables.
func ReplayRoute(b []byte, fx *Fixtures) (*RouteReport, error) {
	rows, lines, err := decodeLines(b)
	if err != nil {
		return nil, fmt.Errorf("route ledger: %w", err)
	}
	rep := &RouteReport{IncompleteBy: map[string]int{}, EligibleByVersion: map[string]int{}, EligibleByRule: map[string]int{}, Excused: map[string][]string{}}
	seenRule := map[string]bool{}
	for i, m := range rows {
		rep.replayRouteRow(m, lines[i], fx, seenRule)
	}
	switch {
	case rep.Eligible == 0 && fx.Disp.RouteNoEligible:
		rep.Status = "no_eligible_history"
	case rep.Eligible == 0:
		rep.Status = "FAIL"
		rep.Failures = append(rep.Failures, "route: zero eligible rows and no no_eligible_history disposition")
	default:
		rep.Status = "pass"
	}
	for _, rule := range sortedKeys(seenRule) {
		if rep.EligibleByRule[rule] > 0 || fx.Route.LiveRules[rule] != "" {
			continue
		}
		if names := fx.Disp.RouteMissing[rule]; fx.Route.ruleCovered(rule, names) {
			rep.Excused[rule] = names
		} else {
			rep.Failures = append(rep.Failures, "route rule "+rule+": no eligible row and no missing_corpus disposition covered by a rule case")
		}
	}
	rep.Failures = append(rep.Failures, fx.Route.checkRuleCases()...)
	for _, rule := range fx.Route.Baseline {
		if rep.EligibleByRule[rule] == 0 {
			rep.Failures = append(rep.Failures, "route rule "+rule+": demonstrated coverage lost")
		}
	}
	if len(rep.Failures) > 0 {
		rep.Status = "FAIL"
	}
	return rep, nil
}

func (rep *RouteReport) replayRouteRow(m map[string]any, line int, fx *Fixtures, seenRule map[string]bool) {
	rep.Rows++
	if str(m, "event") != "ask" {
		return
	}
	rep.Ask++
	rule, ver, rid := str(m, "rule"), str(m, "table_version"), str(m, "route_id")
	asked, _ := m["asked"].(map[string]any)
	kind, class, model := str(asked, "kind"), str(m, "class"), str(m, "model")
	inc := func(why string) { rep.Incomplete++; rep.IncompleteBy[why]++ }
	if rule != "" {
		seenRule[rule] = true
	}
	if rule == "" || ver == "" || rid == "" || kind == "" || class == "" || model == "" {
		inc("missing_field")
		return
	}
	if expected, live := fx.Route.LiveRules[rule]; live {
		if expected != kind {
			rep.Failures = append(rep.Failures, fmt.Sprintf("route line %d: live rule %s does not cover %s", line, rule, kind))
		}
		inc("live_lane_rule")
		return
	}
	cands := fx.Route.Candidates[ver]
	if len(cands) == 0 {
		inc("no_candidate_table")
		return
	}
	var outs []tableOut
	for _, sum := range cands {
		o, ok := tableOnly(fx.Route.Tables[sum], kind, fx.Route.Models[ver])
		if ok {
			outs = append(outs, o)
		}
	}
	if len(outs) == 0 {
		rep.Unmatched++
		rep.Failures = append(rep.Failures, fmt.Sprintf("route line %d: no candidate supports %s", line, kind))
		return
	}
	agree := len(outs) == len(cands)
	rec := tableOut{rule, class, model}
	for _, o := range outs {
		agree = agree && o == outs[0]
	}
	if !agree {
		if !slices.Contains(outs, rec) {
			rep.Unmatched++
			rep.Failures = append(rep.Failures, fmt.Sprintf("route line %d: no candidate produced %+v", line, rec))
			return
		}
		rep.Ambiguous++
		return
	}
	if outs[0].Model == "" {
		inc("no_model_for_class")
		return
	}
	rep.Eligible++
	rep.EligibleByVersion[ver]++
	rep.EligibleByRule[rule]++
	if outs[0] != rec {
		rep.Unmatched++
		rep.Failures = append(rep.Failures, fmt.Sprintf("route line %d: recorded %+v, table-only %+v", line, rec, outs[0]))
	}
}

func (r *RouteReport) write(sb *strings.Builder) {
	fmt.Fprintf(sb, "route: rows=%d ask=%d eligible=%d incomplete=%d ambiguous_table=%d unmatched=%d compared=rule,class,model status=%s\n",
		r.Rows, r.Ask, r.Eligible, r.Incomplete, r.Ambiguous, r.Unmatched, r.Status)
	for _, k := range sortedKeys(r.IncompleteBy) {
		fmt.Fprintf(sb, "  incomplete.%s=%d\n", k, r.IncompleteBy[k])
	}
	for _, k := range sortedKeys(r.EligibleByVersion) {
		fmt.Fprintf(sb, "  eligible.version.%s=%d\n", k, r.EligibleByVersion[k])
	}
	for _, k := range sortedKeys(r.EligibleByRule) {
		fmt.Fprintf(sb, "  eligible.rule.%s=%d\n", k, r.EligibleByRule[k])
	}
	for _, k := range sortedKeys(r.Excused) {
		fmt.Fprintf(sb, "  missing_corpus.rule.%s=%s\n", k, strings.Join(r.Excused[k], ","))
	}
}
