package quota

import (
	"context"
	"slices"
	"sync"
	"time"
)

// Answer is one account's probe response. A complete answer distinguishes
// omitted optional windows from a failed probe. Statusline updates may be partial.
type Answer struct {
	Account          string
	Windows          map[string]Reading
	Health           *Health
	Complete, Failed bool
}

type Probe interface{ Read(Meter) Answer }
type Sampler struct {
	Probe             Probe
	mu                sync.Mutex
	flight            map[string]bool
	nextIdle, backoff map[string]int64
}

func (e *Engine) refresh(r Request) {
	var candidates []Step
	e.run(Read, false, func(p Policy, st *State, now int64) Result {
		role, c, why := p.resolve(r)
		if why != "" {
			return Result{}
		}
		seen := map[Meter]bool{}
		for _, s := range c.Steps {
			if s.Account == "" || seen[s.Meter] || p.filter(r, s) != "" || s.shape(r, role, e.platform()) != "" {
				continue
			}
			if s.Path == Balance || s.Path == Subscription && (s.Bank != "claude" && s.Bank != "codex" || st.stale(p, s, now)) {
				candidates = append(candidates, s)
				seen[s.Meter] = true
			}
		}
		return Result{}
	})
	for _, s := range candidates {
		e.Sample(s.Meter, false)
	}
}

func (st *State) stale(p Policy, s Step, now int64) bool {
	for _, w := range s.Windows {
		if w.Model != "" && w.Model != s.Model {
			continue
		}
		k := s.key(w.Name)
		v := st.Readings[k]
		if w.Optional && v.State == Unsupported && now-v.Observed <= p.limits(k).MaxAge {
			continue
		}
		if !v.fresh(now, p.limits(k).MaxAge) {
			return true
		}
	}
	return false
}

func (e *Engine) refreshJob(id string, o, child Process) {
	var meter Meter
	e.run(Read, false, func(_ Policy, st *State, _ int64) Result {
		if j := st.Jobs[id]; e.owned(j, o) == "" && !j.RefusalReported && (j.Phase == HandedOff || (j.Phase == Running || j.Phase == Ended) && j.Session == child) {
			meter = j.Meter
		}
		return Result{}
	})
	if meter.Account != "" {
		e.Sample(meter, false)
	}
}

// RunSampler checks for a due settle probe every minute. A single call
// covers all jobs due on this account. The separate sweep never needs a probe.
func (e *Engine) RunSampler(ctx context.Context, m Meter) {
	if m.Bank != "claude" {
		return
	}
	ticker := time.NewTicker(time.Minute)
	defer ticker.Stop()
	var last int64
	for ctx.Err() == nil {
		last = e.sampleDue(m, last)
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
		}
	}
}

func (e *Engine) sampleDue(m Meter, last int64) int64 {
	var due int64
	result := e.run(Read, false, func(p Policy, st *State, now int64) Result {
		for _, j := range st.Jobs {
			if j.Meter != m || j.Phase != Ended {
				continue
			}
			var settle int64
			for _, h := range j.Holds {
				if h.Reason == "" {
					settle = max(settle, j.EndedAt+p.limits(h.Key).Settle)
				}
			}
			if settle <= now {
				due = max(due, settle)
			}
		}
		return Result{}
	})
	if result.Verdict == "" && e.Sample(m, due <= last) {
		return max(last, due)
	}
	return last
}

func (e *Engine) Sample(m Meter, idle bool) bool {
	s := e.Sampler
	if s == nil {
		return false
	}
	now := e.Now()
	s.mu.Lock()
	if s.flight == nil {
		s.flight = map[string]bool{}
		s.nextIdle = map[string]int64{}
		s.backoff = map[string]int64{}
	}
	if s.flight[m.Account] || now < s.backoff[m.Account] || idle && now < s.nextIdle[m.Account] {
		s.mu.Unlock()
		return false
	}
	s.flight[m.Account] = true
	if m.Bank == "claude" {
		s.nextIdle[m.Account] = now + 3540
	}
	s.mu.Unlock()
	a := s.Probe.Read(m)
	e.Record(m, a)
	s.mu.Lock()
	if a.Failed && m.Bank == "claude" {
		s.backoff[m.Account] = e.Now() + 300
	}
	delete(s.flight, m.Account)
	s.mu.Unlock()
	return true
}

func (p Policy) steps(m Meter) []Step {
	var steps []Step
	add := func(c Chain) {
		for _, s := range c.Steps {
			if s.Enabled && s.Meter == m {
				steps = append(steps, s)
			}
		}
	}
	for _, c := range p.Chains {
		add(c)
	}
	for _, c := range p.Derived {
		add(c)
	}
	return steps
}

// Record runs after the network call. The same transaction sets and clears
// latches, records the sample, then sweeps against that new reading.
func (e *Engine) Record(m Meter, a Answer) Result {
	return e.run(Write, false, func(p Policy, st *State, now int64) Result {
		steps := p.steps(m)
		names := map[string]bool{}
		for w := range a.Windows {
			names[w] = true
		}
		if a.Complete || a.Failed || a.Account != m.Account {
			for _, s := range steps {
				if s.Path == Balance {
					names[Credit] = true
				}
				for _, w := range s.Windows {
					names[w.Name] = true
				}
			}
		}
		var cooldown int64
		for w := range names {
			r, ok := a.Windows[w]
			switch {
			case a.Failed:
				r = Reading{State: Unknown, Reason: "probe_failed"}
			case a.Account != m.Account:
				r = Reading{State: Mismatched}
			case !ok:
				r = Reading{State: Unsupported}
			case r.State == Cooling:
				if r.CooldownUntil == 0 {
					r.CooldownUntil = r.Reset
				}
				if r.CooldownUntil <= 0 {
					r.CooldownUntil = now + 900
				}
				cooldown = max(cooldown, r.CooldownUntil)
			case r.State == OK && w != Credit && w != Reactive && (r.UsedCP < 0 || r.UsedCP > 10000 || r.Reset <= now):
				r = Reading{State: Unknown, Reason: "malformed"}
			}
			r.Observed = now
			k := m.key(w)
			st.Readings[k] = r
			if r.State == OK && w != Credit && w != Reactive {
				st.observe(p, k, r, steps)
			}
		}
		if a.Health != nil && a.Account == m.Account {
			h := *a.Health
			h.Checked = now
			if h.State == "rate_limited" || h.State == "cooling" {
				if cooldown == 0 {
					cooldown = now + 900
				}
			} else {
				st.Health[m.Account] = h
			}
		}
		if cooldown > 0 {
			st.Readings[m.key(Reactive)] = Reading{State: Cooling, Observed: now, CooldownUntil: cooldown}
		}
		e.sweep(p, st, now)
		return Result{}
	})
}

func (st *State) observe(p Policy, k Key, r Reading, steps []Step) {
	history := st.Recent[k]
	history = slices.DeleteFunc(history, func(v Sample) bool { return v.At == r.Observed })
	st.Recent[k] = append(history, Sample{r.Observed, r.Reset, r.UsedCP})
	for latch := range st.Latches {
		if latch.Key == k && (latch.Epoch < r.Reset || r.UsedCP < latch.CeilingCP-100*(*p.limits(k).Hysteresis)) {
			delete(st.Latches, latch)
		}
	}
	for _, s := range steps {
		for _, w := range s.Windows {
			if w.Name != k.Window || w.Model != "" && w.Model != s.Model {
				continue
			}
			l := Latch{k, r.Reset, p.ceiling(s, k, r.Observed)}
			if _, exists := st.Latches[l]; !exists && r.UsedCP >= l.CeilingCP {
				st.Latches[l] = r.Observed
			}
		}
	}
}
