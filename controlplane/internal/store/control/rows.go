package control

import (
	"bytes"
	"crypto/sha256"
	"database/sql"
	"encoding/binary"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"math"
	"strings"
	"sync"
)

type table struct {
	columns, pk []string
}
type definitions struct {
	schema string
	tables map[string]table
}

// Derive identifiers exclusively from the embedded reference database.
var catalog = sync.OnceValues(func() (definitions, error) {
	db, tx, err := scratch()
	if err != nil {
		return definitions{}, err
	}
	defer db.Close()
	defer tx.Rollback()
	ddl, err := layout(tx)
	if err != nil {
		return definitions{}, err
	}
	d := definitions{ddl, map[string]table{}}
	for _, name := range authority {
		rows, err := tx.Query("SELECT name,pk FROM pragma_table_info(?) ORDER BY cid", name)
		if err != nil {
			return d, err
		}
		var t table
		for rows.Next() {
			var col string
			var pk int
			if err = rows.Scan(&col, &pk); err != nil {
				rows.Close()
				return d, err
			}
			t.columns = append(t.columns, col)
			if pk > 0 {
				if pk != len(t.pk)+1 {
					return d, errors.New("unexpected key order")
				}
				t.pk = append(t.pk, col)
			}
		}
		if err = rows.Err(); err != nil {
			return d, err
		}
		d.tables[name] = t
	}
	return d, nil
})

func checkLayout(tx *sql.Tx) error {
	d, err := catalog()
	if err != nil {
		return err
	}
	actual, err := layout(tx)
	if err != nil {
		return err
	}
	if actual != d.schema {
		return errors.New("unexpected control schema")
	}
	return nil
}

// Write carries a full named post-image (including the primary key) or just
// the key for a deletion. Prepare adds the assigned event_id before signing.
type Write struct {
	Table string         `json:"table"`
	Key   map[string]any `json:"key"`
	Op    string         `json:"op"`
	Row   map[string]any `json:"row,omitempty"`
}
type Payload struct {
	Writes []Write `json:"writes"`
}

func Put(name string, row map[string]any) Write    { return Write{Table: name, Op: "put", Row: row} }
func Delete(name string, key map[string]any) Write { return Write{Table: name, Op: "delete", Key: key} }

func Prepare(id int64, writes []Write) ([]byte, error) {
	d, err := catalog()
	if err != nil {
		return nil, err
	}
	out := append([]Write(nil), writes...)
	for i, w := range out {
		t, ok := d.tables[w.Table]
		if !ok {
			return nil, errors.New("not an authority table")
		}
		if w.Op == "delete" {
			continue
		}
		if w.Op != "put" || w.Key != nil || len(w.Row) != len(t.columns)-1 {
			return nil, errors.New("expected full post-image")
		}
		image := map[string]any{"event_id": id}
		for _, c := range t.columns[:len(t.columns)-1] {
			v, ok := w.Row[c]
			if !ok {
				return nil, fmt.Errorf("missing %s.%s", w.Table, c)
			}
			image[c] = v
		}
		out[i].Row = image
		out[i].Key = map[string]any{}
		for _, c := range t.pk {
			out[i].Key[c] = image[c]
		}
	}
	return json.Marshal(Payload{out})
}

func values(cols []string, row map[string]any) ([]any, error) {
	if len(row) != len(cols) {
		return nil, errors.New("invalid column count")
	}
	var v []any
	for _, c := range cols {
		x, ok := row[c]
		if !ok {
			return nil, fmt.Errorf("missing %s", c)
		}
		switch n := x.(type) {
		case json.Number:
			// SQLite applies the declared STRICT affinity, including exact int64s.
			x = n.String()
		case nil, string, int64, float64:
		default:
			return nil, errors.New("invalid SQL value")
		}
		v = append(v, x)
	}
	return v, nil
}

func apply(tx *sql.Tx, payload []byte) error {
	var p Payload
	dec := json.NewDecoder(bytes.NewReader(payload))
	dec.UseNumber()
	if err := dec.Decode(&p); err != nil {
		return err
	}
	d, err := catalog()
	if err != nil {
		return err
	}
	for _, w := range p.Writes {
		t, ok := d.tables[w.Table]
		if !ok {
			return errors.New("unknown table")
		}
		args, err := values(t.pk, w.Key)
		if err != nil {
			return err
		}
		if w.Op == "delete" && w.Row == nil {
			result, err := tx.Exec("DELETE FROM "+w.Table+" WHERE "+strings.Join(t.pk, "=? AND ")+"=?", args...)
			if err != nil {
				return err
			}
			if n, err := result.RowsAffected(); err != nil || n != 1 {
				return errors.New("missing deletion target")
			}
			continue
		}
		if w.Op != "put" {
			return errors.New("invalid operation")
		}
		args, err = values(t.columns, w.Row)
		if err != nil {
			return err
		}
		if err = upsert(tx, w.Table, t, args); err != nil {
			return err
		}
	}
	return nil
}

func upsert(tx *sql.Tx, name string, t table, args []any) error {
	updates := make([]string, 0, len(args))
	for _, c := range t.columns {
		updates = append(updates, c+"=excluded."+c)
	}
	_, err := tx.Exec("INSERT INTO "+name+" VALUES (?"+strings.Repeat(",?", len(args)-1)+") ON CONFLICT ("+strings.Join(t.pk, ",")+") DO UPDATE SET "+strings.Join(updates, ","), args...)
	return err
}

func walk(tx *sql.Tx, name string, visit func([]any) error) error {
	d, err := catalog()
	if err != nil {
		return err
	}
	t := d.tables[name]
	rows, err := tx.Query("SELECT * FROM " + name + " ORDER BY " + strings.Join(t.pk, ","))
	if err != nil {
		return err
	}
	defer rows.Close()
	row := make([]any, len(t.columns))
	ptrs := make([]any, len(row))
	for i := range row {
		ptrs[i] = &row[i]
	}
	for rows.Next() {
		if err = rows.Scan(ptrs...); err != nil {
			return err
		}
		if err = visit(row); err != nil {
			return err
		}
	}
	return rows.Err()
}

// One-byte type and uint64 big-endian byte length. INTEGER is two's
// complement, REAL is IEEE-754. NULL and empty TEXT have distinct tags.
func field(dst io.Writer, tag byte, b []byte) {
	dst.Write(binary.BigEndian.AppendUint64([]byte{tag}, uint64(len(b))))
	dst.Write(b)
}

func digest(tx *sql.Tx) ([]byte, error) {
	h := sha256.New()
	for _, name := range authority {
		field(h, 'T', []byte(name))
		err := walk(tx, name, func(row []any) error {
			for _, v := range row {
				switch x := v.(type) {
				case nil:
					field(h, 'N', nil)
				case string:
					field(h, 'S', []byte(x))
				case int64:
					field(h, 'I', binary.BigEndian.AppendUint64(nil, uint64(x)))
				case float64:
					field(h, 'R', binary.BigEndian.AppendUint64(nil, math.Float64bits(x)))
				default:
					return fmt.Errorf("unexpected %T in %s", v, name)
				}
			}
			return nil
		})
		if err != nil {
			return nil, err
		}
	}
	return h.Sum(nil), nil
}
