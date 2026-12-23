// Package attrib is the B.2 display-only attribution split.
//
// It splits an account's total utilization (TAU, the provider's own figure)
// into before-tracking, Other and Mixed shares for a human to read. Nothing
// here gates admission, writes a file or touches quota state: it reads the
// readings, ledger summaries and telemetry totals it is handed through the
// small interfaces below (T11).
package attrib

import (
	"fmt"
	"math/bits"
	"sort"
)

// GapMaxS is the longest gap between readings before the split re-baselines
// (twice the Claude idle floor).
const GapMaxS int64 = 7200

// EpochSlackS is how far two resets_at values may differ and still name one
// window: providers jitter the value around a second boundary.
const EpochSlackS int64 = 5

// Reading is one stored reading of one window, as attrib sees it.
type Reading struct {
	Account    string
	Bank       string
	Window     string
	Epoch      int64 // the window's resets_at; identifies the window epoch
	UsedCP     int   // centi-points, 0..10000; meaningful only when Known
	ObservedAt int64
	Known      bool // false for an unknown reading (never counted as 0)
}

// Activity answers, from the ledger and session map, whether Himmel made a
// call on the account, or had a local job running on it, in [from, to].
type Activity interface {
	HimmelActive(account string, from, to int64) (bool, error)
}

// Telemetry returns Himmel's weighted token total for a bank in [from, to].
type Telemetry interface {
	WeightedTokens(bank string, from, to int64) (int64, error)
}

// Interval is one mixed interval: Himmel's part is somewhere in [0, DeltaCP].
type Interval struct {
	From, To int64
	DeltaCP  int
}

// Split is the identity Unattributed + OtherMin + Mixed = Total (all in cp).
type Split struct {
	Account, Bank, Window string
	Epoch                 int64
	TotalCP               int
	UnattributedCP        int
	OtherMinCP            int
	MixedCP               int
	Mixed                 []Interval
	Rebaselines           int
	Degraded              bool
	Reasons               []string
}

func (s *Split) degrade(reason string) {
	s.Degraded = true
	for _, r := range s.Reasons {
		if r == reason {
			return
		}
	}
	s.Reasons = append(s.Reasons, reason)
}

// Compute splits the latest reading's bank, window and epoch. Readings of
// other banks, windows or epochs are ignored (a reset starts a new baseline). A missing Activity
// or a lookup error makes the interval Mixed and the split Degraded.
func Compute(readings []Reading, act Activity, gapMaxS int64) Split {
	var s Split
	rs := make([]Reading, len(readings))
	copy(rs, readings)
	sort.SliceStable(rs, func(i, j int) bool { return rs[i].ObservedAt < rs[j].ObservedAt })

	known := rs[:0:0]
	for _, r := range rs {
		if !r.Known {
			s.degrade("unknown reading skipped")
			continue
		}
		known = append(known, r)
	}
	if len(known) == 0 {
		s.degrade("no known readings")
		return s
	}
	last := known[len(known)-1]
	s.Account, s.Bank, s.Window, s.Epoch = last.Account, last.Bank, last.Window, last.Epoch

	var prev *Reading
	for i := range known {
		cur := known[i]
		if cur.Bank != last.Bank || cur.Window != last.Window ||
			cur.Epoch-last.Epoch > EpochSlackS || last.Epoch-cur.Epoch > EpochSlackS {
			continue
		}
		switch {
		case prev == nil:
			s.baseline(cur)
		case cur.Account != prev.Account || cur.UsedCP < prev.UsedCP || cur.ObservedAt-prev.ObservedAt > gapMaxS:
			s.baseline(cur)
			s.Rebaselines++
		case cur.UsedCP > prev.UsedCP:
			s.interval(*prev, cur, act)
		}
		c := cur
		prev = &c
	}
	s.TotalCP = last.UsedCP
	return s
}

func (s *Split) baseline(cur Reading) {
	s.UnattributedCP = cur.UsedCP
	s.OtherMinCP, s.MixedCP, s.Mixed = 0, 0, nil
}

func (s *Split) interval(prev, cur Reading, act Activity) {
	delta := cur.UsedCP - prev.UsedCP
	mixed := true
	switch {
	case act == nil:
		s.degrade("no activity source")
	default:
		active, err := act.HimmelActive(cur.Account, prev.ObservedAt, cur.ObservedAt)
		if err != nil {
			s.degrade("activity lookup failed")
		} else {
			mixed = active
		}
	}
	if mixed {
		s.MixedCP += delta
		s.Mixed = append(s.Mixed, Interval{From: prev.ObservedAt, To: cur.ObservedAt, DeltaCP: delta})
	} else {
		s.OtherMinCP += delta
	}
}

// Rate is the learned usage rate: DeltaCP centi-points per Tokens weighted tokens.
type Rate struct {
	DeltaCP int64
	Tokens  int64
}

// RateSample is one observed (increase, Himmel tokens) pair.
type RateSample struct {
	DeltaCP        int
	WeightedTokens int64
}

// LearnRate sums the usable samples. ok is false when there are no tokens,
// so a zero denominator never reaches a division.
func LearnRate(samples []RateSample) (Rate, bool) {
	var r Rate
	for _, s := range samples {
		if s.DeltaCP < 0 || s.WeightedTokens <= 0 {
			continue
		}
		r.DeltaCP += int64(s.DeltaCP)
		r.Tokens += s.WeightedTokens
	}
	return r, r.Tokens > 0
}

// Estimate is a point estimate of Himmel's share of the mixed intervals,
// clamped to [0, MixedCP]. ok is false when no estimate can be made.
func Estimate(s Split, tel Telemetry, r Rate) (cp int, ok bool) {
	if tel == nil || r.Tokens <= 0 || r.DeltaCP < 0 || len(s.Mixed) == 0 {
		return 0, false
	}
	var tokens int64
	for _, iv := range s.Mixed {
		n, err := tel.WeightedTokens(s.Bank, iv.From, iv.To)
		if err != nil || n < 0 {
			return 0, false
		}
		tokens += n
	}
	hi, lo := bits.Mul64(uint64(r.DeltaCP), uint64(tokens))
	if hi >= uint64(r.Tokens) {
		return s.MixedCP, true
	}
	q, _ := bits.Div64(hi, lo, uint64(r.Tokens))
	if q > uint64(s.MixedCP) {
		return s.MixedCP, true
	}
	return int(q), true
}

// Pct formats centi-points as a decimal percentage number: 6200 is "62",
// 6250 is "62.5", 1 is "0.01".
func Pct(cp int) string {
	switch {
	case cp%100 == 0:
		return fmt.Sprintf("%d", cp/100)
	case cp%10 == 0:
		return fmt.Sprintf("%d.%d", cp/100, cp%100/10)
	}
	return fmt.Sprintf("%d.%02d", cp/100, cp%100)
}

// Display renders the split, e.g.
// "Total 64 % · before tracking 62 % · Himmel 0 to 2 % · Other at least 0 %".
// A non-nil est shows the point estimate, labelled as one.
func Display(s Split, est *int) string {
	himmel := fmt.Sprintf("Himmel 0 to %s %%", Pct(s.MixedCP))
	if est != nil {
		himmel = fmt.Sprintf("Himmel about %s %% (estimate, 0 to %s %%)", Pct(*est), Pct(s.MixedCP))
	}
	out := fmt.Sprintf("Total %s %% · before tracking %s %% · %s · Other at least %s %%",
		Pct(s.TotalCP), Pct(s.UnattributedCP), himmel, Pct(s.OtherMinCP))
	if s.Degraded {
		out += " · degraded"
	}
	return out
}
