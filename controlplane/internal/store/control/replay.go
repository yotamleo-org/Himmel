package control

import (
	"database/sql"
	"slices"
)

// Replay independently rebuilds authority from the verified event bytes.
func Replay(tx *Tx, repair bool) (Head, error) {
	db, copyTx, err := scratch()
	if err != nil {
		return Head{}, err
	}
	defer db.Close()
	defer copyTx.Rollback()
	return verify(tx, copyTx, repair)
}

// Preview exercises the exact write set and SQLite constraints on a private
// copy. The challenge itself holds only a read transaction on control.db.
func Preview(tx *Tx, kind string, writes []Write, validate func(*sql.Tx) error) (Head, []byte, error) {
	db, candidate, err := scratch()
	if err != nil {
		return Head{}, nil, err
	}
	defer db.Close()
	defer candidate.Rollback()
	var h Head
	if kind == Bootstrap {
		h, err = Genesis(tx)
	} else {
		h, err = verify(tx, candidate, false)
	}
	if err != nil {
		return Head{}, nil, err
	}
	data, err := Prepare(h.Last+1, writes)
	if err != nil {
		return Head{}, nil, err
	}
	e := event{id: h.Last + 1, kind: kind, payload: data, prev: h.Chain, key: tx.pin.Current, sig: []byte{}}
	e.hash = e.sum()
	if err = e.materialize(candidate); err != nil {
		return Head{}, nil, err
	}
	if err = validate(candidate); err != nil {
		return Head{}, nil, err
	}
	return h, data, nil
}

func restore(dst, src *sql.Tx) error {
	// Keep live FK dependents. Deleting credentials would otherwise cascade
	// health away even for unchanged identities.
	if _, err := dst.Exec("PRAGMA defer_foreign_keys=ON; CREATE TEMP TABLE saved_health AS SELECT * FROM credential_health"); err != nil {
		return err
	}
	for _, name := range slices.Backward(authority) {
		if _, err := dst.Exec("DELETE FROM " + name); err != nil {
			return err
		}
	}
	d, err := catalog()
	if err != nil {
		return err
	}
	for _, name := range authority {
		if err = walk(src, name, func(row []any) error { return upsert(dst, name, d.tables[name], row) }); err != nil {
			return err
		}
	}
	_, err = dst.Exec("INSERT INTO credential_health SELECT h.* FROM saved_health h JOIN account_credentials USING(account_id,access); DROP TABLE saved_health")
	return err
}
