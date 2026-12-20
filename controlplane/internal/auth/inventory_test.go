package auth

import (
	"crypto/sha256"
	"errors"
	"fmt"
	"testing"
)

func TestInventory(t *testing.T) {
	providers := []Provider{
		{ID: "a", SignIn: true, Enabled: true, APIKey: true, APILabels: []string{"A"}},
		{ID: "b", SignIn: true},
	}
	called := 0
	ws, err := Inventory(providers, func(p string) (string, error) { called++; return "identity", nil })
	if err != nil || called != 1 || len(ws) != 6 {
		t.Fatalf("%v %v", ws, err)
	}
	if ws[1].Row["account_key"] != fmt.Sprintf("%.8x", sha256.Sum256([]byte("identity"))) ||
		ws[3].Row["account_key"] != fmt.Sprintf("%x", sha256.Sum256([]byte("a:A"))) ||
		ws[4].Row["key_source"] != "legacy" || ws[4].Row["fingerprint"] != nil {
		t.Fatal(ws)
	}
	unavailable := errors.New("signed out")
	_, err = Inventory(providers, func(string) (string, error) { return "", unavailable })
	if !errors.Is(err, unavailable) {
		t.Fatal(err)
	}
}
