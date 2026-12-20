// Package provider describes supported account paths. Capabilities imply
// neither enablement nor a healthy login. Telegram's token stays in the bridge.
package provider

import (
	"bytes"
	_ "embed"
	"encoding/json"
	"errors"
	"slices"
)

type ID string
type Kind string
type Access string
type State string

const (
	Model    Kind = "model"
	Reviewer Kind = "reviewer"
	Forge    Kind = "forge"
	Channel  Kind = "channel"
	Tracker  Kind = "tracker"

	SignIn Access = "sign_in"
	APIKey Access = "api_key"

	Active   State = "active"
	Disabled State = "disabled"
	Removed  State = "removed"
)

var (
	ErrUnknownProvider   = errors.New("unknown provider")
	ErrUnsupportedAccess = errors.New("unsupported provider access")
	ErrInvalidAccount    = errors.New("invalid provider account")
	ErrSecondSignIn      = errors.New("provider already has a sign-in account")
)

type Provider struct {
	ID      ID
	Kind    Kind
	Display string
	Family  string
	SignIn  bool `json:"sign_in"`
	APIKey  bool `json:"api_key"`
}

//go:embed providers.json
var definitions []byte

var registry []Provider

func init() {
	decoder := json.NewDecoder(bytes.NewReader(definitions))
	decoder.DisallowUnknownFields()
	if err := decoder.Decode(&registry); err != nil {
		panic(err)
	}
}

// List returns a private copy in provider ID order.
func List() []Provider { return slices.Clone(registry) }

func Lookup(id ID) (Provider, error) {
	for _, p := range registry {
		if p.ID == id {
			return p, nil
		}
	}
	return Provider{}, ErrUnknownProvider
}

func ValidateAccess(id ID, access Access) error {
	p, err := Lookup(id)
	if err != nil {
		return err
	}
	if (access == SignIn && p.SignIn) || (access == APIKey && p.APIKey) {
		return nil
	}
	return ErrUnsupportedAccess
}

// Account projects an account and its single credential onto the fields
// needed for C.8 validation. Removed accounts have no credential.
type Account struct {
	ID         string
	Provider   ID
	AccountKey string
	Kind       Access
	State      State
	Credential Access
}

// ValidateAccounts checks one station's proposed roster before signing.
// Multiple homes share one account row. Disabled sign-ins still occupy
// the provider's only slot, and removed rows retain their identity.
func ValidateAccounts(accounts []Account) error {
	type identity struct {
		provider ID
		key      string
	}
	ids := make(map[string]bool)
	identities := make(map[identity]bool)
	signedIn := make(map[ID]bool)
	for _, a := range accounts {
		if err := ValidateAccess(a.Provider, a.Kind); err != nil {
			return err
		}
		key := identity{a.Provider, a.AccountKey}
		if a.ID == "" || a.AccountKey == "" || ids[a.ID] || identities[key] {
			return ErrInvalidAccount
		}
		ids[a.ID], identities[key] = true, true
		switch a.State {
		case Removed:
			if a.Credential != "" {
				return ErrInvalidAccount
			}
		case Active, Disabled:
			if a.Credential != a.Kind {
				return ErrInvalidAccount
			}
			if a.Kind == SignIn {
				if signedIn[a.Provider] {
					return ErrSecondSignIn
				}
				signedIn[a.Provider] = true
			}
		default:
			return ErrInvalidAccount
		}
	}
	return nil
}
