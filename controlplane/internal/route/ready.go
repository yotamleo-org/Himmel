package route

import (
	"fmt"
	"runtime"
	"time"

	"himmel/controlplane/internal/store/control"
)

type Path struct{ Provider, Access, Bank string }

// Ready reports every missing prerequisite for the derived default chains.
// The caller supplies the login Keychain probe on macOS.
func Ready(tx *control.Tx, paths []Path, now time.Time, keychain func() error) ([]string, error) {
	return ready(tx, paths, now, runtime.GOOS, keychain)
}

func ready(tx *control.Tx, paths []Path, now time.Time, platform string, keychain func() error) ([]string, error) {
	if _, err := control.Verify(tx); err != nil {
		return []string{"control.unverified"}, err
	}
	var missing []string
	if len(paths) == 0 {
		missing = append(missing, "default chains")
	}
	for _, p := range paths {
		var ok bool
		if p.Bank != "" {
			err := tx.QueryRow("SELECT EXISTS(SELECT 1 FROM quota_banks WHERE id=? AND provider_id=? AND access=?)", p.Bank, p.Provider, p.Access).Scan(&ok)
			if err != nil {
				return nil, err
			}
			if !ok {
				missing = append(missing, "bank "+p.Bank)
			}
		}
		err := tx.QueryRow(`SELECT EXISTS(
    SELECT 1 FROM providers p JOIN provider_accounts a ON p.id=a.provider_id
    JOIN account_credentials c ON c.account_id=a.id AND c.access=a.kind
    JOIN credential_health h USING(account_id,access)
    WHERE p.id=? AND p.enabled AND a.kind=? AND a.state='active'
    AND h.health='ok' AND h.checked_at BETWEEN ? AND ?
    AND (h.expires_at IS NULL OR h.expires_at>?)
    AND ((a.kind='api_key' AND p.api_key) OR
         (a.kind='sign_in' AND p.sign_in AND h.observed_identity=a.account_key)))`,
			p.Provider, p.Access, now.Unix()-3600, now.Unix(), now.Unix()).Scan(&ok)
		if err != nil {
			return nil, err
		}
		if !ok {
			missing = append(missing, fmt.Sprintf("%s %s account", p.Provider, p.Access))
		}
	}
	if platform == "darwin" && (keychain == nil || keychain() != nil) {
		missing = append(missing, "login Keychain")
	}
	return missing, nil
}
