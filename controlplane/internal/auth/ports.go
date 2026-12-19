package auth

import "context"

// The interfaces below stand for internal/keyring, internal/provider,
// internal/store/control and internal/sign, which this package consumes.

// Keyring is the same-user secret store (service "himmel"). A locked store
// returns an error matching ErrLocked.
type Keyring interface {
	Set(ctx context.Context, item string, secret []byte) error
	Get(ctx context.Context, item string) ([]byte, error)
	// Delete of a missing item is not an error.
	Delete(ctx context.Context, item string) error
	// Probe reports whether the store answers.
	Probe(ctx context.Context) error
}

// Capabilities is what the provider registry says about one provider.
type Capabilities struct {
	SignIn bool
	APIKey bool
	// KeyEnv is the variable a runner reads the API key from.
	KeyEnv string
	// LoginCommand is shown to the operator. Himmel never runs it.
	LoginCommand string
}

// Providers is the provider registry.
type Providers interface {
	Capabilities(ctx context.Context, providerID string) (Capabilities, error)
}

// Store is control.db. Accounts returns only rows that pass the signed-state
// verifier, and errors otherwise. Health rows are live class, unsigned.
type Store interface {
	Accounts(ctx context.Context) ([]Account, error)
	Health(ctx context.Context, accountID string) (Health, bool, error)
	PutHealth(ctx context.Context, h Health) error
}

// Mutation is one authority change. Put rows replace the rows of the same ID,
// credential included, all in one commit.
//
// Expect holds the rows Put was derived from: each Put ID must still read
// exactly as its Expect row, or still be absent if it has none. It is part of
// what the operator signs.
type Mutation struct {
	Op     string
	Put    []Account
	Expect []Account
}

// Challenge is what the operator signs.
type Challenge struct {
	ID      string
	Payload []byte
}

// Signer is the signed commit (S.3), the only authority write.
type Signer interface {
	Challenge(ctx context.Context, m Mutation) (Challenge, error)
	// Commit verifies the signature and applies the mutation atomically. m is
	// the mutation the caller checked: unless it is exactly the one stored under
	// challengeID (Op, Put and Expect, credentials included), Commit returns an
	// error matching ErrInvalid, writing nothing. Challenge must therefore keep
	// its own copy of m, not one that shares memory with the caller's.
	//
	// In the same transaction it checks Expect, and returns an error matching
	// ErrStale, writing nothing, if a row has changed.
	//
	// Expect cannot see a newly inserted row, so the same transaction also
	// enforces OR-3 on the accounts as they would read after the mutation: at
	// most one sign-in that is not removed per provider. It returns an error
	// matching ErrSecondSignIn, writing nothing, if there would be more.
	Commit(ctx context.Context, challengeID string, m Mutation, signature []byte) error
}

// ProbeResult is what a zero-quota provider probe reports.
type ProbeResult struct {
	State HealthState
	// Identity is the non-secret hash the CLI reports (an AccountKey).
	Identity string
	Code     string
}

// Prober asks a provider about one account without spending quota.
type Prober interface {
	Probe(ctx context.Context, a Account) (ProbeResult, error)
}
