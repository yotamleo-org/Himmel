// Package identity maps route names and replay lanes to provider registry ids
// for the one-sign-in and no-pooling rules. It imports only the standard library.
package identity

import (
	"bytes"
	_ "embed"
	"encoding/json"
)

//go:embed identity.json
var definitions []byte

var tables struct {
	Names map[string]string
	Lanes map[string]struct{ ID, Access string }
}

func init() {
	decoder := json.NewDecoder(bytes.NewReader(definitions))
	decoder.DisallowUnknownFields()
	if err := decoder.Decode(&tables); err != nil {
		panic(err)
	}
}

// Of returns the registry id for a route provider name. The step carries its
// own access.
func Of(name string) (id string, ok bool) {
	id, ok = tables.Names[name]
	return id, ok
}

// Lane returns the registry id and access for a replay lane.
func Lane(lane string) (id, access string, ok bool) {
	l, ok := tables.Lanes[lane]
	return l.ID, l.Access, ok
}
