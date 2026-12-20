package route

import (
	"crypto/rand"
	"encoding/hex"
)

// Claim is the one start permission of a delegated dispatch. The nonce it
// returns is the launch identity every later receipt must carry.
func (e *Engine) Claim(id string, owner Proc, q Request, raw []byte) (Result, error) {
	return e.on("delegate-claim", id, func(tx Tx, head, now int64, row Row) (Result, error) {
		if row.State != "delegated" {
			return state(row)
		}
		refused := func(code string) (Result, error) { return Result{Verdict: code}, nil }
		switch {
		case row.Owner != owner:
			return notOwner()
		case row.ClaimedAt != 0 && row.Outcome == "":
			return refused("ALREADY-CLAIMED")
		case row.Outcome != "" || now >= row.Created+table.Seconds.Handoff:
			return refused("DELEGATION-EXPIRED")
		}
		b, ok := bound(row, q, owner, raw)
		if !ok {
			return refused("binding_mismatch")
		}
		if head != b.Head {
			return refused("policy_changed")
		}
		role, chain, code, err := e.resolve(tx, q)
		if err != nil {
			return Result{}, err
		}
		s, found := stepAt(chain, b)
		if code != "" || !found || table.rail(s) != "api_7069" || s.APIAccount != row.Delegate || !table.delegable(q, role) || e.filter(q, role, chain, s) != "" {
			return refused("policy_changed")
		}
		var nonce [16]byte
		if _, err := rand.Read(nonce[:]); err != nil {
			return Result{}, err
		}
		row.Claimant, row.ClaimedAt, row.Nonce = owner, now, hex.EncodeToString(nonce[:])
		return Result{Verdict: "CLAIMED", State: row.State, Nonce: row.Nonce}, tx.Put(row)
	})
}

// Delegated records the launch outcome from the receipt. It takes none from
// the caller, and an outcome once stored never changes.
func (e *Engine) Delegated(id string, claimant Proc) (Result, error) {
	return e.on("delegated", id, func(tx Tx, _, now int64, row Row) (Result, error) {
		switch {
		case row.State != "delegated" || row.ClaimedAt == 0:
			return Result{Verdict: "NOT-CLAIMED", State: row.State}, nil
		case row.Claimant != claimant:
			return Result{Verdict: "NOT-CLAIMANT", State: row.State}, nil
		case row.Outcome == "":
			outcome, ok, err := e.outcome(row)
			if err != nil {
				return Result{}, err
			}
			if !ok {
				if now < row.ClaimedAt+table.Seconds.AdmitWait {
					return Result{Verdict: "PENDING", State: row.State}, nil
				}
				if outcome, err = e.fence(row); err != nil {
					return Result{}, err
				}
			}
			row.Outcome = outcome
			if err := tx.Put(row); err != nil {
				return Result{}, err
			}
		}
		return Result{Verdict: row.Outcome, State: row.State}, nil
	})
}

// outcome applies the one receipt rule.
func (e *Engine) outcome(row Row) (string, bool, error) {
	r, found, err := e.Receipts.Receipt(row.ID, "json")
	if err != nil || !found || r.Phase != "result" || r.Correlation != row.ID || r.Nonce != row.Nonce ||
		r.LauncherPID <= 0 || r.LauncherStart <= 0 || r.Exit == nil {
		return "", false, err
	}
	phase := "refused"
	if *r.Exit == 0 {
		phase = "authorized"
	}
	a, found, err := e.Receipts.Receipt(row.ID, "auth")
	if err != nil || !found || a.Correlation != row.ID || a.Nonce != row.Nonce || a.Phase != phase {
		return "", false, err
	}
	switch *r.Exit {
	case 0:
		return "admitted", true, nil
	case 11:
		return "refused_d2", true, nil
	case 10:
		return "refused_fleet", true, nil
	case 2:
		return "refused_shape", true, nil
	}
	return "lost", true, nil
}

// fence takes both receipt paths before a row closes without a result, so a
// paused launcher or runner can never start work afterwards.
func (e *Engine) fence(row Row) (string, error) {
	mark := Receipt{Correlation: row.ID, Nonce: row.Nonce, Phase: "fenced"}
	created, err := e.Receipts.Create(row.ID, "json", mark)
	if err != nil {
		return "", err
	}
	if _, err := e.Receipts.Create(row.ID, "auth", mark); err != nil {
		return "", err
	}
	if created {
		return "lost", nil
	}
	outcome, ok, err := e.outcome(row)
	if !ok {
		outcome = "lost"
	}
	return outcome, err
}

// recover closes a delegated row whose claimant did not.
func (e *Engine) recover(tx Tx, row Row, now int64) error {
	if row.ClaimedAt == 0 {
		if now < row.Created+table.Seconds.Handoff {
			return nil
		}
		row.Outcome = "unclaimed"
		return tx.Put(row)
	}
	late := now >= row.ClaimedAt+table.Seconds.AdmitWait+table.Seconds.RecoveryGrace
	outcome, ok, err := e.outcome(row)
	if err != nil {
		return err
	}
	switch {
	case ok && (late || !e.Procs.Alive(row.Claimant)):
	case !ok && late:
		if outcome, err = e.fence(row); err != nil {
			return err
		}
	default:
		return nil
	}
	row.Outcome = outcome
	return tx.Put(row)
}
