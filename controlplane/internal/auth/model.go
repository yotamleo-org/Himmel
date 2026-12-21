// Package auth holds provider accounts, credentials, health, identity and API
// key staging (design v5, Part C). It never signs in, never reads a provider's
// credential file, and writes authority only through a Signer.
package auth

import (
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"regexp"
	"time"
)

// Kind is an account's single access path.
type Kind string

// Access paths.
const (
	SignIn Kind = "sign_in"
	APIKey Kind = "api_key"
)

// AccountState is the signed lifecycle state of an account.
type AccountState string

// Account states.
const (
	Active   AccountState = "active"
	Disabled AccountState = "disabled"
	Removed  AccountState = "removed"
)

// Key sources of an api_key credential.
const (
	SourceKeyring = "keyring"
	SourceLegacy  = "legacy" // today's resolution; names no key material
)

// Credential is one account_credentials row.
type Credential struct {
	Access      Kind
	KeySource   string
	KeyringItem string
	KeyVersion  int
	Fingerprint string
}

// Account is one identity at one provider with at most one credential.
type Account struct {
	ID         string
	ProviderID string
	Kind       Kind
	Label      string
	AccountKey string
	State      AccountState
	Credential *Credential
}

// HealthState is the stored credential_health value (C.4).
type HealthState string

// Health states.
const (
	OK               HealthState = "ok"
	Expiring         HealthState = "expiring"
	Expired          HealthState = "expired"
	SignedOut        HealthState = "signed_out"
	Locked           HealthState = "locked"
	Rejected         HealthState = "rejected"
	RateLimited      HealthState = "rate_limited"
	NotInstalled     HealthState = "not_installed"
	IdentityMismatch HealthState = "identity_mismatch"
	Unknown          HealthState = "unknown"
)

// Rollup is the coarse status shown for an account.
type Rollup string

// Rollups.
const (
	RollupOK           Rollup = "ok"
	RollupDegraded     Rollup = "degraded"
	RollupExpired      Rollup = "expired"
	RollupRevoked      Rollup = "revoked"
	RollupUnconfigured Rollup = "unconfigured"
)

// Health is one live-class credential_health row.
type Health struct {
	AccountID        string
	Access           Kind
	State            HealthState
	ObservedIdentity string
	Code             string
	CheckedAt        time.Time
}

// Refusals.
var (
	ErrSecondSignIn        = errors.New("auth: provider already has its one sign-in account")
	ErrDuplicateAccount    = errors.New("auth: account already registered")
	ErrNoAccount           = errors.New("auth: no such account")
	ErrUnsupported         = errors.New("auth: provider does not offer this access path")
	ErrInvalid             = errors.New("auth: invalid input")
	ErrReadOnly            = errors.New("auth: serve is down, authority is read-only")
	ErrLocked              = errors.New("auth_locked: keyring is locked")
	ErrFingerprintMismatch = errors.New("auth_fingerprint_mismatch")
	ErrRunnerNotListed     = errors.New("auth: runner may not receive a key")
	ErrNoKey               = errors.New("auth: no activated keyring key")
	ErrStale               = errors.New("auth: staged change is stale")
)

var providerIDPattern = regexp.MustCompile(`^[a-z0-9][a-z0-9_-]{0,63}$`)

// AccountKey is the 16-hex canonical identity hash of a non-secret id, the same
// rule as scripts/lib/usage-cache-identity.sh.
func AccountKey(nonSecretID string) string {
	sum := sha256.Sum256([]byte(nonSecretID))
	return hex.EncodeToString(sum[:])[:16]
}

// APIAccountKey is the identity hash of an API account, known only by label.
func APIAccountKey(providerID, label string) string { return AccountKey(providerID + ":" + label) }

func accountID(providerID string, kind Kind, key string) string {
	return providerID + "." + string(kind) + "." + key
}

func fingerprint(key []byte) string {
	sum := sha256.Sum256(key)
	return hex.EncodeToString(sum[:])
}
