package quota

import (
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
)

type Outcome string

const (
	Accepted  Outcome = "admitted"
	Dry       Outcome = "refused_d2"
	Fleet     Outcome = "refused_fleet"
	BadShape  Outcome = "refused_shape"
	Lost      Outcome = "lost"
	Unclaimed Outcome = "unclaimed"
	admitWait         = 120
)

// CorrelationFiles reads one atomically published file. Missing is (nil,nil).
// ExclusiveCreate must return (false,nil) only on an existing path. The auth
// flag selects the separate runner authorization file. Fences survive rollback.
type CorrelationFiles interface {
	Read(id string, auth bool) ([]byte, error)
	ExclusiveCreate(id string, auth bool, data []byte) (bool, error)
}

func (e *Engine) DelegateClaim(id string, o Process, r Request, raw []byte) Result {
	return e.run(Write, true, func(p Policy, st *State, now int64) Result {
		j := st.Jobs[id]
		if j == nil || j.Phase != Delegated {
			return fail("NOT-CLAIMED")
		}
		if j.Outcome != "" || now >= j.Created+handoffSeconds {
			return j.status("DELEGATION-EXPIRED")
		}
		if why := e.owned(j, o); why != "" {
			return j.status(why)
		}
		if j.Claimant.valid() {
			return j.status("ALREADY-CLAIMED")
		}
		if _, why := e.verify(p, j, r, raw, true); why != "" {
			if why != "policy_changed" {
				why = "binding_mismatch"
			}
			return j.status(why)
		}
		var nonce [16]byte
		rand.Read(nonce[:])
		j.Claimant, j.Claimed, j.Nonce = o, now, hex.EncodeToString(nonce[:])
		return Result{Phase: Delegated, Nonce: j.Nonce, Decision: deny(Delegate, "claimed")}
	})
}

func (e *Engine) Delegated(id string, o Process) Result {
	return e.run(Write, true, func(_ Policy, st *State, now int64) Result {
		j := st.Jobs[id]
		if j == nil || j.Phase != Delegated {
			return fail("NOT-CLAIMED")
		}
		if j.Outcome != "" {
			return j.status(string(j.Outcome))
		}
		if !j.Claimant.valid() {
			return j.status("NOT-CLAIMED")
		}
		if o != j.Claimant || !e.Alive(o) {
			return j.status("NOT-CLAIMANT")
		}
		invalid := e.complete(j, now, now >= j.Claimed+admitWait)
		if j.Outcome != "" {
			return j.status(string(j.Outcome))
		}
		result := j.status("PENDING")
		if invalid {
			result.Warnings = []string{"receipt_invalid"}
		}
		return result
	})
}

func (e *Engine) recover(j *Job, now int64) {
	if j.Outcome != "" {
		return
	}
	if !j.Claimant.valid() {
		if now >= j.Created+handoffSeconds {
			j.Outcome = Unclaimed
		}
		return
	}
	deadline := now >= j.Claimed+admitWait+60
	if deadline || !e.Alive(j.Claimant) {
		e.complete(j, now, deadline)
	}
}

// Do not release a retry group on an I/O failure to fence its predecessor.
func (e *Engine) complete(j *Job, now int64, deadline bool) bool {
	if e.Files == nil {
		return true
	}
	outcome, invalid := e.result(j)
	if outcome != "" {
		j.Outcome = outcome
		return false
	}
	if !deadline {
		return invalid
	}
	fence := canonical(map[string]any{"phase": "fenced", "correlation": j.ID, "nonce": j.Nonce, "at": now})
	created, err := e.Files.ExclusiveCreate(j.ID, false, fence)
	if err != nil {
		return true
	}
	if !created {
		if _, err = e.Files.ExclusiveCreate(j.ID, true, fence); err != nil {
			return true
		}
		if outcome, _ = e.result(j); outcome != "" {
			j.Outcome = outcome
			return false
		}
	}
	j.Outcome = Lost
	return invalid
}

type record struct {
	Correlation string `json:"correlation"`
	Nonce       string `json:"nonce"`
	Phase       string `json:"phase"`
	PID         int64  `json:"launcher_pid"`
	Start       int64  `json:"launcher_start"`
	Exit        *int   `json:"exit"`
}

func (e *Engine) result(j *Job) (Outcome, bool) {
	data, err := e.Files.Read(j.ID, false)
	if err != nil || data == nil {
		return "", err != nil
	}
	var r, a record
	if json.Unmarshal(data, &r) != nil || r.Correlation != j.ID || r.Nonce != j.Nonce || r.Phase != "result" || r.PID <= 0 || r.Start <= 0 || r.Exit == nil {
		return "", true
	}
	auth, err := e.Files.Read(j.ID, true)
	want := "refused"
	if *r.Exit == 0 {
		want = "authorized"
	}
	if err != nil || json.Unmarshal(auth, &a) != nil || a.Correlation != j.ID || a.Nonce != j.Nonce || a.Phase != want {
		return "", true
	}
	switch *r.Exit {
	case 0:
		return Accepted, false
	case 11:
		return Dry, false
	case 10:
		return Fleet, false
	case 2:
		return BadShape, false
	default:
		return Lost, false
	}
}
