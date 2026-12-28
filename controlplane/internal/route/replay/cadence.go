package replay

import (
	"bytes"
	"encoding/json"
	"fmt"
	"io"
	"regexp"
	"sort"
	"strconv"
	"strings"
)

const (
	maxPct   = 100.0
	maxAge   = 600
	burstCap = 3.0
	orFloor  = 3.0
)

// The verdict tokens of the legacy evaluator.
const (
	Proceed    = "PROCEED"
	SkippedBnk = "SKIPPED-BANK"
	BankStale  = "BANK-STALE"
	BankUnk    = "BANK-UNKNOWN"
)

// CadenceClasses is the closed set of replayed verdict classes.
var CadenceClasses = []string{Proceed, SkippedBnk, BankStale, BankUnk}

var readingRE = regexp.MustCompile(`^(0|[1-9][0-9]*)(\.[0-9]+)?$`)
var hex16RE = regexp.MustCompile(`^[0-9a-f]{16}$`)

// Reading is a quoted-string or JSON-number reading: absent, a number or malformed.
type Reading struct {
	State int // 0 absent, 1 number, 2 malformed
	V     float64
}

// IsNum reports a usable number.
func (r Reading) IsNum() bool { return r.State == 1 }

func parseReading(v any) Reading {
	if v == nil {
		return Reading{}
	}
	var s string
	switch t := v.(type) {
	case string:
		s = t
	case json.Number:
		s = t.String()
	default:
		return Reading{State: 2}
	}
	if s == "" {
		return Reading{}
	}
	if !readingRE.MatchString(s) {
		return Reading{State: 2}
	}
	f, err := strconv.ParseFloat(s, 64)
	if err != nil || f < 0 || f > 100 {
		return Reading{State: 2}
	}
	return Reading{State: 1, V: f}
}

// parseBalance mirrors the script's is_num on an OpenRouter balance: one
// optional leading minus, digits and at most one dot, any magnitude.
func parseBalance(v string) Reading {
	if v == "" {
		return Reading{}
	}
	body := strings.TrimPrefix(v, "-")
	if strings.Count(body, ".") > 1 || strings.Trim(body, "0123456789.") != "" || strings.Trim(body, ".") == "" {
		return Reading{State: 2}
	}
	f, err := strconv.ParseFloat(body, 64)
	if err != nil {
		return Reading{State: 2}
	}
	if body != v {
		f = -f
	}
	return Reading{State: 1, V: f}
}

// Input is everything the legacy projection reads.
type Input struct {
	Lane      string
	FiveHour  Reading
	SevenDay  Reading
	Age       int64
	Lift      bool
	BurstBase Reading
	OrBalance Reading
	// Claudex is the status line state of the claudex lane: funded, spent or empty.
	Claudex    string
	AccountBad bool
}

// Project is the legacy projection: today's defaults of 100 points, 600 s and burst 3.
// The burst comparison matches the pinned awk expression a-b>c, including its rounding.
func Project(in Input) string {
	if in.Lane == "openrouter" {
		if !in.OrBalance.IsNum() {
			return BankUnk
		}
		if in.OrBalance.V < orFloor {
			return SkippedBnk
		}
		return Proceed
	}
	if in.Lane == "claudex" {
		if in.Claudex == "spent" {
			return SkippedBnk
		}
		return Proceed
	}
	if (!in.FiveHour.IsNum() && !in.SevenDay.IsNum()) || in.AccountBad {
		return BankUnk
	}
	if in.Age < 0 || in.Age > maxAge {
		return BankStale
	}
	if in.FiveHour.IsNum() && in.FiveHour.V >= maxPct {
		return SkippedBnk
	}
	if in.SevenDay.IsNum() && in.SevenDay.V >= maxPct {
		return SkippedBnk
	}
	if in.SevenDay.IsNum() && !in.FiveHour.IsNum() && in.BurstBase.IsNum() &&
		in.SevenDay.V-in.BurstBase.V > burstCap && !in.Lift {
		return SkippedBnk
	}
	return Proceed
}

type cadenceRow struct {
	incomplete bool
	why        string
	recorded   string
	in         Input
	account    string
	burstGap   bool
}

func decodeLines(b []byte) ([]map[string]any, []int, error) {
	var rows []map[string]any
	var nums []int
	for i, ln := range bytes.Split(b, []byte("\n")) {
		ln = bytes.TrimSpace(ln)
		if len(ln) == 0 {
			continue
		}
		dec := json.NewDecoder(bytes.NewReader(ln))
		dec.UseNumber()
		var m map[string]any
		if err := dec.Decode(&m); err != nil {
			return nil, nil, fmt.Errorf("line %d: %w", i+1, err)
		}
		if m == nil {
			return nil, nil, fmt.Errorf("line %d: expected an object", i+1)
		}
		if _, err := dec.Token(); err != io.EOF {
			return nil, nil, fmt.Errorf("line %d: more than one value", i+1)
		}
		rows = append(rows, m)
		nums = append(nums, i+1)
	}
	return rows, nums, nil
}

func str(m map[string]any, k string) string {
	switch t := m[k].(type) {
	case string:
		return t
	case json.Number:
		return t.String()
	}
	return ""
}

func classify(m map[string]any) cadenceRow {
	r := cadenceRow{recorded: str(m, "verdict")}
	inc := func(why string) cadenceRow { r.incomplete, r.why = true, why; return r }
	known := false
	for _, c := range CadenceClasses {
		known = known || c == r.recorded
	}
	if !known {
		return inc("verdict_not_replayed")
	}
	r.in.FiveHour, r.in.SevenDay = parseReading(m["five_hour"]), parseReading(m["seven_day"])
	r.in.Lane = "native"
	if r.in.FiveHour.State == 2 || r.in.SevenDay.State == 2 {
		return inc("malformed_reading")
	}
	n := 0
	if r.in.FiveHour.IsNum() {
		n++
	}
	if r.in.SevenDay.IsNum() {
		n++
	}
	if n == 0 {
		return inc("no_reading")
	}
	r.account = str(m, "account")
	if !hex16RE.MatchString(r.account) {
		return inc("no_account")
	}
	if deg, ok := m["degraded"].(bool); !ok || deg != (n == 1) {
		return inc("fields_disagree")
	}
	age, err := strconv.ParseInt(str(m, "age"), 10, 64)
	if err != nil {
		return inc("age_missing")
	}
	r.in.Age = age
	if lf, present := m["lift"]; present {
		var ok bool
		if r.in.Lift, ok = lf.(bool); !ok {
			return inc("fields_disagree")
		}
	}
	r.in.BurstBase = parseReading(m["burst_base"])
	if r.in.BurstBase.State == 2 {
		return inc("malformed_reading")
	}
	r.burstGap = !r.in.BurstBase.IsNum()
	if r.recorded == Proceed && r.burstGap && !r.in.FiveHour.IsNum() && r.in.SevenDay.V > burstCap && !r.in.Lift && Project(r.in) == Proceed {
		return inc("burst_history_absent")
	}
	return r
}

// ClassResult is one verdict class of the cadence replay.
type ClassResult struct {
	Eligible, Matched, Explained, Unmatched int
	Status                                  string
}

// CadenceReport is the deterministic T8a result.
type CadenceReport struct {
	Rows, Incomplete int
	IncompleteBy     map[string]int
	Class            map[string]*ClassResult
	Reasons          map[string]int // explained unmatched, by reason
	Delta            map[string]int // admission differences by reason code
	Status           string
	Failures         []string
}

// ReplayCadence replays a cadence ledger against the legacy projection.
func ReplayCadence(b []byte, fx *Fixtures, adm Admitter) (*CadenceReport, error) {
	rows, lines, err := decodeLines(b)
	if err != nil {
		return nil, fmt.Errorf("cadence ledger: %w", err)
	}
	rep := &CadenceReport{IncompleteBy: map[string]int{}, Class: map[string]*ClassResult{}, Reasons: map[string]int{}, Delta: map[string]int{}}
	for _, c := range CadenceClasses {
		rep.Class[c] = &ClassResult{}
	}
	for i, m := range rows {
		rep.Rows++
		r := classify(m)
		if r.incomplete {
			rep.Incomplete++
			rep.IncompleteBy[r.why]++
			continue
		}
		cr := rep.Class[r.recorded]
		cr.Eligible++
		got := Project(r.in)
		if got == r.recorded {
			cr.Matched++
		} else if why := fx.explain(r, got); why != "" {
			cr.Explained++
			rep.Reasons[why]++
		} else {
			cr.Unmatched++
			rep.Failures = append(rep.Failures, fmt.Sprintf("cadence line %d: recorded %s, projection %s, no listed reason", lines[i], r.recorded, got))
		}
		tok, code := adm.Admit(r.in, got)
		if f := fx.admissionFault(r.in, got, tok, code); f != "" {
			rep.Failures = append(rep.Failures, fmt.Sprintf("cadence line %d: %s", lines[i], f))
		}
		if code != "" {
			rep.Delta[code]++
		}
	}
	missing := 0
	for _, c := range CadenceClasses {
		cr := rep.Class[c]
		switch {
		case cr.Matched > 0:
			cr.Status = "replayed"
		case cr.Eligible > 0:
			cr.Status = "FAIL"
			rep.Failures = append(rep.Failures, "cadence class "+c+": no eligible row matches the projection, so nothing was replayed")
		case fx.parityCovers(c, fx.Disp.CadenceMissing[c]):
			cr.Status = "missing_corpus"
			missing++
		default:
			cr.Status = "FAIL"
			rep.Failures = append(rep.Failures, "cadence class "+c+": no eligible row and no missing_corpus disposition covered by parity fixtures")
		}
	}
	rep.Status = "pass"
	if missing == len(CadenceClasses) {
		rep.Failures = append(rep.Failures, "cadence: no eligible rows")
	}
	if len(rep.Failures) > 0 {
		rep.Status = "FAIL"
	}
	return rep, nil
}

func sortedKeys[V any](m map[string]V) []string {
	k := make([]string, 0, len(m))
	for x := range m {
		k = append(k, x)
	}
	sort.Strings(k)
	return k
}

func (r *CadenceReport) write(sb *strings.Builder) {
	fmt.Fprintf(sb, "cadence: rows=%d incomplete=%d status=%s\n", r.Rows, r.Incomplete, r.Status)
	for _, k := range sortedKeys(r.IncompleteBy) {
		fmt.Fprintf(sb, "  incomplete.%s=%d\n", k, r.IncompleteBy[k])
	}
	for _, c := range CadenceClasses {
		cr := r.Class[c]
		fmt.Fprintf(sb, "  class %s: eligible=%d matched=%d explained=%d unmatched=%d status=%s\n", c, cr.Eligible, cr.Matched, cr.Explained, cr.Unmatched, cr.Status)
	}
	for _, k := range sortedKeys(r.Reasons) {
		fmt.Fprintf(sb, "  unmatched.reason.%s=%d\n", k, r.Reasons[k])
	}
	for _, k := range sortedKeys(r.Delta) {
		fmt.Fprintf(sb, "  admission.delta.%s=%d\n", k, r.Delta[k])
	}
}
