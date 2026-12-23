package sign

import (
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"strings"

	"himmel/controlplane/internal/store/control"
)

var singles = map[string]string{
	"provider.set": "providers", "credential.api_key.set": "account_credentials", "credential.api_key.removed": "account_credentials",
	"quota.bank.set": "quota_banks", "quota.policy.set": "quota_policy", "quota.cap.set": "quota_caps",
	"quota.estimate.set": "quota_estimates", "quota.override.set": "quota_overrides", "quota.override.cleared": "quota_overrides",
}
var invalid = errors.New("writes do not match event kind")

func shape(kind string, ws []control.Write) error {
	if len(ws) == 0 {
		return invalid
	}
	if name, ok := singles[kind]; ok {
		del := kind == "quota.override.cleared" || kind == "credential.api_key.removed"
		w := ws[0]
		if len(ws) != 1 || w.Table != name || (w.Op == "delete") != del {
			return invalid
		}
		if name == "account_credentials" {
			fields := w.Row
			if del {
				fields = w.Key
			}
			if fields["access"] != "api_key" {
				return invalid
			}
		}
		return nil
	}
	switch kind {
	case control.Bootstrap:
		for _, w := range ws {
			if w.Op != "put" {
				return invalid
			}
			switch w.Table {
			case "providers", "quota_banks":
			case "provider_accounts":
				if w.Row["state"] != "active" {
					return invalid
				}
			case "account_credentials":
				if w.Row["access"] == "api_key" && w.Row["key_source"] != "legacy" {
					return invalid
				}
			default:
				return invalid
			}
		}
	case "account.set", "account.removed":
		accounts := map[string]bool{}
		removed := 0
		for _, w := range ws {
			if w.Table == "provider_accounts" && w.Op == "put" {
				id, ok := w.Row["id"].(string)
				if !ok || accounts[id] {
					return invalid
				}
				accounts[id] = true
				if w.Row["state"] == "removed" {
					removed++
				}
			} else if w.Table != "account_credentials" {
				return invalid
			}
		}
		if kind == "account.removed" {
			if removed != 1 || len(accounts) != 1 {
				return invalid
			}
		} else if len(accounts)-removed != 1 || removed > 1 {
			return invalid
		}
		for _, w := range ws {
			if w.Table != "account_credentials" {
				continue
			}
			f := w.Row
			if w.Op == "delete" {
				f = w.Key
			}
			id, ok := f["account_id"].(string)
			if !ok || !accounts[id] {
				return invalid
			}
		}
	case "route.policy.set":
		if ws[0].Table != "route_policies" || ws[0].Op != "put" {
			return invalid
		}
		id, ok := ws[0].Row["id"].(string)
		if !ok {
			return invalid
		}
		for _, w := range ws[1:] {
			f := w.Row
			if w.Op == "delete" {
				f = w.Key
			}
			if w.Table != "route_steps" || f["policy_id"] != id {
				return invalid
			}
		}
	default:
		return invalid
	}
	return nil
}

func (s *Service) validate(tx *sql.Tx, kind string) error {
	var bad bool
	if err := tx.QueryRow(`SELECT EXISTS(
 SELECT 1 FROM provider_accounts a JOIN providers p ON p.id=a.provider_id
 LEFT JOIN account_credentials c ON c.account_id=a.id
 WHERE (a.state='removed' AND c.account_id IS NOT NULL)
 OR (a.state!='removed' AND a.kind='sign_in' AND (c.account_id IS NULL OR p.sign_in=0))
 OR (a.state!='removed' AND a.kind='api_key' AND (p.api_key=0 OR (? AND c.account_id IS NULL))))`, kind == control.Bootstrap).Scan(&bad); err != nil {
		return err
	}
	if bad {
		return errors.New("inconsistent provider account or credential")
	}
	switch kind {
	case control.Bootstrap, "quota.bank.set":
		return banks(tx, kind == control.Bootstrap)
	case "route.policy.set":
		if err := tx.QueryRow(`SELECT EXISTS(SELECT 1 FROM route_steps s WHERE s.on_unknown='use' AND NOT EXISTS
   (SELECT 1 FROM quota_banks b WHERE b.provider_id=s.provider_id AND b.access=s.access AND b.meter='pct' AND b.id IN ('claude','codex')))`).Scan(&bad); err != nil {
			return err
		}
		if bad {
			return errors.New("on_unknown use unavailable")
		}
		if s.slots == nil {
			return errors.New("no protected routing catalog")
		}
		slots, err := s.slots(tx)
		if err != nil {
			return err
		}
		return resilient(slots)
	}
	return nil
}

func banks(tx *sql.Tx, bootstrap bool) error {
	if bootstrap {
		var missing bool
		err := tx.QueryRow(`SELECT NOT EXISTS(SELECT 1 FROM providers) OR EXISTS(
   SELECT 1 FROM providers p WHERE p.enabled AND p.sign_in AND NOT EXISTS(
    SELECT 1 FROM provider_accounts a WHERE a.provider_id=p.id AND a.kind='sign_in'))`).Scan(&missing)
		if err != nil {
			return err
		}
		if missing {
			return errors.New("missing inventory")
		}
	}
	rows, err := tx.Query("SELECT id,windows_json FROM quota_banks WHERE meter='pct'")
	if err != nil {
		return err
	}
	defer rows.Close()
	for rows.Next() {
		var id, raw string
		if err = rows.Scan(&id, &raw); err != nil {
			return err
		}
		var windows []string
		if json.Unmarshal([]byte(raw), &windows) != nil || len(windows) == 0 {
			return errors.New("invalid percentage windows")
		}
		for _, w := range windows {
			if w == "5h" || w == "weekly" || w == "model_scoped" {
				continue
			}
			var ok bool
			if err = tx.QueryRow("SELECT EXISTS(SELECT 1 FROM quota_estimates WHERE bank_id=? AND window=?)", id, w).Scan(&ok); err != nil {
				return err
			}
			if !ok {
				return fmt.Errorf("%s window %s lacks an estimate", id, w)
			}
		}
	}
	return rows.Err()
}

// Slot is one protected capability class or review slot after filtering
// disabled and ineligible steps against the effective candidate policy.
type Slot struct {
	Name  string
	Lanes []Lane
}
type Lane struct {
	Provider, Family        string
	NamedOnly, ExplicitOnly bool
}

func resilient(slots []Slot) error {
	if len(slots) == 0 {
		return errors.New("no protected slots")
	}
	var gaps []string
	for _, slot := range slots {
		providers := map[string]bool{}
		for _, l := range slot.Lanes {
			if !l.NamedOnly && !l.ExplicitOnly {
				providers[l.Provider] = true
			}
		}
		if len(providers) == 0 {
			gaps = append(gaps, slot.Name+": no automatic providers")
		}
		for gone := range providers {
			families := map[string]bool{}
			for _, l := range slot.Lanes {
				if !l.NamedOnly && !l.ExplicitOnly && l.Provider != gone && l.Family != "" {
					families[l.Family] = true
				}
			}
			if len(families) < 2 {
				gaps = append(gaps, fmt.Sprintf("%s: removing %s leaves %d families", slot.Name, gone, len(families)))
			}
		}
	}
	if len(gaps) > 0 {
		return errors.New(strings.Join(gaps, ", "))
	}
	return nil
}
