package provider

import (
	"encoding/json"
	"os"
	"slices"
	"sync"
	"testing"
)

func TestCapabilities(t *testing.T) {
	want := []Provider{
		{"antigravity", Model, "Antigravity", "google", true, true},
		{"claude", Model, "Claude", "anthropic", true, true},
		{"coderabbit", Reviewer, "CodeRabbit", "", true, true},
		{"codex", Model, "Codex", "openai", true, true},
		{"github", Forge, "GitHub", "", true, false},
		{"grok", Model, "Grok", "xai", true, true},
		{"grok-build", Model, "Grok Build", "xai", true, false},
		{"openrouter", Model, "OpenRouter", "", false, true},
		{"telegram", Channel, "Telegram", "", false, true},
	}
	if !slices.Equal(List(), want) {
		t.Fatalf("registry = %+v", List())
	}
	for _, p := range want {
		if got, err := Lookup(p.ID); got != p || err != nil {
			t.Errorf("lookup %s = %+v, %v", p.ID, got, err)
		}
		for path, allowed := range map[Access]bool{SignIn: p.SignIn, APIKey: p.APIKey, "": false, "sso": false, "API_KEY": false, "switch": false} {
			var wantErr error
			if !allowed {
				wantErr = ErrUnsupportedAccess
			}
			if err := ValidateAccess(p.ID, path); err != wantErr {
				t.Errorf("%s %q = %v", p.ID, path, err)
			}
		}
	}
	for _, id := range []ID{"", "Codex", "codex ", "unknown"} {
		if err := ValidateAccess(id, APIKey); err != ErrUnknownProvider {
			t.Errorf("%q = %v", id, err)
		}
	}
}

func TestIndependentLists(t *testing.T) {
	var wg sync.WaitGroup
	for range 32 {
		wg.Go(func() {
			list := List()
			if list[0].ID != "antigravity" {
				t.Error("shared mutation")
			}
			list[0] = Provider{}
		})
	}
	wg.Wait()
}

func TestOneSignInPerProvider(t *testing.T) {
	first := Account{"a", "codex", "identity", SignIn, Active, SignIn}
	second := Account{"b", "codex", "other", SignIn, Active, SignIn}
	api := Account{"c", "codex", "api1", APIKey, Active, APIKey}
	otherAPI := Account{"d", "codex", "api2", APIKey, Active, APIKey}
	otherProvider := Account{"e", "claude", "identity", SignIn, Active, SignIn}
	disabled := first
	disabled.State = Disabled
	removed := first
	removed.State, removed.Credential = Removed, ""
	for _, tc := range []struct {
		name string
		rows []Account
		want error
	}{
		{"no accounts", nil, nil},
		{"independent providers and API accounts", []Account{first, api, otherAPI, otherProvider}, nil},
		{"second login", []Account{first, api, second}, ErrSecondSignIn},
		{"disabled retains slot", []Account{second, disabled}, ErrSecondSignIn},
		{"registration", []Account{removed, second}, nil},
		{"duplicate row", []Account{first, first}, ErrInvalidAccount},
		{"duplicate identity", []Account{removed, {"f", "codex", "identity", APIKey, Active, APIKey}}, ErrInvalidAccount},
		{"duplicate id", []Account{first, {"a", "github", "other", SignIn, Active, SignIn}}, ErrInvalidAccount},
	} {
		t.Run(tc.name, func(t *testing.T) {
			if err := ValidateAccounts(tc.rows); err != tc.want {
				t.Fatalf("got %v, want %v", err, tc.want)
			}
		})
	}
}

func TestInvalidAccount(t *testing.T) {
	for _, tc := range []struct {
		row  Account
		want error
	}{
		{Account{"a", "unknown", "k", SignIn, Active, SignIn}, ErrUnknownProvider},
		{Account{"a", "openrouter", "k", SignIn, Active, SignIn}, ErrUnsupportedAccess},
		{Account{"a", "codex", "k", "token", Active, "token"}, ErrUnsupportedAccess},
		{Account{"a", "codex", "k", SignIn, Active, APIKey}, ErrInvalidAccount},
		{Account{"a", "codex", "k", APIKey, Active, SignIn}, ErrInvalidAccount},
		{Account{"a", "codex", "k", SignIn, Removed, SignIn}, ErrInvalidAccount},
		{Account{"a", "codex", "k", SignIn, Active, ""}, ErrInvalidAccount},
		{Account{"a", "codex", "k", SignIn, "pending", SignIn}, ErrInvalidAccount},
		{Account{"", "codex", "k", SignIn, Active, SignIn}, ErrInvalidAccount},
		{Account{"a", "codex", "", SignIn, Active, SignIn}, ErrInvalidAccount},
	} {
		if err := ValidateAccounts([]Account{tc.row}); err != tc.want {
			t.Errorf("%+v: %v", tc.row, err)
		}
	}
}

func TestIdentityTablesMatchRegistry(t *testing.T) {
	raw, err := os.ReadFile("identity/identity.json")
	if err != nil {
		t.Fatal(err)
	}
	var tables struct {
		Names map[string]ID
		Lanes map[string]struct {
			ID     ID
			Access Access
		}
	}
	if err := json.Unmarshal(raw, &tables); err != nil {
		t.Fatal(err)
	}
	if len(tables.Names) == 0 || len(tables.Lanes) == 0 {
		t.Fatal("empty identity table")
	}
	for name, id := range tables.Names {
		if _, err := Lookup(id); err != nil {
			t.Errorf("name %s: %v", name, err)
		}
	}
	for name, lane := range tables.Lanes {
		if err := ValidateAccess(lane.ID, lane.Access); err != nil {
			t.Errorf("lane %s: %v", name, err)
		}
	}
}
