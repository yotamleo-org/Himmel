package quota

import (
	"context"
	"slices"
	"time"
)

// RunSweeper is independent of sampling and caller traffic.
func (e *Engine) RunSweeper(ctx context.Context) {
	ticker := time.NewTicker(time.Minute)
	defer ticker.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
			e.Sweep()
		}
	}
}

func (e *Engine) Sweep() Result {
	return e.run(Write, true, func(Policy, *State, int64) Result { return Result{} })
}

func (e *Engine) sweep(p Policy, st *State, now int64) {
	for k, history := range st.Recent {
		st.Recent[k] = slices.DeleteFunc(history, func(v Sample) bool { return v.At < now-3600 })
	}
	for id, j := range st.Jobs {
		switch j.Phase {
		case Admitted:
			if !e.Alive(j.Owner) {
				j.cancel("owner_gone", now)
			} else if now >= min(j.Created+handoffSeconds, j.Expires) {
				j.cancel("pending_lapsed", now)
			}
		case Running, Overlong:
			if !e.Alive(j.Session) {
				j.Phase, j.EndedAt = Ended, now
			}
		case Delegated:
			e.recover(j, now)
		}
		open := false
		for i := range j.Holds {
			h := &j.Holds[i]
			if h.Reason != "" {
				continue
			}
			r := st.Readings[h.Key]
			if j.Phase == Ended && r.State == OK && r.Observed >= j.EndedAt+p.limits(h.Key).Settle {
				h.Reason, h.Released = "settled", now
			} else if r.State == OK && h.Epoch < r.Reset {
				if j.Phase == Ended {
					h.Reason, h.Released = "reset", now
				} else {
					h.Epoch = r.Reset
				}
			}
			open = open || h.Reason == ""
		}
		if now >= j.Expires {
			switch j.Phase {
			case Running:
				j.release("overlong", now)
				j.Phase, j.Doctor = Overlong, "quota.reservation-overlong"
			case HandedOff:
				j.release("expired", now)
				j.Phase, j.Doctor = Expired, "quota.reservation-expired"
			case Ended:
				if open {
					j.release("expired", now)
					j.Phase = Expired
				}
			}
		}
		terminal := j.Phase == Refused || j.Phase == Cancelled || j.Phase == Expired || j.Phase == Ended && !open || j.Phase == Delegated && j.Outcome != ""
		if terminal && now-j.Created > 7*86400 {
			delete(st.Jobs, id)
		}
	}
}
