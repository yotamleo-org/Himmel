// Package auth builds the operator's inventory from non-secret provider IDs,
// API labels and bank seeds. It never obtains API key material.
package auth

import (
	"crypto/sha256"
	"encoding/json"
	"fmt"

	"himmel/controlplane/internal/store/control"
)

type Provider struct {
	ID, Kind, Family, Display string
	SignIn, APIKey, Enabled   bool
	APILabels                 []string
	Banks                     []Bank
}
type Bank struct {
	ID, Access, Meter, Probe string
	Windows                  []string
	Legacy                   *string
}

func Inventory(providers []Provider, identity func(string) (string, error)) ([]control.Write, error) {
	var out []control.Write
	for _, p := range providers {
		out = append(out, control.Put("providers", map[string]any{
			"id": p.ID, "kind": p.Kind, "family": p.Family, "display": p.Display,
			"sign_in": flag(p.SignIn), "api_key": flag(p.APIKey), "enabled": flag(p.Enabled),
		}))
		if !p.Enabled {
			continue
		}
		if p.SignIn {
			raw, err := identity(p.ID)
			if err != nil {
				return nil, err
			}
			if raw == "" {
				return nil, fmt.Errorf("no identity for %s", p.ID)
			}
			sum := sha256.Sum256([]byte(raw))
			out = append(out, account(p.ID, "sign_in", p.Display, fmt.Sprintf("%x", sum[:8]))...)
		}
		for _, label := range p.APILabels {
			if !p.APIKey || label == "" {
				return nil, fmt.Errorf("invalid API label for %s", p.ID)
			}
			sum := sha256.Sum256([]byte(p.ID + ":" + label))
			out = append(out, account(p.ID, "api_key", label, fmt.Sprintf("%x", sum))...)
		}
		for _, b := range p.Banks {
			windows, err := json.Marshal(b.Windows)
			if err != nil {
				return nil, err
			}
			out = append(out, control.Put("quota_banks", map[string]any{
				"id": b.ID, "provider_id": p.ID, "access": b.Access, "meter": b.Meter,
				"windows_json": string(windows), "probe": b.Probe, "legacy_bank": b.Legacy,
			}))
		}
	}
	return out, nil
}

func account(provider, access, label, key string) []control.Write {
	id := provider + ":" + key
	var source any
	if access == "api_key" {
		source = "legacy"
	}
	return []control.Write{
		control.Put("provider_accounts", map[string]any{"id": id, "provider_id": provider, "kind": access, "label": label, "account_key": key, "state": "active"}),
		control.Put("account_credentials", map[string]any{"account_id": id, "provider_id": provider, "access": access, "key_source": source, "keyring_item": nil, "key_version": nil, "fingerprint": nil}),
	}
}

func flag(b bool) int {
	if b {
		return 1
	}
	return 0
}
