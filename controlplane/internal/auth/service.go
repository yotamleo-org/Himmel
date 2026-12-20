package auth

import (
	"context"
	"errors"
	"fmt"
	"strings"
	"sync"
	"time"
)

// Service is the Part C surface. All fields but Now and ServeDown are required.
type Service struct {
	Rules     Rules
	Keyring   Keyring
	Providers Providers
	Store     Store
	Signer    Signer
	Prober    Prober
	// StagingDir records every keyring item this package creates, never a key.
	StagingDir string
	// ServeDown marks an in-process CLI run while `himmel serve` is down (C.7).
	ServeDown bool
	Now       func() time.Time
	// mu keeps Sweep from deleting a key ActivateKey is committing.
	mu sync.Mutex
}

// Pending is an authority change waiting for the operator's signature.
type Pending struct {
	Challenge Challenge
	Mutation  Mutation
}

func (s *Service) now() time.Time {
	if s.Now != nil {
		return s.Now()
	}
	return time.Now()
}

func (s *Service) account(ctx context.Context, id string) (Account, error) {
	rows, err := s.Store.Accounts(ctx)
	if err != nil {
		return Account{}, err
	}
	for _, a := range rows {
		if a.ID == id && a.State != Removed {
			return a, nil
		}
	}
	return Account{}, ErrNoAccount
}

func (s *Service) challenge(ctx context.Context, m Mutation) (Pending, error) {
	c, err := s.Signer.Challenge(ctx, m)
	if err != nil {
		return Pending{}, fmt.Errorf("auth: challenge %s: %w", m.Op, err)
	}
	return Pending{Challenge: c, Mutation: m}, nil
}

func (s *Service) capabilities(ctx context.Context, providerID, label string) (Capabilities, error) {
	if s.ServeDown {
		return Capabilities{}, ErrReadOnly
	}
	if !providerIDPattern.MatchString(providerID) || strings.TrimSpace(label) == "" {
		return Capabilities{}, ErrInvalid
	}
	return s.Providers.Capabilities(ctx, providerID)
}

// checkSignIns enforces OR-3 over rows as they would read after puts.
func (s *Service) checkSignIns(rows, puts []Account) error {
	merged := map[string]Account{}
	for _, a := range rows {
		merged[a.ID] = a
	}
	for _, a := range puts {
		merged[a.ID] = a
	}
	for _, p := range puts {
		if p.Kind != SignIn || p.State == Removed {
			continue
		}
		n := 0
		for _, a := range merged {
			if a.ProviderID == p.ProviderID && a.Kind == SignIn && a.State != Removed {
				n++
			}
		}
		if n > s.Rules.MaxOAuthPerProvider {
			return ErrSecondSignIn
		}
	}
	return nil
}

// addAccount puts a; replaceSignIn also retires the provider's other sign-in.
// One read supplies both the Put rows and their Expect rows.
func (s *Service) addAccount(ctx context.Context, a Account, replaceSignIn bool) (Pending, error) {
	rows, err := s.Store.Accounts(ctx)
	if err != nil {
		return Pending{}, err
	}
	m := Mutation{Op: "account.set"}
	for _, r := range rows {
		if r.ProviderID == a.ProviderID && r.AccountKey == a.AccountKey && r.State != Removed {
			return Pending{}, ErrDuplicateAccount
		}
		if r.ID == a.ID {
			m.Expect = append(m.Expect, r) // a removed row being registered again
		}
		if replaceSignIn && r.ProviderID == a.ProviderID && r.Kind == SignIn && r.State != Removed && r.AccountKey != a.AccountKey {
			m.Expect = append(m.Expect, r)
			r.State, r.Credential = Removed, nil
			m.Put = append(m.Put, r)
		}
	}
	m.Put = append(m.Put, a)
	if err := s.checkSignIns(rows, m.Put); err != nil {
		return Pending{}, err
	}
	return s.challenge(ctx, m)
}

func (s *Service) signInAccount(ctx context.Context, providerID, label, identity string) (Account, error) {
	c, err := s.capabilities(ctx, providerID, label)
	if err != nil {
		return Account{}, err
	}
	if !c.SignIn {
		return Account{}, ErrUnsupported
	}
	if strings.TrimSpace(identity) == "" {
		return Account{}, ErrInvalid
	}
	key := AccountKey(identity)
	return Account{ID: accountID(providerID, SignIn, key), ProviderID: providerID, Kind: SignIn,
		Label: label, AccountKey: key, State: Active, Credential: &Credential{Access: SignIn}}, nil
}

// AddSignIn registers a provider's one sign-in identity. identity is the
// non-secret id the provider's CLI reports.
func (s *Service) AddSignIn(ctx context.Context, providerID, label, identity string) (Pending, error) {
	a, err := s.signInAccount(ctx, providerID, label, identity)
	if err != nil {
		return Pending{}, err
	}
	return s.addAccount(ctx, a, false)
}

// RegisterSignIn is "Register this account" after the operator changed the
// login (C.6): one commit removes the old sign-in and adds the new one.
func (s *Service) RegisterSignIn(ctx context.Context, providerID, label, identity string) (Pending, error) {
	a, err := s.signInAccount(ctx, providerID, label, identity)
	if err != nil {
		return Pending{}, err
	}
	return s.addAccount(ctx, a, true)
}

// AddAPIAccount registers one of any number of API accounts. Its credential is
// legacy (no key material) until a key is staged and activated.
func (s *Service) AddAPIAccount(ctx context.Context, providerID, label string) (Pending, error) {
	c, err := s.capabilities(ctx, providerID, label)
	if err != nil {
		return Pending{}, err
	}
	if !c.APIKey {
		return Pending{}, ErrUnsupported
	}
	key := APIAccountKey(providerID, label)
	return s.addAccount(ctx, Account{ID: accountID(providerID, APIKey, key), ProviderID: providerID,
		Kind: APIKey, Label: label, AccountKey: key, State: Active,
		Credential: &Credential{Access: APIKey, KeySource: SourceLegacy}}, false)
}

// SetState enables, disables or removes an account. Removing drops the
// credential; a keyring item it named is deleted by the next Sweep.
func (s *Service) SetState(ctx context.Context, id string, state AccountState) (Pending, error) {
	if s.ServeDown {
		return Pending{}, ErrReadOnly
	}
	a, err := s.account(ctx, id)
	if err != nil {
		return Pending{}, err
	}
	was := a
	switch state {
	case Active, Disabled:
	case Removed:
		a.Credential = nil
	default:
		return Pending{}, ErrInvalid
	}
	a.State = state
	return s.challenge(ctx, Mutation{Op: "account.set", Put: []Account{a}, Expect: []Account{was}})
}

// Commit applies a signed account change. OR-3 is checked again to fail fast
// if the rows moved since the challenge; Signer.Commit is what enforces it
// atomically.
func (s *Service) Commit(ctx context.Context, p Pending, signature []byte) error {
	if s.ServeDown {
		return ErrReadOnly
	}
	// Key changes commit only through ActivateKey and CommitDeactivate.
	switch p.Mutation.Op {
	case "credential.api_key.set", "credential.api_key.delete":
		return ErrInvalid
	}
	rows, err := s.Store.Accounts(ctx)
	if err != nil {
		return err
	}
	if err := s.checkSignIns(rows, p.Mutation.Put); err != nil {
		return err
	}
	return s.Signer.Commit(ctx, p.Challenge.ID, p.Mutation, signature)
}

// SignInHelp returns the provider's login command for the operator to run.
func (s *Service) SignInHelp(ctx context.Context, providerID string) (string, error) {
	c, err := s.Providers.Capabilities(ctx, providerID)
	if err != nil {
		return "", err
	}
	if !c.SignIn {
		return "", ErrUnsupported
	}
	return c.LoginCommand, nil
}

// Check probes one account now and records the result. A failed probe is
// unknown, and a sign-in identity that differs is identity_mismatch.
func (s *Service) Check(ctx context.Context, id string) (Health, error) {
	a, err := s.account(ctx, id)
	if err != nil {
		return Health{}, err
	}
	res, perr := s.Prober.Probe(ctx, a)
	h := Health{AccountID: a.ID, Access: a.Kind, State: res.State, ObservedIdentity: res.Identity,
		Code: res.Code, CheckedAt: s.now()}
	switch {
	case errors.Is(perr, ErrLocked):
		h.State, h.Code = Locked, "keyring_locked"
	case perr != nil:
		h.State, h.Code = Unknown, "probe_failed"
	case a.Kind == SignIn && res.Identity != "" && res.Identity != a.AccountKey:
		h.State = IdentityMismatch
	case a.Kind == SignIn && res.State == OK && res.Identity == "":
		h.State, h.Code = Unknown, "no_identity"
	}
	if _, known := s.Rules.HealthStates[h.State]; !known {
		h.State, h.Code = Unknown, "unrecognised_state"
	}
	if err := s.Store.PutHealth(ctx, h); err != nil {
		return Health{}, err
	}
	return h, nil
}

// Verdict says whether an account's step may run, and why not.
type Verdict struct {
	Usable bool
	Reason string
}

// Availability applies the skip rules of B.6.3, C.6, C.7 and T13.
func (s *Service) Availability(ctx context.Context, id string) (Verdict, error) {
	a, err := s.account(ctx, id)
	if err != nil {
		return Verdict{}, err
	}
	return s.availability(ctx, a)
}

func (s *Service) availability(ctx context.Context, a Account) (Verdict, error) {
	locked := false
	if err := s.Keyring.Probe(ctx); err != nil {
		if !errors.Is(err, ErrLocked) {
			return Verdict{}, err
		}
		locked = true
	}
	switch {
	case locked && s.ServeDown:
		return Verdict{Reason: "LOCKED"}, nil
	case a.State != Active:
		return Verdict{Reason: "account_" + string(a.State)}, nil
	case a.Credential == nil:
		return Verdict{Reason: "unconfigured"}, nil
	case locked && a.Credential.KeySource == SourceKeyring:
		return Verdict{Reason: "auth_locked"}, nil
	}
	h, state, err := s.health(ctx, a)
	if err != nil {
		return Verdict{}, err
	}
	if a.Kind == SignIn && (state == IdentityMismatch || (state == OK && h.ObservedIdentity != a.AccountKey)) {
		return Verdict{Reason: string(IdentityMismatch)}, nil
	}
	if !s.Rules.HealthStates[state].Usable {
		return Verdict{Reason: "auth_" + string(state)}, nil
	}
	return Verdict{Usable: true}, nil
}

// health returns the row and its effective state: missing or stale is unknown.
func (s *Service) health(ctx context.Context, a Account) (Health, HealthState, error) {
	h, found, err := s.Store.Health(ctx, a.ID)
	if err != nil {
		return Health{}, Unknown, err
	}
	if !found || h.Access != a.Kind || s.now().Sub(h.CheckedAt) > s.Rules.healthMaxAge() {
		return h, Unknown, nil
	}
	return h, h.State, nil
}

// UnregisteredAlert is the operator alert for auth.identity-unregistered.
func UnregisteredAlert(providerID string) string {
	return "Signed in to " + providerID + " as an account Himmel does not know. Register it to use it."
}

// AccountStatus is one row of the read-only status view.
type AccountStatus struct {
	Account Account
	State   HealthState
	Rollup  Rollup
	Verdict Verdict
	Alert   string
}

// Status is the read view. Degraded is true when serve is down, which also
// makes authority read-only.
type Status struct {
	Degraded bool
	ReadOnly bool
	Accounts []AccountStatus
}

// Status reads every account that is not removed. It writes nothing.
func (s *Service) Status(ctx context.Context) (Status, error) {
	rows, err := s.Store.Accounts(ctx)
	if err != nil {
		return Status{}, err
	}
	out := Status{Degraded: s.ServeDown, ReadOnly: s.ServeDown}
	for _, a := range rows {
		if a.State == Removed {
			continue
		}
		v, err := s.availability(ctx, a)
		if err != nil {
			return Status{}, err
		}
		_, state, err := s.health(ctx, a)
		if err != nil {
			return Status{}, err
		}
		st := AccountStatus{Account: a, State: state, Rollup: s.Rules.HealthStates[state].Rollup, Verdict: v}
		if a.Credential == nil {
			st.Rollup = RollupUnconfigured
		}
		if state == IdentityMismatch {
			st.Alert = UnregisteredAlert(a.ProviderID)
		}
		out.Accounts = append(out.Accounts, st)
	}
	return out, nil
}
