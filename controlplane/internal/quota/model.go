// Package quota evaluates whole-account readings and reserves estimated usage.
// Times are Unix seconds. The caller supplies verified policies and OS identities.
// There is no provider, persistence or launch implementation in this package.
package quota

import (
	_ "embed"
	"encoding/json"
	"math/big"
	"regexp"
)

const (
	FiveHour       = "5h"
	Weekly         = "weekly"
	Credit         = "credit"
	Reactive       = "cooldown"
	jobSeconds     = 21600
	handoffSeconds = 600
	retrySeconds   = 21600
)

type Key struct{ Account, Bank, Window string }
type Meter struct{ Account, Bank string }

func (m Meter) key(w string) Key { return Key{m.Account, m.Bank, w} }

type Status string

const (
	OK          Status = "ok"
	Unknown     Status = "unknown"
	Unsupported Status = "unsupported"
	Mismatched  Status = "mismatched"
	Cooling     Status = "cooling"
)

type Reading struct {
	State                          Status
	Observed, Reset, CooldownUntil int64
	UsedCP                         int     // meaningful only on OK percentage readings
	Remaining                      float64 // USD only
	Source, Reason                 string
}

var decimal = regexp.MustCompile(`^[+-]?([0-9]+(\.[0-9]*)?|\.[0-9]+)([eE][+-]?[0-9]+)?$`)

// Percentage accepts the original decimal token, including a json.Number's String.
// Round only here, before any admission arithmetic.
func Percentage(raw string, reset int64) Reading {
	bad := Reading{State: Unknown, Reason: "malformed"}
	if !decimal.MatchString(raw) {
		return bad
	}
	r, ok := new(big.Rat).SetString(raw)
	if !ok || r.Sign() < 0 || r.Cmp(big.NewRat(100, 1)) > 0 {
		return bad
	}
	r.Mul(r, big.NewRat(100, 1))
	cp, rem := new(big.Int).QuoRem(r.Num(), r.Denom(), new(big.Int))
	if rem.Sign() != 0 {
		cp.Add(cp, big.NewInt(1))
	}
	return Reading{State: OK, Reset: reset, UsedCP: int(cp.Int64())}
}

type Sample struct {
	At, Epoch int64
	CP        int
}

type Forecast struct {
	ETASeconds   *int64
	ProjectedPct float64
}

// Project extrapolates the trailing, uninterrupted non-decreasing segment.
// A flat series below the ceiling has no ETA. This is display-only.
func Project(samples []Sample, ceilingCP int) (Forecast, bool) {
	if len(samples) < 2 {
		return Forecast{}, false
	}
	last := samples[len(samples)-1]
	first := last
	for i := len(samples) - 2; i >= 0; i-- {
		s := samples[i]
		if s.Epoch != last.Epoch || s.At >= first.At || s.CP > first.CP || last.At-s.At > 3600 {
			break
		}
		first = s
	}
	if last.At == first.At || last.Epoch <= last.At {
		return Forecast{}, false
	}
	dt, delta := last.At-first.At, int64(last.CP-first.CP)
	f := Forecast{ProjectedPct: (float64(last.CP) + float64(delta)*float64(last.Epoch-last.At)/float64(dt)) / 100}
	if last.CP >= ceilingCP {
		f.ETASeconds = new(int64)
	} else if delta > 0 {
		eta := (int64(ceilingCP-last.CP)*dt + delta - 1) / delta
		f.ETASeconds = &eta
	}
	return f, true
}

//go:embed defaults.json
var defaultsJSON []byte
var defaults map[string]struct {
	Ceiling int
	Age     int64
	Use     bool
}

func init() {
	if err := json.Unmarshal(defaultsJSON, &defaults); err != nil {
		panic(err)
	}
}

type Window struct {
	Name, Model string
	Optional    bool
}

type Limits struct {
	Reserve, BurstCP int
	Hysteresis       *int
	MaxAge, Settle   int64
	Floor            *float64
}

func (p Policy) limits(k Key) Limits {
	l := p.Windows[k]
	if l.MaxAge == 0 {
		l.MaxAge = defaults[k.Bank].Age
		if l.MaxAge == 0 {
			l.MaxAge = 60
		}
	}
	if l.Settle == 0 {
		l.Settle = 90
	}
	if l.BurstCP == 0 {
		l.BurstCP = 300
	}
	if l.Hysteresis == nil {
		v := 3
		l.Hysteresis = &v
	}
	if l.Floor == nil {
		v := 3.0
		l.Floor = &v
	}
	return l
}

type Lift struct {
	Account string
	Until   int64
}

// An empty Lift is a standing lift (no account, no end); delete the map entry to clear it.
func (p Policy) lifted(k Key, now int64) bool {
	l, ok := p.WeeklyLifts[k.Bank]
	return k.Window == Weekly && ok && (l.Account == "" && l.Until == 0 || l.Account == k.Account && now < l.Until)
}

func (p Policy) ceiling(s Step, k Key, now int64) int {
	if p.lifted(k, now) {
		return 10000
	}
	cap := s.Below
	if cap == 0 {
		cap = defaults[k.Bank].Ceiling
		if cap == 0 {
			cap = 99
		}
	}
	for _, model := range []string{"*", s.Model} {
		if v, ok := p.Caps[model]; ok {
			cap = min(cap, v)
		}
	}
	return 100 * min(cap, 100-p.Windows[k].Reserve)
}

type EstimateKey struct{ Bank, Window, Role, Depth string }
type Estimate struct {
	CP            int
	MaxJob, Event int64
}

func (p Policy) estimate(s Step, w Window, role string) (Estimate, bool) {
	e, ok := p.Estimates[EstimateKey{s.Bank, w.Name, role, s.Depth}]
	if !ok {
		switch {
		case w.Name == Weekly:
			e.CP = 50
		case w.Name == FiveHour || w.Model != "":
			e.CP = 200
		case s.Path != Subscription:
			return Estimate{MaxJob: jobSeconds}, true
		default:
			return Estimate{}, false
		}
	}
	if e.MaxJob == 0 {
		e.MaxJob = jobSeconds
	}
	return e, e.CP >= 10 && e.CP <= 5000 && e.MaxJob >= 300 && e.MaxJob <= 86400
}

type Latch struct {
	Key
	Epoch     int64
	CeilingCP int
}

type Hold struct {
	Key
	Epoch, Expires, Released, EstimateEvent int64
	CP                                      int
	Reason                                  string
}

type Health struct {
	State, Identity string
	Checked         int64
}

type State struct {
	Readings map[Key]Reading
	Recent   map[Key][]Sample
	Latches  map[Latch]int64
	Jobs     map[string]*Job
	Health   map[string]Health
	CreditOK map[string]bool // OpenAI ledger decision
}

func NewState() *State {
	return &State{
		Readings: map[Key]Reading{}, Recent: map[Key][]Sample{}, Latches: map[Latch]int64{},
		Jobs: map[string]*Job{}, Health: map[string]Health{}, CreditOK: map[string]bool{},
	}
}
