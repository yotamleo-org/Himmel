package replay

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"strings"
)

// RouteFixtures holds the candidate tables per version, by content, and the
// rules that read live lane state.
type RouteFixtures struct {
	Candidates map[string][]string // table_version -> blob sha256 list
	Tables     map[string]tableDoc // blob sha256 -> table
	LiveRules  map[string]bool
	Baseline   []string // rules whose coverage was demonstrated and must not be lost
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
	rf := &RouteFixtures{Tables: map[string]tableDoc{}, LiveRules: map[string]bool{}}
	if err := readJSON(dir, "route/tables.json", &rf.Candidates); err != nil {
		return nil, err
	}
	var live struct {
		Rules []string `json:"rules"`
	}
	if err := readJSON(dir, "route/live-rules.json", &live); err != nil {
		return nil, err
	}
	for _, r := range live.Rules {
		rf.LiveRules[r] = true
	}
	var base struct {
		Rules []string `json:"rules"`
	}
	if err := readJSON(dir, "route/coverage.json", &base); err != nil {
		return nil, err
	}
	rf.Baseline = base.Rules
	for _, v := range sortedKeys(rf.Candidates) {
		for _, sum := range rf.Candidates[v] {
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

type tableOut struct{ Rule, Class string }

// tableOnly is the table-only decision: the first row that takes the asked kind.
func tableOnly(t tableDoc, kind string) (tableOut, bool) {
	for _, r := range t.Rows {
		for _, k := range r.Kinds {
			if k == kind {
				return tableOut{r.ID, r.Today.Class}, true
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
	Status                                                string
	Failures                                              []string
}

// ReplayRoute replays a route ledger's ask rows against the candidate tables.
func ReplayRoute(b []byte, fx *Fixtures) (*RouteReport, error) {
	rows, lines, err := decodeLines(b)
	if err != nil {
		return nil, fmt.Errorf("route ledger: %w", err)
	}
	rep := &RouteReport{IncompleteBy: map[string]int{}, EligibleByVersion: map[string]int{}, EligibleByRule: map[string]int{}}
	seenRule := map[string]bool{}
	for i, m := range rows {
		rep.Rows++
		if str(m, "event") != "ask" {
			continue
		}
		rep.Ask++
		rule, ver, rid := str(m, "rule"), str(m, "table_version"), str(m, "route_id")
		asked, _ := m["asked"].(map[string]any)
		kind := str(asked, "kind")
		inc := func(why string) { rep.Incomplete++; rep.IncompleteBy[why]++ }
		if rule == "" || ver == "" || rid == "" || kind == "" || str(m, "model") == "" {
			inc("missing_field")
			continue
		}
		seenRule[rule] = true
		if fx.Route.LiveRules[rule] {
			inc("live_lane_rule")
			continue
		}
		cands := fx.Route.Candidates[ver]
		if len(cands) == 0 {
			inc("no_candidate_table")
			continue
		}
		var outs []tableOut
		okAll := true
		for _, sum := range cands {
			o, ok := tableOnly(fx.Route.Tables[sum], kind)
			okAll = okAll && ok
			outs = append(outs, o)
		}
		agree := okAll
		for _, o := range outs {
			agree = agree && o == outs[0]
		}
		if !agree {
			rep.Ambiguous++
			continue
		}
		rep.Eligible++
		rep.EligibleByVersion[ver]++
		rep.EligibleByRule[rule]++
		recClass := str(m, "class")
		if outs[0].Rule != rule || (recClass != "" && outs[0].Class != recClass) {
			rep.Unmatched++
			rep.Failures = append(rep.Failures, fmt.Sprintf("route line %d: recorded rule %s class %q, table-only %s %q", lines[i], rule, recClass, outs[0].Rule, outs[0].Class))
		}
	}
	switch {
	case rep.Eligible == 0 && fx.Disp.RouteNoEligible:
		rep.Status = "no_eligible_history"
	case rep.Eligible == 0:
		rep.Status = "FAIL"
		rep.Failures = append(rep.Failures, "route: zero eligible rows and no no_eligible_history disposition")
	default:
		rep.Status = "pass"
		for _, rule := range sortedKeys(seenRule) {
			if rep.EligibleByRule[rule] == 0 && len(fx.Disp.RouteMissing[rule]) == 0 && !fx.Route.LiveRules[rule] {
				rep.Failures = append(rep.Failures, "route rule "+rule+": no eligible row and no missing_corpus disposition")
			}
		}
		for _, rule := range fx.Route.Baseline {
			if rep.EligibleByRule[rule] == 0 {
				rep.Failures = append(rep.Failures, "route rule "+rule+": demonstrated coverage lost")
			}
		}
	}
	if len(rep.Failures) > 0 {
		rep.Status = "FAIL"
	}
	return rep, nil
}

func (r *RouteReport) write(sb *strings.Builder) {
	fmt.Fprintf(sb, "route: rows=%d ask=%d eligible=%d incomplete=%d ambiguous_table=%d unmatched=%d status=%s\n",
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
}
